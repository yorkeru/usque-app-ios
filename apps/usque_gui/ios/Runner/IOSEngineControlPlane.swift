import Flutter
import Foundation
import NetworkExtension
import Security

/// Main-app engine bridge. iOS VPN activation is intentionally unavailable until
/// signed-device route and traffic-leak validation is complete.
final class IOSEngineControlPlane: NSObject, FlutterPlugin, FlutterStreamHandler {
  private static let channelName = "io.github.georgexie2333.usque/engine"
  private static let eventChannelName = "io.github.georgexie2333.usque/engine_events"
  private static let extensionBundleIdentifier = "io.github.georgexie2333.usque.PacketTunnel"
  private static let profileKey = "io.github.georgexie2333.usque.engine.profiles.v1"
  private static let activeProfileKey = "io.github.georgexie2333.usque.engine.active-profile.v1"
  private static let identityService = "io.github.georgexie2333.usque.warp-identities"
  private static let defaults = UserDefaults(suiteName: "group.io.github.georgexie2333.usque")!

  private var eventSink: FlutterEventSink?
  private var eventTimer: Timer?

  static func register(with registrar: FlutterPluginRegistrar) {
    let instance = IOSEngineControlPlane()
    let method = FlutterMethodChannel(name: channelName, binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(instance, channel: method)
    let events = FlutterEventChannel(name: eventChannelName, binaryMessenger: registrar.messenger())
    events.setStreamHandler(instance)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getCapabilities":
      result(Self.capabilities)
    case "snapshot":
      snapshot(result)
    case "connect", "retry":
      // This bridge never requests a provider start.
      result(FlutterError(code: "IOS_RUNTIME_UNVERIFIED", message: "iOS VPN connection is disabled until route and traffic-leak validation is complete.", details: nil))
    case "disconnect":
      disconnect(result)
    case "importLegacyProfiles":
      importProfiles(call.arguments, result: result)
    case "upsertProfile":
      mutateProfile(call.arguments, operation: "upsert", result: result)
    case "renameProfile":
      mutateProfile(call.arguments, operation: "rename", result: result)
    case "deleteProfile":
      mutateProfile(call.arguments, operation: "delete", result: result)
    case "setActiveProfile":
      mutateProfile(call.arguments, operation: "activate", result: result)
    case "initializeIdentity":
      registerIdentity(call.arguments, result: result)
    case "getInitialIdentityState":
      initialIdentityState(call.arguments, result: result)
    case "provisionIdentity":
      var args = call.arguments as? [String: Any] ?? [:]
      args["operation_id"] = UUID().uuidString.lowercased()
      registerIdentity(args, result: { value in result(value is FlutterError ? value : nil) })
    case "createProfileWithIdentity":
      createProfileWithIdentity(call.arguments, result: result)
    case "getOnboardingPermissions", "prepareOnboardingPermissions":
      result(["notification": "notRequired"])
    case "consumeLaunchTarget":
      result(nil)
    case "perAppProxy":
      result(["enabled": false, "package_names": [String]()])
    case "reconfigureActiveProfile":
      reconfigureActiveProfile(call.arguments, result: result)
    case "platformPreferences":
      result(["start_on_boot": false, "close_to_tray": false, "tray_available": false, "hide_from_recents": false])
    case "getNetworkSettingsState":
      result(Self.disabledNetworkSettings)
    case "saveNetworkSettings":
      result(FlutterError(code: "IOS_RUNTIME_UNVERIFIED", message: "iOS network settings cannot be applied before route validation.", details: nil))
    default:
      result(FlutterError(code: "IOS_UNSUPPORTED", message: "This engine operation is not available on iOS.", details: nil))
    }
  }

  func onListen(withArguments _: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    eventSink = events
    eventTimer?.invalidate()
    eventTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
      self?.snapshot { value in
        guard let self, let sink = self.eventSink else { return }
        sink(value)
      }
    }
    snapshot { events($0) }
    return nil
  }

  func onCancel(withArguments _: Any?) -> FlutterError? {
    eventTimer?.invalidate()
    eventTimer = nil
    eventSink = nil
    return nil
  }

  private static let capabilities: [String: Any] = [
    "vpn": false, "system_proxy": false, "vpn_gate_tcp": false,
    "chain_profile_import": false, "chain_openvpn_udp": false, "chain_wireguard": false,
    "chain_warp_wireguard": false, "chain_proton_vpn": false,
    "proton_account_warp_fallback": false, "proton_server_switching": false,
    "connection_scenarios": false, "chain_http_proxy": false, "chain_socks5_proxy": false,
    "chain_proxy_encrypted_dns": false, "custom_bypass": false, "routing_rules": false,
    "live_ads_rules": false, "automatic_endpoints": false, "endpoint_presets": false,
    "continuous_connection": false, "zero_trust_endpoint_editing": false,
    "chain_openvpn_multi_endpoint": false, "vpn_gate_pool_favorites": false,
    "vpn_gate_epoch_requests": false, "network_settings_application": false,
    "application_quic_blocking": false, "account_metadata_mutations": false,
    "shared_proxy_auth_application": false, "l4_tcp": false, "l4_tun_tcp": false,
    "l4_dns_conversion": false, "h3_congestion_control_algorithms": [String](),
    "tls_fingerprints": [String](), "max_masque_connections": 0,
    "l4_masque_connections": false, "network_quality": false,
    "encrypted_direct_dns": false, "encrypted_warp_dns": false,
    "quic_migration": false, "automatic_pmtu": false,
  ]

  private static let disabledNetworkSettings: [String: Any] = [
    "runtime_observed": false,
  ]

  private func snapshot(_ completion: @escaping (Any) -> Void) {
    NETunnelProviderManager.loadAllFromPreferences { managers, error in
      if error != nil {
        let unavailable: [String: Any] = [
          "phase": "error",
          "error_code": "IOS_NETWORK_EXTENSION_STATUS_UNAVAILABLE",
          "error_retryable": true,
          "warning": "The system VPN state could not be read.",
          "frontends": [["kind": "tunnel", "phase": "error",
                         "error_code": "IOS_NETWORK_EXTENSION_STATUS_UNAVAILABLE"]],
          "active_listeners": [String](), "platform_lockdown": false,
          "always_on": false, "ios_system_status": "unknown",
          "ios_runtime_unverified": true, "production_capable": false,
        ]
        DispatchQueue.main.async { completion(unavailable) }
        return
      }
      let manager = managers?.first { candidate in
        (candidate.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Self.extensionBundleIdentifier
      }
      let systemStatus = manager?.connection.status ?? .invalid
      let statusName: String
      switch systemStatus {
      case .invalid: statusName = "invalid"
      case .disconnected: statusName = "disconnected"
      case .connecting: statusName = "connecting"
      case .connected: statusName = "connected"
      case .reasserting: statusName = "reasserting"
      case .disconnecting: statusName = "disconnecting"
      @unknown default: statusName = "unknown"
      }

      // Even when iOS reports connected, the current provider is not certified.
      // Never map that operating-system observation to a Flutter connected phase.
      let observedActive = [.connected, .connecting, .reasserting, .disconnecting].contains(systemStatus)
      let phase = observedActive ? "error" : "disconnected"
      let errorCode: Any = observedActive ? "IOS_RUNTIME_UNVERIFIED" : NSNull()
      let snapshot: [String: Any] = [
        "phase": phase,
        "error_code": errorCode,
        "error_retryable": false,
        "warning": observedActive ? "System tunnel state is unverified; production capability is false." : NSNull(),
        "frontends": [["kind": "tunnel", "phase": observedActive ? "error" : "disabled", "error_code": errorCode]],
        "active_listeners": [String](), "platform_lockdown": false, "always_on": false,
        "ios_system_status": statusName,
        "ios_runtime_unverified": true,
        "production_capable": false,
      ]
      DispatchQueue.main.async { completion(snapshot) }
    }
  }

  private func disconnect(_ result: @escaping FlutterResult) {
    NETunnelProviderManager.loadAllFromPreferences { managers, error in
      if error != nil {
        self.snapshot { result($0) }
        return
      }
      let manager = managers?.first { candidate in
        (candidate.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Self.extensionBundleIdentifier
      }
      guard let manager else {
        self.snapshot { result($0) }
        return
      }
      manager.connection.stopVPNTunnel()
      self.waitForDisconnect(remainingChecks: 50, result: result)
    }
  }

  private func waitForDisconnect(
    remainingChecks: Int,
    result: @escaping FlutterResult
  ) {
    NETunnelProviderManager.loadAllFromPreferences { managers, error in
      if error != nil {
        self.snapshot { result($0) }
        return
      }
      let manager = managers?.first { candidate in
        (candidate.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Self.extensionBundleIdentifier
      }
      let status = manager?.connection.status ?? .invalid
      if status == .disconnected || status == .invalid {
        self.snapshot { result($0) }
        return
      }
      guard remainingChecks > 0 else {
        self.snapshot { value in
          var snapshot = value as? [String: Any] ?? [:]
          snapshot["phase"] = "error"
          snapshot["error_code"] = "IOS_VPN_STOP_INCOMPLETE"
          snapshot["error_retryable"] = true
          snapshot["warning"] = "The system VPN has not completed disconnection."
          DispatchQueue.main.async { result(snapshot) }
        }
        return
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(200)) {
        self.waitForDisconnect(remainingChecks: remainingChecks - 1, result: result)
      }
    }
  }

  private func importProfiles(_ arguments: Any?, result: @escaping FlutterResult) {
    let values = arguments as? [String: Any] ?? [:]
    let defaults = Self.defaults
    var profiles: [[String: Any]] = []
    if let incoming = values["profiles"] as? [[String: Any]], !incoming.isEmpty {
      profiles = incoming.compactMap(Self.sanitizeProfile)
      guard profiles.count == incoming.count else {
        result(FlutterError(code: "CONFIGURATION_INVALID", message: "The profile catalog is invalid.", details: nil)); return
      }
    } else if let stored = defaults.string(forKey: Self.profileKey),
              let data = stored.data(using: .utf8),
              let decoded = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
      profiles = decoded.compactMap(Self.sanitizeProfile)
    }
    if profiles.isEmpty {
      profiles = [Self.defaultProfile]
    }
    guard profiles.count <= 128 else {
      result(FlutterError(code: "CONFIGURATION_INVALID", message: "At most 128 profiles are supported.", details: nil)); return
    }

    let requestedActive = (values["active_profile_id"] as? String)?.lowercased()
    let storedActive = defaults.string(forKey: Self.activeProfileKey)?.lowercased()
    let active = [requestedActive, storedActive].compactMap { $0 }.first { id in profiles.contains { $0["id"] as? String == id } } ?? (profiles[0]["id"] as? String ?? "")
    defaults.set(Self.encode(profiles), forKey: Self.profileKey)
    defaults.set(active, forKey: Self.activeProfileKey)
    result(catalog(profiles: profiles, active: active))
  }

  private func mutateProfile(_ arguments: Any?, operation: String, result: @escaping FlutterResult) {
    let args = arguments as? [String: Any] ?? [:]
    let defaults = Self.defaults
    var profiles = Self.loadProfiles()
    var active = defaults.string(forKey: Self.activeProfileKey) ?? (profiles.first?["id"] as? String ?? "")
    switch operation {
    case "upsert":
      guard let raw = args as? [String: Any], let profile = Self.sanitizeProfile(raw) else {
        result(FlutterError(code: "CONFIGURATION_INVALID", message: "The profile is invalid.", details: nil)); return
      }
      if let index = profiles.firstIndex(where: { $0["id"] as? String == profile["id"] as? String }) { profiles[index] = profile } else {
        guard profiles.count < 128 else { result(FlutterError(code: "CONFIGURATION_INVALID", message: "At most 128 profiles are supported.", details: nil)); return }
        profiles.append(profile)
      }
    case "rename":
      guard let id = args["profile_id"] as? String, let name = args["name"] as? String,
            !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 64,
            let index = profiles.firstIndex(where: { $0["id"] as? String == id }) else {
        result(FlutterError(code: "CONFIGURATION_INVALID", message: "The profile name or identifier is invalid.", details: nil)); return
      }
      profiles[index]["name"] = name.trimmingCharacters(in: .whitespacesAndNewlines)
    case "delete":
      guard let id = args["profile_id"] as? String, profiles.count > 1,
            profiles.contains(where: { $0["id"] as? String == id }) else {
        result(FlutterError(code: "CONFIGURATION_INVALID", message: "At least one profile must remain.", details: nil)); return
      }
      profiles.removeAll { $0["id"] as? String == id }
      if active == id { active = profiles[0]["id"] as? String ?? "" }
      deleteIdentity(profileID: id)
    case "activate":
      guard let id = args["profile_id"] as? String, profiles.contains(where: { $0["id"] as? String == id }) else {
        result(FlutterError(code: "CONFIGURATION_INVALID", message: "The profile identifier is invalid.", details: nil)); return
      }
      active = id
    default: break
    }
    defaults.set(Self.encode(profiles), forKey: Self.profileKey)
    defaults.set(active, forKey: Self.activeProfileKey)
    result(nil)
  }

  private static let defaultProfile: [String: Any] = [
    "id": "8c30b771-9ebd-457a-b67b-bbc74a1ddba6", "name": "Default", "mode": "vpn",
    "transport": "automatic", "data_plane": "connect_ip", "congestion_control": "cubic",
    "masque_connections": 1, "tls_fingerprint": "chrome155", "ip_policy": "automatic",
    "endpoint_selection": "automatic", "endpoint_v4": "162.159.198.2", "endpoint_v6": "2606:4700:103::2",
    "endpoint_port": 443, "sni": "speed.cloudflare.com", "mtu": 1280, "dns_v4": "1.1.1.1",
    "dns_v6": "2606:4700:4700::1111", "dns_mode": "tunnel", "kill_switch": true,
    "allow_lan": true, "disable_quic": false, "auto_connect": false,
    "bypass_cidrs": [String](), "geo_direct_countries": [String](), "bypass_domains": [String](),
    "routing": [String: Any](), "proxy": ["socks_ipv4": "127.0.0.1", "socks_ipv6": "::1", "socks_port": 1080,
      "http_ipv4": "127.0.0.1", "http_ipv6": "::1", "http_port": 8080, "dns_mode": "remote",
      "dns_v4": "1.1.1.1", "dns_v6": "2606:4700:4700::1111", "system_proxy": false],
    "frontends": ["tunnel": true, "socks5": false, "http": false],
    "direct_dns": [String: Any](), "warp_dns": [String: Any](), "vpn_gate": [String: Any](),
  ]

  private static func sanitizeProfile(_ profile: [String: Any]) -> [String: Any]? {
    guard let id = profile["id"] as? String,
          UUID(uuidString: id) != nil,
          let name = profile["name"] as? String,
          !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          name.count <= 64,
          JSONSerialization.isValidJSONObject(profile),
          let data = try? JSONSerialization.data(withJSONObject: profile, options: [.fragmentsAllowed]),
          let clean = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    // Strip known credential fields if a legacy caller included them accidentally.
    var cleanProfile = clean
    cleanProfile["id"] = id.lowercased()
    return scrubSecrets(cleanProfile) as? [String: Any]
  }

  private static func scrubSecrets(_ value: Any) -> Any {
    let sensitiveFragments = ["password", "secret", "credential", "license_key", "token", "auth_username", "identity", "cookie"]
    if let object = value as? [String: Any] {
      var clean: [String: Any] = [:]
      for (key, value) in object {
        let normalizedKey = key.lowercased()
        if sensitiveFragments.contains(where: { normalizedKey.contains($0) }) { continue }
        clean[key] = scrubSecrets(value)
      }
      return clean
    }
    if let values = value as? [Any] { return values.map(scrubSecrets) }
    return value
  }

  private static func loadProfiles() -> [[String: Any]] {
    guard let text = Self.defaults.string(forKey: profileKey), let data = text.data(using: .utf8),
          let saved = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [defaultProfile] }
    let profiles = saved.compactMap(sanitizeProfile)
    return profiles.isEmpty ? [defaultProfile] : profiles
  }

  private func catalog(profiles: [[String: Any]], active: String) -> [String: Any] {
    let statuses: [[String: Any]] = profiles.compactMap { profile in
      guard let id = profile["id"] as? String else { return nil }
      let ready = hasValidIdentity(id)
      return ["profile_id": id, "state": ready ? "ready" : "missing",
              "license_state": ready ? "free" : "unknown", "provider": "consumer",
              "account_type": "", "cleanup_pending": false, "organization": "",
              "registered_endpoint_ipv4": "", "registered_endpoint_ipv6": ""]
    }
    return ["profiles": profiles, "active_profile_id": active, "identity_statuses": statuses]
  }

  private func reconfigureActiveProfile(_ arguments: Any?, result: @escaping FlutterResult) {
    let args = arguments as? [String: Any] ?? [:]
    guard let profile = Self.sanitizeProfile(args),
          let active = Self.defaults.string(forKey: Self.activeProfileKey),
          profile["id"] as? String == active else {
      result(FlutterError(code: "IOS_UNSUPPORTED", message: "Only the saved active profile can be reconfigured on iOS.", details: nil)); return
    }
    mutateProfile(profile, operation: "upsert", result: result)
  }

  private func createProfileWithIdentity(_ arguments: Any?, result: @escaping FlutterResult) {
    guard let args = arguments as? [String: Any],
          let raw = args["profile"] as? [String: Any],
          let profile = Self.sanitizeProfile(raw), let profileID = profile["id"] as? String else {
      result(FlutterError(code: "CONFIGURATION_INVALID", message: "The profile is invalid.", details: nil)); return
    }
    var registration = args
    registration["profile_id"] = profileID
    registration["operation_id"] = UUID().uuidString.lowercased()
    registerIdentity(registration) { value in
      if let error = value as? FlutterError { result(error); return }
      var profiles = Self.loadProfiles()
      if !profiles.contains(where: { $0["id"] as? String == profileID }) {
        guard profiles.count < 128 else { result(FlutterError(code: "CONFIGURATION_INVALID", message: "At most 128 profiles are supported.", details: nil)); return }
        profiles.append(profile)
      }
      Self.defaults.set(Self.encode(profiles), forKey: Self.profileKey)
      let active = Self.defaults.string(forKey: Self.activeProfileKey) ?? profileID
      Self.defaults.set(active, forKey: Self.activeProfileKey)
      result(self.catalog(profiles: profiles, active: active))
    }
  }

  private func initialIdentityState(_ arguments: Any?, result: @escaping FlutterResult) {
    let args = arguments as? [String: Any] ?? [:]
    guard let profileID = args["profile_id"] as? String, UUID(uuidString: profileID) != nil else {
      result(FlutterError(code: "INVALID_ARGUMENT", message: "The profile identifier is invalid.", details: nil)); return
    }
    let ready = hasValidIdentity(profileID)
    result(["profile_id": profileID, "operation_id": "", "phase": ready ? "completed" : "idle", "error_code": "", "reused": ready])
  }

  private func registerIdentity(_ arguments: Any?, result: @escaping FlutterResult) {
    let incoming = arguments as? [String: Any] ?? [:]
    if incoming["method"] as? String == "zeroTrust" {
      result(FlutterError(code: "IOS_UNSUPPORTED", message: "Zero Trust identity provisioning is not supported on iOS.", details: nil)); return
    }
    guard let args = arguments as? [String: Any],
          let profileID = args["profile_id"] as? String, UUID(uuidString: profileID) != nil,
          let operationID = args["operation_id"] as? String, UUID(uuidString: operationID) != nil,
          let method = args["method"] as? String, ["register", "registerWithLicense"].contains(method),
          let termsAccepted = args["terms_accepted"] as? Bool, termsAccepted,
          let locale = args["locale"] as? String, !locale.isEmpty, locale.count <= 32 else {
      result(FlutterError(code: "IDENTITY_REQUEST_INVALID", message: "The Consumer identity request is invalid.", details: nil)); return
    }
    let license = args["license_key"] as? String
    if (method == "registerWithLicense") != (license?.isEmpty == false) {
      result(FlutterError(code: "IDENTITY_REQUEST_INVALID", message: "The Consumer identity request is invalid.", details: nil)); return
    }
    if hasValidIdentity(profileID) {
      result(["profile_id": profileID, "operation_id": operationID, "phase": "completed", "error_code": "", "reused": true])
      return
    }
    var request: [String: Any] = ["method": method, "locale": locale, "terms_accepted": true]
    if let license { request["license_key"] = license }
    guard var requestBytes = try? JSONSerialization.data(withJSONObject: request) else {
      result(FlutterError(code: "IDENTITY_REQUEST_INVALID", message: "The Consumer identity request is invalid.", details: nil)); return
    }
    request.removeAll(keepingCapacity: false)
    DispatchQueue.global(qos: .userInitiated).async {
      var output = UsqueMacosBuffer(data: nil, len: 0)
      let status = requestBytes.withUnsafeBytes { raw -> Int32 in
        let bytes = raw.bindMemory(to: UInt8.self)
        return usque_macos_register_ios_consumer_identity(bytes.baseAddress, requestBytes.count, &output)
      }
      requestBytes.resetBytes(in: 0..<requestBytes.count)
      defer { usque_macos_buffer_free(output) }
      guard status == 0, let pointer = output.data, output.len > 0, output.len <= 32 * 1024 else {
        DispatchQueue.main.async {
          result(FlutterError(code: "IDENTITY_REGISTRATION_FAILED", message: "Consumer identity registration could not be completed.", details: nil))
        }
        return
      }
      var identity = Data(bytes: pointer, count: output.len)
      let isValid = identity.withUnsafeBytes { raw -> Bool in
        let bytes = raw.bindMemory(to: UInt8.self)
        return usque_macos_validate_warp_identity(bytes.baseAddress, identity.count) == 0
      }
      let stored = isValid && self.saveIdentity(identity, profileID: profileID)
      identity.resetBytes(in: 0..<identity.count)
      guard stored else {
        DispatchQueue.main.async {
          result(FlutterError(code: "IDENTITY_STORAGE_FAILED", message: "The identity could not be securely stored.", details: nil))
        }
        return
      }
      DispatchQueue.main.async {
        result(["profile_id": profileID, "operation_id": operationID, "phase": "completed", "error_code": "", "reused": false])
      }
    }
  }

  private func hasValidIdentity(_ profileID: String) -> Bool {
    guard let accessGroup = Self.keychainAccessGroup else { return false }
    let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: Self.identityService,
                                kSecAttrAccount as String: profileID.lowercased(),
                                kSecAttrAccessGroup as String: accessGroup,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
          var data = item as? Data, data.count <= 32 * 1024 else { return false }
    let valid = data.withUnsafeBytes { raw -> Bool in
      let bytes = raw.bindMemory(to: UInt8.self)
      return usque_macos_validate_warp_identity(bytes.baseAddress, data.count) == 0
    }
    data.resetBytes(in: 0..<data.count)
    item = nil
    return valid
  }

  private func saveIdentity(_ identity: Data, profileID: String) -> Bool {
    guard let accessGroup = Self.keychainAccessGroup else { return false }
    let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: Self.identityService,
                                kSecAttrAccount as String: profileID.lowercased(),
                                kSecAttrAccessGroup as String: accessGroup]
    let attributes: [String: Any] = [kSecValueData as String: identity,
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
    let update = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if update == errSecSuccess { return true }
    guard update == errSecItemNotFound else { return false }
    var add = query
    for (key, value) in attributes { add[key] = value }
    return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
  }

  private func deleteIdentity(profileID: String) {
    guard let accessGroup = Self.keychainAccessGroup else { return }
    let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: Self.identityService,
                                kSecAttrAccount as String: profileID.lowercased(),
                                kSecAttrAccessGroup as String: accessGroup]
    SecItemDelete(query as CFDictionary)
  }

  private static var keychainAccessGroup: String? {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "UsqueKeychainAccessGroup") as? String,
          let bundleID = Bundle.main.bundleIdentifier,
          group.hasSuffix(bundleID + ".shared"), !group.contains("$(AppIdentifierPrefix)") else { return nil }
    return group
  }

  private static func encode(_ profiles: [[String: Any]]) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: profiles, options: [.fragmentsAllowed]) else { return "[]" }
    return String(data: data, encoding: .utf8) ?? "[]"
  }
}
