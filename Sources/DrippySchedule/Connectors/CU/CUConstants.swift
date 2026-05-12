//
//  CUConstants.swift
//  DrippySchedule
//
//  Created by Тимофей Фролов on 12.05.2026.
//



enum CUConstants {
    static let baseURL = "https://my.centraluniversity.ru"
    static let idpURL = "https://id.centraluniversity.ru"
    static let realm = "central-university"
    static let clientId = "api-gateway"
    static let scope = "openid email offline_access"
    static let redirectURI = "https://my.centraluniversity.ru/api/account/signin/callback"
}
