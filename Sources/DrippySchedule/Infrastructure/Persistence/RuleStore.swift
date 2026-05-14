//
//  RuleStore.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Foundation
import CoreData


/// Persistence facade for schedule rules.
///
/// Wraps CoreData (NSPersistentContainer) and exposes a clean async API over
/// the `Rule` value type. The CoreData model and managed object subclasses
/// (RuleEntity) are internal implementation details and never cross this boundary.
///
/// All CoreData operations are dispatched to the viewContext's queue via
/// `context.perform`, which serializes access. The actor layer serializes
/// callers so that `ensureLoaded` is checked exactly once before any operation.
actor RuleStore {


    // MARK: - State

    private let container: NSPersistentContainer
    private var isLoaded = false


    // MARK: - Init

    init() {
        self.container = NSPersistentContainer(
            name: "Model",
            managedObjectModel: Self.makeModel()
        )
    }


    // MARK: - Public API

    /// Loads all rules for the given universities and returns them as value types.
    /// Rules are returned in no particular order - caller sorts as needed.
    func load(for universities: Set<University>) async throws -> [Rule] {
        try await ensureLoaded()
        return try await perform { context in
            let request = RuleEntity.fetchRequest()
            request.predicate = NSPredicate(
                format: "universityKey IN %@",
                universities.map(Self.universityKey)
            )
            let entities = try context.fetch(request)
            return entities.compactMap { entity -> Rule? in
                do {
                    return try entity.toRule()
                } catch {
                    Log.core.error("RuleStore.load: dropped entity id=\(entity.id) — \(error)")
                    return nil
                }
            }
        }
    }

    /// Replaces all rules for a single university with the given set.
    /// Old rules for this university are deleted; new ones inserted.
    /// Other universities' rules are untouched.
    func save(_ rules: [Rule], for university: University) async throws {
        Log.core.trace("RuleStore.save: entered. rules \(rules.count)")
        try await ensureLoaded()
        try await perform { context in
            try Self.deleteRules(for: university, in: context)
            for rule in rules {
                let entity = RuleEntity(context: context)
                entity.populate(from: rule)
            }
            try context.save()
        }
        Log.core.trace("RuleStore.save: exited")
    }

    /// Deletes all rules for the given university.
    /// Called by Schedule.signOut when detaching a source.
    func deleteAll(for university: University) async throws {
        try await ensureLoaded()
        try await perform { context in
            try Self.deleteRules(for: university, in: context)
            try context.save()
        }
    }

    /// Deletes every rule across all universities.
    /// Used during full wipe (sign out from all sources).
    func deleteEverything() async throws {
        try await ensureLoaded()
        try await perform { context in
            let request: NSFetchRequest<NSFetchRequestResult> = RuleEntity.fetchRequest()
            let batchDelete = NSBatchDeleteRequest(fetchRequest: request)
            _ = try context.execute(batchDelete)
            try context.save()
        }
    }


    // MARK: - Store loading

    /// Loads the persistent store on first call; subsequent calls return
    /// immediately.
    private func ensureLoaded() async throws {
        guard !isLoaded else { return }

        // Prevent actor reentrancy: set flag before the await so a second
        // caller that enters while we're suspended won't double-load.
        isLoaded = true

        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                container.loadPersistentStores { [self] _, error in
                    if let error {
                        Log.core.error("CoreData failed to load: \(error.localizedDescription)")
                        continuation.resume(throwing: RuleStoreError.coreDataFailure(error))
                    } else {
                        let ctx = self.container.viewContext
                        ctx.automaticallyMergesChangesFromParent = true
                        ctx.mergePolicy = NSMergePolicy.mergeByPropertyObjectTrump
                        continuation.resume()
                    }
                }
            }
        } catch {
            isLoaded = false
            throw error
        }
    }


    // MARK: - Internal helpers

    /// Runs a block on the viewContext using its perform-wrapper.
    /// Async-bridges CoreData's callback model into our async/await world.
    private func perform<T: Sendable>(
        _ block: @Sendable @escaping (NSManagedObjectContext) throws -> T
    ) async throws -> T {
        let context = container.viewContext
        return try await withCheckedThrowingContinuation { continuation in
            context.perform {
                do {
                    let result = try block(context)
                    continuation.resume(returning: result)
                } catch {
                    Log.core.error("CoreData perform failed: \(String(describing: error))")
                    continuation.resume(throwing: RuleStoreError.coreDataFailure(error))
                }
            }
        }
    }

    private static func deleteRules(for university: University,
                                    in context: NSManagedObjectContext) throws {
        let fetch = RuleEntity.fetchRequest()
        fetch.predicate = NSPredicate(format: "universityKey == %@",
                                      universityKey(university))
        let toDelete = try context.fetch(fetch)
        for entity in toDelete {
            context.delete(entity)
        }
    }

    /// Stable string representation of University used as a fetchable column.
    static func universityKey(_ university: University) -> String {
        switch university {
        case .hse: return "hse"
        case .cu:  return "cu"
        }
    }

    /// Builds the CoreData model programmatically.
    /// Avoids the need for an `.xcdatamodeld` file inside a Swift Package
    /// (which has quirks with model versioning in SPM).
    private static func makeModel() -> NSManagedObjectModel {
        return RuleEntity.makeModel()
    }


}


// MARK: - Error type


/// Internal error type for RuleStore failures.
/// Bridged to ScheduleError.internalError at the Schedule facade.
enum RuleStoreError: Error {
    case coreDataFailure(Error)
    case mappingFailure(reason: String)
}
