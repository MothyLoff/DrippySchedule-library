//
//  CookieJar.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Foundation


/// Custom cookie storage for HTTP requests.
///
/// We don't use `HTTPCookieStorage.shared` because system storage persists to
/// `Library/Cookies/Cookies.binarycookies` - unencrypted, readable on an
/// unlocked device. Our `cu_session` cookie grants full account access at CU,
/// including endpoints with PII (taxpayer ID, phone, date of birth). Storing
/// it through this jar lets us persist via KeychainStore instead.
///
/// Lite implementation of RFC 6265 - supports Max-Age, Expires, Domain, Path,
/// Secure, HttpOnly. Ignores SameSite (not relevant for our HTTP-only,
/// non-CSRF threat model).
struct CookieJar: Codable, Hashable, Sendable {
    
    
    // MARK: - Persisted cookie
    
    /// One stored cookie. Codable for Keychain persistence via KeychainStore.
    struct PersistedCookie: Codable, Hashable, Sendable {
        var name: String
        var value: String
        var domain: String          // lowercased, leading dot trimmed
        var path: String            // defaults to "/"
        var expires: Date?          // nil means session cookie
        var secure: Bool
        var httpOnly: Bool
    }
    
    
    // MARK: - State
    
    private(set) var cookies: [PersistedCookie]
    
    init(cookies: [PersistedCookie] = []) {
        self.cookies = cookies
    }
    
    
    // MARK: - Cookie header for outgoing requests
    
    /// Builds the `Cookie:` header value for a request URL.
    /// Returns nil if no cookies apply (caller should omit the header entirely).
    ///
    /// Matching follows RFC 6265 §5.4:
    ///   - cookie's domain must match the request host (suffix match)
    ///   - cookie's path must be a prefix of the request path
    ///   - secure cookies only sent over https
    ///   - expired cookies skipped
    func header(for url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        let path = url.path.isEmpty ? "/" : url.path
        let scheme = url.scheme?.lowercased() ?? ""
        let now = Date()
        
        let matching = cookies.filter { cookie in
            if let expires = cookie.expires, expires <= now { return false }
            if cookie.secure && scheme != "https" { return false }
            guard Self.domainMatches(cookie.domain, host: host) else { return false }
            guard Self.pathMatches(cookie.path, requestPath: path) else { return false }
            return true
        }
        
        guard !matching.isEmpty else { return nil }
        return matching
            .map { "\($0.name)=\($0.value)" }
            .joined(separator: "; ")
    }
    
    
    // MARK: - Ingesting Set-Cookie headers
    
    /// Ingests cookies from an `HTTPURLResponse`, correctly handling multiple
    /// `Set-Cookie` headers (which `allHeaderFields` coalesces into one entry).
    /// Uses Apple's `HTTPCookie` parser as the source of truth.
    mutating func ingest(from response: HTTPURLResponse) {
        guard let url = response.url else { return }
        let headerFields = response.allHeaderFields as? [String: String] ?? [:]
        let httpCookies = HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: url)
        ingest(httpCookies: httpCookies)
    }

    /// Converts Foundation `HTTPCookie` objects into persisted cookies and
    /// merges them into the jar. Existing cookies with the same (name, domain,
    /// path) triple are replaced atomically per RFC 6265 §5.3 step 11.
    mutating func ingest(httpCookies: [HTTPCookie]) {
        for cookie in httpCookies {
            let domain = cookie.domain.lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let path = cookie.path.isEmpty ? "/" : cookie.path
            let expires: Date? = cookie.expiresDate

            cookies.removeAll { existing in
                existing.name == cookie.name
                    && existing.domain == domain
                    && existing.path == path
            }

            if let expires, expires <= Date() {
                continue
            }

            cookies.append(PersistedCookie(
                name: cookie.name,
                value: cookie.value,
                domain: domain,
                path: path,
                expires: expires,
                secure: cookie.isSecure,
                httpOnly: cookie.isHTTPOnly
            ))
        }
    }
    
    
    // MARK: - Maintenance
    
    /// Removes cookies whose `expires` is in the past.
    /// Session cookies (expires == nil) are kept.
    mutating func purgeExpired(now: Date) {
        cookies.removeAll { cookie in
            guard let expires = cookie.expires else { return false }
            return expires <= now
        }
    }
    
    
    // MARK: - Domain / path matching (RFC 6265 §5.1)
    
    /// True if `cookieDomain` matches `host` per RFC rules.
    /// Either an exact match, or the host is a subdomain of `cookieDomain`.
    private static func domainMatches(_ cookieDomain: String, host: String) -> Bool {
        if cookieDomain == host { return true }
        // Subdomain match: host must end with ".cookieDomain"
        // (and the prefix must not be empty - cookieDomain alone already covered above).
        return host.hasSuffix("." + cookieDomain)
    }
    
    /// True if `cookiePath` is a prefix of `requestPath` in the path-matching sense.
    private static func pathMatches(_ cookiePath: String, requestPath: String) -> Bool {
        if cookiePath == requestPath { return true }
        if requestPath.hasPrefix(cookiePath) {
            // Either cookie path ends with `/`, or the next char in request is `/`.
            if cookiePath.hasSuffix("/") { return true }
            let nextIndex = requestPath.index(requestPath.startIndex, offsetBy: cookiePath.count)
            if nextIndex < requestPath.endIndex, requestPath[nextIndex] == "/" {
                return true
            }
        }
        return false
    }
    
    
    // MARK: - Set-Cookie parsing
    
    /// Parses one `Set-Cookie` header value.
    /// Returns nil if the header is malformed (no name=value pair).
    private static func parseSetCookie(_ raw: String, requestHost: String) -> PersistedCookie? {
        let parts = raw.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let firstPart = parts.first else { return nil }
        
        // First part is "name=value".
        guard let eqIndex = firstPart.firstIndex(of: "=") else { return nil }
        let name = String(firstPart[..<eqIndex]).trimmingCharacters(in: .whitespaces)
        let value = String(firstPart[firstPart.index(after: eqIndex)...])
        guard !name.isEmpty else { return nil }
        
        var domain = requestHost
        var path = "/"
        var expires: Date? = nil
        var maxAgeSeconds: Int? = nil
        var secure = false
        var httpOnly = false
        
        for attr in parts.dropFirst() {
            let lowered = attr.lowercased()
            
            if lowered.hasPrefix("domain=") {
                let raw = String(attr.dropFirst("domain=".count))
                    .trimmingCharacters(in: .whitespaces)
                    .lowercased()
                // Strip a single leading dot if present.
                domain = raw.hasPrefix(".") ? String(raw.dropFirst()) : raw
                
            } else if lowered.hasPrefix("path=") {
                path = String(attr.dropFirst("path=".count)).trimmingCharacters(in: .whitespaces)
                if path.isEmpty { path = "/" }
                
            } else if lowered.hasPrefix("max-age=") {
                let n = String(attr.dropFirst("max-age=".count)).trimmingCharacters(in: .whitespaces)
                maxAgeSeconds = Int(n)
                
            } else if lowered.hasPrefix("expires=") {
                let dateString = String(attr.dropFirst("expires=".count)).trimmingCharacters(in: .whitespaces)
                expires = parseHTTPDate(dateString)
                
            } else if lowered == "secure" {
                secure = true
                
            } else if lowered == "httponly" {
                httpOnly = true
            }
            // SameSite ignored.
        }
        
        // Max-Age overrides Expires per RFC §5.3.
        if let seconds = maxAgeSeconds {
            expires = Date().addingTimeInterval(TimeInterval(seconds))
        }
        
        return PersistedCookie(
            name: name,
            value: value,
            domain: domain,
            path: path,
            expires: expires,
            secure: secure,
            httpOnly: httpOnly
        )
    }
    
    /// Parses RFC 7231 IMF-fixdate (the modern HTTP date format).
    /// Some older servers may send rfc850 / asctime - those are ignored.
    private static func parseHTTPDate(_ string: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: string)
    }
    
    
}
