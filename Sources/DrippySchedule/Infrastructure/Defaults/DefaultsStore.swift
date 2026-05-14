//
//  DefaultsStore.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Foundation


/// Wrapper over UserDefaults for non-secret library state.
///
/// All keys are namespaced under "drippy." to avoid collisions with the host
/// application's preferences. Codable values are stored as JSON `Data`.
///
/// What goes here vs Keychain:
///   - UserDefaults: profile cache, refresh timers, attached universities,
///                   header overrides. Public-ish, not exploitable on its own.
///   - Keychain:     tokens, cookies. Sensitive credentials.
///
///
@MainActor
final class DefaultsStore: Sendable {
    
    
    // MARK: - Configuration
    
    private nonisolated(unsafe) let defaults: UserDefaults
    
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }
    
    
    // MARK: - Keys
    
    private enum Key {
        static let attachedUniversities = "drippy.attachedUniversities"
        static let lastRefreshAt = "drippy.lastRefreshAt"
        static let nextAllowedRefreshAt = "drippy.nextAllowedRefreshAt"
        static let profileCache = "drippy.profileCache"
        static let hseHeaderOverride = "drippy.hse.headerOverride"
        // post-MVP:
        // static let publicGroupSettings = "drippy.publicGroupSettings"
    }
    
    
    // MARK: - Attached universities
    
    /// Set of universities that have been successfully signed in to.
    /// Mirrors Schedule.attachedUniversities but persists across launches.
    var attachedUniversities: Set<University> {
        get { decode(Set<University>.self, forKey: Key.attachedUniversities) ?? [] }
        set { encode(newValue, forKey: Key.attachedUniversities) }
    }
    
    
    // MARK: - Refresh timing
    
    /// Timestamp of the last successful refresh per university.
    /// Used by refreshIfNeeded() to enforce the 12-hour quiet period.
    var lastRefreshAt: [University: Date] {
        get { decode([University: Date].self, forKey: Key.lastRefreshAt) ?? [:] }
        set { encode(newValue, forKey: Key.lastRefreshAt) }
    }
    
    /// Earliest moment a refresh may be attempted per university.
    /// Set by rate-limit responses (retryAfter from 418/429) and exponential
    /// backoff for 5xx. While a future date is set, refreshIfNeeded() skips
    /// this university.
    var nextAllowedRefreshAt: [University: Date] {
        get { decode([University: Date].self, forKey: Key.nextAllowedRefreshAt) ?? [:] }
        set { encode(newValue, forKey: Key.nextAllowedRefreshAt) }
    }
    
    
    // MARK: - Profile cache
    
    /// Cached user profiles per university. Lets UI display the user's name
    /// immediately at cold start, before the network bootstrap completes.
    /// Refreshed automatically on every successful sign-in and refresh.
    var profileCache: [University: UserProfile] {
        get { decode([University: UserProfile].self, forKey: Key.profileCache) ?? [:] }
        set { encode(newValue, forKey: Key.profileCache) }
    }
    
    
    // MARK: - HSE header override
    
    /// Optional override of User-Agent and x-ios-build headers for HSE API.
    /// HSE's WAF (Qrator) blocks outdated User-Agent values; this override
    /// lets the library swap headers via remote-config or a debug screen
    /// without an AppStore release.
    /// Nil means: use the hardcoded defaults defined inside HSEConnector.
    var hseHeaderOverride: HSEHeaderOverride? {
        get { decode(HSEHeaderOverride.self, forKey: Key.hseHeaderOverride) }
        set { encode(newValue, forKey: Key.hseHeaderOverride) }
    }

    /// Thread-safe read of hseHeaderOverride for use from non-MainActor contexts.
    /// Safe because UserDefaults reads are atomic.
    nonisolated func readHSEHeaderOverride() -> HSEHeaderOverride? {
        guard let data = defaults.data(forKey: Key.hseHeaderOverride) else { return nil }
        return try? JSONDecoder().decode(HSEHeaderOverride.self, from: data)
    }
    
    
    // MARK: - Wipe
    
    /// Removes every key owned by DrippySchedule.
    /// Called by Schedule.signOut when detaching all universities.
    func wipeAll() {
        defaults.removeObject(forKey: Key.attachedUniversities)
        defaults.removeObject(forKey: Key.lastRefreshAt)
        defaults.removeObject(forKey: Key.nextAllowedRefreshAt)
        defaults.removeObject(forKey: Key.profileCache)
        defaults.removeObject(forKey: Key.hseHeaderOverride)
    }
    
    
    // MARK: - Codable helpers
    
    private func decode<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
    
    private func encode<T: Encodable>(_ value: T, forKey key: String) {
        if let optional = value as? OptionalProtocol, optional.isNil {
            defaults.removeObject(forKey: key)
            return
        }
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }
    
    
}


// MARK: - Header override type


/// Override pair for HSE API headers, stored as JSON in UserDefaults.
struct HSEHeaderOverride: Codable {
    let userAgent: String?
    let xIOSBuild: String?
}


// MARK: - Optional helper


/// Protocol used by `encode` to detect nil Optional values at runtime
/// and remove the corresponding key instead of storing "null".
private protocol OptionalProtocol {
    var isNil: Bool { get }
}

extension Optional: OptionalProtocol {
    var isNil: Bool { self == nil }
}
