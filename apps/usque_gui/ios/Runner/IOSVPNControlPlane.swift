import Flutter
import NetworkExtension
import Foundation
import CoreFoundation

/// Control-plane adapter for the Packet Tunnel configuration.
/// Start envelopes are passed only in startVPNTunnel(options:); they are never
/// copied into preferences or providerConfiguration.
final class IOSVPNControlPlane: NSObject, FlutterPlugin {
  private static let channelName = "io.github.georgexie2333.usque/ios_vpn"
  private static let extensionBundleIdentifier =
    "io.github.georgexie2333.usque.PacketTunnel"
  private static let displayName = "Usque-ios"
  private static let startOptionKey = "runtime_start_envelope"
  private static let maximumStartEnvelopeBytes = 2 * 1024 * 1024
  // Both the app and its embedded Network Extension must be the explicitly
  // marked device-test build; ordinary and mismatched bundles fail closed.
  static let runtimeActivationAllowed: Bool = {
    guard Bundle.main.object(forInfoDictionaryKey: "USQUEDeviceTestBuild") as? String == "YES",
      let extensionInfoURL = Bundle.main.builtInPlugInsURL?
        .appendingPathComponent("PacketTunnel.appex", isDirectory: true)
        .appendingPathComponent("Info.plist"),
      let extensionInfoData = try? Data(contentsOf: extensionInfoURL),
      let propertyList = try? PropertyListSerialization.propertyList(
        from: extensionInfoData,
        options: [],
        format: nil
      ),
      let extensionInfo = propertyList as? [String: Any],
      extensionInfo["CFBundleIdentifier"] as? String == extensionBundleIdentifier,
      let networkExtension = extensionInfo["NSExtension"] as? [String: Any],
      networkExtension["NSExtensionPointIdentifier"] as? String
        == "com.apple.networkextension.packet-tunnel",
      extensionInfo["USQUEDeviceTestBuild"] as? String == "YES"
    else { return false }
    return true
  }()

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: channelName,
      binaryMessenger: registrar.messenger()
    )
    registrar.addMethodCallDelegate(IOSVPNControlPlane(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "status":
      status(result)
    case "prepare":
      prepare(result)
    case "start":
      start(call, result)
    case "stop":
      stop(result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  func status(_ result: @escaping FlutterResult) {
    loadManager { manager, error in
      if let error {
        Self.fail(result, error, operation: "status")
        return
      }
      self.providerStatus(manager, requestAccepted: false, result: result)
    }
  }

  private func loadManager(
    completion: @escaping (NETunnelProviderManager?, Error?) -> Void
  ) {
    NETunnelProviderManager.loadAllFromPreferences { managers, error in
      if let error {
        completion(nil, error)
        return
      }
      let manager = managers?.first { candidate in
        (candidate.protocolConfiguration as? NETunnelProviderProtocol)?
          .providerBundleIdentifier == Self.extensionBundleIdentifier
      }
      completion(manager, nil)
    }
  }

  func prepare(_ result: @escaping FlutterResult) {
    guard #available(iOS 14.0, *) else {
      result(Self.flutterError(
        code: "IOS_FULL_TUNNEL_UNAVAILABLE",
        message: "A safe iOS full-tunnel VPN requires iOS 14.0 or later."
      ))
      return
    }
    NETunnelProviderManager.loadAllFromPreferences { managers, loadError in
      if let loadError {
        Self.fail(result, loadError, operation: "load")
        return
      }

      let manager = managers?.first { candidate in
        (candidate.protocolConfiguration as? NETunnelProviderProtocol)?
          .providerBundleIdentifier == Self.extensionBundleIdentifier
      } ?? NETunnelProviderManager()

      let tunnelProtocol =
        (manager.protocolConfiguration as? NETunnelProviderProtocol)
        ?? NETunnelProviderProtocol()
      tunnelProtocol.providerBundleIdentifier = Self.extensionBundleIdentifier
      tunnelProtocol.serverAddress = Self.displayName
      // Apple routes all traffic through the tunnel in this mode while
      // automatically excluding traffic that communicates directly with the
      // VPN server. Do not create endpoint /32 or /128 exceptions: those are
      // destination-IP routes and would also bypass other apps using that IP.
      tunnelProtocol.includeAllNetworks = true
      if #available(iOS 14.2, *) {
        // These modes are mutually exclusive; avoid retaining an older saved
        // route-enforcement setting when the API is available.
        tunnelProtocol.enforceRoutes = false
      }
      // Deliberately no credential, profile, or endpoint material is stored in
      // providerConfiguration; each session receives a one-shot start option.
      tunnelProtocol.providerConfiguration = ["config_schema": 1]

      manager.protocolConfiguration = tunnelProtocol
      manager.localizedDescription = Self.displayName
      manager.isEnabled = true

      manager.saveToPreferences { saveError in
        if let saveError {
          Self.fail(result, saveError, operation: "save")
          return
        }
        manager.loadFromPreferences { reloadError in
          if let reloadError {
            Self.fail(result, reloadError, operation: "reload")
            return
          }
          result(Self.statusMap(manager))
        }
      }
    }
  }

  private func start(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    guard Self.runtimeActivationAllowed else {
      result(Self.flutterError(
        code: "IOS_RUNTIME_UNVERIFIED",
        message: "iOS VPN activation is disabled until signed-device traffic and leak validation is complete."
      ))
      return
    }
    guard let arguments = call.arguments as? [String: Any],
      Set(arguments.keys) == Set(["start_envelope_json"]),
      let envelopeJSON = arguments["start_envelope_json"] as? String,
      let envelope = Self.validateStartEnvelope(envelopeJSON)
    else {
      result(Self.flutterError(
        code: "IOS_VPN_START_REQUEST_INVALID",
        message: "A restricted, one-time iOS VPN start envelope is required."
      ))
      return
    }

    start(envelopeData: envelope, result: result)
  }

  func start(envelopeData: Data, result: @escaping FlutterResult) {
    guard Self.runtimeActivationAllowed else {
      result(Self.flutterError(
        code: "IOS_RUNTIME_UNVERIFIED",
        message: "iOS VPN activation is disabled until signed-device traffic and leak validation is complete."
      ))
      return
    }
    guard Self.validateStartEnvelope(envelopeData) else {
      result(Self.flutterError(
        code: "IOS_VPN_START_REQUEST_INVALID",
        message: "A restricted, one-time iOS VPN start envelope is required."
      ))
      return
    }
    loadManager { manager, error in
      if let error {
        Self.fail(result, error, operation: "start_load")
        return
      }
      guard let manager,
        manager.isEnabled,
        let tunnelProtocol = manager.protocolConfiguration as? NETunnelProviderProtocol,
        tunnelProtocol.providerBundleIdentifier == Self.extensionBundleIdentifier
      else {
        result(Self.flutterError(
          code: "IOS_VPN_NOT_CONFIGURED",
          message: "Prepare the iOS VPN configuration before starting it."
        ))
        return
      }
      guard #available(iOS 14.0, *), tunnelProtocol.includeAllNetworks
      else {
        result(Self.flutterError(
          code: "IOS_FULL_TUNNEL_UNAVAILABLE",
          message: "The saved iOS VPN configuration does not include all networks."
        ))
        return
      }

      guard let session = manager.connection as? NETunnelProviderSession else {
        result(Self.flutterError(
          code: "IOS_VPN_SESSION_UNAVAILABLE",
          message: "The iOS VPN provider session is unavailable."
        ))
        return
      }

      do {
        try session.startVPNTunnel(options: [Self.startOptionKey: envelopeData as NSData])
        result(Self.statusMap(manager, requestAccepted: true))
      } catch {
        Self.fail(result, error, operation: "start")
      }
    }
  }

  func stop(_ result: @escaping FlutterResult) {
    loadManager { manager, error in
      if let error {
        Self.fail(result, error, operation: "stop_load")
        return
      }
      guard let manager else {
        result(Self.statusMap(nil))
        return
      }
      manager.connection.stopVPNTunnel()
      self.waitForStop(manager, remainingChecks: 50, result: result)
    }
  }

  private func waitForStop(
    _ manager: NETunnelProviderManager,
    remainingChecks: Int,
    result: @escaping FlutterResult
  ) {
    let status = manager.connection.status
    if status == .disconnected || status == .invalid {
      result(Self.statusMap(manager, requestAccepted: true))
      return
    }
    guard remainingChecks > 0 else {
      result(Self.flutterError(
        code: "IOS_VPN_STOP_INCOMPLETE",
        message: "iOS did not confirm that the VPN disconnected."
      ))
      return
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(200)) {
      self.waitForStop(manager, remainingChecks: remainingChecks - 1, result: result)
    }
  }

  private func providerStatus(
    _ manager: NETunnelProviderManager?,
    requestAccepted: Bool,
    result: @escaping FlutterResult
  ) {
    guard let manager,
      manager.connection.status == .connected,
      let session = manager.connection as? NETunnelProviderSession,
      let request = try? JSONSerialization.data(withJSONObject: ["type": "snapshot"])
    else {
      result(Self.statusMap(manager, requestAccepted: requestAccepted))
      return
    }
    do {
      try session.sendProviderMessage(request) { response in
        var status = Self.statusMap(manager, requestAccepted: requestAccepted)
        guard let response,
          let object = try? JSONSerialization.jsonObject(with: response) as? [String: Any],
          let snapshot = Self.sanitizedProviderSnapshot(object)
        else {
          result(status)
          return
        }
        status["provider_snapshot"] = snapshot
        let operational = status["status"] as? String == "connected"
          && status["configured"] as? Bool == true
          && status["enabled"] as? Bool == true
          && snapshot["phase"] as? String == "connected"
          && snapshot["production_capable"] as? Bool == true
          && snapshot["protection_active"] as? Bool == true
          && snapshot["network_settings_installed"] as? Bool == true
          && snapshot["blocked"] as? Bool == false
        status["data_plane_ready"] = operational
        if operational {
          status["readiness_reason"] = NSNull()
        } else {
          status["readiness_reason"] = "ios_runtime_unverified"
        }
        result(status)
      }
    } catch {
      result(Self.statusMap(manager, requestAccepted: requestAccepted))
    }
  }

  private static func statusMap(
    _ manager: NETunnelProviderManager?,
    requestAccepted: Bool = false
  ) -> [String: Any] {
    let status: String
    switch manager?.connection.status ?? .invalid {
    case .invalid:
      status = "invalid"
    case .disconnected:
      status = "disconnected"
    case .connecting:
      status = "connecting"
    case .connected:
      status = "connected"
    case .reasserting:
      status = "reasserting"
    case .disconnecting:
      status = "disconnecting"
    @unknown default:
      status = "unknown"
    }

    let configured = manager != nil
    return [
      "configured": configured,
      "enabled": manager?.isEnabled ?? false,
      "status": status,
      "request_accepted": requestAccepted,
      // The Provider keeps production_capable false until signed device tests
      // establish route and traffic-leak safety.
      "data_plane_ready": false,
      "readiness_reason": "ios_runtime_unverified",
    ]
  }

  private static func validateStartEnvelope(_ string: String) -> Data? {
    let data = Data(string.utf8)
    guard validateStartEnvelope(data) else { return nil }
    return data
  }

  private static func validateStartEnvelope(_ data: Data) -> Bool {
    guard !data.isEmpty, data.count <= maximumStartEnvelopeBytes,
      let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      integer(root["version"]) == 1,
      let operationID = root["operation_id"] as? String,
      UUID(uuidString: operationID) != nil,
      let session = root["session"] as? [String: Any],
      Set(session.keys) == Set(["session_id", "config_revision", "network_generation"]),
      let sessionID = session["session_id"] as? String,
      UUID(uuidString: sessionID) != nil,
      positiveInteger(session["config_revision"]) != nil,
      positiveInteger(session["network_generation"]) != nil,
      let command = root["command"] as? [String: Any],
      command["type"] as? String == "start"
    else { return false }
    return true
  }

  private static func sanitizedProviderSnapshot(_ value: [String: Any]) -> [String: Any]? {
    guard let phase = value["phase"] as? String,
      ["stopped", "protected", "starting", "connected", "stopping", "failed"].contains(phase),
      let productionCapable = value["production_capable"] as? Bool,
      let protectionActive = value["protection_active"] as? Bool,
      let settingsInstalled = value["network_settings_installed"] as? Bool,
      let blocked = value["blocked"] as? Bool
    else { return nil }
    var sanitized: [String: Any] = [
      "phase": phase,
      "production_capable": productionCapable,
      "protection_active": protectionActive,
      "network_settings_installed": settingsInstalled,
      "blocked": blocked,
    ]
    if let metrics = value["packet_bridge_metrics"] as? [String: Any],
      Set(metrics.keys) == Set([
        "invalid_packet_drops", "outbound_backpressure_drops", "inbound_write_failures",
        "flow_to_rust_queued_packets", "flow_to_rust_queued_bytes",
        "rust_to_flow_written_packets", "rust_to_flow_written_bytes",
      ]),
      let invalidPacketDrops = metrics["invalid_packet_drops"] as? Int,
      let backpressureDrops = metrics["outbound_backpressure_drops"] as? Int,
      let writeFailures = metrics["inbound_write_failures"] as? Int,
      let queuedPackets = metrics["flow_to_rust_queued_packets"] as? Int,
      let queuedBytes = metrics["flow_to_rust_queued_bytes"] as? Int,
      let writtenPackets = metrics["rust_to_flow_written_packets"] as? Int,
      let writtenBytes = metrics["rust_to_flow_written_bytes"] as? Int,
      invalidPacketDrops >= 0, backpressureDrops >= 0, writeFailures >= 0,
      queuedPackets >= 0, queuedBytes >= 0, writtenPackets >= 0, writtenBytes >= 0
    {
      sanitized["packet_bridge_metrics"] = [
        "invalid_packet_drops": invalidPacketDrops,
        "outbound_backpressure_drops": backpressureDrops,
        "inbound_write_failures": writeFailures,
        "flow_to_rust_queued_packets": queuedPackets,
        "flow_to_rust_queued_bytes": queuedBytes,
        "rust_to_flow_written_packets": writtenPackets,
        "rust_to_flow_written_bytes": writtenBytes,
      ]
    }
    return sanitized
  }

  private static func integer(_ value: Any?) -> Int? {
    guard let number = value as? NSNumber,
      CFGetTypeID(number) != CFBooleanGetTypeID(),
      number.doubleValue.isFinite,
      number.doubleValue.rounded() == number.doubleValue
    else { return nil }
    return number.intValue
  }

  private static func positiveInteger(_ value: Any?) -> UInt64? {
    guard let number = value as? NSNumber,
      CFGetTypeID(number) != CFBooleanGetTypeID(),
      number.doubleValue.isFinite,
      number.doubleValue >= 1,
      number.doubleValue.rounded() == number.doubleValue,
      number.doubleValue < Double(UInt64.max)
    else { return nil }
    return number.uint64Value
  }

  private static func fail(
    _ result: @escaping FlutterResult,
    _ error: Error,
    operation: String
  ) {
    // Only the error's allowlisted domain name and numeric code leave this
    // process; localized descriptions may contain device or network details.
    let summary = IOSVPNDiagnostics.summary(of: error)
    IOSVPNDiagnostics.recordControlFailure(operation: operation, summary: summary)
    result(flutterError(
      code: "IOS_VPN_CONTROL_FAILED",
      message: "iOS could not update the VPN configuration. [ios-detail: \(operation) \(summary.domain) \(summary.code)]"
    ))
  }

  private static func flutterError(code: String, message: String) -> FlutterError {
    FlutterError(code: code, message: message, details: nil)
  }
}

/// Privacy-safe VPN facts for the exported diagnostic report: system status,
/// allowlisted error domains with numeric codes, and fixed identifiers written
/// by the Packet Tunnel. No addresses, profile values or free text.
enum IOSVPNDiagnostics {
  private static let controlFailureKey = "io.github.georgexie2333.usque.diagnostics.control-failure.v1"
  private static let suite = "group.io.github.georgexie2333.usque"
  private static let providerOutcomeKey = "io.github.georgexie2333.usque.diagnostics.provider-outcome.v1"
  private static let providerStopKey = "io.github.georgexie2333.usque.diagnostics.provider-stop.v1"
  private static let extensionBundleIdentifier = "io.github.georgexie2333.usque.PacketTunnel"
  private static let knownDomains: [String: String] = [
    "NEVPNErrorDomain": "NEVPNErrorDomain",
    "NEVPNConnectionErrorDomain": "NEVPNConnectionErrorDomain",
    "NETunnelProviderErrorDomain": "NETunnelProviderErrorDomain",
    "NEConfigurationErrorDomain": "NEConfigurationErrorDomain",
    "NSCocoaErrorDomain": "NSCocoaErrorDomain",
    "NSOSStatusErrorDomain": "NSOSStatusErrorDomain",
    "NSPOSIXErrorDomain": "NSPOSIXErrorDomain",
    "io.github.georgexie2333.usque.PacketTunnel": "PacketTunnel",
  ]

  struct Summary {
    let domain: String
    let code: Int
  }

  static func summary(of error: Error) -> Summary {
    let nsError = error as NSError
    return Summary(domain: knownDomains[nsError.domain] ?? "other", code: nsError.code)
  }

  private static func errorMap(_ error: Error) -> [String: Any] {
    let nsError = error as NSError
    let top = summary(of: error)
    var map: [String: Any] = ["domain": top.domain, "code": top.code]
    if let runtimeCode = nsError.userInfo["usque_runtime_error_code"] as? String,
      let slug = slug(runtimeCode)
    {
      map["runtime_error_code"] = slug
    }
    if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
      let inner = summary(of: underlying)
      map["underlying"] = ["domain": inner.domain, "code": inner.code] as [String: Any]
    }
    return map
  }

  static func recordControlFailure(operation: String, summary: Summary) {
    let formatter = ISO8601DateFormatter()
    UserDefaults.standard.set(
      [
        "operation": slug(operation) ?? "other",
        "domain": summary.domain,
        "code": summary.code,
        "at": formatter.string(from: Date()),
      ] as [String: Any],
      forKey: controlFailureKey
    )
  }

  static func slug(_ value: Any?) -> String? {
    guard let text = value as? String, !text.isEmpty, text.count <= 64,
      text.unicodeScalars.allSatisfy({ scalar in
        (scalar.value >= 0x61 && scalar.value <= 0x7A)
          || (scalar.value >= 0x30 && scalar.value <= 0x39)
          || scalar == "_"
      })
    else { return nil }
    return text
  }

  /// Re-validates a stored record so a corrupted or tampered value can never
  /// carry free text into the report.
  private static func sanitizedRecord(_ value: Any?) -> [String: Any]? {
    guard let record = value as? [String: Any] else { return nil }
    var output: [String: Any] = [:]
    for (key, entry) in record {
      switch key {
      case "outcome", "stage", "operation", "runtime_error_code":
        if let text = slug(entry) { output[key] = text }
      case "domain":
        if let text = entry as? String, knownDomains.values.contains(text) || text == "other" {
          output[key] = text
        }
      case "code", "provider_code", "reason":
        if let number = entry as? Int { output[key] = number }
      case "at":
        if let text = entry as? String, text.count <= 32,
          ISO8601DateFormatter().date(from: text) != nil
        {
          output[key] = text
        }
      default:
        continue
      }
    }
    return output.isEmpty ? nil : output
  }

  private static func statusName(_ status: NEVPNStatus) -> String {
    switch status {
    case .invalid: return "invalid"
    case .disconnected: return "disconnected"
    case .connecting: return "connecting"
    case .connected: return "connected"
    case .reasserting: return "reasserting"
    case .disconnecting: return "disconnecting"
    @unknown default: return "unknown"
    }
  }

  /// Collects the VPN section on the main queue. Always calls completion once.
  static func collect(completion: @escaping ([String: Any]) -> Void) {
    let shared = UserDefaults(suiteName: suite)
    var vpn: [String: Any] = [
      "device_test_build": IOSVPNControlPlane.runtimeActivationAllowed,
      "app_group_container": FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: suite
      ) != nil,
      "app_group_defaults": shared != nil,
    ]
    if let record = sanitizedRecord(UserDefaults.standard.dictionary(forKey: controlFailureKey)) {
      vpn["last_control_failure"] = record
    }
    if let record = sanitizedRecord(shared?.dictionary(forKey: providerOutcomeKey)) {
      vpn["provider_last_outcome"] = record
    }
    if let record = sanitizedRecord(shared?.dictionary(forKey: providerStopKey)) {
      vpn["provider_last_stop"] = record
    }
    let finish: ([String: Any]) -> Void = { value in
      DispatchQueue.main.async { completion(value) }
    }
    NETunnelProviderManager.loadAllFromPreferences { managers, error in
      if let error {
        vpn["manager_load_error"] = Self.errorMap(error)
        finish(vpn)
        return
      }
      let all = managers ?? []
      vpn["manager_count"] = all.count
      guard let manager = all.first(where: { candidate in
        (candidate.protocolConfiguration as? NETunnelProviderProtocol)?
          .providerBundleIdentifier == Self.extensionBundleIdentifier
      }) else {
        vpn["configured"] = false
        finish(vpn)
        return
      }
      vpn["configured"] = true
      vpn["enabled"] = manager.isEnabled
      vpn["status"] = Self.statusName(manager.connection.status)
      if #available(iOS 14.0, *) {
        vpn["include_all_networks"] =
          (manager.protocolConfiguration as? NETunnelProviderProtocol)?.includeAllNetworks ?? false
      }
      if #available(iOS 16.0, *) {
        manager.connection.fetchLastDisconnectError { disconnectError in
          if let disconnectError {
            vpn["last_disconnect_error"] = Self.errorMap(disconnectError)
          }
          finish(vpn)
        }
      } else {
        finish(vpn)
      }
    }
  }
}
