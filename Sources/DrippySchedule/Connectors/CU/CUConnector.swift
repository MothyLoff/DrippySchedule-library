//
//  CUConnector.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Foundation
@preconcurrency import Combine


/// Connector for Центральный Университет.
///
/// Authentication: 3-step Keycloak SSO + SMS OTP. The flow is fragile - it
/// parses runtime HTML pages with regex to extract action URLs.
///
/// Schedule API: my.centraluniversity.ru/api/micro-lms/students/me/timetables
/// returns the whole semester as rule-based records in one call. No range
/// parameters supported.
///
/// Sessions are maintained via cookies (cu_session + bff.cookie). The BFF
/// silently refreshes the inner JWT on each request, so the client does not
/// need its own refresh flow - only periodic pings to keep cookies warm.
actor CUConnector: Connector {
    
    
    // MARK: - Identity
    
    nonisolated let university: University = .cu
    
    nonisolated var statusPublisher: AnyPublisher<University.Status, Never> {
        statusSubject.eraseToAnyPublisher()
    }
    private nonisolated let statusSubject = CurrentValueSubject<University.Status, Never>(
        .needsReauth(reason: .unknown)
    )
    
    
    // MARK: - Dependencies
    
    private let httpClient: HTTPClient
    private let keychainStore: KeychainStore
    private var cookieJar: CookieJar
    
    private let keychainAccount = "cu.cookies"
    
    
    // MARK: - In-memory state
    
    /// Captured during step 3 of authentication, used by submitOTP/resendOTP.
    private var pendingOTPAction: URL?
    
    /// User credentials retained only between password POST and OTP verification.
    /// Used by resendOTP to repeat step 3 without asking the user again.
    private var pendingCredentials: (email: String, password: String)?
    
    private var profile: UserProfile?
    
    
    // MARK: - Init
    
    init(keychain: KeychainStore, httpClient: HTTPClient? = nil) {
        self.keychainStore = keychain
        self.httpClient = httpClient ?? HTTPClient(session: Self.makeSessionWithoutCookies())
        self.cookieJar = CookieJar()
    }
    
    /// Custom URLSession with cookies and automatic redirects disabled.
    /// Cookies are managed via CookieJar (persisted to Keychain).
    /// Redirects are followed manually by `getFollowing` so that cookies
    /// are applied on each hop — URLSession's auto-redirect drops them
    /// because httpCookieStorage is nil.
    private static let noRedirectDelegate = NoRedirectDelegate()

    private static func makeSessionWithoutCookies() -> URLSession {
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        return URLSession(
            configuration: config,
            delegate: noRedirectDelegate,
            delegateQueue: nil
        )
    }
    
    
    // MARK: - Bootstrap
    
    func bootstrap() async {
        let stored: CookieJar?
        do {
            stored = try keychainStore.load(CookieJar.self, account: keychainAccount)
        } catch {
            statusSubject.send(.needsReauth(reason: .unknown))
            return
        }
        
        guard let stored else {
            statusSubject.send(.needsReauth(reason: .unknown))
            return
        }
        
        self.cookieJar = stored
        cookieJar.purgeExpired(now: Date())
        
        do {
            try await ensureValidSession()
        } catch {
            // ensureValidSession already published a status.
        }
    }
    
    
    // MARK: - Authentication (multi-step)
    
    func beginAuth(email: String, password: String) async throws -> AuthState {
        // Reset any prior in-flight flow.
        cookieJar = CookieJar()
        pendingOTPAction = nil
        pendingCredentials = nil
        
        // Step 1: GET email page from Keycloak.
        let emailPage = try await getAuthInitialPage()
        guard let loginAction = CUHTMLParser.extractLoginAction(from: emailPage) else {
            throw ScheduleError.internalError(reason: "Could not find loginAction in email page")
        }
        guard CUHTMLParser.activePage(in: emailPage) == "emailLogin" else {
            throw ScheduleError.internalError(reason: "Unexpected initial activePage")
        }
        
        // Step 2: POST email.
        let passwordPage = try await postForm(
            to: loginAction,
            fields: ["username": email, "credentialId": ""]
        )
        guard CUHTMLParser.activePage(in: passwordPage) == "password" else {
            throw ScheduleError.internalError(reason: "Did not reach password page after email")
        }
        guard let registrationAction = CUHTMLParser.extractAction(from: passwordPage) else {
            throw ScheduleError.internalError(reason: "Could not find action on password page")
        }
        
        // Step 3: POST password.
        let otpPage = try await postForm(
            to: registrationAction,
            fields: ["password": password, "credentialId": ""]
        )
        
        // Server may return the password page again on wrong password.
        let active = CUHTMLParser.activePage(in: otpPage)
        if active == "password" {
            throw ScheduleError.wrongCredentials
        }
        guard active == "otp" else {
            throw ScheduleError.internalError(reason: "Did not reach OTP page: activePage=\(active ?? "nil")")
        }
        
        guard let otpAction = CUHTMLParser.extractAction(from: otpPage) else {
            throw ScheduleError.internalError(reason: "Could not find action on OTP page")
        }
        
        self.pendingOTPAction = otpAction
        self.pendingCredentials = (email, password)
        
        return .needsOTP
    }
    
    func submitOTP(code: String) async throws -> UserProfile {
        guard let otpAction = pendingOTPAction else {
            throw ScheduleError.internalError(reason: "submitOTP called without active flow")
        }
        
        // Step 4: POST OTP. The server replies with 302 - we must capture
        // Location ourselves rather than following automatically (URLSession
        // follow gives 405 on the callback).
        var request = URLRequest(url: otpAction)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded",
                         forHTTPHeaderField: "Content-Type")
        request.httpBody = HTTPClient.encodeForm(["code": code, "credentialId": ""])
        applyCookies(to: &request)
        
        let (_, response) = try await httpClient.rawSend(request)
        ingestCookies(from: response)
        
        switch response.statusCode {
        case 302, 303:
            break
        case 200:
            // 200 means server returned the OTP page again - wrong code.
            throw ScheduleError.wrongOTP
        default:
            throw ScheduleError.internalError(
                reason: "Unexpected OTP status \(response.statusCode)"
            )
        }
        
        guard let location = response.value(forHTTPHeaderField: "Location"),
              let callbackURL = URL(string: location) else {
            throw ScheduleError.internalError(reason: "No Location header after OTP")
        }
        
        // Step 5: GET the callback URL. This sets cu_session and bff.cookie.
        try await getFollowing(callbackURL)
        
        // Step 6: fetch profile to confirm session is alive.
        let userProfile = try await fetchAccountMe()
        
        // Persist cookies.
        try keychainStore.save(cookieJar, account: keychainAccount)
        
        self.profile = userProfile
        self.pendingOTPAction = nil
        self.pendingCredentials = nil
        statusSubject.send(.ok)
        return userProfile
    }
    
    func resendOTP() async throws {
        guard let creds = pendingCredentials else {
            throw ScheduleError.internalError(reason: "resendOTP without pending flow")
        }
        
        // Easiest reliable way to retrigger SMS: re-run the full pre-OTP flow.
        // Server invalidates the previous code and sends a new one.
        let outcome = try await beginAuth(email: creds.email, password: creds.password)
        guard case .needsOTP = outcome else {
            throw ScheduleError.internalError(reason: "resendOTP reached unexpected state")
        }
    }
    
    
    // MARK: - Session maintenance
    
    func ensureValidSession() async throws {
        do {
            self.profile = try await fetchAccountMe()
            statusSubject.send(.ok)
        } catch ScheduleError.internalError {
            statusSubject.send(.needsReauth(reason: .cookieExpired))
            throw ScheduleError.internalError(reason: "CU session dead")
        } catch {
            // Network errors, server errors, etc. — don't change auth status,
            // just propagate so refresh retries later.
            throw error
        }
    }
    
    
    // MARK: - Fetching rules
    
    func fetchRules(in range: DateInterval) async throws -> [Rule] {
        // CU /timetables ignores range parameters and returns the whole semester.
        let url = URL(string: "\(CUConstants.baseURL)/api/micro-lms/students/me/timetables")!
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        applyCookies(to: &request)
        
        let response: [CUTimetableDTO]
        do {
            response = try await httpClient.send(request, decoding: [CUTimetableDTO].self)
        } catch let error as HTTPError {
            throw Self.mapFetchError(error)
        }
        
        // Update cookies if the BFF refreshed bff.cookie on this response.
        // (httpClient.send does not surface response headers, so cookie refresh
        // for fetchRules is done lazily; CU server tolerates aging cookies.)
        
        return Self.flattenToRules(response)
    }
    
    
    // MARK: - Profile
    
    func fetchProfile() async throws -> UserProfile {
        if let profile {
            return profile
        }
        return try await fetchAccountMe()
    }
    
    
    // MARK: - Logout
    
    func logout() async {
        try? keychainStore.delete(account: keychainAccount)
        cookieJar = CookieJar()
        profile = nil
        pendingOTPAction = nil
        pendingCredentials = nil
        statusSubject.send(.needsReauth(reason: .unknown))
    }
    
    
    // MARK: - Auth flow helpers
    
    private func getAuthInitialPage() async throws -> String {
        var components = URLComponents(string: "\(CUConstants.idpURL)/realms/\(CUConstants.realm)/protocol/openid-connect/auth")!
        components.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: CUConstants.clientId),
            URLQueryItem(name: "scope", value: CUConstants.scope),
            URLQueryItem(name: "redirect_uri", value: CUConstants.redirectURI)
        ]

        let (data, _) = try await getFollowingData(components.url!)
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func postForm(to url: URL, fields: [String: String]) async throws -> String {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded",
                         forHTTPHeaderField: "Content-Type")
        request.setValue(CUConstants.idpURL, forHTTPHeaderField: "Origin")
        request.setValue("\(CUConstants.idpURL)/", forHTTPHeaderField: "Referer")
        request.httpBody = HTTPClient.encodeForm(fields)
        applyCookies(to: &request)

        let (data, response) = try await httpClient.rawSend(request)
        ingestCookies(from: response)

        if (300..<400).contains(response.statusCode),
           let location = response.value(forHTTPHeaderField: "Location"),
           let next = URL(string: location, relativeTo: url) {
            let (redirectData, _) = try await getFollowingData(next)
            return String(data: redirectData, encoding: .utf8) ?? ""
        }

        return String(data: data, encoding: .utf8) ?? ""
    }
    
    /// Follows a redirect chain manually, capturing all cookies along the way.
    /// Used for the post-OTP callback that sets the main session cookies.
    private func getFollowing(_ initialURL: URL) async throws {
        _ = try await getFollowingData(initialURL)
    }

    /// Follows a redirect chain manually, returning the final response body.
    /// Cookies are applied on each hop so that session cookies propagate correctly.
    private func getFollowingData(_ initialURL: URL, maxRedirects: Int = 10) async throws -> (Data, HTTPURLResponse) {
        var currentURL = initialURL
        for _ in 0..<maxRedirects {
            var request = URLRequest(url: currentURL)
            request.httpMethod = "GET"
            applyCookies(to: &request)

            let (data, response) = try await httpClient.rawSend(request)
            ingestCookies(from: response)

            if (300..<400).contains(response.statusCode),
               let location = response.value(forHTTPHeaderField: "Location"),
               let next = URL(string: location, relativeTo: currentURL) {
                currentURL = next
                continue
            }
            return (data, response)
        }
        throw ScheduleError.internalError(reason: "Too many redirects in callback chain")
    }
    
    private func fetchAccountMe() async throws -> UserProfile {
        let url = URL(string: "\(CUConstants.baseURL)/api/account/me")!
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        applyCookies(to: &request)
        
        let dto: CUAccountMeDTO
        do {
            dto = try await httpClient.send(request, decoding: CUAccountMeDTO.self)
        } catch let error as HTTPError {
            throw Self.mapAuthError(error)
        }
        
        return UserProfile(
            university: .cu,
            subjectId: dto.sub,
            email: dto.email,
            fullName: dto.name,
            givenName: dto.given_name,
            familyName: dto.family_name
        )
    }
    
    
    // MARK: - Cookie helpers
    
    private func applyCookies(to request: inout URLRequest) {
        if let url = request.url, let header = cookieJar.header(for: url) {
            request.setValue(header, forHTTPHeaderField: "Cookie")
        }
    }
    
    private func ingestCookies(from response: HTTPURLResponse) {
        cookieJar.ingest(from: response)
    }
    
    
    // MARK: - Error mapping
    
    private static func mapAuthError(_ error: HTTPError) -> ScheduleError {
        switch error {
        case .unauthorized:        return .internalError(reason: "CU 401 during auth")
        case .rateLimited(let r):  return .rateLimited(retryAfter: r)
        case .network:             return .networkUnavailable
        case .serverError(let c):  return .serverError(code: c, message: nil)
        case .decoding:            return .internalError(reason: "CU response decoding failed")
        case .wafBlocked:          return .wafBlocked
        case .other(let c):        return .serverError(code: c, message: nil)
        }
    }
    
    private static func mapFetchError(_ error: HTTPError) -> ScheduleError {
        switch error {
        case .unauthorized:        return .internalError(reason: "CU session lost during fetch")
        case .rateLimited(let r):  return .rateLimited(retryAfter: r)
        case .network:             return .networkUnavailable
        case .serverError(let c):  return .serverError(code: c, message: nil)
        case .decoding:            return .internalError(reason: "Timetable decoding failed")
        case .wafBlocked:          return .wafBlocked
        case .other(let c):        return .serverError(code: c, message: nil)
        }
    }
    
    
    // MARK: - Rule construction
    
    /// Converts CU timetable DTOs (which are already rule-based) directly to Rules.
    /// No folding needed - CU's API returns the recurrence form natively.
    private static func flattenToRules(_ courses: [CUTimetableDTO]) -> [Rule] {
        var result: [Rule] = []
        let timeZone = TimeZone(identifier: "Europe/Moscow") ?? .current
        
        for course in courses {
            for row in course.eventRows {
                guard let rule = makeRule(
                    from: row,
                    course: course,
                    timeZone: timeZone
                ) else { continue }
                result.append(rule)
            }
        }
        return result
    }
    
    private static func makeRule(
        from row: CUTimetableDTO.EventRow,
        course: CUTimetableDTO,
        timeZone: TimeZone
    ) -> Rule? {
        let event = row.calendarEvent
        let schedule = event.schedule
        
        guard let validFrom = parseDate(schedule.startDate),
              let validTo = parseDate(schedule.endDate),
              let startTime = TimeOfDay(schedule.startTime),
              let endTime = TimeOfDay(schedule.endTime),
              let dayOfWeek = isoDayOfWeek(fromName: schedule.dayOfWeek) else {
            return nil
        }
        
        let kind = LessonKind.from(rawAPIValue: event.eventType)
        let location: Location? = {
            guard let loc = event.location, !loc.isEmpty else { return nil }
            return Location(auditorium: loc, building: nil)
        }()
        let lecturers: [Lecturer] = {
            guard let host = event.host else { return [] }
            return [Lecturer(fullName: host.name, email: host.email, externalId: nil)]
        }()
        
        return Rule(
            university: .cu,
            courseId: "cu:\(course.courseId)",
            courseName: course.courseName,
            kind: kind,
            validFrom: validFrom,
            validTo: validTo,
            dayOfWeek: dayOfWeek,
            startTime: startTime,
            endTime: endTime,
            timeZone: timeZone,
            intervalWeeks: max(1, schedule.interval),
            anchorDate: validFrom,
            location: location,
            lecturers: lecturers,
            exceptions: [],
            externalIds: ["calendarEventId": event.calendarEventId]
        )
    }
    
    private static func parseDate(_ string: String) -> Date? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(identifier: "Europe/Moscow") ?? .current
        return formatter.date(from: string)
    }
    
    private static func isoDayOfWeek(fromName name: String) -> Int? {
        switch name.lowercased() {
        case "monday":    return 1
        case "tuesday":   return 2
        case "wednesday": return 3
        case "thursday":  return 4
        case "friday":    return 5
        case "saturday":  return 6
        case "sunday":    return 7
        default:          return nil
        }
    }


}


private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
