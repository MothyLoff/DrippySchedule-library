//
//  Log.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Foundation
import OSLog


/// Centralized logging facade for DrippySchedule.
///
/// All logs go through OSLog (Apple's structured logging system) and surface
/// in Console.app, Instruments, and `log show` on the command line.
///
/// Critical: every interpolation of credentials, tokens, cookies, emails,
/// or any PII MUST use `privacy: .private`. Otherwise the value leaks
/// to Console.app in plain text - visible to anyone with the device unlocked.
///
/// Categories:
///   - auth:    sign-in flow, token refresh, OTP, session validation
///   - network: HTTP requests, status codes, retries
///   - storage: Keychain, CoreData, UserDefaults operations
///   - core:    Schedule lifecycle, status transitions, bootstrap
enum Log {
    
    
    // MARK: - Subsystem
    
    private static let subsystem = "ru.drippy.schedule"
    
    
    // MARK: - Loggers
    
    /// Authentication, OTP, token refresh. PRIVACY CRITICAL.
    static let auth = Logger(subsystem: subsystem, category: "auth")
    
    /// HTTP requests, responses, retries, rate limits.
    static let network = Logger(subsystem: subsystem, category: "network")
    
    /// Keychain, CoreData, UserDefaults reads/writes.
    static let storage = Logger(subsystem: subsystem, category: "storage")
    
    /// Schedule lifecycle: bootstrap, refresh orchestration, status changes.
    static let core = Logger(subsystem: subsystem, category: "core")
    
    
}
