//
//  ScheduleStatus.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//



extension Schedule {
    
    public enum Status: Equatable, Sendable {
        
        /// No university is attached. UI should present the onboarding screen.
        case empty
        
        /// Initial load is in progress after signIn or bootstrap, no cache yet.
        /// UI should show a loading indicator.
        case loading
        
        /// All attached sources are working and have up-to-date data.
        /// UI should display the schedule.
        case ready
        
        /// At least one source is in .needsReauth. See statusByUniversity for details.
        /// UI should route to the re-auth screen for the affected source.
        case needsReauth
        
    }
    
}
