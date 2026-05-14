//
//  HSEConnector.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Foundation
@preconcurrency import Combine


/// Connector for НИУ ВШЭ.
///
/// Authentication: OAuth 2.0 Resource Owner Password Credentials (ROPC) against
/// saml.hse.ru/realms/hse. Single-step flow - no OTP. Tokens live in Keychain.
///
/// Schedule API: api.hseapp.ru/v3/ruz/lessons returns flat lesson events for
/// one week. To produce rule-based storage, we fold weeks together via
/// `Fold.fold(_:)` in Domain.
///
/// WAF protection: Qrator blocks unfamiliar User-Agent values. The default
/// header set mimics HSE App X for iOS; overrides can be supplied via
/// DefaultsStore.hseHeaderOverride.
actor HSEConnector: Connector {
    
    
    // MARK: - Identity
    
    nonisolated let university: University = .hse
    
    nonisolated var statusPublisher: AnyPublisher<University.Status, Never> {
        statusSubject.eraseToAnyPublisher()
    }
    private nonisolated let statusSubject = CurrentValueSubject<University.Status, Never>(
        .needsReauth(reason: .unknown)
    )
    
    
    // MARK: - Dependencies
    
    private let httpClient: HTTPClient
    private let keychainStore: KeychainStore
    private let defaultsStore: DefaultsStore
    
    private let keychainAccount = "hse.tokens"
    
    
    // MARK: - In-memory state
    
    private var tokens: HSETokens?
    private var profile: UserProfile?
    
    
    // MARK: - Init
    
    init(keychain: KeychainStore, defaults: DefaultsStore, httpClient: HTTPClient? = nil) {
        self.keychainStore = keychain
        self.defaultsStore = defaults
        self.httpClient = httpClient ?? HTTPClient(session: .shared)
    }
    
    
    // MARK: - Bootstrap
    
    func bootstrap() async {
        // Try to restore tokens from Keychain.
        let stored: HSETokens?
        do {
            stored = try keychainStore.load(HSETokens.self, account: keychainAccount)
        } catch {
            // Corrupted Keychain entry. Treat as no credentials.
            statusSubject.send(.needsReauth(reason: .unknown))
            return
        }
        
        guard let stored else {
            statusSubject.send(.needsReauth(reason: .unknown))
            return
        }
        
        self.tokens = stored
        
        // Try to extract profile from JWT - cheap, no network.
        if let profile = Self.parseProfile(fromAccessToken: stored.accessToken) {
            self.profile = profile
        }
        
        // Validate session. ensureValidSession refreshes if needed and
        // updates statusSubject accordingly.
        do {
            try await ensureValidSession()
        } catch {
            // ensureValidSession already published the appropriate status.
        }
    }
    
    
    // MARK: - Authentication (ROPC, single-step)
    
    func beginAuth(email: String, password: String) async throws -> AuthState {
        
        Log.auth.info("HSE sign-in attempt for \(email, privacy: .private)")
        
        let body: [String: String] = [
            "grant_type": "password",
            "client_id": HSEConstants.clientId,
            "username": email,
            "password": password,
            "scope": HSEConstants.scope
        ]
        
        let request = makeTokenRequest(formFields: body)
        let response: HSETokenResponse
        do {
            response = try await httpClient.sendForm(
                request,
                fields: body,
                decoding: HSETokenResponse.self
            )
        } catch let error as HTTPError {
            
            Log.auth.error("HSE refresh failed: \(error.localizedDescription, privacy: .private)")
            
            throw Self.mapAuthError(error)
        }
        
        let newTokens = HSETokens(from: response)
        try keychainStore.save(newTokens, account: keychainAccount)
        self.tokens = newTokens
        
        guard let profile = Self.parseProfile(fromAccessToken: newTokens.accessToken) else {
            throw ScheduleError.internalError(reason: "Failed to parse JWT after sign-in")
        }
        self.profile = profile
        
        statusSubject.send(.ok)
        return .completed(profile)
    }
    
    func submitOTP(code: String) async throws -> UserProfile {
        throw ScheduleError.internalError(reason: "OTP not supported by HSE connector")
    }
    
    func resendOTP() async throws {
        throw ScheduleError.internalError(reason: "OTP not supported by HSE connector")
    }
    
    
    // MARK: - Session maintenance
    
    func ensureValidSession() async throws {
        guard let current = tokens else {
            statusSubject.send(.needsReauth(reason: .unknown))
            throw ScheduleError.internalError(reason: "No tokens loaded")
        }
        
        // Refresh dead?
        if current.isRefreshDead {
            statusSubject.send(.needsReauth(reason: .refreshTokenExpired))
            throw ScheduleError.internalError(reason: "Refresh token expired")
        }
        
        // Access still fresh enough?
        if !current.isAccessExpiringSoon {
            statusSubject.send(.ok)
            return
        }
        
        // Otherwise: refresh.
        try await refreshTokens()
    }
    
    private func refreshTokens() async throws {
        guard let current = tokens else {
            statusSubject.send(.needsReauth(reason: .unknown))
            throw ScheduleError.internalError(reason: "No tokens loaded for refresh")
        }
        
        let body: [String: String] = [
            "grant_type": "refresh_token",
            "client_id": HSEConstants.clientId,
            "refresh_token": current.refreshToken
        ]
        let request = makeTokenRequest(formFields: body)
        
        do {
            let response = try await httpClient.sendForm(
                request,
                fields: body,
                decoding: HSETokenResponse.self
            )
            let newTokens = HSETokens(from: response)
            // Atomic: save first, only then update memory.
            try keychainStore.save(newTokens, account: keychainAccount)
            self.tokens = newTokens
            statusSubject.send(.ok)
            
        } catch let error as HTTPError {
            // 400/401 from the token endpoint means refresh is dead.
            if case .unauthorized = error {
                statusSubject.send(.needsReauth(reason: .refreshTokenExpired))
                throw ScheduleError.internalError(reason: "Refresh rejected")
            }
            throw Self.mapAuthError(error)
        }
    }
    
    
    // MARK: - Fetching rules
    
    func fetchRules(in range: DateInterval) async throws -> [Rule] {
        Log.core.debug("fetchRules: entered")
        guard let tokens else {
            throw ScheduleError.internalError(reason: "No tokens for fetchRules")
        }
        guard let profile else {
            throw ScheduleError.internalError(reason: "No profile for fetchRules")
        }
        Log.core.debug("fetchRules: got post guards")
        
        // HSE returns lessons per week. We fetch all weeks intersecting the range
        // in parallel — fetching 30+ weeks sequentially takes ~15s.
        let weeks = Self.mondays(in: range)
        let email = profile.email
        let accessToken = tokens.accessToken

        Log.core.debug("fetchRules: pre appending, weeks=\(weeks.count)")

        let allLessons: [HSELessonDTO] = try await withThrowingTaskGroup(
            of: [HSELessonDTO].self
        ) { group in
            for monday in weeks {
                group.addTask { [self] in
                    try await self.fetchLessons(
                        startingFromMonday: monday,
                        email: email,
                        accessToken: accessToken
                    )
                }
            }
            var collected: [HSELessonDTO] = []
            for try await lessons in group {
                collected.append(contentsOf: lessons)
            }
            return collected
        }

        Log.core.debug("fetchRules: got post appending, lessons=\(allLessons.count)")
        
        // Fold flat events into recurring rules.
        return Fold.fold(events: allLessons, university: .hse)
    }
    
    private func fetchLessons(
        startingFromMonday monday: Date,
        email: String,
        accessToken: String
    ) async throws -> [HSELessonDTO] {
        
        Log.core.debug("fetchLessons: entered")
        
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        let dateString = formatter.string(from: monday)
        
        var components = URLComponents(string: "\(HSEConstants.appAPI)/v3/ruz/lessons")!
        components.queryItems = [
            URLQueryItem(name: "email", value: email),
            URLQueryItem(name: "start", value: dateString)
        ]
        
        var request = URLRequest(url: components.url!)
        request.httpMethod = "GET"
        applyMandatoryHeaders(to: &request)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        
        Log.core.debug("fetchLessons: post-request")
        
        do {
            return try await httpClient.send(request, decoding: [HSELessonDTO].self)
        } catch let error as HTTPError {
            throw Self.mapFetchError(error)
        }
    }
    
    
    // MARK: - Profile
    
    func fetchProfile() async throws -> UserProfile {
        if let profile {
            return profile
        }
        // Profile is normally extracted from JWT during bootstrap/auth.
        // If we got here without it, something is wrong upstream.
        throw ScheduleError.internalError(reason: "Profile unavailable")
    }
    
    
    // MARK: - Logout
    
    func logout() async {
        try? keychainStore.delete(account: keychainAccount)
        self.tokens = nil
        self.profile = nil
        statusSubject.send(.needsReauth(reason: .unknown))
    }
    
    
    // MARK: - Helpers
    
    private func makeTokenRequest(formFields: [String: String]) -> URLRequest {
        var request = URLRequest(url: HSEConstants.tokenEndpoint)
        request.httpMethod = "POST"
        applyMandatoryHeaders(to: &request)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        return request
    }
    
    /// Applies User-Agent, x-ios-build and Accept-Language headers required by
    /// HSE's WAF. Allows runtime override via DefaultsStore.hseHeaderOverride.
    private func applyMandatoryHeaders(to request: inout URLRequest) {
        let override = defaultsStore.readHSEHeaderOverride()
        let userAgent = override?.userAgent ?? HSEConstants.defaultUserAgent
        let iOSBuild = override?.xIOSBuild ?? HSEConstants.defaultIOSBuild
        
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(iOSBuild, forHTTPHeaderField: "x-ios-build")
        request.setValue(HSEConstants.acceptLanguage, forHTTPHeaderField: "Accept-Language")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
    }
    
    /// Lists all Mondays whose week intersects the range.
    private static func mondays(in range: DateInterval) -> [Date] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Moscow") ?? .current
        calendar.firstWeekday = 2 // Monday
        
        guard let firstWeek = calendar.dateInterval(of: .weekOfYear, for: range.start) else {
            return []
        }
        var cursor = firstWeek.start
        var result: [Date] = []
        while cursor < range.end {
            result.append(cursor)
            guard let next = calendar.date(byAdding: .weekOfYear, value: 1, to: cursor) else {
                break
            }
            cursor = next
        }
        return result
    }
    
    /// Extracts a UserProfile from JWT claims.
    private static func parseProfile(fromAccessToken token: String) -> UserProfile? {
        guard let claims = JWT.parsePayload(token) else { return nil }
        guard let sub = claims["sub"] as? String,
              let email = claims["email"] as? String,
              let name = claims["name"] as? String
        else { return nil }
        
        return UserProfile(
            university: .hse,
            subjectId: sub,
            email: email,
            fullName: name,
            givenName: claims["given_name"] as? String,
            familyName: claims["family_name"] as? String
        )
    }
    
    /// Maps HTTPError (raw network/decoder layer) to ScheduleError for the auth path.
    private static func mapAuthError(_ error: HTTPError) -> ScheduleError {
        switch error {
        case .unauthorized:        return .wrongCredentials
        case .wafBlocked:          return .wafBlocked
        case .rateLimited(let r):  return .rateLimited(retryAfter: r)
        case .network:             return .networkUnavailable
        case .serverError(let c):  return .serverError(code: c, message: nil)
        case .decoding:            return .internalError(reason: "Token response parsing failed")
        case .other(let c):        return .serverError(code: c, message: nil)
        }
    }
    
    private static func mapFetchError(_ error: HTTPError) -> ScheduleError {
        switch error {
        case .unauthorized:        return .internalError(reason: "Unexpected 401 during fetch")
        case .wafBlocked:          return .wafBlocked
        case .rateLimited(let r):  return .rateLimited(retryAfter: r)
        case .network:             return .networkUnavailable
        case .serverError(let c):  return .serverError(code: c, message: nil)
        case .decoding:            return .internalError(reason: "Lesson response parsing failed")
        case .other(let c):        return .serverError(code: c, message: nil)
        }
    }
    
    
}


// MARK: - Internal types


/// Token pair stored in Keychain.
struct HSETokens: Codable, Sendable {
    
    let accessToken: String
    let refreshToken: String
    let accessExpiresAt: Date
    let refreshExpiresAt: Date
    
    init(from response: HSETokenResponse) {
        self.accessToken = response.access_token
        self.refreshToken = response.refresh_token
        self.accessExpiresAt = Date().addingTimeInterval(TimeInterval(response.expires_in))
        self.refreshExpiresAt = Date().addingTimeInterval(TimeInterval(response.refresh_expires_in))
    }
    
    var isAccessExpiringSoon: Bool {
        Date().addingTimeInterval(360) >= accessExpiresAt
    }
    
    var isRefreshDead: Bool {
        Date() >= refreshExpiresAt
    }
}


/// Raw decoder for /token response body.
struct HSETokenResponse: Decodable {
    let access_token: String
    let refresh_token: String
    let expires_in: Int
    let refresh_expires_in: Int
}





