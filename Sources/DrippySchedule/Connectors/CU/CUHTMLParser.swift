//
//  CUHTMLParser.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Foundation


/// Parses authentication action URLs and page state from Keycloak HTML pages
/// served by id.centraluniversity.ru.
///
/// The parser uses regex on JavaScript variables embedded in the HTML rather
/// than scraping a classical <form action="...">. The Keycloak template at CU
/// stores these as window-level JS assignments, with two known variations:
///
///   - Pre-May 2026 (old template):
///       window.authConfiguration.urls.loginAction = "..."
///       window.authConfiguration.registrationAction = "..."
///       activePage = 'login'
///
///   - Post-May 2026 (current template, per cu_auth_fix_patch.md):
///       loginAction = "..."
///       registrationAction: "..."
///       activePage = 'emailLogin'
///
/// Patterns below accept both shapes for forward compatibility.
/// All extracted URLs go through HTML entity decoding (`&amp;` -> `&`).
enum CUHTMLParser {
    
    
    // MARK: - Public API
    
    /// Extracts the `loginAction` URL from a Keycloak page.
    /// Returns nil if not present or unparseable.
    static func extractLoginAction(from html: String) -> URL? {
        return extract(html: html, pattern: Patterns.loginAction)
    }
    
    /// Extracts the `registrationAction` URL from a Keycloak page.
    /// Returns nil if not present or unparseable.
    static func extractRegistrationAction(from html: String) -> URL? {
        return extract(html: html, pattern: Patterns.registrationAction)
    }
    
    /// Best-effort generic action extractor. Tries loginAction first, falls back
    /// to registrationAction. Suitable for pages where either may be present
    /// (password page, OTP page).
    static func extractAction(from html: String) -> URL? {
        return extractLoginAction(from: html) ?? extractRegistrationAction(from: html)
    }
    
    /// Extracts the `activePage` identifier embedded in the page script.
    /// Known values: "emailLogin", "password", "otp", and the legacy "login".
    /// Returns nil if not found.
    static func activePage(in html: String) -> String? {
        return matchFirstGroup(in: html, pattern: Patterns.activePage)
    }
    
    
    // MARK: - Patterns
    
    /// All patterns capture the action URL or activePage value in group 1.
    /// They are written to accept both the old (assignment with `=`) and the
    /// new (property-style with `:`) syntaxes where applicable.
    private enum Patterns {
        /// Matches: loginAction = "..."
        /// Tolerant of optional `window.authConfiguration.urls.` prefix.
        static let loginAction = #"loginAction\s*=\s*"([^"]+)""#
        
        /// Matches: registrationAction: "..."  OR  registrationAction = "..."
        /// The colon variant is used in the current CU template.
        static let registrationAction = #"registrationAction\s*[:=]\s*"([^"]+)""#
        
        /// Matches: activePage = 'value'
        static let activePage = #"activePage\s*=\s*'([^']+)'"#
    }
    
    
    // MARK: - Implementation
    
    /// Runs a URL-extracting pattern, decodes HTML entities, and returns a URL.
    private static func extract(html: String, pattern: String) -> URL? {
        guard let raw = matchFirstGroup(in: html, pattern: pattern) else {
            return nil
        }
        let decoded = decodeHTMLEntities(raw)
        return URL(string: decoded)
    }
    
    /// Returns the first capture group of the first match for `pattern` in `text`,
    /// or nil if no match exists.
    private static func matchFirstGroup(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 2,
              let captureRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[captureRange])
    }
    
    /// Decodes the minimum set of HTML entities encountered in Keycloak templates.
    /// `&amp;` is critical for URLs - missed decoding breaks query parameters
    /// (`session_code=...&amp;execution=...` becomes a single garbage parameter).
    private static func decodeHTMLEntities(_ string: String) -> String {
        return string
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }
    
    
}
