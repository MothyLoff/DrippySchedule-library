//
//  Lecturer.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Foundation


/// Person conducting a lesson.
///
/// Populated from the source API at lesson level. A single lesson may have
/// multiple lecturers (co-taught courses) - hence ScheduleItem holds
/// `lecturers: [Lecturer]` rather than a single value.
public struct Lecturer: Codable, Hashable, Sendable {
    
    
    /// Full name as reported by the source.
    /// For Russian institutions, typically "Фамилия Имя Отчество".
    public let fullName: String
    
    /// Corporate email of the lecturer, if reported by the source.
    /// Useful for deep-linking ("write to lecturer") in UI.
    public let email: String?
    
    /// Source-specific stable identifier of the lecturer.
    /// Example: "lk2844260" at HSE. Used for grouping lessons by lecturer
    /// when the same person teaches different courses, and as a stable
    /// reference if fullName is edited at the source.
    /// Nil when the source did not provide an identifier.
    public let externalId: String?
    
    
    public init(
        fullName: String,
        email: String? = nil,
        externalId: String? = nil
    ) {
        self.fullName = fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.email = email?.trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty
            .map { $0.lowercased() }
        self.externalId = externalId?.trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty
    }

    
}


private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
