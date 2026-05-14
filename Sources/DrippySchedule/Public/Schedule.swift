//
//  ScheduleHSE.swift
//  ScheduleHSE
//
//  Created by Тимофей Фролов on 24.02.2026.
//

import Foundation
import Combine


/// The main facade of DrippySchedule. Single point of interaction for the UI.
///
/// `Schedule` aggregates connectors to all attached universities, exposes
/// observable state via `@Published` properties, and provides high-level
/// commands: sign-in, sign-out, refresh.
///
/// Lifecycle:
/// 1. Create one instance per app, typically in `@main App` or `AppDelegate`.
/// 2. Inject it via `@EnvironmentObject` (SwiftUI) or pass by reference (UIKit).
/// 3. Trigger `refreshIfNeeded()` from `.task` modifiers.
/// 4. React to status changes via Combine subscriptions or SwiftUI bindings.
@MainActor
public final class Schedule: ObservableObject {
    
    
    // MARK: - Published state
    
    /// Aggregated global status. Derived from `statusByUniversity`.
    @Published public private(set) var status: Status = .loading
    
    /// Per-source status. UI uses this for detailed diagnostics
    /// (which university requires re-auth, which is in a temporary error state).
    @Published public private(set) var statusByUniversity: [University: University.Status] = [:]
    
    /// All expanded schedule items across attached universities, sorted by startUTC.
    /// Source of truth for the UI - read this to render the schedule.
    @Published public private(set) var items: [ScheduleItem] = []
    
    /// Profile information for each attached university.
    /// Used by UI to show user's name in account settings.
    @Published public private(set) var profiles: [University: UserProfile] = [:]
    
    /// Set of universities currently attached. Equivalent to `statusByUniversity.keys`.
    @Published public private(set) var attachedUniversities: Set<University> = []
    
    /// Whether a network refresh is in progress. Independent of `status`.
    /// UI uses this for spinner indicators, not blocking screens.
    @Published public private(set) var isRefreshing: Bool = false
    
    
    // MARK: - Internal state
    
    private var connectors: [University: any Connector] = [:]
    private var refreshTasks: [University: Task<Void, Error>] = [:]
    private var statusSubscriptions: [University: AnyCancellable] = [:]
    private var activeRefresh: Task<Void, Never>?
    
    private let keychainStore: KeychainStore
    private let defaultsStore: DefaultsStore
    private let ruleStore: RuleStore
    
    
    // MARK: - Initialization
    
    /// Creates a new Schedule instance. All dependencies are initialized internally.
    /// Bootstrap (restoring sessions from Keychain, loading cached rules) runs
    /// asynchronously - `status` reflects progress via `.loading` until completed.
    public init() {
        self.keychainStore = KeychainStore()
        self.defaultsStore = DefaultsStore()
        self.ruleStore = RuleStore()
        
        Task { await bootstrap() }
    }
    
    
}


// MARK: - Bootstrap


extension Schedule {
    
    /// Restores previously attached universities from persistent storage
    /// and validates their sessions in parallel.
    private func bootstrap() async {
        let saved = defaultsStore.attachedUniversities
        Log.core.fault("bootstrap: saved=\(saved.count)")
        guard !saved.isEmpty else {
            status = .empty
            return
        }

        profiles = defaultsStore.profileCache

        for university in saved {
            let connector = makeConnector(for: university)
            connectors[university] = connector
            subscribeToStatus(of: connector)
        }

        attachedUniversities = Set(connectors.keys)

        await withTaskGroup(of: Void.self) { group in
            for connector in connectors.values {
                group.addTask { await connector.bootstrap() }
            }
        }

        await reloadItemsFromStorage()
        Log.core.fault("bootstrap: items=\(self.items.count), attached=\(self.attachedUniversities.count)")
        recomputeGlobalStatus()
        Log.core.fault("bootstrap: status=\(String(describing: self.status))")
    }
    
    private func makeConnector(for university: University) -> any Connector {
        switch university {
        case .hse: return HSEConnector(keychain: keychainStore, defaults: defaultsStore)
        case .cu:  return CUConnector(keychain: keychainStore)
        }
    }
    
    private func subscribeToStatus(of connector: any Connector) {
        let university = connector.university
        statusSubscriptions[university] = connector.statusPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                self?.statusByUniversity[university] = status
                self?.recomputeGlobalStatus()
            }
    }
    
}


// MARK: - Sign in


extension Schedule {
    
    /// Initiates the authentication flow for a user.
    ///
    /// The university is detected from the email domain. For HSE, the flow
    /// completes in this single call. For CU, a SignInFlow with `needsOTP == true`
    /// is returned and the caller must invoke `verify(otp:)` on it.
    ///
    /// - Throws: ScheduleError.unknownUniversity if the email domain doesn't match
    ///           any supported source.
    ///           ScheduleError.alreadyAttached if the detected university is already
    ///           attached and in a working state.
    ///           Plus any connector-specific auth errors.
    public func signIn(email: String, password: String) async throws -> SignInFlow {
        let domain = String(email.split(separator: "@").last ?? "")
        
        guard let university = University.detect(fromEmail: email) else {
            throw ScheduleError.unknownUniversity(domain: domain)
        }
        
        // Block double-attachment only if the existing one is functional.
        // .needsReauth is a legitimate re-auth case - allow it to proceed.
        if let existing = statusByUniversity[university] {
            if case .needsReauth = existing {
                // Allow re-auth to proceed.
            } else {
                throw ScheduleError.alreadyAttached(university)
            }
        }
        
        // Reuse existing connector if it was just sitting in .needsReauth,
        // otherwise create fresh. Don't store new connectors in `connectors`
        // until auth succeeds — avoids polluting statusByUniversity mid-flow.
        let isExisting = connectors[university] != nil
        let connector = connectors[university] ?? makeConnector(for: university)

        let authState = try await connector.beginAuth(email: email, password: password)

        switch authState {
        case .completed(let profile):
            if !isExisting {
                connectors[university] = connector
                subscribeToStatus(of: connector)
            }
            await handleSuccessfulAuth(university: university, profile: profile)
            return SignInFlow(
                university: university,
                needsOTP: false,
                schedule: self,
                connector: connector,
                onCompleted: nil
            )

        case .needsOTP:
            return SignInFlow(
                university: university,
                needsOTP: true,
                schedule: self,
                connector: connector,
                onCompleted: { [weak self] profile in
                    if !isExisting {
                        self?.connectors[university] = connector
                        self?.subscribeToStatus(of: connector)
                    }
                    await self?.handleSuccessfulAuth(university: university, profile: profile)
                }
            )
        }
    }
    
    /// Called by SignInFlow when auth completes successfully.
    /// Persists state and triggers initial refresh.
    private func handleSuccessfulAuth(university: University, profile: UserProfile) async {
        profiles[university] = profile
        attachedUniversities.insert(university)

        var savedSet = defaultsStore.attachedUniversities
        savedSet.insert(university)
        defaultsStore.attachedUniversities = savedSet

        var cache = defaultsStore.profileCache
        cache[university] = profile
        defaultsStore.profileCache = cache

        recomputeGlobalStatus()

        // Trigger initial refresh in background - don't block sign-in completion.
        Task { await startRefresh(only: [university]) }
    }
    
}


// MARK: - Sign out


extension Schedule {
    
    /// Detaches the specified universities. Idempotent for non-attached entries.
    ///
    /// Cancels in-flight tasks, deletes credentials from Keychain, removes rules
    /// from CoreData, and updates all observable state.
    public func signOut(_ universities: Set<University>) async {
        for university in universities {
            await detach(university)
        }
        recomputeGlobalStatus()
    }
    
    private func detach(_ university: University) async {
        refreshTasks[university]?.cancel()
        refreshTasks[university] = nil
        
        await connectors[university]?.logout()
        connectors[university] = nil
        
        statusSubscriptions[university] = nil
        statusByUniversity[university] = nil
        profiles[university] = nil
        attachedUniversities.remove(university)
        
        var saved = defaultsStore.attachedUniversities
        saved.remove(university)
        defaultsStore.attachedUniversities = saved
        
        var cache = defaultsStore.profileCache
        cache[university] = nil
        defaultsStore.profileCache = cache
        
        try? await ruleStore.deleteAll(for: university)
        await reloadItemsFromStorage()
    }
    
}


// MARK: - Refresh


extension Schedule {
    
    /// Forces an immediate refresh of all attached universities,
    /// ignoring the 12-hour timer and rate-limit backoff.
    /// Typically called from pull-to-refresh.
    public func refresh() async {
        await startRefresh(only: attachedUniversities)
    }

    /// Performs a refresh only if needed: respects 12-hour per-source timer
    /// and rate-limit backoff. Safe to call from `.task` on every view appearance.
    public func refreshIfNeeded() async {
        let now = Date()
        let candidates = attachedUniversities.filter { university in
            let last = defaultsStore.lastRefreshAt[university] ?? Date.distantPast
            let nextAllowed = defaultsStore.nextAllowedRefreshAt[university] ?? Date.distantPast
            return now.timeIntervalSince(last) >= 12 * 3600
                && now >= nextAllowed
        }

        guard !candidates.isEmpty else { return }
        await startRefresh(only: candidates)
    }

    /// Launches a refresh in an unstructured Task so SwiftUI view lifecycle
    /// cancellation doesn't kill in-flight network requests. If a refresh is
    /// already running, awaits the existing one instead of starting a new one.
    private func startRefresh(only universities: Set<University>) async {
        if let existing = activeRefresh {
            await existing.value
            return
        }
        let task = Task {
            await self.doRefresh(only: universities)
        }
        activeRefresh = task
        await task.value
        activeRefresh = nil
    }

    /// Internal: refresh a specific subset in parallel.
    private func doRefresh(only universities: Set<University>) async {
        guard !universities.isEmpty else {
            Log.core.info("refresh skipped: no universities to refresh")
            return
        }
        Log.core.info("refresh starting for \(universities.count) universities")
        isRefreshing = true
        defer { isRefreshing = false }

        await withTaskGroup(of: Void.self) { group in
            for university in universities {
                group.addTask { [weak self] in
                    do {
                        try await self?.refreshOne(university)
                    } catch {
                        Log.core.fault("refresh: \(String(describing: university)) failed: \(String(describing: error))")
                    }
                }
            }
        }

        Log.core.fault("refresh done, reloading items")
        await reloadItemsFromStorage()
    }
    
    private func refreshOne(_ university: University) async throws {
        Log.core.info("refreshOne for \(String(describing: university))")
        guard let connector = connectors[university] else {
            Log.core.error("refreshOne: no connector for \(String(describing: university))")
            return
        }
        
        do {
            Log.core.info("refreshOne: ensureValidSession for \(String(describing: university))")
            try await connector.ensureValidSession()
            let range = refreshRange(for: university)
            Log.core.info("refreshOne: fetchRules range \(range.start) to \(range.end)")
            let rules = try await connector.fetchRules(in: range)
            Log.core.info("refreshOne: fetchRules returned \(rules.count) rules")
            try await ruleStore.save(rules, for: university)
            Log.core.info("refreshOne: saved \(rules.count) rules for \(String(describing: university))")
            
            var last = defaultsStore.lastRefreshAt
            last[university] = Date()
            defaultsStore.lastRefreshAt = last
            
        } catch let error as ScheduleError {
            Log.core.error("refreshOne: refresh error: \(String(describing: error))")
            try handleRefreshError(error, for: university)
        } catch {
            Log.core.error("refreshOne: unexpected error: \(String(describing: error))")
        }
    }
    
    /// Returns the date range a connector should fetch on this refresh.
    /// HSE: 4 weeks ahead from current week. CU: ignored (always whole semester).
    private func refreshRange(for university: University) -> DateInterval {
        let calendar = Calendar.current
        let now = Date()
        let startOfWeek = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        let end = calendar.date(byAdding: .weekOfYear, value: 4, to: startOfWeek) ?? now
        return DateInterval(start: startOfWeek, end: end)
    }
    
    /// Maps refresh errors to backoff state. Rethrows critical ones, swallows transient.
    private func handleRefreshError(_ error: ScheduleError, for university: University) throws {
        switch error {
        case .rateLimited(let retryAfter):
            var next = defaultsStore.nextAllowedRefreshAt
            next[university] = Date().addingTimeInterval(retryAfter ?? 60)
            defaultsStore.nextAllowedRefreshAt = next
            
        case .networkUnavailable, .wafBlocked, .serverError:
            // Don't propagate; cache stays valid, next .task tries again.
            break
            
        default:
            throw error
        }
    }
    
}


// MARK: - Internal helpers


extension Schedule {
    
    /// Reloads rules from CoreData, expands them, and updates `items`.
    /// Called after refresh and after sign-out.
    private func reloadItemsFromStorage() async {
        do {
            let rules = try await ruleStore.load(for: attachedUniversities)
            Log.core.fault("reload: \(rules.count) rules for \(self.attachedUniversities.count) unis")
            let range = expansionRange()
            let expanded = Expand.expand(rules: rules, in: range)
            let deduplicated = Dedupe.dedupe(expanded)
            items = deduplicated.sorted { $0.startUTC < $1.startUTC }
            Log.core.fault("reload: \(self.items.count) items after expand")
        } catch {
            Log.core.fault("reload FAILED: \(String(describing: error))")
        }
    }
    
    /// Returns the range over which to expand rules into items.
    /// Currently the entire validity range of all rules (semester-scale).
    private func expansionRange() -> DateInterval {
        let calendar = Calendar.current
        let now = Date()
        let from = calendar.date(byAdding: .month, value: -1, to: now) ?? now
        let to = calendar.date(byAdding: .month, value: 6, to: now) ?? now
        return DateInterval(start: from, end: to)
    }
    
    /// Recomputes `status` from `statusByUniversity` and `attachedUniversities`.
    private func recomputeGlobalStatus() {
        if attachedUniversities.isEmpty {
            status = .empty
            return
        }
        let statuses = statusByUniversity.values
        if statuses.contains(where: { if case .needsReauth = $0 { return true } else { return false } }) {
            status = .needsReauth
            return
        }
        if items.isEmpty && statuses.contains(where: { $0 == .ok }) == false {
            status = .loading
            return
        }
        status = .ready
    }
    
}
