//
//  Dedupe.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Foundation


/// Removes duplicate schedule items that arise when a single physical lesson
/// is reported by multiple sources.
///
/// In MVP this function is a no-op for typical input: with only `.hse` and `.cu`
/// attached, no overlap is possible (different universities, different courses).
/// The dedupe pipeline is still invoked from `Schedule.reloadItemsFromStorage`
/// so that adding `.hsePublic(groupoid:)` post-MVP requires zero changes to the
/// expansion pipeline - duplicates from the authenticated and public HSE feeds
/// will start being collapsed automatically.
///
/// All logic in this type is pure: no I/O, no state.
enum Dedupe {
    
    
    // MARK: - Public entry point
    
    /// Collapses duplicate ScheduleItems based on a canonical key, picking
    /// the highest-priority source as the representative.
    ///
    /// Canonical key: (disciplineName, kind, startUTC, auditorium).
    /// If any of these differ, items are considered distinct lessons even
    /// when they technically occupy the same time slot (parallel groups,
    /// same course taught in different rooms, etc.).
    ///
    /// Priority: `.hse` > `.hsePublic(_)` > anything else.
    /// The authenticated source typically carries richer metadata
    /// (full lecturer emails, externalIds), so it wins.
    static func dedupe(_ items: [ScheduleItem]) -> [ScheduleItem] {
        guard items.count > 1 else { return items }
        
        var winners: [Key: ScheduleItem] = [:]
        winners.reserveCapacity(items.count)
        
        for item in items {
            let key = makeKey(item)
            if let existing = winners[key] {
                if priority(of: item) > priority(of: existing) {
                    winners[key] = item
                }
            } else {
                winners[key] = item
            }
        }
        
        return Array(winners.values)
    }
    
    
    // MARK: - Key
    
    /// Composite identity used to recognize duplicates across sources.
    /// Equatable / Hashable synthesized by the compiler.
    private struct Key: Hashable {
        let courseName: String
        let kind: LessonKind
        let startUTC: Date
        let auditorium: String?
    }
    
    private static func makeKey(_ item: ScheduleItem) -> Key {
        return Key(
            courseName: item.courseName.lowercased(),
            kind: item.kind,
            startUTC: item.startUTC,
            auditorium: item.location?.auditorium?.lowercased()
        )
    }
    
    
    // MARK: - Priority
    
    /// Higher value wins. Used to pick the canonical item when multiple
    /// sources produced the same physical lesson.
    private static func priority(of item: ScheduleItem) -> Int {
        switch item.university {
        case .hse:
            return 100
        case .cu:
            return 100
        // post-MVP:
        // case .hsePublic:
        //     return 50
        }
    }
    
    
}
