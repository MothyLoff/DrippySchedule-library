//
//  RuleEntity.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Foundation
import CoreData


/// CoreData managed object subclass for persisting Rule.
///
/// This type is an implementation detail of RuleStore and never leaves
/// the persistence layer. Conversion to/from the value-type `Rule` happens
/// in `RuleEntity+Mapping.swift`.
///
/// Schema is defined programmatically via `makeModel()` rather than via
/// .xcdatamodeld file - simpler for Swift Package distribution.
@objc(RuleEntity)
final class RuleEntity: NSManagedObject {
    
    
    // MARK: - Attributes
    
    @NSManaged var id: String
    @NSManaged var universityKey: String
    
    @NSManaged var courseId: String
    @NSManaged var courseName: String
    @NSManaged var kindRaw: String
    
    @NSManaged var validFrom: Date
    @NSManaged var validTo: Date
    @NSManaged var dayOfWeek: Int16
    
    @NSManaged var startHour: Int16
    @NSManaged var startMinute: Int16
    @NSManaged var endHour: Int16
    @NSManaged var endMinute: Int16
    
    @NSManaged var timeZoneIdentifier: String
    @NSManaged var intervalWeeks: Int16
    @NSManaged var anchorDate: Date
    
    @NSManaged var auditorium: String?
    @NSManaged var building: String?
    
    /// JSON-encoded `[Lecturer]`.
    @NSManaged var lecturersData: Data?
    
    /// JSON-encoded `Set<Date>` (as `[Date]` for codable compatibility).
    @NSManaged var exceptionsData: Data?
    
    /// JSON-encoded `[String: String]`.
    @NSManaged var externalIdsData: Data?
    
    
    // MARK: - Fetch request
    
    @nonobjc class func fetchRequest() -> NSFetchRequest<RuleEntity> {
        return NSFetchRequest<RuleEntity>(entityName: "RuleEntity")
    }
    
    
    // MARK: - Programmatic schema
    
    /// Builds the entire NSManagedObjectModel containing just RuleEntity.
    /// Called once at RuleStore initialization.
    static func makeModel() -> NSManagedObjectModel {
        let entity = NSEntityDescription()
        entity.name = "RuleEntity"
        entity.managedObjectClassName = NSStringFromClass(RuleEntity.self)
        
        entity.properties = [
            stringAttr("id"),
            stringAttr("universityKey"),
            stringAttr("courseId"),
            stringAttr("courseName"),
            stringAttr("kindRaw"),
            
            dateAttr("validFrom"),
            dateAttr("validTo"),
            int16Attr("dayOfWeek"),
            
            int16Attr("startHour"),
            int16Attr("startMinute"),
            int16Attr("endHour"),
            int16Attr("endMinute"),
            
            stringAttr("timeZoneIdentifier"),
            int16Attr("intervalWeeks"),
            dateAttr("anchorDate"),
            
            stringAttr("auditorium", optional: true),
            stringAttr("building", optional: true),
            
            dataAttr("lecturersData", optional: true),
            dataAttr("exceptionsData", optional: true),
            dataAttr("externalIdsData", optional: true),
        ]
        
        // Index on (id) for primary lookup and on (universityKey) for
        // load(for:) / deleteAll(for:) queries.
        entity.uniquenessConstraints = [["id"]]
        
        let model = NSManagedObjectModel()
        model.entities = [entity]
        return model
    }
    
    
    // MARK: - Attribute builders
    
    private static func stringAttr(_ name: String, optional: Bool = false) -> NSAttributeDescription {
        let attr = NSAttributeDescription()
        attr.name = name
        attr.attributeType = .stringAttributeType
        attr.isOptional = optional
        return attr
    }
    
    private static func dateAttr(_ name: String, optional: Bool = false) -> NSAttributeDescription {
        let attr = NSAttributeDescription()
        attr.name = name
        attr.attributeType = .dateAttributeType
        attr.isOptional = optional
        return attr
    }
    
    private static func int16Attr(_ name: String, optional: Bool = false) -> NSAttributeDescription {
        let attr = NSAttributeDescription()
        attr.name = name
        attr.attributeType = .integer16AttributeType
        attr.isOptional = optional
        return attr
    }
    
    private static func dataAttr(_ name: String, optional: Bool = false) -> NSAttributeDescription {
        let attr = NSAttributeDescription()
        attr.name = name
        attr.attributeType = .binaryDataAttributeType
        attr.isOptional = optional
        return attr
    }
    
    
}
