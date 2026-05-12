//
//  TimeOfDay.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//



/// Wall-clock time independent of any specific date.
/// Used by Rule for daily start/end times in the rule's timezone.
struct TimeOfDay: Hashable, Codable, Comparable, Sendable {
    
    let hour: Int
    let minute: Int
    
    init(hour: Int, minute: Int) {
        precondition((0..<24).contains(hour))
        precondition((0..<60).contains(minute))
        self.hour = hour
        self.minute = minute
    }
    
    /// Parses "HH:MM" format. Returns nil on malformed input.
    init?(_ string: String) {
        let parts = string.split(separator: ":")
        guard parts.count == 2,
              let h = Int(parts[0]), let m = Int(parts[1]),
              (0..<24).contains(h), (0..<60).contains(m)
        else { return nil }
        self.hour = h
        self.minute = m
    }
    
    static func < (lhs: TimeOfDay, rhs: TimeOfDay) -> Bool {
        (lhs.hour, lhs.minute) < (rhs.hour, rhs.minute)
    }
    
}
