//
//  JWT.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Foundation


/// JWT payload parser.
///
/// Parses the middle segment of a JWT token and decodes its JSON claims.
/// Does NOT verify the cryptographic signature - that is the server's job,
/// done on every request that uses the token. Client-side verification adds
/// complexity without security gain.
///
/// Usage: `JWT.parsePayload(accessToken)` returns claims as a `[String: Any]`
/// dictionary. Connectors extract `sub`, `email`, `name`, `exp` from it.
enum JWT {
    
    
    // MARK: - Public API
    
    /// Decodes and parses the payload (middle segment) of a JWT.
    /// Returns nil if the token is malformed or its payload is not valid JSON.
    static func parsePayload(_ token: String) -> [String: Any]? {
        let segments = token.split(separator: ".")
        guard segments.count == 3 else { return nil }
        
        let payloadSegment = String(segments[1])
        guard let data = decodeBase64URL(payloadSegment) else { return nil }
        
        let json = try? JSONSerialization.jsonObject(with: data, options: [])
        return json as? [String: Any]
    }
    
    /// Extracts the expiration claim (`exp`) as a Date, or nil if absent / malformed.
    /// The `exp` claim per RFC 7519 is a NumericDate (seconds since UNIX epoch).
    static func expirationDate(from token: String) -> Date? {
        guard let claims = parsePayload(token) else { return nil }
        guard let exp = claims["exp"] as? TimeInterval else { return nil }
        return Date(timeIntervalSince1970: exp)
    }
    
    
    // MARK: - Base64URL decoding
    
    /// Decodes a base64url-encoded string into Data.
    ///
    /// Base64URL (RFC 4648 §5) differs from standard Base64 in two ways:
    ///   - Uses `-` and `_` instead of `+` and `/`.
    ///   - Padding `=` may be omitted.
    ///
    /// Apple's `Data(base64Encoded:)` doesn't accept these variations directly,
    /// so we convert back to standard Base64 before decoding.
    private static func decodeBase64URL(_ input: String) -> Data? {
        var s = input
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        
        // Re-add stripped padding so length becomes a multiple of 4.
        let remainder = s.count % 4
        if remainder > 0 {
            s.append(String(repeating: "=", count: 4 - remainder))
        }
        
        return Data(base64Encoded: s)
    }
    
    
}
