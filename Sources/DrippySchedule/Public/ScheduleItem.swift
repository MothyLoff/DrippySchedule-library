//
//  ScheduleItem.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Foundation


/// A concrete lesson occurrence on the user's schedule.
///
/// Produced by expanding internal Rule objects against a date range.
/// This is the only schedule data type exposed to the UI - internal Rules
/// and Override types never cross the public boundary.
public struct ScheduleItem: Identifiable, Hashable, Codable, Sendable {
    
    
    /// Stable identifier, deterministically computed from immutable fields.
    /// Format: "{university}:{courseId}:{kind}:{unixTimestamp}".
    /// Remains constant across refreshes for the same physical lesson,
    /// enabling stable diffs in SwiftUI ForEach and List.
    public var id: String {
        let universityKey: String
        switch university {
        case .hse: universityKey = "hse"
        case .cu:  universityKey = "cu"
        }
        let timestamp = Int(startUTC.timeIntervalSince1970)
        return "\(universityKey):\(courseId):\(kind.rawValue):\(timestamp)"
    }
    
    /// The university this lesson belongs to.
    public let university: University
    
    /// Source-specific course identifier with a university prefix.
    /// Examples: "cu:820", "hse:ruz41917".
    /// Used for grouping by course and for potential deep links to course materials.
    public let courseId: String
    
    /// Human-readable course name. Source-dependent and may change between
    /// fetches (rename, translation, formatting) - do not use for identity.
    public let courseName: String
    
    /// Lesson type (lecture, seminar, exam, ...).
    public let kind: LessonKind
    
    /// Start of the lesson in UTC.
    public let startUTC: Date
    
    /// End of the lesson in UTC.
    public let endUTC: Date
    
    /// Timezone in which the lesson is locally scheduled.
    /// De-facto Europe/Moscow for both supported universities.
    public let timeZone: TimeZone
    
    /// Physical location of the lesson. Nil for online-only sessions or
    /// when the source omitted location information.
    public let location: Location?
    
    /// Teachers conducting the lesson. May be empty if the source did not
    /// provide lecturer information.
    public let lecturers: [Lecturer]
    
    
    public init(
        university: University,
        courseId: String,
        courseName: String,
        kind: LessonKind,
        startUTC: Date,
        endUTC: Date,
        timeZone: TimeZone,
        location: Location?,
        lecturers: [Lecturer]
    ) {
        self.university = university
        self.courseId = courseId
        self.courseName = courseName
        self.kind = kind
        self.startUTC = startUTC
        self.endUTC = endUTC
        self.timeZone = timeZone
        self.location = location
        self.lecturers = lecturers
    }
    
    
    /// Maps a University case to a stable string fragment for the ID.
    /// Kept separate so that future associated-value cases (e.g.
    /// .hsePublic(groupoid:)) get a meaningful, collision-free key.
    private static func universityKey(_ university: University) -> String {
        switch university {
        case .hse: return "hse"
        case .cu:  return "cu"
            // post-MVP:
            // case .hsePublic(let groupoid): return "hsePublic.\(groupoid)"
        }
    }
    
    
}
