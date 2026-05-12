//
//  Expand.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Foundation


/// Expands recurring rules into concrete schedule items.
///
/// This is the core algorithm of DrippySchedule: it converts the rule-based
/// storage form (Rule) into the event-based UI form ([ScheduleItem]).
/// The function is pure - no I/O, no side effects, no state. Same input
/// produces same output, every time.
enum Expand {
    
    
    // MARK: - Public entry point
    
    /// Expands a collection of rules over the given date range.
    /// Returns concrete schedule items, unsorted.
    /// Caller (Schedule) is responsible for deduplication and sorting.
    ///
    /// - Parameter rules: All rules across all attached universities.
    /// - Parameter range: The window of interest. Rules whose validity period
    ///   does not intersect this range produce no items.
    /// - Parameter calendar: Calendar used for date math. Defaults to Gregorian.
    static func expand(
        rules: [Rule],
        in range: DateInterval,
        calendar: Calendar = .init(identifier: .gregorian)
    ) -> [ScheduleItem] {
        var result: [ScheduleItem] = []
        result.reserveCapacity(rules.count * 4) // rough heuristic
        
        for rule in rules {
            result.append(contentsOf: expand(rule, in: range, calendar: calendar))
        }
        
        return result
    }
    
    
    // MARK: - Per-rule expansion
    
    /// Computes all occurrences of a single rule within the range.
    /// Algorithm:
    ///   1. Intersect the rule's validity [validFrom, validTo] with the requested range.
    ///   2. Find the first date matching the rule's day-of-week within the intersection.
    ///   3. Adjust for interval parity using anchorDate.
    ///   4. Iterate forward by intervalWeeks weeks, skipping exceptions.
    ///   5. For each occurrence, combine the date with startTime/endTime in the
    ///      rule's timezone, convert to UTC, and emit a ScheduleItem.
    static func expand(
        _ rule: Rule,
        in range: DateInterval,
        calendar: Calendar = .init(identifier: .gregorian)
    ) -> [ScheduleItem] {
        var cal = calendar
        cal.timeZone = rule.timeZone
        
        // Step 1: clip the range to the rule's validity window.
        let lo = max(rule.validFrom, range.start)
        let hi = min(rule.validTo, range.end)
        guard lo <= hi else { return [] }
        
        // Step 2: find the first occurrence date at or after `lo`
        // matching the rule's day-of-week.
        guard let firstCandidate = firstDateOnDayOfWeek(
            rule.dayOfWeek,
            onOrAfter: lo,
            calendar: cal
        ) else { return [] }
        
        // If the first candidate already overshoots the window, no occurrences.
        guard firstCandidate <= hi else { return [] }
        
        // Step 3: adjust for biweekly (or longer) parity.
        // weeksFromAnchor must be a multiple of intervalWeeks.
        let firstOccurrence: Date
        if rule.intervalWeeks <= 1 {
            firstOccurrence = firstCandidate
        } else {
            guard let adjusted = alignToInterval(
                firstCandidate,
                anchor: rule.anchorDate,
                intervalWeeks: rule.intervalWeeks,
                calendar: cal
            ) else { return [] }
            firstOccurrence = adjusted
        }
        guard firstOccurrence <= hi else { return [] }
        
        // Step 4: iterate by intervalWeeks weeks, emit items.
        var items: [ScheduleItem] = []
        var current = firstOccurrence
        
        while current <= hi {
            if !rule.exceptions.contains(startOfDay(current, calendar: cal)),
               let item = makeItem(for: rule, on: current, calendar: cal) {
                items.append(item)
            }
            
            guard let next = cal.date(
                byAdding: .weekOfYear,
                value: rule.intervalWeeks,
                to: current
            ) else { break }
            current = next
        }
        
        return items
    }
    
    
    // MARK: - Helpers
    
    /// Returns the first date with the given dayOfWeek on or after `lo`.
    /// dayOfWeek follows ISO 8601: 1 = Monday, ..., 7 = Sunday.
    /// Calendar.component(.weekday, ...) uses 1 = Sunday, so we convert.
    private static func firstDateOnDayOfWeek(
        _ dayOfWeek: Int,
        onOrAfter lo: Date,
        calendar: Calendar
    ) -> Date? {
        let loStart = startOfDay(lo, calendar: calendar)
        let appleWeekday = calendar.component(.weekday, from: loStart) // 1...7, Sun=1
        let isoWeekday = ((appleWeekday + 5) % 7) + 1 // convert to Mon=1
        
        let daysAhead = (dayOfWeek - isoWeekday + 7) % 7
        return calendar.date(byAdding: .day, value: daysAhead, to: loStart)
    }
    
    /// Adjusts `candidate` forward by some number of whole weeks so that
    /// the result aligns to `(anchor + N * intervalWeeks)` for some N >= 0.
    /// Returns nil if alignment cannot be performed (calendar math failure).
    private static func alignToInterval(
        _ candidate: Date,
        anchor: Date,
        intervalWeeks: Int,
        calendar: Calendar
    ) -> Date? {
        let anchorStart = startOfDay(anchor, calendar: calendar)
        let candidateStart = startOfDay(candidate, calendar: calendar)
        
        let weeksFromAnchor = calendar.dateComponents(
            [.weekOfYear],
            from: anchorStart,
            to: candidateStart
        ).weekOfYear ?? 0
        
        let remainder = ((weeksFromAnchor % intervalWeeks) + intervalWeeks) % intervalWeeks
        if remainder == 0 {
            return candidate
        }
        
        let weeksToAdd = intervalWeeks - remainder
        return calendar.date(byAdding: .weekOfYear, value: weeksToAdd, to: candidate)
    }
    
    /// Builds a ScheduleItem for a specific occurrence date.
    /// Returns nil if combining the date with the rule's start/end times fails
    /// (extremely unlikely; would indicate a calendar misconfiguration).
    private static func makeItem(
        for rule: Rule,
        on date: Date,
        calendar: Calendar
    ) -> ScheduleItem? {
        guard let startUTC = combine(date: date, time: rule.startTime, calendar: calendar),
              let endUTC = combine(date: date, time: rule.endTime, calendar: calendar)
        else { return nil }
        
        return ScheduleItem(
            university: rule.university,
            courseId: rule.courseId,
            courseName: rule.courseName,
            kind: rule.kind,
            startUTC: startUTC,
            endUTC: endUTC,
            timeZone: rule.timeZone,
            location: rule.location,
            lecturers: rule.lecturers
        )
    }
    
    /// Combines a local date with a wall-clock TimeOfDay in the calendar's
    /// configured timezone, returning an absolute UTC moment.
    private static func combine(
        date: Date,
        time: TimeOfDay,
        calendar: Calendar
    ) -> Date? {
        var components = calendar.dateComponents(
            [.year, .month, .day],
            from: date
        )
        components.hour = time.hour
        components.minute = time.minute
        components.second = 0
        return calendar.date(from: components)
    }
    
    private static func startOfDay(_ date: Date, calendar: Calendar) -> Date {
        return calendar.startOfDay(for: date)
    }
    
    
}
