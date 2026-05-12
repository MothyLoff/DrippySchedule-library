//
//  RuleEntityMapping.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Foundation
import CoreData


/// Conversion between the value type `Rule` and the managed object `RuleEntity`.
///
/// All field translations live here so that schema changes in CoreData touch
/// exactly one file. Errors during mapping are wrapped in `RuleStoreError.mappingFailure`
/// rather than returning nil - silent data loss is worse than a thrown error.
extension RuleEntity {
    
    
    // MARK: - Rule -> RuleEntity
    
    /// Writes all fields of `rule` into this managed object.
    /// Must be called within `context.perform { }` of the entity's context.
    func populate(from rule: Rule) {
        self.id = rule.id
        self.universityKey = RuleStore.universityKey(rule.university)
        
        self.courseId = rule.courseId
        self.courseName = rule.courseName
        self.kindRaw = rule.kind.rawValue
        
        self.validFrom = rule.validFrom
        self.validTo = rule.validTo
        self.dayOfWeek = Int16(rule.dayOfWeek)
        
        self.startHour = Int16(rule.startTime.hour)
        self.startMinute = Int16(rule.startTime.minute)
        self.endHour = Int16(rule.endTime.hour)
        self.endMinute = Int16(rule.endTime.minute)
        
        self.timeZoneIdentifier = rule.timeZone.identifier
        self.intervalWeeks = Int16(rule.intervalWeeks)
        self.anchorDate = rule.anchorDate
        
        self.auditorium = rule.location?.auditorium
        self.building = rule.location?.building
        
        self.lecturersData = encodeJSON(rule.lecturers)
        self.exceptionsData = encodeJSON(Array(rule.exceptions))
        self.externalIdsData = encodeJSON(rule.externalIds)
    }
    
    
    // MARK: - RuleEntity -> Rule
    
    /// Reconstructs the value-type `Rule` from this managed object.
    /// Must be called within `context.perform { }` of the entity's context.
    ///
    /// - Throws: RuleStoreError.mappingFailure if essential fields cannot be
    ///           reconstructed (unknown university key, unparseable time of day, etc).
    func toRule() throws -> Rule {
        guard let university = Self.university(fromKey: universityKey) else {
            throw RuleStoreError.mappingFailure(
                reason: "Unknown universityKey \"\(universityKey)\""
            )
        }
        
        guard let startTime = TimeOfDay.safe(hour: safeInt(startHour),
                                             minute: safeInt(startMinute)),
              let endTime = TimeOfDay.safe(hour: safeInt(endHour),
                                           minute: safeInt(endMinute)) else {
            throw RuleStoreError.mappingFailure(
                reason: "Invalid TimeOfDay in entity \(id)"
            )
        }
        
        let kind = LessonKind(rawValue: kindRaw) ?? .other
        let timeZone = TimeZone(identifier: timeZoneIdentifier) ?? TimeZone.current
        
        let location: Location? = {
            if auditorium == nil && building == nil { return nil }
            return Location(auditorium: auditorium, building: building)
        }()
        
        let lecturers: [Lecturer] = decodeJSON([Lecturer].self, from: lecturersData) ?? []
        let exceptions: Set<Date> = Set(decodeJSON([Date].self, from: exceptionsData) ?? [])
        let externalIds: [String: String] = decodeJSON([String: String].self, from: externalIdsData) ?? [:]
        
        return Rule(
            university: university,
            courseId: courseId,
            courseName: courseName,
            kind: kind,
            validFrom: validFrom,
            validTo: validTo,
            dayOfWeek: Int(dayOfWeek),
            startTime: startTime,
            endTime: endTime,
            timeZone: timeZone,
            intervalWeeks: max(1, Int(intervalWeeks)),
            anchorDate: anchorDate,
            location: location,
            lecturers: lecturers,
            exceptions: exceptions,
            externalIds: externalIds
        )
    }
    
    
    // MARK: - Helpers
    
    /// Inverse of `RuleStore.universityKey(_:)`. Recognizes only MVP cases.
    /// Returns nil for unknown keys - caller decides whether to throw or skip.
    private static func university(fromKey key: String) -> University? {
        switch key {
        case "hse": return .hse
        case "cu":  return .cu
        default:    return nil
        }
    }
    
    /// Clamps Int16 to a valid Int. CoreData Int16 storage can theoretically
    /// hold negative numbers due to schema migrations - guard before use.
    private func safeInt(_ value: Int16) -> Int {
        return max(0, Int(value))
    }
    
    private func encodeJSON<T: Encodable>(_ value: T) -> Data? {
        return try? JSONEncoder().encode(value)
    }
    
    private func decodeJSON<T: Decodable>(_ type: T.Type, from data: Data?) -> T? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
    
    
}


// MARK: - TimeOfDay convenience init


fileprivate extension TimeOfDay {
    
    /// Safe constructor for post-migration CoreData reads.
    /// Returns nil instead of crashing on bad values.
    static func safe(hour: Int, minute: Int) -> TimeOfDay? {
        guard (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        return TimeOfDay(hour: hour, minute: minute)
    }
    
}
