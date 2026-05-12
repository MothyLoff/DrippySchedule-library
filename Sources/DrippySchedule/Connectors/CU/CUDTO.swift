//
//  CUDTO.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//



/// /api/account/me response.
struct CUAccountMeDTO: Decodable {
    let sub: String
    let email: String
    let name: String
    let given_name: String?
    let family_name: String?
}


/// One course block from /api/micro-lms/students/me/timetables.
struct CUTimetableDTO: Decodable {
    let courseId: Int
    let courseName: String
    let eventRows: [EventRow]
    
    struct EventRow: Decodable {
        let eventType: String
        let eventRowNumber: Int
        let calendarEvent: CalendarEvent
    }
    
    struct CalendarEvent: Decodable {
        let calendarEventId: String
        let eventType: String
        let location: String?
        let host: Host?
        let schedule: ScheduleSpec
        
        struct Host: Decodable {
            let name: String
            let email: String?
        }
        
        struct ScheduleSpec: Decodable {
            let startDate: String     // "YYYY-MM-DD"
            let endDate: String
            let startTime: String     // "HH:MM" local MSK
            let endTime: String
            let dayOfWeek: String     // "monday" ... "sunday"
            let interval: Int         // 1 = weekly
            let comment: String?
        }
    }
}
