//
//  SignInFlow.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Combine


@MainActor
public final class SignInFlow: ObservableObject {
    
    public let university: University
    public let needsOTP: Bool
    
    @Published public private(set) var stage: Stage
    
    private weak var schedule: Schedule?
    private let connector: any Connector
    private let onCompleted: ((UserProfile) async -> Void)?
    private var isConsumed: Bool
    
    
    internal init(
        university: University,
        needsOTP: Bool,
        schedule: Schedule,
        connector: any Connector,
        onCompleted: ((UserProfile) async -> Void)? = nil
    ) {
        self.university = university
        self.needsOTP = needsOTP
        self.schedule = schedule
        self.connector = connector
        self.onCompleted = onCompleted
        self.isConsumed = !needsOTP
        self.stage = needsOTP ? .otp : .completed
    }
    
    
    /// Submits the SMS verification code to complete the sign-in flow.
    /// Only valid for flows where needsOTP == true and stage == .otp.
    ///
    /// - Parameter otp: SMS code received by the user.
    /// - Throws: ScheduleError.flowConsumed if the flow is already in a terminal state.
    ///           ScheduleError.wrongOTP if the server rejected the code.
    ///           ScheduleError.otpExpired if the code or intermediate session has expired.
    ///           ScheduleError.networkUnavailable on connectivity failure.
    public func verify(otp: String) async throws {
        guard !isConsumed else {
            throw ScheduleError.flowConsumed
        }
        isConsumed = true
        
        do {
            let profile = try await connector.submitOTP(code: otp)
            await onCompleted?(profile)
            stage = .completed
        } catch {
            // Rollback isConsumed for recoverable errors so the user can retry
            // the same flow (wrong code → enter again, expired → resend).
            if let scheduleError = error as? ScheduleError,
               scheduleError == .wrongOTP || scheduleError == .otpExpired {
                isConsumed = false
            }
            throw error
        }
    }
    
    
    /// Requests the server to send a fresh SMS code. Invalidates the previous code.
    /// Repeats the password POST step internally to trigger a new SMS dispatch.
    ///
    /// - Throws: ScheduleError.flowConsumed if the flow is in a terminal state.
    ///           ScheduleError.otpExpired if the intermediate Keycloak session has expired
    ///                                   and the flow must be restarted from scratch.
    ///           ScheduleError.networkUnavailable on connectivity failure.
    public func resendOTP() async throws {
        guard !isConsumed else {
            throw ScheduleError.flowConsumed
        }
        guard stage == .otp else {
            throw ScheduleError.flowConsumed
        }
        
        try await connector.resendOTP()
    }
    
    
    /// Cancels the flow. Releases intermediate state. Idempotent.
    /// Does not affect the global Schedule status - the user was never signed in.
    public func cancel() {
        guard !isConsumed else {
            return
        }
        isConsumed = true
        stage = .cancelled
    }
    
}




public extension SignInFlow {
    
    enum Stage: Equatable, Sendable {
        case password
        case otp
        case completed
        case cancelled
    }
    
}
