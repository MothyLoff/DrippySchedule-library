//
//  HSEDTO.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//



/// Raw decoder for one lesson event from /v3/ruz/lessons.
/// Mapped into universal Lesson form inside Fold or in a per-source adapter.
struct HSELessonDTO: Decodable {
    let id: String?
    let discipline: String
    let type: String?
    let date_start: String
    let date_end: String
    let auditorium: String?
    let building: String?
    let group_id: String?
    let lecturer_profiles: [LecturerProfile]?
    
    struct LecturerProfile: Decodable {
        let id: String?
        let email: String?
        let full_name: String?
    }
}
