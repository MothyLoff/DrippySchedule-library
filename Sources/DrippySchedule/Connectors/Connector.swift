//
//  Connector.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Foundation
import Combine



/// Internal abstraction over a single university backend.
///
/// One concrete connector exists per supported `University` case
/// (HSEConnector, CUConnector). Connectors are owned by `Schedule` and
/// are not exposed publicly. They encapsulate all source-specific logic:
/// authentication flow, session refresh, network requests, and parsing.
///
/// Conforming types are reference types (AnyObject) because they hold
/// mutable state (tokens, cookies, in-flight tasks) and must be observable
/// via Combine publishers.
protocol Connector: AnyObject, Sendable {
    
    
    // MARK: - Identity
    
    /// The university this connector serves.
    var university: University { get }
    
    
    // MARK: - Observable state
    
    /// Emits the current authentication status whenever it changes.
    /// Schedule subscribes to this publisher to update `statusByUniversity`.
    var statusPublisher: AnyPublisher<University.Status, Never> { get }
    
    
    // MARK: - Lifecycle
    
    /// Restores in-memory state (tokens, cookies) from Keychain at app startup.
    /// Performs a lightweight session validity check.
    /// Updates statusPublisher with the resulting status.
    ///
    /// Called once per connector during Schedule's bootstrap phase.
    /// Safe to call when no credentials exist - leaves status as .needsReauth.
    func bootstrap() async
    
    
    // MARK: - Authentication
    
    /// Starts the authentication flow with user-provided credentials.
    ///
    /// For single-step flows (HSE ROPC), returns .completed with the profile
    /// and persists credentials to Keychain before returning.
    ///
    /// For multi-step flows (CU Keycloak + SMS), performs the initial steps
    /// up to the OTP challenge and returns .needsOTP. Caller is expected to
    /// invoke submitOTP(code:) on this connector to complete the flow.
    ///
    /// - Throws: ScheduleError.wrongCredentials, .networkUnavailable,
    ///           .wafBlocked, .serverError, .internalError.
    func beginAuth(email: String, password: String) async throws -> AuthState
    
    /// Submits the SMS verification code to complete a multi-step auth flow.
    /// Only valid after beginAuth returned .needsOTP for this connector.
    ///
    /// On success, persists credentials to Keychain and returns the profile.
    ///
    /// - Throws: ScheduleError.wrongOTP, .otpExpired, .networkUnavailable,
    ///           .internalError (including "OTP not supported" for connectors
    ///           that do not require an OTP step).
    func submitOTP(code: String) async throws -> UserProfile
    
    /// Requests a fresh SMS code from the server. Invalidates the previous code.
    /// Only valid after beginAuth returned .needsOTP for this connector.
    ///
    /// - Throws: ScheduleError.otpExpired (if the intermediate session is dead
    ///           and the flow must be restarted from scratch),
    ///           .networkUnavailable, .internalError.
    func resendOTP() async throws
    
    
    // MARK: - Session maintenance
    
    /// Ensures the current session is valid for upcoming API requests.
    ///
    /// HSE: refreshes the access token if it expires within 5 minutes.
    /// CU:  pings /api/account/me to confirm cookies are alive; the BFF
    ///      refreshes the inner JWT silently on each request.
    ///
    /// If the session cannot be revived (refresh token dead / cookies dead),
    /// updates statusPublisher to .needsReauth and throws.
    ///
    /// - Throws: ScheduleError.networkUnavailable on transport failure,
    ///           or a status-equivalent error if the session is permanently dead.
    func ensureValidSession() async throws
    
    
    // MARK: - Data
    
    /// Fetches rules covering the given date range.
    ///
    /// Caller is responsible for invoking ensureValidSession beforehand.
    ///
    /// HSE: fetches week-by-week within the range, folds plain events
    ///      into Rule[] using incremental folding against existing storage.
    /// CU:  performs a single GET on /api/micro-lms/students/me/timetables
    ///      (the range argument is ignored - the API returns the whole semester).
    ///
    /// - Throws: ScheduleError.rateLimited, .wafBlocked, .serverError,
    ///           .networkUnavailable, .internalError.
    func fetchRules(in range: DateInterval) async throws -> [Rule]
    
    /// Fetches the user profile of the currently authenticated user.
    /// May read from JWT claims (HSE) or call /api/account/me (CU).
    ///
    /// - Throws: ScheduleError.networkUnavailable, .internalError.
    func fetchProfile() async throws -> UserProfile
    
    
    // MARK: - Teardown
    
    /// Cancels in-flight tasks, deletes tokens / cookies from Keychain,
    /// and resets in-memory state. Idempotent.
    ///
    /// After this call, statusPublisher emits .needsReauth.
    /// Caller (Schedule) is responsible for cleaning up CoreData rules.
    func logout() async
    
}


// MARK: - Auth state


/// Result of the first step of authentication.
/// Internal to the library - not exposed via the public API.
enum AuthState {
    
    /// Single-step auth completed (HSE). The connector has already persisted
    /// credentials. The associated profile should be forwarded to Schedule.
    case completed(UserProfile)
    
    /// Multi-step auth: SMS code required. Caller must invoke
    /// submitOTP(code:) on the same connector to complete the flow.
    case needsOTP
    
}
