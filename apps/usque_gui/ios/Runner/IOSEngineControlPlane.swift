import Flutter
import Foundation
import NetworkExtension
import Security
import UIKit

enum IOSOnboardingDiagnosticsReport {
  private static let allowedPhases: Set<String> = [
    "idle", "submitting", "reconciling", "ready", "interrupted", "failed", "unavailable",
  ]
  private static let allowedFailureCategories: Set<String> = [
    "invalid_request", "registration_failed", "secure_storage_failed", "keychain_group_unavailable",
    "local_persistence_failed", "unsupported_operation", "setup_recovery_required",
    "interrupted", "engine_or_timeout", "other", "unknown",
  ]

  static func make(supportContext: Any?, vpn: [String: Any]? = nil) -> [String: Any] {
    let context = supportContext as? [String: Any] ?? [:]
    let os = ProcessInfo.processInfo.operatingSystemVersion
    let phase = context["onboarding_phase"] as? String ?? ""
    let category = context["failure_category"] as? String ?? ""
    var onboarding: [String: Any] = [
      "phase": allowedPhases.contains(phase) ? phase : "unknown",
      "failure_category": allowedFailureCategories.contains(category) ? category : "unknown",
      "step": NSNull(),
    ]
    if let step = context["onboarding_step"] as? Int, (0...3).contains(step) {
      onboarding["step"] = step
    }
    if let complete = context["onboarding_complete"] as? Bool {
      onboarding["complete"] = complete
    }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    var report: [String: Any] = [
      "schema_version": 2,
      "generated_at_utc": formatter.string(from: Date()),
      "app": [
        "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
        "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
      ],
      "system": [
        "name": "iOS",
        "version": "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
      ],
      "onboarding": onboarding,
      "keychain": UsqueSharedKeychainGroup.diagnostics(),
      "privacy": [
        "automatic_upload": false,
        "included_fields": [
          "schema_version", "generated_at_utc", "app_version", "app_build", "ios_version",
          "onboarding_phase", "onboarding_step", "failure_category", "onboarding_complete",
          "keychain_status_codes", "keychain_group_shape", "bundle_id_unchanged",
          "vpn_status", "vpn_error_domains_and_codes", "packet_tunnel_failure_stage",
          "runtime_error_identifiers", "profile_check_stage",
        ],
        "excluded_fields": [
          "account_names_or_ids", "credentials_and_keys", "zero_trust_links", "profile_settings",
          "network_addresses", "raw_error_text", "logs",
        ],
      ],
    ]
    if let vpn, JSONSerialization.isValidJSONObject(vpn) {
      report["vpn"] = vpn
    }
    return report
  }
}

/// Main-app engine bridge. The Network Extension lifecycle is wired, but VPN
/// activation remains gated until signed-device route/leak validation passes.
final class IOSEngineControlPlane: NSObject, FlutterPlugin, FlutterStreamHandler, UIDocumentPickerDelegate {
  private static let channelName = "io.github.georgexie2333.usque/engine"
  private static let eventChannelName = "io.github.georgexie2333.usque/engine_events"
  private static let extensionBundleIdentifier = "io.github.georgexie2333.usque.PacketTunnel"
  private static let profileKey = "io.github.georgexie2333.usque.engine.profiles.v1"
  private static let activeProfileKey = "io.github.georgexie2333.usque.engine.active-profile.v1"
  private static let runtimeProfileKey = "io.github.georgexie2333.usque.engine.runtime-profile.v1"
  private static let identityService = "io.github.georgexie2333.usque.warp-identities"
  /// App-private Keychain service used only when the Network Extension cannot
  /// run (for example a free Apple ID re-signing the app with new identifiers),
  /// so the shared access group is unavailable. Items stored here never reach
  /// the Packet Tunnel; they only back third-party configuration exports.
  private static let exportOnlyIdentityService = "io.github.georgexie2333.usque.warp-identities.export-only"
  private static let defaults = UserDefaults(suiteName: "group.io.github.georgexie2333.usque")!

  private var eventSink: FlutterEventSink?
  private var eventTimer: Timer?
  private var pendingDiagnosticsResult: FlutterResult?
  private var diagnosticsCollecting = false
  private var pendingDiagnosticsTemporaryURL: URL?
  private var wireguardExportInFlight = false
  private var clientExportInFlight = false
  private let lifecycleStateQueue = DispatchQueue(
    label: "io.github.georgexie2333.usque.engine.lifecycle"
  )
  private var pendingLifecycleOperations: [() -> Void] = []
  private var lifecycleOperationInFlight = false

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
    case "connect":
      enqueueLifecycleOperation {
        self.connect(call.arguments) { value in
          self.completeLifecycleOperation(value, result: result)
        }
      }
    case "retry":
      enqueueLifecycleOperation {
        self.retry { value in
          self.completeLifecycleOperation(value, result: result)
        }
      }
    case "disconnect":
      enqueueLifecycleOperation {
        self.disconnect { value in
          self.completeLifecycleOperation(value, result: result)
        }
      }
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
    case "exportDiagnostics":
      exportDiagnostics(call.arguments, result: result)
    case "exportWarpWireguardConfig":
      exportWarpWireguardConfig(call.arguments, result: result)
    case "exportClientConfig":
      exportClientConfig(call.arguments, result: result)
    case "getExportAvailability":
      result(exportAvailability())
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

  private func exportDiagnostics(_ arguments: Any?, result: @escaping FlutterResult) {
    guard pendingDiagnosticsResult == nil, !diagnosticsCollecting else {
      result(FlutterError(
        code: "IOS_DIAGNOSTICS_EXPORT_IN_PROGRESS",
        message: "A diagnostic report is already being saved.",
        details: nil
      ))
      return
    }
    let context = (arguments as? [String: Any])?["support_context"]
    diagnosticsCollecting = true
    IOSVPNDiagnostics.collect { vpn in
      var section = vpn
      section["active_profile_check"] = self.activeProfileCheck()
      self.diagnosticsCollecting = false
      self.writeDiagnostics(context: context, vpn: section, result: result)
    }
  }

  /// Dry-runs the Rust profile adapter on the saved active profile and keeps
  /// only the outcome and the fixed name of a rejecting validation stage.
  private func activeProfileCheck() -> String {
    guard let activeID = Self.defaults.string(forKey: Self.activeProfileKey),
      let profile = Self.loadProfiles().first(where: {
        ($0["id"] as? String) == activeID.lowercased()
      })
    else { return "no_active_profile" }
    do {
      var configuration = try runtimeConfiguration(profile: profile)
      configuration.resetBytes(in: 0..<configuration.count)
      return "ok"
    } catch StartEnvelopeError.rejectedProfile(let unsupported, let stage) {
      return (unsupported ? "unsupported_" : "invalid_") + stage
    } catch let error as StartEnvelopeError {
      return error.code.lowercased()
    } catch {
      return "failed"
    }
  }

  private func writeDiagnostics(
    context: Any?,
    vpn: [String: Any],
    result: @escaping FlutterResult
  ) {
    let report = IOSOnboardingDiagnosticsReport.make(supportContext: context, vpn: vpn)
    guard JSONSerialization.isValidJSONObject(report),
          let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) else {
      result(FlutterError(
        code: "IOS_DIAGNOSTICS_EXPORT_FAILED",
        message: "The local diagnostic report could not be prepared.",
        details: nil
      ))
      return
    }
    let timestamp = Int(Date().timeIntervalSince1970 * 1000)
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("Usque-ios-diagnostics-\(timestamp).json")
    do {
      try data.write(to: url, options: .atomic)
    } catch {
      result(FlutterError(
        code: "IOS_DIAGNOSTICS_EXPORT_FAILED",
        message: "The local diagnostic report could not be written.",
        details: nil
      ))
      return
    }
    pendingDiagnosticsResult = result
    pendingDiagnosticsTemporaryURL = url
    DispatchQueue.main.async {
      guard let presenter = self.topmostViewController() else {
        self.finishDiagnosticsExport(
          path: nil,
          error: FlutterError(
            code: "IOS_DIAGNOSTICS_EXPORT_UNAVAILABLE",
            message: "The save location picker is unavailable.",
            details: nil
          )
        )
        return
      }
      let picker: UIDocumentPickerViewController
      if #available(iOS 14.0, *) {
        picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
      } else {
        picker = UIDocumentPickerViewController(url: url, in: .exportToService)
      }
      picker.delegate = self
      picker.shouldShowFileExtensions = true
      presenter.present(picker, animated: true)
    }
  }

  /// Generates a fresh WARP WireGuard configuration and hands it to the share
  /// sheet as a .conf file, so it can be imported into the WireGuard app.
  /// This works without the Network Extension entitlement (free signing).
  /// With `follow_profile`, the active profile's MTU, DNS, IPv4-only policy and
  /// a WireGuard-compatible port (500/1701/2408/4500) are applied.
  private func exportWarpWireguardConfig(_ arguments: Any?, result: @escaping FlutterResult) {
    guard !wireguardExportInFlight else {
      result(FlutterError(code: "WIREGUARD_EXPORT_IN_PROGRESS", message: "A WireGuard configuration is already being generated.", details: nil))
      return
    }
    let followProfile = (arguments as? [String: Any])?["follow_profile"] as? Bool == true
    var profileData: Data?
    if followProfile {
      guard let data = Self.activeProfileJSON() else {
        result(FlutterError(code: "EXPORT_PROFILE_INVALID", message: "The active profile could not be read.", details: nil))
        return
      }
      profileData = data
    }
    wireguardExportInFlight = true
    DispatchQueue.global(qos: .userInitiated).async {
      var output = UsqueMacosBuffer(data: nil, len: 0)
      let status: Int32
      if let profileData {
        status = profileData.withUnsafeBytes { raw -> Int32 in
          let bytes = raw.bindMemory(to: UInt8.self)
          return usque_macos_generate_warp_wireguard_config_for_profile(bytes.baseAddress, profileData.count, &output)
        }
      } else {
        status = usque_macos_generate_warp_wireguard_config(&output)
      }
      defer { usque_macos_buffer_free(output) }
      guard status == 0, let pointer = output.data, output.len > 0, output.len <= 16 * 1024 else {
        DispatchQueue.main.async {
          self.wireguardExportInFlight = false
          if status == -2 {
            result(FlutterError(code: "EXPORT_PROFILE_INVALID", message: "The active profile cannot be exported.", details: nil))
          } else {
            result(FlutterError(code: "WIREGUARD_GENERATION_FAILED", message: "The WireGuard configuration could not be generated. Check the network connection and try again.", details: nil))
          }
        }
        return
      }
      var configuration = Data(bytes: pointer, count: output.len)
      memset(pointer, 0, output.len)
      self.shareSecretFile(configuration, fileName: "usque-warp.conf") { value in
        self.wireguardExportInFlight = false
        result(value)
      }
      configuration.resetBytes(in: 0..<configuration.count)
    }
  }

  /// Which exports can run now. Never returns key material.
  private func exportAvailability() -> [String: Any] {
    let profileID = Self.defaults.string(forKey: Self.activeProfileKey)
      ?? (Self.loadProfiles().first?["id"] as? String ?? "")
    var identity = readExportIdentity(profileID: profileID)
    let ready = identity != nil
    if identity != nil { identity!.resetBytes(in: 0..<identity!.count) }
    identity = nil
    return [
      "vpn_available": IOSVPNControlPlane.runtimeActivationAllowed,
      "identity_ready": ready,
      "profile_id": profileID,
    ]
  }

  /// Builds a Stash YAML, Shadowrocket link or Hiddify link from the active
  /// profile and its stored WARP identity, then shares it or copies it to the
  /// clipboard (local-only, expiring). The secret never crosses into Dart.
  private func exportClientConfig(_ arguments: Any?, result: @escaping FlutterResult) {
    guard !clientExportInFlight else {
      result(FlutterError(code: "EXPORT_IN_PROGRESS", message: "An export is already running.", details: nil))
      return
    }
    guard let args = arguments as? [String: Any],
      let kindName = args["kind"] as? String,
      let action = args["action"] as? String,
      ["share", "copy"].contains(action)
    else {
      result(FlutterError(code: "EXPORT_REQUEST_INVALID", message: "The export request is invalid.", details: nil))
      return
    }
    let kind: UInt32
    let fileName: String
    switch kindName {
    case "stash":
      kind = 1
      fileName = "Usque-ios-stash.yaml"
    case "shadowrocket":
      kind = 2
      fileName = "Usque-ios-shadowrocket.txt"
    case "hiddify":
      kind = 3
      fileName = "Usque-ios-hiddify.txt"
    default:
      result(FlutterError(code: "EXPORT_REQUEST_INVALID", message: "The export request is invalid.", details: nil))
      return
    }
    guard let profileID = Self.defaults.string(forKey: Self.activeProfileKey)
      ?? (Self.loadProfiles().first?["id"] as? String),
      let profileData = Self.activeProfileJSON()
    else {
      result(FlutterError(code: "EXPORT_PROFILE_INVALID", message: "The active profile could not be read.", details: nil))
      return
    }
    guard var identity = readExportIdentity(profileID: profileID) else {
      result(FlutterError(code: "WARP_IDENTITY_MISSING", message: "Register a WARP identity before exporting.", details: nil))
      return
    }
    clientExportInFlight = true
    DispatchQueue.global(qos: .userInitiated).async {
      var output = UsqueMacosBuffer(data: nil, len: 0)
      let status = identity.withUnsafeBytes { identityRaw -> Int32 in
        profileData.withUnsafeBytes { profileRaw -> Int32 in
          let identityBytes = identityRaw.bindMemory(to: UInt8.self)
          let profileBytes = profileRaw.bindMemory(to: UInt8.self)
          return usque_macos_export_masque_client_config(
            identityBytes.baseAddress, identity.count,
            profileBytes.baseAddress, profileData.count,
            kind, &output
          )
        }
      }
      identity.resetBytes(in: 0..<identity.count)
      defer { usque_macos_buffer_free(output) }
      guard status == 0, let pointer = output.data, output.len > 0, output.len <= 16 * 1024 else {
        DispatchQueue.main.async {
          self.clientExportInFlight = false
          switch status {
          case -2:
            result(FlutterError(code: "EXPORT_PROFILE_INVALID", message: "The active profile cannot be exported.", details: nil))
          case -3:
            result(FlutterError(code: "WARP_IDENTITY_INVALID", message: "The saved WARP identity could not be used.", details: nil))
          default:
            result(FlutterError(code: "EXPORT_FAILED", message: "The configuration could not be created.", details: nil))
          }
        }
        return
      }
      var configuration = Data(bytes: pointer, count: output.len)
      memset(pointer, 0, output.len)
      if action == "copy" {
        let text = String(decoding: configuration, as: UTF8.self)
        configuration.resetBytes(in: 0..<configuration.count)
        DispatchQueue.main.async {
          // Local-only so Universal Clipboard never syncs it; expires after
          // five minutes so the key does not linger on the pasteboard.
          UIPasteboard.general.setItems(
            [["public.utf8-plain-text": text]],
            options: [
              .localOnly: true,
              .expirationDate: Date().addingTimeInterval(300),
            ]
          )
          self.clientExportInFlight = false
          result("copied")
        }
        return
      }
      self.shareSecretFile(configuration, fileName: fileName) { value in
        self.clientExportInFlight = false
        result(value)
      }
      configuration.resetBytes(in: 0..<configuration.count)
    }
  }

  /// Writes a secret to a protected temporary file, presents the share sheet
  /// and removes the file when the sheet closes. Call from a background queue.
  private func shareSecretFile(_ data: Data, fileName: String, completion: @escaping (Any?) -> Void) {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("export-\(UUID().uuidString)", isDirectory: true)
    let url = directory.appendingPathComponent(fileName)
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try data.write(to: url, options: [.atomic, .completeFileProtection])
    } catch {
      try? FileManager.default.removeItem(at: directory)
      DispatchQueue.main.async {
        completion(FlutterError(code: "EXPORT_WRITE_FAILED", message: "The configuration could not be written.", details: nil))
      }
      return
    }
    DispatchQueue.main.async {
      guard let presenter = self.topmostViewController() else {
        try? FileManager.default.removeItem(at: directory)
        completion(FlutterError(code: "EXPORT_UNAVAILABLE", message: "The share sheet is unavailable.", details: nil))
        return
      }
      let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
      var finished = false
      sheet.completionWithItemsHandler = { _, completed, _, _ in
        guard !finished else { return }
        finished = true
        try? FileManager.default.removeItem(at: directory)
        completion(completed ? "shared" : nil)
      }
      if let popover = sheet.popoverPresentationController {
        popover.sourceView = presenter.view
        popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 0, height: 0)
        popover.permittedArrowDirections = []
      }
      presenter.present(sheet, animated: true)
    }
  }

  private static func activeProfileJSON() -> Data? {
    let profiles = loadProfiles()
    let activeID = defaults.string(forKey: activeProfileKey)
    guard let profile = profiles.first(where: { ($0["id"] as? String) == activeID }) ?? profiles.first,
      JSONSerialization.isValidJSONObject(profile),
      let data = try? JSONSerialization.data(withJSONObject: profile, options: [.sortedKeys]),
      data.count <= 64 * 1024
    else { return nil }
    return data
  }

  private func topmostViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let root = scenes.flatMap { $0.windows }.first(where: { $0.isKeyWindow })?.rootViewController
    var top = root
    while let presented = top?.presentedViewController {
      top = presented
    }
    return top
  }

  private func finishDiagnosticsExport(path: String?, error: FlutterError? = nil) {
    let completion = pendingDiagnosticsResult
    let temporaryURL = pendingDiagnosticsTemporaryURL
    pendingDiagnosticsResult = nil
    pendingDiagnosticsTemporaryURL = nil
    if let temporaryURL {
      try? FileManager.default.removeItem(at: temporaryURL)
    }
    guard let completion else { return }
    if let error {
      completion(error)
    } else {
      completion(path)
    }
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    finishDiagnosticsExport(path: urls.first?.path)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finishDiagnosticsExport(path: nil)
  }

  private func enqueueLifecycleOperation(_ operation: @escaping () -> Void) {
    lifecycleStateQueue.async {
      self.pendingLifecycleOperations.append(operation)
      self.startNextLifecycleOperation()
    }
  }

  private func startNextLifecycleOperation() {
    guard !lifecycleOperationInFlight, !pendingLifecycleOperations.isEmpty else { return }
    lifecycleOperationInFlight = true
    let operation = pendingLifecycleOperations.removeFirst()
    operation()
  }

  private func finishLifecycleOperation() {
    lifecycleStateQueue.async {
      self.lifecycleOperationInFlight = false
      self.startNextLifecycleOperation()
    }
  }

  private func completeLifecycleOperation(_ value: Any?, result: @escaping FlutterResult) {
    DispatchQueue.main.async {
      result(value)
      self.finishLifecycleOperation()
    }
  }

  /// The Packet Tunnel hands the profile's congestion control and TLS
  /// fingerprint to the shared Rust data plane (ios_profile.rs ->
  /// DataPlaneRuntime), so they are offered whenever that tunnel can run.
  /// Export-only builds advertise none and hide these options.
  private static let tunnelCongestionControl: [String] =
    IOSVPNControlPlane.runtimeActivationAllowed ? ["cubic", "reno", "bbr", "bbr3"] : []
  private static let tunnelTlsFingerprints: [String] =
    IOSVPNControlPlane.runtimeActivationAllowed ? ["default", "chrome155"] : []

  private static let capabilities: [String: Any] = [
    "vpn": IOSVPNControlPlane.runtimeActivationAllowed, "system_proxy": false, "vpn_gate_tcp": false,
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
    "l4_dns_conversion": false, "h3_congestion_control_algorithms": tunnelCongestionControl,
    "tls_fingerprints": tunnelTlsFingerprints, "max_masque_connections": 0,
    "l4_masque_connections": false, "network_quality": false,
    "encrypted_direct_dns": false, "encrypted_warp_dns": false,
    "quic_migration": false, "automatic_pmtu": false,
  ]

  private static let disabledNetworkSettings: [String: Any] = [
    "runtime_observed": false,
  ]

  private func snapshot(_ completion: @escaping (Any) -> Void) {
    // Without a runnable Packet Tunnel (for example a free Apple ID through
    // SideStore) NETunnelProviderManager cannot be read, so report an idle
    // tunnel instead of a status error on every poll.
    guard IOSVPNControlPlane.runtimeActivationAllowed else {
      completion(Self.engineSnapshot(from: ["status": "disconnected"] as [String: Any]))
      return
    }
    IOSVPNControlPlane().status { value in
      DispatchQueue.main.async {
        if let error = value as? FlutterError {
          completion(Self.unavailableSnapshot(error.code))
        } else {
          completion(Self.engineSnapshot(from: value))
        }
      }
    }
  }

  private func disconnect(_ result: @escaping FlutterResult) {
    IOSVPNControlPlane().stop { value in
      if let error = value as? FlutterError {
        result(error)
      } else {
        let status = (value as? [String: Any])?["status"] as? String
        if status == "disconnected" || status == "invalid" {
          Self.defaults.removeObject(forKey: Self.runtimeProfileKey)
        }
        result(Self.engineSnapshot(from: value))
      }
    }
  }

  private func connect(_ arguments: Any?, result: @escaping FlutterResult) {
    guard IOSVPNControlPlane.runtimeActivationAllowed else {
      result(Self.runtimeUnverifiedError)
      return
    }
    guard let args = arguments as? [String: Any],
      Set(args.keys) == Set(["profile_id"]),
      let profileID = args["profile_id"] as? String,
      UUID(uuidString: profileID) != nil,
      let profile = Self.loadProfiles().first(where: {
        ($0["id"] as? String) == profileID.lowercased()
      })
    else {
      result(Self.flutterError(
        code: "CONFIGURATION_INVALID",
        message: "The selected iOS profile is unavailable."
      ))
      return
    }

    let control = IOSVPNControlPlane()
    control.status { current in
      if let error = current as? FlutterError {
        result(error)
        return
      }
      let systemStatus = (current as? [String: Any])?["status"] as? String
      if let systemStatus,
        ["connecting", "connected", "reasserting", "disconnecting"].contains(systemStatus)
      {
        let runningProfileID = Self.defaults.string(forKey: Self.runtimeProfileKey)
        if runningProfileID == profileID.lowercased() {
          result(Self.engineSnapshot(from: current))
          return
        }
        control.stop { stopped in
          if let error = stopped as? FlutterError {
            result(error)
            return
          }
          let stoppedStatus = (stopped as? [String: Any])?["status"] as? String
          guard stoppedStatus == "disconnected" || stoppedStatus == "invalid" else {
            result(Self.flutterError(
              code: "IOS_VPN_STOP_INCOMPLETE",
              message: "iOS did not confirm that the previous VPN disconnected."
            ))
            return
          }
          Self.defaults.removeObject(forKey: Self.runtimeProfileKey)
          self.startProfile(profile: profile, result: result)
        }
        return
      }
      self.startProfile(profile: profile, result: result)
    }
  }

  private func startProfile(profile: [String: Any], result: @escaping FlutterResult) {
    if let profileID = profile["id"] as? String {
      Self.defaults.set(profileID.lowercased(), forKey: Self.activeProfileKey)
    }
    prepareAndStart(profile: profile, result: result)
  }

  private func retry(_ result: @escaping FlutterResult) {
    guard IOSVPNControlPlane.runtimeActivationAllowed else {
      result(Self.runtimeUnverifiedError)
      return
    }
    guard let activeID = Self.defaults.string(forKey: Self.activeProfileKey),
      UUID(uuidString: activeID) != nil
    else {
      result(Self.flutterError(
        code: "CONFIGURATION_INVALID",
        message: "The active iOS profile is unavailable."
      ))
      return
    }
    IOSVPNControlPlane().stop { stopped in
      if let error = stopped as? FlutterError {
        result(error)
        return
      }
      self.connect(["profile_id": activeID], result: result)
    }
  }

  private func prepareAndStart(
    profile: [String: Any],
    result: @escaping FlutterResult
  ) {
    var envelope: Data
    do {
      envelope = try makeStartEnvelope(profile: profile)
    } catch let error as StartEnvelopeError {
      result(Self.flutterError(code: error.code, message: error.message))
      return
    } catch {
      result(Self.flutterError(
        code: "IOS_VPN_START_REQUEST_INVALID",
        message: "The iOS VPN start request could not be prepared."
      ))
      return
    }

    let control = IOSVPNControlPlane()
    control.prepare { prepared in
      if let error = prepared as? FlutterError {
        envelope.resetBytes(in: 0..<envelope.count)
        result(error)
        return
      }
      guard let state = prepared as? [String: Any],
        state["configured"] as? Bool == true,
        state["enabled"] as? Bool == true
      else {
        envelope.resetBytes(in: 0..<envelope.count)
        result(Self.flutterError(
          code: "IOS_VPN_NOT_CONFIGURED",
          message: "The iOS VPN configuration was not confirmed."
        ))
        return
      }
      control.start(envelopeData: envelope) { started in
        envelope.resetBytes(in: 0..<envelope.count)
        if let error = started as? FlutterError {
          result(error)
        } else {
          let startStatus = started as? [String: Any]
          if startStatus?["request_accepted"] as? Bool == true,
            let profileID = profile["id"] as? String
          {
            Self.defaults.set(profileID.lowercased(), forKey: Self.runtimeProfileKey)
          }
          result(Self.engineSnapshot(from: started))
        }
      }
    }
  }

  private func makeStartEnvelope(profile: [String: Any]) throws -> Data {
    guard let profileID = profile["id"] as? String,
      UUID(uuidString: profileID) != nil
    else { throw StartEnvelopeError.invalidProfile }
    let configuration = try runtimeConfiguration(profile: profile)
    guard var identity = readIdentity(profileID: profileID) else {
      throw StartEnvelopeError.identityMissing
    }
    defer { identity.resetBytes(in: 0..<identity.count) }
    let identityStatus = identity.withUnsafeBytes { raw -> Int32 in
      let bytes = raw.bindMemory(to: UInt8.self)
      return usque_macos_validate_warp_identity(bytes.baseAddress, identity.count)
    }
    guard identityStatus == 0,
      var quotedIdentity = Self.jsonString(identity),
      !quotedIdentity.isEmpty
    else { throw StartEnvelopeError.identityInvalid }
    defer { quotedIdentity.resetBytes(in: 0..<quotedIdentity.count) }

    let operation = UUID().uuidString.lowercased()
    let session = UUID().uuidString.lowercased()
    var envelope = Data(
      "{\"version\":1,\"operation_id\":\"\(operation)\",\"session\":{\"session_id\":\"\(session)\",\"config_revision\":1,\"network_generation\":1},\"command\":{\"type\":\"start\",\"configuration\":".utf8
    )
    envelope.append(configuration)
    envelope.append(Data(",\"credentials\":{\"warp_identity\":".utf8))
    envelope.append(quotedIdentity)
    envelope.append(Data(",\"chain\":null}}}".utf8))
    guard envelope.count <= 2 * 1024 * 1024 else {
      envelope.resetBytes(in: 0..<envelope.count)
      throw StartEnvelopeError.invalidProfile
    }
    return envelope
  }

  private func runtimeConfiguration(profile: [String: Any]) throws -> Data {
    guard JSONSerialization.isValidJSONObject(profile),
      let profileData = try? JSONSerialization.data(withJSONObject: profile, options: [.sortedKeys]),
      let container = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: "group.io.github.georgexie2333.usque"
      )
    else { throw StartEnvelopeError.invalidProfile }
    let cacheDirectory = container.appendingPathComponent("ios-geo-cache", isDirectory: true)
    do {
      try FileManager.default.createDirectory(
        at: cacheDirectory,
        withIntermediateDirectories: true
      )
    } catch {
      throw StartEnvelopeError.configurationUnavailable
    }
    let pathData = Data(cacheDirectory.path.utf8)
    var output = UsqueMacosBuffer(data: nil, len: 0)
    let status = profileData.withUnsafeBytes { profileRaw -> Int32 in
      pathData.withUnsafeBytes { pathRaw -> Int32 in
        let profileBytes = profileRaw.bindMemory(to: UInt8.self)
        let pathBytes = pathRaw.bindMemory(to: UInt8.self)
        return usque_macos_ios_session_configuration_json(
          profileBytes.baseAddress,
          profileData.count,
          pathBytes.baseAddress,
          pathData.count,
          &output
        )
      }
    }
    defer { if output.data != nil { usque_macos_buffer_free(output) } }
    guard status == 0, let pointer = output.data, output.len > 0,
      output.len <= 256 * 1024
    else {
      // A rejection may carry {"rejected_stage": "<fixed identifier>"}.
      var stage = "unknown"
      if status != 0, let pointer = output.data, output.len > 0, output.len <= 1024,
        let object = (try? JSONSerialization.jsonObject(
          with: Data(bytes: pointer, count: output.len)
        )) as? [String: Any],
        let reported = IOSVPNDiagnostics.slug(object["rejected_stage"])
      {
        stage = reported
      }
      throw StartEnvelopeError.rejectedProfile(unsupported: status == -2, stage: stage)
    }
    return Data(bytes: pointer, count: output.len)
  }

  private func readIdentity(profileID: String) -> Data? {
    guard let accessGroup = Self.keychainAccessGroup else { return nil }
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.identityService,
      kSecAttrAccount as String: profileID.lowercased(),
      kSecAttrAccessGroup as String: accessGroup,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
      let data = item as? Data,
      !data.isEmpty,
      data.count <= 32 * 1024
    else { return nil }
    item = nil
    return data
  }

  private static func jsonString(_ value: Data) -> Data? {
    guard !value.isEmpty, value.count <= 32 * 1024 else { return nil }
    var output = Data([0x22])
    let hex = Array("0123456789abcdef".utf8)
    for byte in value {
      switch byte {
      case 0x22, 0x5c:
        output.append(0x5c)
        output.append(byte)
      case 0x00..<0x20:
        output.append(contentsOf: [0x5c, 0x75, 0x30, 0x30, hex[Int(byte >> 4)], hex[Int(byte & 0x0f)]])
      default:
        output.append(byte)
      }
    }
    output.append(0x22)
    return output
  }

  private static let runtimeUnverifiedError = FlutterError(
    code: "IOS_RUNTIME_UNVERIFIED",
    message: "iOS VPN activation is disabled until signed-device traffic and leak validation is complete.",
    details: nil
  )

  private static func unavailableSnapshot(_ code: String) -> [String: Any] {
    [
      "phase": "error",
      "error_code": code,
      "error_retryable": true,
      "warning": "The iOS Network Extension status could not be read.",
      "frontends": [["kind": "tunnel", "phase": "error", "error_code": code]],
      "active_listeners": [String](),
      "platform_lockdown": false,
      "always_on": false,
      "ios_system_status": "unknown",
      "ios_runtime_unverified": true,
      "production_capable": false,
    ]
  }

  private static func engineSnapshot(from value: Any) -> [String: Any] {
    guard let status = value as? [String: Any],
      let systemStatus = status["status"] as? String
    else { return unavailableSnapshot("IOS_NETWORK_EXTENSION_STATUS_INVALID") }
    let runtime = status["provider_snapshot"] as? [String: Any]
    let testBuildTunnelActive = IOSVPNControlPlane.runtimeActivationAllowed
      && systemStatus == "connected"
      && runtime?["phase"] as? String == "connected"
      && runtime?["protection_active"] as? Bool == true
      && runtime?["network_settings_installed"] as? Bool == true
      && runtime?["blocked"] as? Bool == false
    let phase: String
    let frontendPhase: String
    let errorCode: Any
    switch systemStatus {
    case "connecting":
      phase = "preparing"
      frontendPhase = "preparing"
      errorCode = NSNull()
    case "reasserting":
      phase = "reconnecting"
      frontendPhase = "reconnecting"
      errorCode = NSNull()
    case "disconnecting":
      phase = "disconnecting"
      frontendPhase = "disabled"
      errorCode = NSNull()
    case "connected":
      if testBuildTunnelActive {
        phase = "connected"
        frontendPhase = "active"
        errorCode = NSNull()
      } else {
        phase = "error"
        frontendPhase = "error"
        errorCode = "IOS_RUNTIME_UNVERIFIED"
      }
    case "invalid", "disconnected", "unknown":
      phase = "disconnected"
      frontendPhase = "disabled"
      errorCode = NSNull()
    default:
      phase = "error"
      frontendPhase = "error"
      errorCode = "IOS_NETWORK_EXTENSION_STATUS_INVALID"
    }
    let observedActive = ["connected", "connecting", "reasserting", "disconnecting"].contains(systemStatus)
    var snapshot: [String: Any] = [
      "phase": phase,
      "error_code": errorCode,
      "error_retryable": false,
      "warning": observedActive
        ? (IOSVPNControlPlane.runtimeActivationAllowed
          ? "TEST BUILD ONLY: verify traffic and leaks manually; iOS production readiness remains disabled."
          : "System tunnel state is observed, but iOS production readiness remains disabled.")
        : NSNull(),
      "frontends": [[
        "kind": "tunnel",
        "phase": frontendPhase,
        "error_code": errorCode,
      ]],
      "active_listeners": [String](),
      "platform_lockdown": false,
      "always_on": false,
      "ios_system_status": systemStatus,
      "ios_vpn_data_plane_ready": false,
      "ios_runtime_unverified": true,
      "production_capable": false,
      "ios_device_test_build": IOSVPNControlPlane.runtimeActivationAllowed,
    ]
    if let runtime { snapshot["ios_provider_snapshot"] = runtime }
    return snapshot
  }

  private enum StartEnvelopeError: Error {
    case invalidProfile
    case unsupportedProfile
    case identityMissing
    case identityInvalid
    case configurationUnavailable
    case rejectedProfile(unsupported: Bool, stage: String)

    var code: String {
      switch self {
      case .invalidProfile: return "CONFIGURATION_INVALID"
      case .unsupportedProfile: return "IOS_PROFILE_UNSUPPORTED"
      case .identityMissing: return "WARP_IDENTITY_MISSING"
      case .identityInvalid: return "WARP_IDENTITY_INVALID"
      case .configurationUnavailable: return "IOS_VPN_CONFIGURATION_UNAVAILABLE"
      case .rejectedProfile(let unsupported, _):
        return unsupported ? "IOS_PROFILE_UNSUPPORTED" : "IOS_PROFILE_INVALID"
      }
    }

    var message: String {
      switch self {
      case .invalidProfile: return "The selected iOS profile is invalid."
      case .unsupportedProfile: return "This iOS profile uses settings not supported by the Packet Tunnel."
      case .identityMissing: return "Register a Consumer WARP identity for this profile before connecting."
      case .identityInvalid: return "The saved Consumer WARP identity could not be validated."
      case .configurationUnavailable: return "The iOS shared configuration directory is unavailable."
      case .rejectedProfile(let unsupported, let stage):
        return (unsupported
          ? "This iOS profile uses settings not supported by the Packet Tunnel."
          : "The selected iOS profile is invalid.") + " [ios-detail: profile \(stage)]"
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
    "endpoint_selection": "custom", "endpoint_preset_region": NSNull(),
    "endpoint_v4": "162.159.198.2", "endpoint_v6": "2606:4700:103::2",
    "endpoint_port": 443, "sni": "speed.cloudflare.com", "mtu": 1280, "dns_v4": "1.1.1.1",
    "dns_v6": "2606:4700:4700::1111", "dns_mode": "tunnel", "kill_switch": true,
    "allow_lan": true, "disable_quic": false, "auto_connect": false,
    "bypass_cidrs": [String](), "geo_direct_countries": [String](), "bypass_domains": [String](),
    "routing": ["rules": [String](), "ads_enabled": false], "proxy": ["socks_ipv4": "127.0.0.1", "socks_ipv6": "::1", "socks_port": 1080,
      "http_ipv4": "127.0.0.1", "http_ipv6": "::1", "http_port": 8080, "dns_mode": "remote",
      "dns_v4": "1.1.1.1", "dns_v6": "2606:4700:4700::1111", "system_proxy": false,
      "socks5_listeners": NSNull(), "http_listeners": NSNull()],
    "frontends": ["tunnel": true, "socks5": false, "http": false],
    "direct_dns": ["mode": "physicalSystem", "server_name": "", "doh_path": "", "bootstrap_ips": [String](), "port": 0],
    "warp_dns": ["mode": "plain", "server_name": "", "doh_path": "", "bootstrap_ips": [String](), "port": 0],
    "vpn_gate": ["enabled": false, "selection": NSNull()],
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
      let storeStatus = isValid ? self.saveIdentity(identity, profileID: profileID) : errSecParam
      identity.resetBytes(in: 0..<identity.count)
      guard storeStatus == errSecSuccess else {
        let code = storeStatus == errSecMissingEntitlement ? "IDENTITY_KEYCHAIN_UNAVAILABLE" : "IDENTITY_STORAGE_FAILED"
        DispatchQueue.main.async {
          result(FlutterError(code: code, message: "The identity could not be securely stored.", details: nil))
        }
        return
      }
      DispatchQueue.main.async {
        result(["profile_id": profileID, "operation_id": operationID, "phase": "completed", "error_code": "", "reused": false])
      }
    }
  }

  private func hasValidIdentity(_ profileID: String) -> Bool {
    guard var data = readExportIdentity(profileID: profileID) else { return false }
    let valid = data.withUnsafeBytes { raw -> Bool in
      let bytes = raw.bindMemory(to: UInt8.self)
      return usque_macos_validate_warp_identity(bytes.baseAddress, data.count) == 0
    }
    data.resetBytes(in: 0..<data.count)
    return valid
  }

  /// True only when this build cannot run the Packet Tunnel at all. The normal
  /// path keeps requiring the shared access group.
  private static var exportOnlyStorageAllowed: Bool {
    !IOSVPNControlPlane.runtimeActivationAllowed
  }

  /// Reads the shared-group identity, or the app-private export-only copy
  /// when the tunnel is unavailable. Never used to start the tunnel.
  private func readExportIdentity(profileID: String) -> Data? {
    guard UUID(uuidString: profileID) != nil else { return nil }
    if let shared = readIdentity(profileID: profileID) { return shared }
    guard Self.exportOnlyStorageAllowed else { return nil }
    let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: Self.exportOnlyIdentityService,
                                kSecAttrAccount as String: profileID.lowercased(),
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
          let data = item as? Data, !data.isEmpty, data.count <= 32 * 1024 else { return nil }
    item = nil
    return data
  }

  private func saveExportOnlyIdentity(_ identity: Data, profileID: String) -> OSStatus {
    let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: Self.exportOnlyIdentityService,
                                kSecAttrAccount as String: profileID.lowercased()]
    let attributes: [String: Any] = [kSecValueData as String: identity,
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
    let update = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    guard update == errSecItemNotFound else { return update }
    var add = query
    for (key, value) in attributes { add[key] = value }
    return SecItemAdd(add as CFDictionary, nil)
  }

  private func saveIdentity(_ identity: Data, profileID: String) -> OSStatus {
    let shared = saveSharedIdentity(identity, profileID: profileID)
    UsqueSharedKeychainGroup.recordStore(shared)
    // Fall back to app-private storage only when the shared group itself is
    // unavailable and the tunnel cannot run anyway (export-only builds).
    guard [errSecMissingEntitlement, errSecNoAccessForItem].contains(shared),
      Self.exportOnlyStorageAllowed
    else { return shared }
    return saveExportOnlyIdentity(identity, profileID: profileID)
  }

  private func saveSharedIdentity(_ identity: Data, profileID: String) -> OSStatus {
    guard let accessGroup = Self.keychainAccessGroup else { return errSecMissingEntitlement }
    let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: Self.identityService,
                                kSecAttrAccount as String: profileID.lowercased(),
                                kSecAttrAccessGroup as String: accessGroup]
    let attributes: [String: Any] = [kSecValueData as String: identity,
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
    let update = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    guard update == errSecItemNotFound else { return update }
    var add = query
    for (key, value) in attributes { add[key] = value }
    return SecItemAdd(add as CFDictionary, nil)
  }

  private func deleteIdentity(profileID: String) {
    let exportOnly: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                     kSecAttrService as String: Self.exportOnlyIdentityService,
                                     kSecAttrAccount as String: profileID.lowercased()]
    SecItemDelete(exportOnly as CFDictionary)
    guard let accessGroup = Self.keychainAccessGroup else { return }
    let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: Self.identityService,
                                kSecAttrAccount as String: profileID.lowercased(),
                                kSecAttrAccessGroup as String: accessGroup]
    SecItemDelete(query as CFDictionary)
  }

  private static var keychainAccessGroup: String? {
    UsqueSharedKeychainGroup.resolve()
  }

  private static func flutterError(code: String, message: String) -> FlutterError {
    FlutterError(code: code, message: message, details: nil)
  }

  private static func encode(_ profiles: [[String: Any]]) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: profiles, options: [.fragmentsAllowed]) else { return "[]" }
    return String(data: data, encoding: .utf8) ?? "[]"
  }
}

/// Resolves the shared Keychain access group at run time. Unsigned device-test
/// builds expand `$(AppIdentifierPrefix)` to an empty string, and re-signing
/// later adds the signer's Team ID only to the entitlements, so the prefix is
/// read from the access group the signed process actually owns.
enum UsqueSharedKeychainGroup {
  static let suffix = "io.github.georgexie2333.usque.shared"
  private static let probeService = "io.github.georgexie2333.usque.keychain-prefix"
  private static let lock = NSLock()
  private static var cached: String?
  /// Privacy-safe facts about the last resolution, for exported diagnostics only.
  static var lastProbeStatus: OSStatus?
  static var lastDefaultGroupShape = "unknown"
  static var lastStoreStatus: OSStatus?

  static func diagnostics() -> [String: Any] {
    _ = resolve()
    lock.lock()
    defer { lock.unlock() }
    return [
      "probe_status": lastProbeStatus.map { Int($0) as Any } ?? NSNull(),
      "default_group_shape": lastDefaultGroupShape,
      "store_status": lastStoreStatus.map { Int($0) as Any } ?? NSNull(),
      "bundle_id_unchanged": Bundle.main.bundleIdentifier == "io.github.georgexie2333.usque",
      "shared_group_resolved": cached != nil,
    ]
  }

  static func recordStore(_ status: OSStatus) {
    lock.lock()
    lastStoreStatus = status
    lock.unlock()
  }

  static func resolve() -> String? {
    lock.lock()
    defer { lock.unlock() }
    if let cached { return cached }
    guard let template = Bundle.main.object(forInfoDictionaryKey: "UsqueKeychainAccessGroup") as? String,
      template == suffix || template.hasSuffix("." + suffix),
      !template.contains("$("),
      let prefix = signedAppIdentifierPrefix()
    else { return nil }
    let group = prefix + "." + suffix
    cached = group
    return group
  }

  private static func signedAppIdentifierPrefix() -> String? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: probeService,
      kSecAttrAccount as String: "app-identifier-prefix",
      kSecReturnAttributes as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    var status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecItemNotFound {
      var add = query
      add.removeValue(forKey: kSecMatchLimit as String)
      add[kSecValueData as String] = Data([0])
      add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      item = nil
      status = SecItemAdd(add as CFDictionary, &item)
    }
    lastProbeStatus = status
    if status == errSecSuccess, let attributes = item as? [String: Any],
      let group = attributes[kSecAttrAccessGroup as String] as? String
    {
      lastDefaultGroupShape = describe(group)
    }
    guard status == errSecSuccess,
      let attributes = item as? [String: Any],
      let group = attributes[kSecAttrAccessGroup as String] as? String,
      let dot = group.firstIndex(of: ".")
    else { return nil }
    let prefix = String(group[..<dot])
    guard prefix.count == 10,
      prefix.unicodeScalars.allSatisfy({ ("A"..."Z").contains($0) || ("0"..."9").contains($0) })
    else { return nil }
    return prefix
  }

  private static func describe(_ group: String) -> String {
    guard let dot = group.firstIndex(of: ".") else { return "no_prefix" }
    let prefix = group[..<dot]
    let rest = String(group[group.index(after: dot)...])
    let prefixShape = prefix.count == 10 ? "team_prefix" : "nonstandard_prefix_\(prefix.count)"
    let restShape: String
    switch rest {
    case suffix: restShape = "shared_group"
    case "io.github.georgexie2333.usque": restShape = "app_bundle_id"
    case "*": restShape = "wildcard"
    default:
      restShape = rest == Bundle.main.bundleIdentifier ? "signed_bundle_id" : "other_group"
    }
    return prefixShape + "+" + restShape
  }
}
