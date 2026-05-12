//
//  KeychainStore.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Foundation
import Security


/// Thin wrapper over Apple's Security framework for storing Codable secrets.
///
/// Each item is stored under a logical `account` string within the library's
/// service namespace ("ru.drippy.secrets"). Values are encoded as JSON and
/// written as `kSecValueData`.
///
/// Items are accessible only after the device has been unlocked at least once
/// since the last reboot, and never leave the device (no iCloud sync).
final class KeychainStore: Sendable {
    
    
    // MARK: - Configuration
    
    private let service: String
    
    init(service: String = "ru.drippy.secrets") {
        self.service = service
    }
    
    
    // MARK: - Public API
    
    /// Encodes `value` to JSON and stores it under `account`. If an item already
    /// exists for this account, it is overwritten atomically.
    ///
    /// - Throws: KeychainError.encoding if JSON encoding fails,
    ///           KeychainError.unexpectedStatus(OSStatus) for Security framework errors.
    func save<T: Encodable>(_ value: T, account: String) throws {
        let data: Data
        do {
            data = try JSONEncoder().encode(value)
        } catch {
            throw KeychainError.encoding(error)
        }
        
        // Try to update first; if the item doesn't exist, fall back to add.
        let updateQuery = baseQuery(account: account)
        let updateAttributes: [String: Any] = [
            kSecValueData as String: data
        ]
        
        let updateStatus = SecItemUpdate(updateQuery as CFDictionary,
                                         updateAttributes as CFDictionary)
        
        switch updateStatus {
        case errSecSuccess:
            return
            
        case errSecItemNotFound:
            var addQuery = baseQuery(account: account)
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            addQuery[kSecAttrSynchronizable as String] = false
            
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainError.unexpectedStatus(addStatus)
            }
            
        default:
            throw KeychainError.unexpectedStatus(updateStatus)
        }
    }
    
    /// Reads the item under `account` and decodes it as the requested type.
    /// Returns nil if no item exists for this account.
    ///
    /// - Throws: KeychainError.decoding if JSON decoding fails,
    ///           KeychainError.unexpectedStatus for Security framework errors
    ///           other than "not found".
    func load<T: Decodable>(_ type: T.Type, account: String) throws -> T? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else {
                throw KeychainError.unexpectedStatus(status)
            }
            do {
                return try JSONDecoder().decode(T.self, from: data)
            } catch {
                throw KeychainError.decoding(error)
            }
            
        case errSecItemNotFound:
            return nil
            
        default:
            throw KeychainError.unexpectedStatus(status)
        }
    }
    
    /// Deletes the item under `account`. Idempotent - missing items are silently ignored.
    ///
    /// - Throws: KeychainError.unexpectedStatus for Security framework errors
    ///           other than "not found".
    func delete(account: String) throws {
        let query = baseQuery(account: account)
        let status = SecItemDelete(query as CFDictionary)
        
        switch status {
        case errSecSuccess, errSecItemNotFound:
            return
        default:
            throw KeychainError.unexpectedStatus(status)
        }
    }
    
    /// Deletes every item in this service namespace.
    /// Used by Schedule.signOut when wiping all attached universities.
    func wipeAll() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        let status = SecItemDelete(query as CFDictionary)
        
        switch status {
        case errSecSuccess, errSecItemNotFound:
            return
        default:
            throw KeychainError.unexpectedStatus(status)
        }
    }
    
    
    // MARK: - Internal
    
    /// Common query fragment that uniquely identifies an item by service + account.
    private func baseQuery(account: String) -> [String: Any] {
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
    
    
}


// MARK: - Error type


/// Internal error type for Keychain failures. Bridged to ScheduleError.internalError
/// at the Schedule public-facade level.
enum KeychainError: Error {
    
    /// JSON encoding of the value failed.
    case encoding(Error)
    
    /// JSON decoding of the stored data failed (most likely schema migration issue).
    case decoding(Error)
    
    /// Security framework returned an unexpected OSStatus.
    /// Common values: errSecAuthFailed (device locked too early),
    /// errSecInteractionNotAllowed (background access blocked).
    case unexpectedStatus(OSStatus)
    
}
