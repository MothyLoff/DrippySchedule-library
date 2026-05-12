//
//  UserProfile.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//



/// Public profile of an authenticated user for a single university attachment.
///
/// Populated at sign-in time from JWT claims (HSE) or /api/account/me (CU)
/// and cached in UserDefaults so the UI can show the user's name on cold
/// start without a network round-trip.
public struct UserProfile: Codable, Hashable, Sendable {
    
    
    /// The university this profile belongs to.
    public let university: University
    
    /// Stable user identifier from the identity provider.
    /// Corresponds to the "sub" claim in the JWT.
    public let subjectId: String
    
    /// Corporate email address used to sign in.
    public let email: String
    
    /// Full name as reported by the identity provider.
    /// For Russian institutions, typically "Фамилия Имя Отчество".
    public let fullName: String
    
    /// Given (first) name, if reported separately.
    public let givenName: String?
    
    /// Family (last) name, if reported separately.
    public let familyName: String?
    
    
    public init(
        university: University,
        subjectId: String,
        email: String,
        fullName: String,
        givenName: String? = nil,
        familyName: String? = nil
    ) {
        self.university = university
        self.subjectId = subjectId
        self.email = email
        self.fullName = fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.givenName = givenName
        self.familyName = familyName
    }
    
    
}
