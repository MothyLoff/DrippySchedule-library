//
//  Location.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Foundation


/// Physical location of a scheduled lesson.
///
/// In MVP, only auditorium and building are exposed. Coordinates were
/// intentionally omitted from the public surface - the UI renders maps
/// by address string, not by lat/lon. If coordinates become necessary
/// post-MVP, an optional field can be added without breaking the contract.
public struct Location: Codable, Hashable, Sendable {
    
    
    /// Room or auditorium identifier as displayed at the source.
    /// Examples: "B302", "R401", "N508".
    ///
    /// May contain compound entries when a lesson spans multiple rooms,
    /// for example "B302 + B304 + B306" at Central University.
    /// Nil when the source omitted room information or the lesson is online-only.
    public let auditorium: String?
    
    /// Street address or building identifier.
    /// Examples: "Покровский б-р, 11", "ул. Старая Басманная, 21/4".
    /// Nil when the source omitted location or for online-only sessions.
    public let building: String?
    
    
    public init(
        auditorium: String?,
        building: String?
    ) {
        self.auditorium = auditorium?.trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty
        self.building = building?.trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty
    }
    
    
}


fileprivate extension String {
    /// Returns nil if the string is empty after trimming - keeps optional semantics
    /// clean for downstream consumers.
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
