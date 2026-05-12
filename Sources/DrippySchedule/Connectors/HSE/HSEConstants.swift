//
//  HSEConstants.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//

import Foundation


/// Hardcoded defaults for HSE WAF-mandatory headers.
/// Override-able via DefaultsStore.hseHeaderOverride if WAF behavior changes.
enum HSEConstants {
    static let tokenEndpoint = URL(string: "https://saml.hse.ru/realms/hse/protocol/openid-connect/token")!
    static let appAPI = "https://api.hseapp.ru"
    static let clientId = "app-x-ios"
    static let scope = "openid profile email"
    
    static let defaultUserAgent = "HSE App X/1.55 ru.hse.HSEAppX build/106075 iOS/26.1.0 Alamofire/5.10.2"
    static let defaultIOSBuild = "106075"
    static let acceptLanguage = "ru-US;q=1.0, en-US;q=0.9"
}
