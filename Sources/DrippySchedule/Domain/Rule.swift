//
//  Rule.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Foundation


/// Internal value type representing a recurring lesson rule.
///
/// Rules are the canonical storage form for schedule data in DrippySchedule.
/// Both sources are normalized into Rules:
///   - CU's API returns rules directly (rule-based by design).
///   - HSE's API returns flat lesson events, which are folded into Rules
///     by the HSEConnector.
///
/// Rules never cross the public boundary - they are converted to
/// `ScheduleItem` via the `Expand` pipeline before reaching the UI.
struct Rule: Hashable, Codable, Sendable {
    
    
    // MARK: - Identity
    
    /// Stable identifier derived from immutable fields.
    /// Format: "{university}:{courseId}:{kind}:{dayOfWeek}:{startTime}-{endTime}".
    /// Used as the primary key in CoreData (RuleEntity.id).
    let id: String
    
    
    // MARK: - Source
    
    let university: University
    
    
    // MARK: - Course identity
    
    let courseId: String
    let courseName: String
    let kind: LessonKind
    
    
    // MARK: - Recurrence
    
    /// First date the rule is active (inclusive, 00:00 in `timeZone`).
    /// For one-off events (exams, single consultations) equals `validTo`.
    let validFrom: Date
    
    /// Last date the rule is active (inclusive, 00:00 in `timeZone`).
    let validTo: Date
    
    /// Day of the week the lesson occurs on. ISO numbering: 1 = Monday, ..., 7 = Sunday.
    let dayOfWeek: Int
    
    /// Local start time in `timeZone`. Combined with each occurrence date
    /// during expansion to produce a UTC `startUTC` on ScheduleItem.
    let startTime: TimeOfDay
    
    /// Local end time in `timeZone`.
    let endTime: TimeOfDay
    
    /// Timezone the rule's clock times are interpreted in.
    /// De-facto Europe/Moscow for both supported universities.
    let timeZone: TimeZone
    
    /// Recurrence interval in weeks. 1 = every week, 2 = every other week.
    /// Values above 2 are theoretically supported but not observed in source data.
    let intervalWeeks: Int
    
    /// Reference date for interval parity calculations.
    /// Decoupled from `validFrom` because incremental HSE folding may move
    /// `validFrom` earlier than the first observed occurrence.
    ///
    /// Example: rule occurs on weeks 2, 4, 6, 8 starting Sep 8. anchorDate = Sep 8.
    /// If a later refresh discovers the rule also covered Aug 25 (validFrom moves back),
    /// anchorDate stays Sep 8 so interval=2 still produces the correct dates.
    let anchorDate: Date
    
    
    // MARK: - Metadata
    
    let location: Location?
    let lecturers: [Lecturer]
    
    /// Dates (00:00 in `timeZone`) on which the rule does NOT fire,
    /// despite otherwise matching the recurrence.
    /// Used for one-off cancellations within an otherwise regular course.
    let exceptions: Set<Date>
    
    /// Source-specific identifiers preserved for diagnostics and incremental
    /// folding decisions. Examples: ("calendarEventId", "08de5c51-..."),
    /// ("hseLessonId", "12345"). Not surfaced via public API.
    let externalIds: [String: String]
    
    
    // MARK: - Init
    
    init(
        university: University,
        courseId: String,
        courseName: String,
        kind: LessonKind,
        validFrom: Date,
        validTo: Date,
        dayOfWeek: Int,
        startTime: TimeOfDay,
        endTime: TimeOfDay,
        timeZone: TimeZone,
        intervalWeeks: Int = 1,
        anchorDate: Date? = nil,
        location: Location? = nil,
        lecturers: [Lecturer] = [],
        exceptions: Set<Date> = [],
        externalIds: [String: String] = [:]
    ) {
        precondition((1...7).contains(dayOfWeek),
                     "dayOfWeek must be in 1...7 (ISO)")
        precondition(intervalWeeks >= 1,
                     "intervalWeeks must be at least 1")
        precondition(validFrom <= validTo,
                     "validFrom must be on or before validTo")
        precondition(startTime < endTime,
                     "startTime must be before endTime")
        
        self.university = university
        self.courseId = courseId
        self.courseName = courseName
        self.kind = kind
        self.validFrom = validFrom
        self.validTo = validTo
        self.dayOfWeek = dayOfWeek
        self.startTime = startTime
        self.endTime = endTime
        self.timeZone = timeZone
        self.intervalWeeks = intervalWeeks
        self.anchorDate = anchorDate ?? validFrom
        self.location = location
        self.lecturers = lecturers
        self.exceptions = exceptions
        self.externalIds = externalIds
        self.id = Self.makeId(
            university: university,
            courseId: courseId,
            kind: kind,
            dayOfWeek: dayOfWeek,
            startTime: startTime,
            endTime: endTime
        )
    }
    
    
    // MARK: - ID formula
    
    /// Deterministic identifier for a rule.
    ///
    /// Excludes mutable fields (`validFrom`, `validTo`, `exceptions`, `location`,
    /// `lecturers`, `anchorDate`) so the same recurring lesson keeps the same
    /// ID across refreshes even as its validity window extends or exceptions
    /// are added/removed by incremental folding.
    ///
    /// Includes (courseId, kind, dayOfWeek, startTime, endTime) - this combo
    /// uniquely identifies "the same recurring lesson" within a university.
    private static func makeId(
        university: University,
        courseId: String,
        kind: LessonKind,
        dayOfWeek: Int,
        startTime: TimeOfDay,
        endTime: TimeOfDay
    ) -> String {
        let uniKey: String
        switch university {
        case .hse: uniKey = "hse"
        case .cu:  uniKey = "cu"
        }
        return "\(uniKey):\(courseId):\(kind.rawValue):\(dayOfWeek):" +
               "\(startTime.hour):\(startTime.minute)-" +
               "\(endTime.hour):\(endTime.minute)"
    }
    
    
}
