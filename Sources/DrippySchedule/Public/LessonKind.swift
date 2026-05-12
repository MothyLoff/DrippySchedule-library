//
//  LessonKind.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Foundation



/// Type of academic session.
///
/// Used by UI for visual differentiation (icons, colors, badges) and by the
/// dedupe pipeline as part of the canonical lesson key.
public enum LessonKind: String, Codable, Hashable, Sendable, CaseIterable {
    
    
    /// Lecture. Typically a one-to-many session conducted by a senior faculty
    /// member for an entire stream.
    case lecture
    
    /// Seminar. Small-group session with active student participation,
    /// often led by a TA or junior faculty.
    case seminar
    
    /// Practical class. Lab work, programming exercises, applied problem solving.
    case practice
    
    /// Consultation. Open-format Q&A or office hours.
    case consultation
    
    /// Colloquium. Intermediate assessment, oral or written.
    case colloquium
    
    /// Exam. Final or midterm assessment.
    case exam
    
    /// Anything else, or an unrecognized type from the source API.
    case other
    
    
    /// Maps a raw string from a source API into a LessonKind.
    /// Recognizes both English identifiers (CU) and Russian terms (HSE),
    /// case-insensitive. Unknown strings fall through to .other.
    static func from(rawAPIValue raw: String?) -> LessonKind {
        guard let raw else { return .other }
        let normalized = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        
        switch normalized {
        case "lecture", "лекция":
            return .lecture
        case "seminar", "семинар":
            return .seminar
        case "practice", "практика", "практическое занятие":
            return .practice
        case "consultation", "консультация":
            return .consultation
        case "colloquium", "коллоквиум":
            return .colloquium
        case "exam", "экзамен", "зачёт", "зачет":
            return .exam
        default:
            return .other
        }
    }
    
    
}
