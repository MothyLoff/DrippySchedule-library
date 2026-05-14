//
//  HTTPClient.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Foundation


/// Thin async wrapper around URLSession with JSON decoding and unified error mapping.
///
/// Used by all connectors. Does NOT know anything about authentication, cookies,
/// or source-specific quirks - those concerns live in connector code. The job
/// of HTTPClient is to send a URLRequest, parse the response, and translate
/// HTTP status codes into typed errors.
///
/// Sendable so it can be safely stored in `actor` connectors without
/// crossing isolation boundaries.
final class HTTPClient: Sendable {
    
    
    // MARK: - Configuration
    
    private let session: URLSession
    
    init(session: URLSession = .shared) {
        self.session = session
    }
    
    
    // MARK: - Public API
    
    /// Sends an arbitrary URLRequest and decodes the response body as `T`.
    /// Returns the decoded value on success, throws HTTPError otherwise.
    func send<T: Decodable>(_ request: URLRequest, decoding: T.Type) async throws -> T {
        Log.core.debug("HTTPClient.send: entered")
        let (data, http) = try await rawSend(request)
        Log.core.debug("HTTPClient.send: await rawSend")
        try Self.validateStatus(http, data: data)
        Log.core.debug("HTTPClient.send: tried validateStatus successfully")
        return try Self.decode(T.self, from: data)
    }
    
    /// Sends a request with form-urlencoded body composed from the given fields.
    /// Convenience for token endpoints and Keycloak form posts.
    func sendForm<T: Decodable>(_ request: URLRequest,
                                fields: [String: String],
                                decoding: T.Type) async throws -> T {
        var mutated = request
        mutated.httpMethod = "POST"
        mutated.setValue(
            "application/x-www-form-urlencoded",
            forHTTPHeaderField: "Content-Type"
        )
        mutated.httpBody = Self.encodeForm(fields)
        return try await send(mutated, decoding: decoding)
    }
    
    /// Sends a request and returns the raw response without trying to decode.
    /// Used for endpoints that return HTML or non-JSON content (CU auth pages,
    /// callback redirects), and for following 302 redirects manually.
    func rawSend(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        Log.core.debug("HTTPClient.rawSend: entered")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await uncancellableData(for: request)
        } catch let urlError as URLError {
            Log.network.error("HTTPClient.rawSend: urlError code = \(urlError.code.rawValue)")
            throw HTTPError(urlError: urlError)
        } catch {
            Log.network.error("HTTPClient.rawSend: caught \(error.localizedDescription)")
            throw HTTPError.network(underlying: error)
        }
        Log.core.debug("HTTPClient.rawSend: got (data, response)")

        guard let http = response as? HTTPURLResponse else {
            Log.core.debug("HTTPClient.rawSend: HTTPError.other(statusCode: -1)")
            throw HTTPError.other(statusCode: -1)
        }

        return (data, http)
    }

    // Uses the callback-based dataTask API which does not participate in
    // Swift concurrency cooperative cancellation. This prevents SwiftUI
    // .task/.refreshable cancellation from killing in-flight requests.
    private func uncancellableData(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, URLResponse), any Error>) in
            let task = self.session.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let data, let response {
                    continuation.resume(returning: (data, response))
                } else {
                    continuation.resume(throwing: URLError(.unknown))
                }
            }
            task.resume()
        }
    }
    
    
    // MARK: - Form encoding
    
    /// URL-encodes a flat string-to-string dictionary as form body data.
    /// Sorted by key for deterministic output (helpful for tests and logs).
    static func encodeForm(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=")
        
        let parts = fields
            .sorted(by: { $0.key < $1.key })
            .map { key, value -> String in
                let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
                let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
                return "\(k)=\(v)"
            }
        return parts.joined(separator: "&").data(using: .utf8) ?? Data()
    }
    
    
    // MARK: - Status validation
    
    /// Maps HTTP status code to either success or a typed HTTPError.
    private static func validateStatus(_ response: HTTPURLResponse, data: Data) throws {
        let code = response.statusCode
        
        switch code {
        case 200..<300:
            return
            
        case 400, 401:
            throw HTTPError.unauthorized
            
        case 403:
            // HSE WAF (Qrator) returns 403 with HTML body. Heuristic: if the
            // content-type isn't JSON, treat as WAF-blocked rather than generic
            // forbidden.
            let contentType = response.value(forHTTPHeaderField: "Content-Type") ?? ""
            if !contentType.lowercased().contains("application/json") {
                throw HTTPError.wafBlocked
            }
            throw HTTPError.unauthorized
            
        case 418, 429:
            let retryAfter = Self.parseRetryAfter(response)
            throw HTTPError.rateLimited(retryAfter: retryAfter)
            
        case 500..<600:
            throw HTTPError.serverError(code: code)
            
        default:
            throw HTTPError.other(statusCode: code)
        }
    }
    
    private static func parseRetryAfter(_ response: HTTPURLResponse) -> TimeInterval? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After") else {
            return nil
        }
        // RFC 7231: Retry-After can be either delta-seconds (Int) or HTTP-date.
        // We accept only delta-seconds in MVP - HTTP-date is rare for rate limits.
        if let seconds = TimeInterval(raw) {
            return seconds
        }
        return nil
    }
    
    
    // MARK: - Decoding
    
    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw HTTPError.decoding(underlying: error)
        }
    }
    
    
}


// MARK: - Error type


/// Errors that may surface from the HTTP layer.
/// Connectors translate these into ScheduleError before throwing out to Schedule.
enum HTTPError: Error {
    
    /// 400 or 401. For auth endpoints means wrong credentials or dead session.
    /// For data endpoints during a normal request means the token expired between
    /// ensureValidSession and the actual call.
    case unauthorized
    
    /// 403 with non-JSON body. Indicates a Web Application Firewall blocked
    /// the request, typically because of an outdated User-Agent header.
    case wafBlocked
    
    /// 418 (HSE-specific) or 429 (standard). Server explicitly asked us to back off.
    case rateLimited(retryAfter: TimeInterval?)
    
    /// 5xx range. Server-side problem we did not cause.
    case serverError(code: Int)
    
    /// Transport failure: no connectivity, DNS resolution failure, TLS error,
    /// connection reset. Carries the underlying URLError or other Error for logs.
    case network(underlying: Error)
    
    /// JSON decoding failed. Schema drift or corrupted response.
    case decoding(underlying: Error)
    
    /// Anything else - unexpected status code outside the categories above.
    case other(statusCode: Int)
    
    
    /// Convenience init for URLSession failures.
    init(urlError: URLError) {
        switch urlError.code {
        case .notConnectedToInternet,
             .networkConnectionLost,
             .timedOut,
             .cannotConnectToHost,
             .cannotFindHost,
             .dnsLookupFailed:
            self = .network(underlying: urlError)
            
        default:
            self = .network(underlying: urlError)
        }
    }
    
}
