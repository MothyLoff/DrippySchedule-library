//
//  ScheduleError.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Foundation



/// All errors that can be thrown by the DrippySchedule public API.
///
/// The library does not localize error messages - it is the UI's responsibility
/// to map cases to user-facing text appropriate for the current screen context.
public enum ScheduleError: Error, Equatable {
    
    
    // MARK: - Sign-in errors
    
    /// The email domain does not match any supported university.
    /// - Parameter domain: The unrecognized domain (the part after "@").
    case unknownUniversity(domain: String)
    
    /// An attempt was made to sign in to a university that is already attached
    /// and in a working state. To re-authenticate an expired session, signOut
    /// the university first or wait for status to become .needsReauth.
    case alreadyAttached(University)
    
    /// The username or password was rejected by the authentication server.
    case wrongCredentials
    
    
    // MARK: - OTP errors
    
    /// The SMS verification code was rejected by the server.
    /// The flow remains active - the user may try again.
    case wrongOTP
    
    /// The SMS code or the intermediate authentication session has expired.
    /// The flow remains active for resendOTP, but a full restart may be required
    /// if the underlying Keycloak session is dead.
    case otpExpired
    
    /// A method was called on a SignInFlow that is in a terminal state
    /// (.completed or .cancelled). Create a new flow via Schedule.signIn.
    case flowConsumed
    
    
    // MARK: - Network and transport errors
    
    /// The device has no network connection or the request timed out.
    case networkUnavailable
    
    /// The server applied a rate limit (HTTP 418 from HSE or 429 from either).
    /// - Parameter retryAfter: Optional hint from the server in seconds.
    case rateLimited(retryAfter: TimeInterval?)
    
    /// A Web Application Firewall (typically HSE Qrator) blocked the request.
    /// This usually means the User-Agent header is outdated and the header
    /// override in DefaultsStore should be updated.
    case wafBlocked
    
    /// The server returned a 5xx response.
    /// - Parameter code: HTTP status code.
    /// - Parameter message: Optional message extracted from the response body.
    case serverError(code: Int, message: String?)
    
    
    // MARK: - Internal errors
    
    /// An unexpected condition was encountered. Examples:
    /// API response did not match the expected schema, HTML parsing failed,
    /// CoreData store could not be opened, JWT could not be decoded.
    /// These indicate a bug in the library or an upstream API change and should
    /// be reported.
    /// - Parameter reason: Diagnostic message for logging and debugging.
    case internalError(reason: String)
    
}
