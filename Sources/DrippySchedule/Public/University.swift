//
//  University.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//



public enum University: Hashable, Codable, Sendable {
    
    case hse
    case cu
//    case hsePublic(groupoid: Int)
    
    
    internal static func detect(fromEmail email: String) -> University? {
        guard let domain = email.components(separatedBy: "@").last else { return nil }
        return switch domain {
        case "edu.hse.ru": .hse
        case "edu.centraluniversity.ru": .cu
        default: nil
        }
    }
    
}



public extension University {
    
    enum Status: Equatable, Sendable {
        case ok
        case needsReauth(reason: ReauthReason)
        case temporaryError(TemporaryReason)
    }
    
}


public enum ReauthReason: Equatable, Sendable {
    
    case refreshTokenExpired
    case cookieExpired
    case revokedByServer
    case unknown
    
}


public enum TemporaryReason: Equatable, Sendable {
    
    case networkUnreachable
    case rateLimited
    case wafBlocked
    case serverError(code: Int)
    
}
