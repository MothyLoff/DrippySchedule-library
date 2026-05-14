//
//  Fold.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Foundation


/// Folds flat lesson events into recurring Rules.
///
/// ВШЭ's API returns concrete lesson instances per week, not recurrence rules.
/// To fit our unified storage model we group events by their identifying
/// "signature" (course + day + time slot + location) and infer the recurrence:
/// weekly, biweekly, or one-off.
///
/// Pure function. No state, no I/O. The folder operates on raw DTO and outputs
/// universal Rule value types ready for persistence.
enum Fold {
    
    
    // MARK: - Public entry point
    
    /// Folds HSE lesson DTOs into recurring rules.
    /// Caller (HSEConnector) accumulates DTOs from multiple weekly fetches
    /// and passes them all here at once.
    ///
    /// - Parameter events: Raw DTOs from /v3/ruz/lessons (possibly from
    ///                     multiple weeks concatenated).
    /// - Parameter university: Source university tag for the produced Rules.
    ///                         At MVP always `.hse`; post-MVP will also be
    ///                         `.hsePublic(_)` for the public HSE endpoint.
    /// - Returns: One Rule per detected recurrence pattern.
    static func fold(events: [HSELessonDTO], university: University) -> [Rule] {
        let parsedEvents = events.compactMap { ParsedEvent(dto: $0, university: university) }
        
        let groups = Dictionary(grouping: parsedEvents) { $0.signature }
        
        return groups.flatMap { _, group in
            buildRules(from: group)
        }
    }
    
    
    // MARK: - Signature
    
    /// Stable identity of a recurring lesson pattern within one university.
    /// Two events with the same signature represent the same recurring lesson;
    /// differing signatures mean structurally different lessons.
    ///
    /// Must match the fields used by Rule.id, otherwise two events that the
    /// folder treats as different (and produces two Rules for) will collide
    /// on Rule.id in CoreData and one will be silently overwritten by the
    /// merge policy. Lecturers and auditorium are intentionally excluded —
    /// a substitute lecturer or a room change for one session is metadata,
    /// not a structural change to the recurring lesson.
    private struct Signature: Hashable {
        let university: University
        let courseId: String
        let kind: LessonKind
        let dayOfWeek: Int
        let startTime: TimeOfDay
        let endTime: TimeOfDay
    }
    
    
    // MARK: - Parsed event (intermediate form)
    
    /// DTO converted into universal value types, paired with its signature.
    /// Used only during folding - never persisted.
    private struct ParsedEvent {
        let signature: Signature
        let date: Date              // 00:00 in MSK on the day of the lesson
        let startUTC: Date
        let endUTC: Date
        let dto: HSELessonDTO       // kept for metadata (lecturers, externalIds)
        
        init?(dto: HSELessonDTO, university: University) {
            guard let startUTC = Self.parseDate(dto.date_start),
                  let endUTC = Self.parseDate(dto.date_end) else {
                return nil
            }
            
            let calendar = Self.mskCalendar()
            let lessonDay = calendar.startOfDay(for: startUTC)
            
            let appleWeekday = calendar.component(.weekday, from: lessonDay)
            let isoWeekday = ((appleWeekday + 5) % 7) + 1
            
            let startComponents = calendar.dateComponents([.hour, .minute], from: startUTC)
            let endComponents = calendar.dateComponents([.hour, .minute], from: endUTC)
            guard let startHour = startComponents.hour,
                  let startMinute = startComponents.minute,
                  let endHour = endComponents.hour,
                  let endMinute = endComponents.minute else {
                return nil
            }
            
            let courseId = Self.makeCourseId(from: dto)
            let kind = LessonKind.from(rawAPIValue: dto.type)
            
            self.signature = Signature(
                university: university,
                courseId: courseId,
                kind: kind,
                dayOfWeek: isoWeekday,
                startTime: TimeOfDay(hour: startHour, minute: startMinute),
                endTime: TimeOfDay(hour: endHour, minute: endMinute)
            )
            self.date = lessonDay
            self.startUTC = startUTC
            self.endUTC = endUTC
            self.dto = dto
        }
        
        private static func parseDate(_ string: String) -> Date? {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = iso.date(from: string) { return d }
            iso.formatOptions = [.withInternetDateTime]
            return iso.date(from: string)
        }
        
        private static func mskCalendar() -> Calendar {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: "Europe/Moscow") ?? .current
            return cal
        }
        
        /// HSE doesn't have a single stable course id. We construct one from
        /// discipline name plus group_id (which represents a stream / seminar group).
        /// This is the best we can do until we reverse-engineer course catalog endpoints.
        private static func makeCourseId(from dto: HSELessonDTO) -> String {
            let normalizedName = dto.discipline.lowercased()
                .replacingOccurrences(of: " ", with: "_")
            let group = dto.group_id ?? "default"
            return "hse:\(normalizedName):\(group)"
        }
    }
    
    
    // MARK: - Building rules from a group
    
    /// Given all events sharing one signature, infer the rule(s).
    /// Most groups produce exactly one Rule. Pathological cases (mixed
    /// intervals, isolated extras) may produce multiple.
    private static func buildRules(from group: [ParsedEvent]) -> [Rule] {
        guard !group.isEmpty else { return [] }
        
        let sorted = group.sorted { $0.date < $1.date }
        let signature = sorted[0].signature
        let calendar = mskCalendar()
        
        // One-off lesson (single date) - produce a degenerate rule.
        if sorted.count == 1 {
            return [makeRule(
                from: sorted[0],
                signature: signature,
                validFrom: sorted[0].date,
                validTo: sorted[0].date,
                intervalWeeks: 1,
                anchorDate: sorted[0].date,
                exceptions: [],
                calendar: calendar
            )]
        }
        
        // Compute week-deltas between consecutive occurrences.
        let dates = sorted.map { $0.date }
        let deltas = zip(dates, dates.dropFirst()).map { a, b -> Int in
            calendar.dateComponents([.weekOfYear], from: a, to: b).weekOfYear ?? 1
        }
        
        // Pick the dominant interval, restricted to {1, 2}.
        let dominantInterval = pickDominantInterval(deltas)
        
        // Build idealized grid: every `dominantInterval` weeks from first to last.
        let firstDate = dates.first!
        let lastDate = dates.last!
        let idealGrid = buildIdealGrid(
            from: firstDate,
            to: lastDate,
            intervalWeeks: dominantInterval,
            calendar: calendar
        )
        let actual = Set(dates)
        let ideal = Set(idealGrid)
        
        let missing = ideal.subtracting(actual)  // expected but absent => exceptions
        let extra = actual.subtracting(ideal)    // present but unexpected => one-off rules
        
        // Main recurring rule covering the grid.
        let mainRule = makeRule(
            from: sorted[0],
            signature: signature,
            validFrom: firstDate,
            validTo: lastDate,
            intervalWeeks: dominantInterval,
            anchorDate: firstDate,
            exceptions: missing,
            calendar: calendar
        )
        
        // Each extra event becomes a one-off rule. Same signature, but its
        // own Rule (validFrom == validTo). Won't collide with mainRule because
        // Rule.id formula doesn't include validFrom/validTo - so technically
        // these extras WOULD collide. Distinguish by suffixing courseId.
        let extraEvents = sorted.filter { extra.contains($0.date) }
        let extraRules: [Rule] = extraEvents.enumerated().map { offset, event in
            makeRule(
                from: event,
                signature: signature,
                validFrom: event.date,
                validTo: event.date,
                intervalWeeks: 1,
                anchorDate: event.date,
                exceptions: [],
                calendar: calendar,
                courseIdSuffix: "extra-\(Int(event.date.timeIntervalSince1970))"
            )
        }
        
        return [mainRule] + extraRules
    }
    
    
    // MARK: - Helpers
    
    /// Returns the most common delta in `deltas`, restricted to allowed intervals.
    /// In observed HSE data, intervals other than 1 or 2 weeks have never been seen.
    private static func pickDominantInterval(_ deltas: [Int]) -> Int {
        guard !deltas.isEmpty else { return 1 }
        let allowed: Set<Int> = [1, 2]
        let filtered = deltas.filter { allowed.contains($0) }
        let pool = filtered.isEmpty ? [1] : filtered
        
        let counts = Dictionary(pool.map { ($0, 1) }, uniquingKeysWith: +)
        let dominant = counts.max { $0.value < $1.value }?.key ?? 1
        return dominant
    }
    
    /// Generates all dates from `start` to `end` (inclusive) stepping by `intervalWeeks`.
    private static func buildIdealGrid(
        from start: Date,
        to end: Date,
        intervalWeeks: Int,
        calendar: Calendar
    ) -> [Date] {
        var result: [Date] = []
        var cursor = start
        while cursor <= end {
            result.append(cursor)
            guard let next = calendar.date(
                byAdding: .weekOfYear,
                value: intervalWeeks,
                to: cursor
            ) else { break }
            cursor = next
        }
        return result
    }
    
    /// Constructs a Rule from a parsed event plus computed recurrence parameters.
    private static func makeRule(
        from event: ParsedEvent,
        signature: Signature,
        validFrom: Date,
        validTo: Date,
        intervalWeeks: Int,
        anchorDate: Date,
        exceptions: Set<Date>,
        calendar: Calendar,
        courseIdSuffix: String? = nil
    ) -> Rule {
        let dto = event.dto
        let location = Self.location(from: dto)
        let lecturers = Self.lecturers(from: dto)
        let externalIds = Self.externalIds(from: dto)
        let courseId = courseIdSuffix.map { "\(signature.courseId).\($0)" } ?? signature.courseId
        
        return Rule(
            university: signature.university,
            courseId: courseId,
            courseName: dto.discipline,
            kind: signature.kind,
            validFrom: validFrom,
            validTo: validTo,
            dayOfWeek: signature.dayOfWeek,
            startTime: signature.startTime,
            endTime: signature.endTime,
            timeZone: calendar.timeZone,
            intervalWeeks: intervalWeeks,
            anchorDate: anchorDate,
            location: location,
            lecturers: lecturers,
            exceptions: exceptions,
            externalIds: externalIds
        )
    }
    
    private static func location(from dto: HSELessonDTO) -> Location? {
        if dto.auditorium == nil && dto.building == nil {
            return nil
        }
        return Location(auditorium: dto.auditorium, building: dto.building)
    }
    
    private static func lecturers(from dto: HSELessonDTO) -> [Lecturer] {
        guard let profiles = dto.lecturer_profiles else { return [] }
        return profiles.compactMap { profile in
            guard let name = profile.full_name, !name.isEmpty else { return nil }
            return Lecturer(
                fullName: name,
                email: profile.email,
                externalId: profile.id
            )
        }
    }
    
    private static func externalIds(from dto: HSELessonDTO) -> [String: String] {
        var ids: [String: String] = [:]
        if let id = dto.id {
            ids["hseLessonId"] = id
        }
        if let groupId = dto.group_id {
            ids["hseGroupId"] = groupId
        }
        return ids
    }
    
    private static func mskCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Moscow") ?? .current
        return cal
    }
    
    
}
