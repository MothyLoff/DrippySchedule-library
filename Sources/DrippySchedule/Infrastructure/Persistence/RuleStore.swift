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
/// Threading: all operations run on the container's viewContext (main thread).
/// At the MVP scale (~30 rules per university) this is fast enough that
/// background contexts add complexity without measurable benefit.
final class RuleStore: @unchecked Sendable {
    
    
    // MARK: - Configuration
    
    private let container: NSPersistentContainer
    
    /// Initializes the store with the bundled CoreData model.
    /// The persistent store is loaded asynchronously; first call to load/save
    /// awaits readiness via `ensureLoaded`.
    init() {
        self.container = NSPersistentContainer(
            name: "Model",
            managedObjectModel: Self.makeModel()
        )
        self.container.loadPersistentStores { _, error in
            if let error {
                Log.core.error("CoreData failed to load: \(error.localizedDescription)")
            }
        }
        // Merge changes from background writes if we ever introduce them post-MVP.
        self.container.viewContext.automaticallyMergesChangesFromParent = true
    }
    
    /// Creates an in-memory container for unit tests.
    /// Tests inject this constructor instead of the default one.
    static func inMemory() -> RuleStore {
        let store = RuleStore()
        let description = NSPersistentStoreDescription()
        description.type = NSInMemoryStoreType
        store.container.persistentStoreDescriptions = [description]
        return store
    }
    
    
    // MARK: - Public API
    
    /// Loads all rules for the given universities and returns them as value types.
    /// Rules are returned in no particular order - caller sorts as needed.
    ///
    /// - Throws: RuleStoreError.coreDataFailure if the fetch request fails.
    func load(for universities: Set<University>) async throws -> [Rule] {
        try await perform { context in
            let request = RuleEntity.fetchRequest()
            request.predicate = NSPredicate(
                format: "universityKey IN %@",
                universities.map(Self.universityKey)
            )
            let entities = try context.fetch(request)
            return entities.compactMap { try? $0.toRule() }
        }
    }
    
    /// Replaces all rules for a single university with the given set.
    /// Old rules for this university are deleted; new ones inserted.
    /// Other universities' rules are untouched.
    ///
    /// - Throws: RuleStoreError.coreDataFailure on save failure.
    func save(_ rules: [Rule], for university: University) async throws {
        Log.core.trace("RuleStore.save: entered. rules \(rules.count)")
        try await perform { context in
            try Self.deleteRules(for: university, in: context)
            for rule in rules {
                let entity = RuleEntity(context: context)
                entity.populate(from: rule)
            }
            try context.save()
        }
        Log.core.trace("RuleStore.save: entered left")
    }
    
    /// Deletes all rules for the given university.
    /// Called by Schedule.signOut when detaching a source.
    func deleteAll(for university: University) async throws {
        try await perform { context in
            try Self.deleteRules(for: university, in: context)
            try context.save()
        }
    }
    
    /// Deletes every rule across all universities.
    /// Used during full wipe (sign out from all sources).
    func deleteEverything() async throws {
        try await perform { context in
            let request: NSFetchRequest<NSFetchRequestResult> = RuleEntity.fetchRequest()
            let batchDelete = NSBatchDeleteRequest(fetchRequest: request)
            _ = try context.execute(batchDelete)
            try context.save()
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
    /// Keeps the schema future-proof for `.hsePublic(groupoid:)` (post-MVP),
    /// which would encode as "hsePublic.41282" and still be queryable.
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
        // ... see "Schema" section below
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
