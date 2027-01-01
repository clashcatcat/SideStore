//  AnisetteConfigManager.swift
//  SideStore
//
//  Created by Magesh K on 31/7/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import Foundation
import AnisetteKit
import SideSign

public struct AnisetteConfig: Codable, Equatable {
    public var clientInfo: String
    public var userAgent: String
    public var customDeviceID: String?
    public var customLocalUserID: String?
    public var customLocale: String?
    public var customTimeZone: String?
    public var customXcodeVersion: String?
    public var customSerialNumber: String?
    public var customRoutingInfo: String?
    
    public init(
        clientInfo: String,
        userAgent: String,
        customDeviceID: String? = nil,
        customLocalUserID: String? = nil,
        customLocale: String? = nil,
        customTimeZone: String? = nil,
        customXcodeVersion: String? = nil,
        customSerialNumber: String? = nil,
        customRoutingInfo: String? = nil
    ) {
        self.clientInfo = clientInfo
        self.userAgent = userAgent
        self.customDeviceID = customDeviceID
        self.customLocalUserID = customLocalUserID
        self.customLocale = customLocale
        self.customTimeZone = customTimeZone
        self.customXcodeVersion = customXcodeVersion
        self.customSerialNumber = customSerialNumber
        self.customRoutingInfo = customRoutingInfo
    }
}

public actor AnisetteConfigManager {
    public static let shared = AnisetteConfigManager()
    
    public nonisolated var anisetteIdentifier: String? {
        get { Keychain.shared.identifier }
        set { Keychain.shared.identifier = newValue }
    }
    
    public nonisolated var anisetteAdiBlob: String? {
        get { Keychain.shared.adiPb }
        set { Keychain.shared.adiPb = newValue }
    }

    /// Serial number the current identity was provisioned with, if any.
    public nonisolated var anisetteSerialNumber: String? {
        get { Keychain.shared.anisetteSerialNumber }
        set { Keychain.shared.anisetteSerialNumber = newValue }
    }

    /// Placeholder serial new identities are provisioned with. Since ~2026-12-20
    /// Apple refuses most identities made without one at sign-in (-29004);
    /// measured by SideInstaller 2026-12-28: 30/30 with the previous value
    /// (`retiredSerialNumber`), 4/105 without. Since 2027-01-01 Apple answers
    /// every sign-in sending that value with -20970, whatever the address, so
    /// new identities use this one instead (iLoader 2.4.9 / SideInstaller
    /// 2.7.5). Sending it at sign-in only changes nothing, and an identity made
    /// without one must keep signing in without one or Apple may refuse it as
    /// another device (-22410). Same value iLoader/SideInstaller send; no real
    /// Mac's.
    public static let provisioningSerialNumber = "C02000010000"

    /// The placeholder used until 2027-01-01. Apple now refuses it at sign-in
    /// with -20970, so an identity provisioned with it must be replaced before
    /// a full sign-in (see `discardRetiredSerialIdentityForSignIn`).
    public static let retiredSerialNumber = "C02000000000"

    /// How many identities provisioned with the placeholder Apple may refuse in
    /// one sign-in before new ones are made without it. Every sideloader sends
    /// the same one, so Apple can stop taking it; then the old odds are better.
    private static let maxProvisioningSerialRefusals = 2
    private var provisioningSerialRefusals = 0

    /// Whether the next new identity should be provisioned with the placeholder.
    public func shouldProvisionWithSerialNumber() -> Bool {
        provisioningSerialRefusals < Self.maxProvisioningSerialRefusals
    }

    /// Records that Apple refused an identity provisioned with the placeholder.
    public func noteProvisioningSerialRefused() {
        provisioningSerialRefusals += 1
    }
    
    public func resolveDeviceIdentifier() -> UUID {
        if let storedId = anisetteIdentifier, !storedId.isEmpty {
            if let parsed = UUID(uuidString: storedId) {
                return parsed
            }
            if let data = Data(base64Encoded: storedId), data.count == 16 {
                let uuid = data.withUnsafeBytes { UUID(uuid: $0.load(as: uuid_t.self)) }
                return uuid
            }
        }
        let generated = UUID()
        anisetteIdentifier = generated.uuidString
        return generated
    }
    
    /// Forgets the provisioned identity. adi.pb is only valid for the identifier it was provisioned
    /// with, so both are cleared: the next fetch provisions a new device.
    /// (Ported from SideStore/SideStore PR #1842.)
    public nonisolated func resetIdentity() {
        anisetteAdiBlob = nil
        anisetteIdentifier = nil
        anisetteSerialNumber = nil
        AnisetteDataManager.shared.clearCache()
    }

    /// Before a full sign-in, forgets an identity provisioned with the retired
    /// placeholder: Apple answers sign-ins sending it with -20970 since
    /// 2027-01-01, so reusing it can never get in. The next anisette fetch
    /// provisions a new identity with `provisioningSerialNumber`; Apple may
    /// ask for a verification code again. The retired number set by hand (in
    /// settings or the config file, as older guides had people save it) is
    /// rewritten to the current placeholder and the identity discarded too,
    /// as SideInstaller 2.7.5 does when handing SideStore its settings; any
    /// other hand-set serial is left alone, as is an identity made without
    /// one or with the current placeholder. Only call this for a full
    /// sign-in: a saved token keeps the identity it was issued to.
    /// Returns whether an identity was discarded.
    @discardableResult
    public nonisolated func discardRetiredSerialIdentityForSignIn() -> Bool {
        let ud = UserDefaults.standard
        let fileConfig: AnisetteConfig? = {
            guard let data = try? Data(contentsOf: configFileURL),
                  let config = try? Foundation.JSONDecoder().decode(AnisetteConfig.self, from: data) else {
                return nil
            }
            return config
        }()
        let userSetSerial = (ud.customAnisetteSerialNumber?.isEmpty == false
            ? ud.customAnisetteSerialNumber : fileConfig?.customSerialNumber)
        if userSetSerial == Self.retiredSerialNumber {
            if ud.customAnisetteSerialNumber == Self.retiredSerialNumber {
                ud.customAnisetteSerialNumber = Self.provisioningSerialNumber
            }
            if var fileConfig, fileConfig.customSerialNumber == Self.retiredSerialNumber {
                fileConfig.customSerialNumber = Self.provisioningSerialNumber
                let encoder = Foundation.JSONEncoder()
                encoder.outputFormatting = .prettyPrinted
                if let data = try? encoder.encode(fileConfig) {
                    try? data.write(to: configFileURL, options: .atomic)
                }
            }
            resetIdentity()
            return true
        }
        if let userSetSerial, !userSetSerial.isEmpty { return false }
        guard anisetteSerialNumber == Self.retiredSerialNumber else { return false }
        resetIdentity()
        return true
    }

    /// Client info Apple still lets sign in: a Mac spelled "Mac OS X" (the
    /// "macOS" spelling gets HTTP 503 since 2026-11-20) on 10.13 or later
    /// (older gets -23782 for some accounts). Anything else is reported as
    /// the current default Mac instead. Ported from SideInstaller's
    /// `keepsClientInfo`.
    static func normalizedClientInfo(_ saved: String) -> String {
        let respelled = saved.replacingOccurrences(of: "<macOS;", with: "<Mac OS X;")
        guard let marker = respelled.range(of: "<Mac OS X;") else {
            return AppConstants.Anisette.defaultClientInfo
        }
        let version = respelled[marker.upperBound...].prefix { $0 != ";" && $0 != ">" }
        let parts = version.split(separator: ".").map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard let major = parts.first ?? nil else {
            return AppConstants.Anisette.defaultClientInfo
        }
        let minor = parts.count > 1 ? (parts[1] ?? 0) : 0
        return (major, minor) >= (10, 13) ? respelled : AppConstants.Anisette.defaultClientInfo
    }
    
    private nonisolated var configFileURL: URL {
        let libraryDirectory = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        return libraryDirectory.appendingPathComponent("anisette-config.json")
    }
    
    private nonisolated var serverHeadersFileURL: URL {
        let libraryDirectory = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        return libraryDirectory.appendingPathComponent("anisette-server-headers.json")
    }
    
    public func saveServerHeaders(_ headers: [String: String]) {
        var existing = loadServerHeaders()
        for (key, val) in headers {
            existing[key] = val
        }
        let encoder = Foundation.JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        if let data = try? encoder.encode(existing) {
            try? data.write(to: serverHeadersFileURL, options: .atomic)
        }
    }
    
    public func loadServerHeaders() -> [String: String] {
        if let data = try? Data(contentsOf: serverHeadersFileURL),
           let headers = try? Foundation.JSONDecoder().decode([String: String].self, from: data) {
            return headers
        }
        return [:]
    }
    
    public nonisolated var isOfflineMode: Bool {
        get {
            UserDefaults.standard.isAnisetteOfflineMode
        }
        set {
            UserDefaults.standard.isAnisetteOfflineMode = newValue
        }
    }
    
    public func loadConfig() -> AnisetteConfig {
        let ud = UserDefaults.standard
        let udClientInfo   = ud.customAnisetteClientInfo
        let udUserAgent    = ud.customAnisetteUserAgent
        let udDeviceID     = ud.customAnisetteDeviceID
        let udLocalUserID  = ud.customAnisetteLocalUserID
        let udLocale       = ud.customAnisetteLocale
        let udTimeZone     = ud.customAnisetteTimeZone
        let udXcodeVersion = ud.customAnisetteXcodeVersion
        let udSerialNumber = ud.customAnisetteSerialNumber
        let udRoutingInfo  = ud.customAnisetteRoutingInfo

        let fileConfig: AnisetteConfig? = {
            guard let data = try? Data(contentsOf: configFileURL),
                  let config = try? Foundation.JSONDecoder().decode(AnisetteConfig.self, from: data) else {
                return nil
            }
            return config
        }()

        // A saved client info Apple no longer accepts (the "macOS" spelling,
        // a pre-10.13 Mac, a non-Mac) is reported as the current default Mac.
        let resolvedClientInfo   = Self.normalizedClientInfo(
            (udClientInfo?.isEmpty == false ? udClientInfo : fileConfig?.clientInfo) ?? AppConstants.Anisette.defaultClientInfo
        )
        let resolvedUserAgent    = (udUserAgent?.isEmpty == false ? udUserAgent : fileConfig?.userAgent) ?? AppConstants.Anisette.defaultUserAgent
        let resolvedDeviceID     = (udDeviceID?.isEmpty == false ? udDeviceID : fileConfig?.customDeviceID)
        let resolvedLocalUserID  = (udLocalUserID?.isEmpty == false ? udLocalUserID : fileConfig?.customLocalUserID)
        let resolvedLocale       = (udLocale?.isEmpty == false ? udLocale : fileConfig?.customLocale)
        let resolvedTimeZone     = (udTimeZone?.isEmpty == false ? udTimeZone : fileConfig?.customTimeZone)
        let resolvedXcode        = (udXcodeVersion?.isEmpty == false ? udXcodeVersion : fileConfig?.customXcodeVersion)
        // A user-set serial wins. Otherwise report the one the current identity
        // was provisioned with; an identity made without one keeps none. The
        // placeholder is only assigned when a new identity is provisioned
        // (see makeRequestHeaders).
        let resolvedSerialNumber = (udSerialNumber?.isEmpty == false ? udSerialNumber : fileConfig?.customSerialNumber) ?? anisetteSerialNumber
        let resolvedRoutingInfo  = (udRoutingInfo?.isEmpty == false ? udRoutingInfo : fileConfig?.customRoutingInfo)

        return AnisetteConfig(
            clientInfo: resolvedClientInfo,
            userAgent: resolvedUserAgent,
            customDeviceID: resolvedDeviceID,
            customLocalUserID: resolvedLocalUserID,
            customLocale: resolvedLocale,
            customTimeZone: resolvedTimeZone,
            customXcodeVersion: resolvedXcode,
            customSerialNumber: resolvedSerialNumber,
            customRoutingInfo: resolvedRoutingInfo
        )
    }

    public func makeRequestHeaders() -> AnisetteRequestHeaders {
        var config = loadConfig()
        // No identity yet (fresh install or just reset): this fetch provisions
        // a new one, so give it the placeholder serial and remember it, so
        // sign-in later reports the same device it was made as.
        if (anisetteAdiBlob?.isEmpty ?? true),
           (config.customSerialNumber?.isEmpty ?? true),
           shouldProvisionWithSerialNumber() {
            config.customSerialNumber = Self.provisioningSerialNumber
            anisetteSerialNumber = Self.provisioningSerialNumber
        }
        return AnisetteRequestHeaders().with {
            $0.clientInfo = config.clientInfo.isEmpty ? AppConstants.Anisette.defaultClientInfo : config.clientInfo
            $0.userAgent  = config.userAgent.isEmpty ? AppConstants.Anisette.defaultUserAgent : config.userAgent
            if let customLU = config.customLocalUserID, !customLU.isEmpty { $0.localUserID = customLU }
            if let customDev = config.customDeviceID, !customDev.isEmpty { $0.deviceID = customDev }
            if let loc = config.customLocale, !loc.isEmpty { $0.locale = loc }
            if let tz = config.customTimeZone, !tz.isEmpty { $0.timeZone = tz }
            if let serial = config.customSerialNumber, !serial.isEmpty { $0.serialNumber = serial }
            if let routing = config.customRoutingInfo, !routing.isEmpty { $0.routingInfo = routing }
        }
    }

    public func resolvedXcodeVersion() async -> String {
        return loadConfig().customXcodeVersion ?? "26.0 (26A242)"
    }
    
    public func saveConfig(_ config: AnisetteConfig) {
        let encoder = Foundation.JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        if let data = try? encoder.encode(config) {
            try? data.write(to: configFileURL, options: .atomic)
        }
        let ud = UserDefaults.standard
        ud.customAnisetteClientInfo   = config.clientInfo
        ud.customAnisetteUserAgent    = config.userAgent
        ud.customAnisetteDeviceID     = config.customDeviceID
        ud.customAnisetteLocalUserID  = config.customLocalUserID
        ud.customAnisetteLocale       = config.customLocale
        ud.customAnisetteTimeZone     = config.customTimeZone
        ud.customAnisetteXcodeVersion = config.customXcodeVersion
        ud.customAnisetteSerialNumber = config.customSerialNumber
        ud.customAnisetteRoutingInfo  = config.customRoutingInfo
    }
    
    public func importFromFile(url: URL) throws -> AnisetteConfig {
        let data = try Data(contentsOf: url)
        
        // Flexible decoding supporting both camelCase and snake_case
        let config: AnisetteConfig
        if let direct = try? Foundation.JSONDecoder().decode(AnisetteConfig.self, from: data) {
            config = direct
        } else {
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard let json = json else {
                throw NSError(domain: "AnisetteConfigManager", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid JSON format."])
            }
            
            let clientInfo = (json["clientInfo"] as? String) ?? (json["client_info"] as? String)
            let userAgent = (json["userAgent"] as? String) ?? (json["user_agent"] as? String)
            
            let customDeviceID = (json["customDeviceID"] as? String) ?? (json["custom_device_id"] as? String) ?? (json["deviceUniqueIdentifier"] as? String)
            let customLocalUserID = (json["customLocalUserID"] as? String) ?? (json["custom_local_user_id"] as? String) ?? (json["localUserID"] as? String)
            let customLocale = (json["customLocale"] as? String) ?? (json["custom_locale"] as? String) ?? (json["locale"] as? String)
            let customTimeZone = (json["customTimeZone"] as? String) ?? (json["custom_time_zone"] as? String) ?? (json["timeZone"] as? String)
            
            let customSerialNumber = (json["customSerialNumber"] as? String) ?? (json["custom_serial_number"] as? String) ?? (json["serialNumber"] as? String)
            let customRoutingInfo = (json["customRoutingInfo"] as? String) ?? (json["custom_routing_info"] as? String) ?? (json["routingInfo"] as? String)
            let customXcodeVersion = (json["customXcodeVersion"] as? String) ?? (json["custom_xcode_version"] as? String) ?? (json["xcodeVersion"] as? String)
            
            guard let finalClientInfo = clientInfo, !finalClientInfo.isEmpty,
                  let finalUserAgent = userAgent, !finalUserAgent.isEmpty else {
                throw NSError(domain: "AnisetteConfigManager", code: -2, userInfo: [NSLocalizedDescriptionKey: "Missing or empty required keys (clientInfo, userAgent)."])
            }
            
            config = AnisetteConfig(
                clientInfo: finalClientInfo,
                userAgent: finalUserAgent,
                customDeviceID: customDeviceID,
                customLocalUserID: customLocalUserID,
                customLocale: customLocale,
                customTimeZone: customTimeZone,
                customXcodeVersion: customXcodeVersion,
                customSerialNumber: customSerialNumber,
                customRoutingInfo: customRoutingInfo
            )
        }
        
        saveConfig(config)
        return config
    }
    
    public func exportConfigData() -> Data? {
        let config = loadConfig()
        let encoder = Foundation.JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        return try? encoder.encode(config)
    }
    
    @discardableResult
    public nonisolated func resetToDefaults() -> AnisetteConfig {
        let ud = UserDefaults.standard
        ud.customAnisetteClientInfo   = nil
        ud.customAnisetteUserAgent    = nil
        ud.customAnisetteDeviceID     = nil
        ud.customAnisetteLocalUserID  = nil
        ud.customAnisetteLocale       = nil
        ud.customAnisetteTimeZone     = nil
        ud.customAnisetteXcodeVersion = nil
        ud.customAnisetteSerialNumber = nil
        ud.customAnisetteRoutingInfo  = nil
        deleteConfigFile()

        let config = AnisetteConfig(
            clientInfo: AppConstants.Anisette.defaultClientInfo,
            userAgent: AppConstants.Anisette.defaultUserAgent
        )
        return config
    }
    
    public nonisolated func deleteConfigFile() {
        try? FileManager.default.removeItem(at: configFileURL)
    }
    
    public nonisolated func hasConfigFile() -> Bool {
        return FileManager.default.fileExists(atPath: configFileURL.path)
    }
}
