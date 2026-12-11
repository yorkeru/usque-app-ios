import CoreFoundation
import Darwin
import Foundation
import NetworkExtension
import Security

/// Owns one Rust runtime for the lifetime of the Network Extension provider.
/// Start configuration and credentials arrive only as one-shot start options;
/// they are never persisted in NETunnelProviderProtocol.providerConfiguration.
final class PacketTunnelProvider: NEPacketTunnelProvider {
  private static let errorDomain = "io.github.georgexie2333.usque.PacketTunnel"
  private static let expectedRuntimeProtocolVersion: UInt32 = 1
  private static let startOptionKey = "runtime_start_envelope"
  private static let maximumControlBytes = 2 * 1024 * 1024
  private static let callbackTimeout: TimeInterval = 15
  private static let startupTimeout: TimeInterval = 90
  /// Privacy-safe outcome records the containing app reads for exported
  /// diagnostics: numeric codes and fixed runtime identifiers only.
  static let diagnosticsSuite = "group.io.github.georgexie2333.usque"
  static let lastOutcomeKey = "io.github.georgexie2333.usque.diagnostics.provider-outcome.v1"
  static let lastStopKey = "io.github.georgexie2333.usque.diagnostics.provider-stop.v1"
  private static let runtimeErrorCodeKey = "usque_runtime_error_code"
  private static var deviceTestBuildEnabled: Bool {
    Bundle.main.object(forInfoDictionaryKey: "USQUEDeviceTestBuild") as? String == "YES"
  }

  private let lifecycleQueue = DispatchQueue(
    label: "io.github.georgexie2333.usque.packet-tunnel.lifecycle",
    qos: .userInitiated
  )
  private let networkSettingsQueue = DispatchQueue(
    label: "io.github.georgexie2333.usque.packet-tunnel.network-settings",
    qos: .userInitiated
  )
  private let stateLock = NSLock()
  private var pendingNetworkSettingsRequests: [NetworkSettingsRequest] = []
  private var networkSettingsRequestActive = false
  private var runtime: OpaquePointer?
  private var runtimeContext: UnsafeMutableRawPointer?
  private var packetBridge: RustPacketFlowBridge?
  private var session: [String: Any]?
  private var profileID: String?
  private var sessionJSON = Data()
  private var endpointAddresses: Set<String> = []
  private var endpointPort: UInt16?
  private var preferredRemoteAddress: String?
  private var currentRemoteAddress: String?
  private var currentNetwork: IOSNetworkSettings?
  private var tunnelSettingsInstalled = false
  private var protectionActive = false
  private var blocked = true
  private var stopping = false
  private var startCompletion: ((Error?) -> Void)?
  private var teardownInProgress = false
  private var teardownTimedOut = false
  private var pendingStopCompletions: [() -> Void] = []

  override func startTunnel(
    options: [String: NSObject]?,
    completionHandler: @escaping (Error?) -> Void
  ) {
    Self.recordOutcome(["outcome": "start_requested"])
    guard Self.deviceTestBuildEnabled else {
      Self.recordFailure(stage: "start", Self.error(1, "Only the explicitly marked iOS device-test build may start a VPN."))
      completionHandler(Self.error(1, "Only the explicitly marked iOS device-test build may start a VPN."))
      return
    }
    guard usque_macos_protocol_version() == Self.expectedRuntimeProtocolVersion,
      RustPacketFlowBridge.packetIOABISymbolsAreLinked
    else {
      Self.recordFailure(stage: "start", Self.error(2, "The linked Rust runtime is unsupported."))
      completionHandler(Self.error(2, "The linked Rust runtime is unsupported."))
      return
    }
    guard var payload = options?[Self.startOptionKey] as? Data,
      payload.count > 0,
      payload.count <= Self.maximumControlBytes,
      let start = Self.validateStartEnvelope(payload)
    else {
      Self.recordFailure(stage: "start", Self.error(3, "A valid, one-time iOS VPN start request is required."))
      completionHandler(Self.error(3, "A valid, one-time iOS VPN start request is required."))
      return
    }
    defer { payload.resetBytes(in: 0..<payload.count) }

    stateLock.lock()
    guard runtime == nil, session == nil, !stopping, !teardownInProgress,
      !teardownTimedOut
    else {
      stateLock.unlock()
      Self.recordFailure(stage: "start", Self.error(4, "An iOS VPN session is already owned by this provider."))
      completionHandler(Self.error(4, "An iOS VPN session is already owned by this provider."))
      return
    }
    session = start.session
    profileID = start.profileID
    sessionJSON = start.sessionJSON
    endpointAddresses = start.endpointAddresses
    endpointPort = start.endpointPort
    preferredRemoteAddress = start.preferredRemoteAddress
    currentRemoteAddress = start.preferredRemoteAddress
    startCompletion = completionHandler
    teardownInProgress = false
    teardownTimedOut = false
    pendingStopCompletions.removeAll(keepingCapacity: false)
    stopping = false
    blocked = true
    protectionActive = false
    stateLock.unlock()

    let oneShotEnvelope = payload
    lifecycleQueue.async { [weak self, oneShotEnvelope] in
      var envelope = oneShotEnvelope
      defer { envelope.resetBytes(in: 0..<envelope.count) }
      guard let self else { return }
      let context = Unmanaged.passRetained(self).toOpaque()
      guard let handle = usque_macos_runtime_create_with_broker(
        iosPlatformCallback,
        iosCredentialCallback,
        context
      ) else {
        Unmanaged<PacketTunnelProvider>.fromOpaque(context).release()
        self.finishStart(Self.error(5, "The iOS Rust runtime could not be created."))
        self.stopRuntimeAndFinish {}
        return
      }
      self.stateLock.lock()
      self.runtime = handle
      self.runtimeContext = context
      self.stateLock.unlock()

      let (status, reply) = self.submit(envelope, to: handle)
      guard status == 0, reply?["acceptance"] as? String == "accepted" else {
        let rejection: String? = (reply?["error_code"] as? String)
          ?? (status == 0 ? nil : "command_status_\(abs(Int(status)))")
        self.failAndCleanStart(Self.error(
          6,
          "The iOS VPN start request was rejected.",
          runtimeCode: rejection
        ))
        return
      }
      self.pollStartup(deadline: Date().addingTimeInterval(Self.startupTimeout))
    }
  }

  override func stopTunnel(
    with reason: NEProviderStopReason,
    completionHandler: @escaping () -> Void
  ) {
    Self.recordStop(reason)
    stateLock.lock()
    stopping = true
    blocked = true
    let bridge = packetBridge
    stateLock.unlock()
    bridge?.blockForwardingImmediately()
    lifecycleQueue.async { [weak self] in
      self?.stopRuntimeAndFinish(completionHandler)
    }
  }

  /// The containing app uses this bounded, read-only message to distinguish
  /// Network Extension connection state from Rust runtime state.
  override func handleAppMessage(
    _ messageData: Data,
    completionHandler: ((Data?) -> Void)?
  ) {
    guard messageData.count <= 128,
      let request = try? JSONSerialization.jsonObject(with: messageData) as? [String: Any],
      request["type"] as? String == "snapshot"
    else {
      completionHandler?(nil)
      return
    }
    lifecycleQueue.async { [weak self] in
      guard let self else {
        completionHandler?(nil)
        return
      }
      let snapshot = self.runtimeSnapshot()
      let data = try? JSONSerialization.data(withJSONObject: snapshot, options: [.sortedKeys])
      completionHandler?(data)
    }
  }

  fileprivate func handlePlatformRequest(_ data: Data) -> Int32 {
    guard !Thread.isMainThread, data.count > 0, data.count <= 16 * 1024,
      let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let type = request["type"] as? String,
      let requestSession = request["session"] as? [String: Any],
      validateSession(
        requestSession,
        allowDuringStop: ["block", "clear_dns_routes", "release"].contains(type)
      )
    else {
      return -1
    }

    switch type {
    case "protect":
      stateLock.lock()
      protectionActive = true
      blocked = true
      stateLock.unlock()
      return 0

    case "configure_dns_routes":
      guard let rawSettings = request["settings"] as? [String: Any],
        let network = IOSNetworkSettings(json: rawSettings),
        network.requiresFullTunnel,
        apply(network: network, remoteAddress: nil)
      else {
        return -1
      }
      stateLock.lock()
      currentNetwork = network
      tunnelSettingsInstalled = true
      blocked = true
      stateLock.unlock()
      return 0

    case "protect_socket":
      guard let socket = Self.integer(request["socket"]),
        (1...Int(Int32.max)).contains(socket),
        let remote = request["remote"] as? String,
        let target = Self.socketAddressTarget(remote),
        let protocolNumber = Self.integer(request["protocol"]),
        protocolNumber == 6 || protocolNumber == 17,
        let generation = Self.positiveInteger(requestSession["network_generation"])
      else {
        return -1
      }
      stateLock.lock()
      let currentGeneration = Self.positiveInteger(session?["network_generation"])
      let allowedEndpoints = endpointAddresses
      let expectedPort = endpointPort
      let selectedRemote = currentRemoteAddress
      let settingsInstalled = tunnelSettingsInstalled && currentNetwork != nil
      stateLock.unlock()
      guard let currentGeneration,
        let expectedPort,
        generation == currentGeneration,
        allowedEndpoints.contains(target.host),
        target.port == expectedPort,
        let selectedRemote,
        target.host == selectedRemote,
        Self.socketFamilyMatches(
          descriptor: Int32(socket),
          host: target.host,
          protocolNumber: protocolNumber
        ),
        settingsInstalled
      else { return -1 }
      // Pin tunnelRemoteAddress before installing full-tunnel routes. The
      // transport may probe IPv4 and IPv6 concurrently; admitting a different
      // candidate here could change iOS's outer-traffic exclusion while the
      // first socket is still connecting. Other candidates fail closed.
      // iOS does not expose Android's protect(fd). In includeAllNetworks mode,
      // Apple automatically excludes traffic communicating directly with the
      // VPN server. Do not install an IP-prefix exception here: it would also
      // send unrelated app traffic to the same address over the physical link.
      return 0

    case "allow":
      stateLock.lock()
      let ready = protectionActive && tunnelSettingsInstalled && !stopping
      if ready { blocked = false }
      let bridge = packetBridge
      stateLock.unlock()
      if ready { bridge?.setForwardingEnabled(true) }
      return ready ? 0 : -1

    case "block":
      stateLock.lock()
      blocked = true
      let bridge = packetBridge
      stateLock.unlock()
      // Keep full-tunnel routes installed and stop forwarding at the packetFlow
      // bridge. Without installed settings, no new traffic has been captured.
      bridge?.setForwardingEnabled(false)
      return 0

    case "clear_dns_routes":
      guard apply(network: nil, remoteAddress: nil) else { return -1 }
      stateLock.lock()
      currentNetwork = nil
      tunnelSettingsInstalled = false
      blocked = true
      stateLock.unlock()
      return 0

    case "release":
      stateLock.lock()
      let safeToRelease = !tunnelSettingsInstalled
      if safeToRelease { protectionActive = false }
      stateLock.unlock()
      return safeToRelease ? 0 : -1

    default:
      return -1
    }
  }

  fileprivate func handleCredentialRequest(_ data: Data) -> Data? {
    guard !Thread.isMainThread,
      !data.isEmpty,
      data.count <= Self.maximumControlBytes,
      var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      Set(root.keys) == Set(["callback_id", "request_digest", "broker"]),
      let callbackID = root["callback_id"] as? String,
      UUID(uuidString: callbackID) != nil,
      let digest = root["request_digest"] as? String,
      digest.count == 64,
      digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
      let broker = root["broker"] as? [String: Any],
      Set(broker.keys) == Set(["type", "session", "profile_id", "previous_identity", "next_identity"]),
      broker["type"] as? String == "persist_pin",
      let brokerSession = broker["session"] as? [String: Any],
      let requestedProfileID = broker["profile_id"] as? String,
      UUID(uuidString: requestedProfileID) != nil,
      let previousIdentity = broker["previous_identity"] as? String,
      let nextIdentity = broker["next_identity"] as? String,
      !previousIdentity.isEmpty,
      !nextIdentity.isEmpty,
      previousIdentity.utf8.count <= 32 * 1024,
      nextIdentity.utf8.count <= 32 * 1024
    else {
      return nil
    }

    stateLock.lock()
    let expectedProfileID = profileID
    stateLock.unlock()
    guard let expectedProfileID,
      expectedProfileID == requestedProfileID.lowercased(),
      validateSession(brokerSession)
    else { return nil }

    var previousBytes = Data(previousIdentity.utf8)
    var nextBytes = Data(nextIdentity.utf8)
    defer {
      previousBytes.resetBytes(in: 0..<previousBytes.count)
      nextBytes.resetBytes(in: 0..<nextBytes.count)
      root.removeValue(forKey: "broker")
      root.removeValue(forKey: "request_digest")
    }
    guard IOSSharedIdentityKeychain.replace(
      profileID: expectedProfileID,
      previous: previousBytes,
      next: nextBytes
    ) else { return nil }

    let response: [String: Any] = [
      "callback_id": callbackID,
      "broker": [
        "accepted": true,
        "session": brokerSession,
        "profile_id": expectedProfileID,
        "revision": UUID().uuidString.lowercased(),
        "request_digest": digest,
      ],
    ]
    return try? JSONSerialization.data(withJSONObject: response, options: [.sortedKeys])
  }

  private func pollStartup(deadline: Date) {
    stateLock.lock()
    let handle = runtime
    let shouldStop = stopping
    stateLock.unlock()
    guard let handle, !shouldStop else {
      failAndCleanStart(Self.error(7, "The iOS VPN start was cancelled."))
      return
    }

    let snapshot = runtimeSnapshot(handle: handle)
    switch snapshot["phase"] as? String {
    case "connected":
      let bridge = RustPacketFlowBridge(packetFlow: packetFlow) { [weak self] code in
        self?.packetBridgeDidFail(code)
      }
      stateLock.lock()
      let activeSessionJSON = sessionJSON
      stateLock.unlock()
      guard bridge.start(runtime: UnsafeMutableRawPointer(handle), sessionJSON: activeSessionJSON) else {
        failAndCleanStart(Self.error(8, "The iOS packet bridge could not be started."))
        return
      }
      stateLock.lock()
      packetBridge = bridge
      let shouldForward = !blocked && !stopping
      if !shouldForward { blocked = true }
      stateLock.unlock()
      bridge.setForwardingEnabled(shouldForward)
      if shouldForward {
        finishStart(nil)
      } else {
        finishStart(Self.error(7, "The iOS VPN start was cancelled."))
      }

    case "failed", "stopped":
      failAndCleanStart(Self.error(
        9,
        "The iOS Rust runtime did not establish a tunnel.",
        runtimeCode: snapshot["error_code"]
      ))

    default:
      guard Date() < deadline else {
        failAndCleanStart(Self.error(10, "The iOS VPN connection timed out."))
        return
      }
      lifecycleQueue.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
        self?.pollStartup(deadline: deadline)
      }
    }
  }

  private func finishStart(_ error: Error?) {
    if let error {
      Self.recordFailure(stage: "start", error)
    } else {
      Self.recordOutcome(["outcome": "started"])
    }
    stateLock.lock()
    let completion = startCompletion
    startCompletion = nil
    stateLock.unlock()
    guard let completion else { return }
    DispatchQueue.main.async { completion(error) }
  }

  private func packetBridgeDidFail(_ code: String) {
    stateLock.lock()
    blocked = true
    let shouldCancel = !stopping && !teardownInProgress && !teardownTimedOut
    stateLock.unlock()
    guard shouldCancel else { return }
    let failure = Self.error(11, "The iOS packet bridge failed (\(code)).", runtimeCode: code)
    Self.recordFailure(stage: "running", failure)
    cancelTunnelWithError(failure)
  }

  private func failAndCleanStart(_ error: Error) {
    finishStart(error)
    stopRuntimeAndFinish {}
  }

  private func stopRuntimeAndFinish(_ completion: @escaping () -> Void) {
    stateLock.lock()
    stopping = true
    if teardownInProgress {
      pendingStopCompletions.append(completion)
      stateLock.unlock()
      return
    }
    if teardownTimedOut {
      stateLock.unlock()
      completion()
      return
    }
    teardownInProgress = true
    let handle = runtime
    let sessionValue = session
    let pendingStart = startCompletion
    startCompletion = nil
    let bridge = packetBridge
    packetBridge = nil
    stateLock.unlock()

    if let pendingStart {
      DispatchQueue.main.async { pendingStart(Self.error(7, "The iOS VPN start was cancelled.")) }
    }
    let stopData: Data? = sessionValue.flatMap { session in
      let stopEnvelope: [String: Any] = [
        "version": 1,
        "operation_id": UUID().uuidString.lowercased(),
        "session": session,
        "command": ["type": "stop"],
      ]
      return try? JSONSerialization.data(withJSONObject: stopEnvelope, options: [.sortedKeys])
    }
    if let handle, let stopData {
      _ = submit(stopData, to: handle)
    }

    let afterBarrier = { [weak self] in
      guard let self else { completion(); return }
      self.lifecycleQueue.async {
        self.stopRuntimeAndFinishAfterBridge(handle: handle, completion: completion)
      }
    }
    if let bridge {
      bridge.stop(completion: afterBarrier)
    } else {
      afterBarrier()
    }
  }

  private func stopRuntimeAndFinishAfterBridge(
    handle: OpaquePointer?,
    completion: @escaping () -> Void
  ) {
    guard let handle else {
      _ = apply(network: nil, remoteAddress: nil)
      stateLock.lock()
      session = nil
      profileID = nil
      sessionJSON.resetBytes(in: 0..<sessionJSON.count)
      sessionJSON.removeAll(keepingCapacity: false)
      endpointAddresses.removeAll()
      endpointPort = nil
      currentNetwork = nil
      currentRemoteAddress = nil
      preferredRemoteAddress = nil
      tunnelSettingsInstalled = false
      protectionActive = false
      blocked = true
      stopping = false
      stateLock.unlock()
      completeTeardown(ownerCompletion: completion)
      return
    }
    pollStop(handle: handle, deadline: Date().addingTimeInterval(30), completion: completion)
  }

  private func pollStop(handle: OpaquePointer, deadline: Date, completion: @escaping () -> Void) {
    let snapshot = runtimeSnapshot(handle: handle)
    if snapshot["phase"] as? String == "stopped" {
      destroyRuntime(handle)
      completeTeardown(ownerCompletion: completion)
      return
    }
    guard Date() < deadline else {
      // Do not destroy a runtime that may still be inside a native callback.
      // Retaining the provider context until the extension exits is safer than
      // creating a callback use-after-free. Normal Stop is expected to finish.
      stateLock.lock()
      teardownTimedOut = true
      stateLock.unlock()
      completeTeardown(ownerCompletion: completion)
      return
    }
    lifecycleQueue.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
      self?.pollStop(handle: handle, deadline: deadline, completion: completion)
    }
  }

  private func destroyRuntime(_ handle: OpaquePointer) {
    stateLock.lock()
    let context = runtimeContext
    runtime = nil
    runtimeContext = nil
    session = nil
    profileID = nil
    sessionJSON.resetBytes(in: 0..<sessionJSON.count)
    sessionJSON.removeAll(keepingCapacity: false)
    endpointAddresses.removeAll()
    endpointPort = nil
    preferredRemoteAddress = nil
    currentRemoteAddress = nil
    currentNetwork = nil
    tunnelSettingsInstalled = false
    protectionActive = false
    blocked = true
    stopping = false
    stateLock.unlock()
    usque_macos_runtime_destroy(handle)
    if let context {
      Unmanaged<PacketTunnelProvider>.fromOpaque(context).release()
    }
  }

  private func completeTeardown(ownerCompletion: @escaping () -> Void) {
    stateLock.lock()
    teardownInProgress = false
    let pending = pendingStopCompletions
    pendingStopCompletions.removeAll(keepingCapacity: false)
    stateLock.unlock()
    ownerCompletion()
    pending.forEach { $0() }
  }

  private func runtimeSnapshot(handle explicitHandle: OpaquePointer? = nil) -> [String: Any] {
    stateLock.lock()
    let handle = explicitHandle ?? runtime
    let protected = protectionActive
    let installed = tunnelSettingsInstalled
    let isBlocked = blocked
    let bridge = packetBridge
    stateLock.unlock()
    guard let handle else {
      return [
        "phase": "stopped",
        "production_capable": false,
        "protection_active": false,
        "network_settings_installed": false,
        "blocked": true,
      ]
    }
    var output = UsqueMacosBuffer(data: nil, len: 0)
    let status = usque_macos_runtime_snapshot(handle, &output)
    guard status == 0, let pointer = output.data, output.len > 0,
      output.len <= Self.maximumControlBytes
    else {
      if output.data != nil { usque_macos_buffer_free(output) }
      return ["phase": "failed", "production_capable": false]
    }
    let data = Data(bytes: pointer, count: output.len)
    usque_macos_buffer_free(output)
    var snapshot = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [
      "phase": "failed",
      "production_capable": false,
    ]
    snapshot["protection_active"] = protected
    snapshot["network_settings_installed"] = installed
    snapshot["blocked"] = isBlocked
    if let bridge {
      snapshot["packet_bridge_metrics"] = bridge.metricsSnapshot()
    }
    // Rust deliberately leaves this false until signed, on-device leak testing.
    snapshot["production_capable"] = false
    return snapshot
  }

  private func submit(_ data: Data, to handle: OpaquePointer) -> (Int32, [String: Any]?) {
    guard data.count > 0, data.count <= Self.maximumControlBytes else { return (-1, nil) }
    var output = UsqueMacosBuffer(data: nil, len: 0)
    let status = data.withUnsafeBytes { bytes -> Int32 in
      guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return -1 }
      return usque_macos_runtime_command(handle, base, bytes.count, &output)
    }
    defer {
      if output.data != nil { usque_macos_buffer_free(output) }
    }
    // A rejected command (nonzero status) still carries {"error_code": ...};
    // callers check the status before trusting any other reply field.
    guard let pointer = output.data, output.len > 0,
      output.len <= Self.maximumControlBytes
    else { return (status, nil) }
    let replyData = Data(bytes: pointer, count: output.len)
    return (status, (try? JSONSerialization.jsonObject(with: replyData)) as? [String: Any])
  }

  private func validateSession(
    _ candidate: [String: Any],
    allowDuringStop: Bool = false
  ) -> Bool {
    stateLock.lock()
    let expected = session
    let isStopping = stopping
    stateLock.unlock()
    guard (!isStopping || allowDuringStop), let expected,
      candidate["session_id"] as? String == expected["session_id"] as? String,
      Self.positiveInteger(candidate["config_revision"]) == Self.positiveInteger(expected["config_revision"]),
      Self.positiveInteger(candidate["network_generation"]) == Self.positiveInteger(expected["network_generation"])
    else {
      return false
    }
    return true
  }

  private func apply(network: IOSNetworkSettings?, remoteAddress: String?) -> Bool {
    let remote: String?
    stateLock.lock()
    if let remoteAddress {
      remote = remoteAddress
    } else {
      remote = currentRemoteAddress ?? preferredRemoteAddress
    }
    stateLock.unlock()
    let settings = network.flatMap { value -> NEPacketTunnelNetworkSettings? in
      guard let remote else { return nil }
      return value.makeNetworkExtensionSettings(remoteAddress: remote)
    }
    if network != nil && settings == nil { return false }
    let request = NetworkSettingsRequest(settings: settings)
    networkSettingsQueue.async { [weak self] in
      guard let self else {
        request.complete(success: false)
        return
      }
      guard self.pendingNetworkSettingsRequests.count < 8 else {
        request.complete(success: false)
        return
      }
      self.pendingNetworkSettingsRequests.append(request)
      self.startNextNetworkSettingsRequest()
    }
    guard request.wait(timeout: Self.callbackTimeout) == .success else {
      // A timed-out non-clear request must not start later and install stale
      // routes. Clear requests remain queued behind any in-flight callback.
      if settings != nil { request.expire() }
      stateLock.lock()
      blocked = true
      let bridge = packetBridge
      let shouldCancel = !stopping
      stateLock.unlock()
      bridge?.blockForwardingImmediately()
      if shouldCancel {
        let failure = Self.error(12, "iOS network settings timed out.")
        Self.recordFailure(stage: "running", failure)
        cancelTunnelWithError(failure)
      }
      return false
    }
    return request.succeeded
  }

  /// Starts at most one setTunnelNetworkSettings call at a time. The next
  /// request is not issued until NetworkExtension completes the current one,
  /// even if its synchronous caller already timed out.
  private func startNextNetworkSettingsRequest() {
    guard !networkSettingsRequestActive else { return }
    while !pendingNetworkSettingsRequests.isEmpty {
      let request = pendingNetworkSettingsRequests.removeFirst()
      guard !request.isExpired else {
        request.complete(success: false)
        continue
      }
      networkSettingsRequestActive = true
      setTunnelNetworkSettings(request.settings) { [weak self] error in
        request.complete(success: error == nil)
        guard let self else { return }
        self.networkSettingsQueue.async {
          self.networkSettingsRequestActive = false
          self.startNextNetworkSettingsRequest()
        }
      }
      return
    }
  }

  private static func validateStartEnvelope(_ data: Data) -> ValidatedStart? {
    guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      Set(root.keys) == Set(["version", "operation_id", "session", "command"]),
      integer(root["version"]) == 1,
      let operationID = root["operation_id"] as? String,
      UUID(uuidString: operationID) != nil,
      let session = root["session"] as? [String: Any],
      Set(session.keys) == Set(["session_id", "config_revision", "network_generation"]),
      let sessionID = session["session_id"] as? String,
      let sessionUUID = UUID(uuidString: sessionID),
      let revision = positiveInteger(session["config_revision"]),
      positiveInteger(session["network_generation"]) != nil,
      let command = root["command"] as? [String: Any],
      Set(command.keys) == Set(["type", "configuration", "credentials"]),
      command["type"] as? String == "start",
      let configuration = command["configuration"] as? [String: Any],
      Set(["profile", "geo_cache_dir"]).isSubset(of: Set(configuration.keys)),
      Set(configuration.keys).isSubset(of: Set(["profile", "geo_cache_dir", "policy_digest"])),
      let profile = configuration["profile"] as? [String: Any],
      let profileID = profile["id"] as? String,
      UUID(uuidString: profileID) != nil,
      let credentials = command["credentials"] as? [String: Any],
      Set(["warp_identity"]).isSubset(of: Set(credentials.keys)),
      Set(credentials.keys).isSubset(of: Set(["warp_identity", "chain"])),
      let warpIdentity = credentials["warp_identity"] as? String,
      !warpIdentity.isEmpty,
      warpIdentity.utf8.count <= 32 * 1024,
      validWarpIdentity(warpIdentity),
      isNull(credentials["chain"]),
      isNull(profile["chain_exit"]),
      let vpnGate = profile["vpn_gate"] as? [String: Any],
      let endpoint = profile["endpoint"] as? [String: Any],
      endpoint["selection"] as? String == "custom",
      isNull(endpoint["preset_region"]),
      let rawIPv4 = endpoint["ipv4"] as? String,
      let ipv4 = canonicalIPAddress(rawIPv4),
      isIPv4(ipv4),
      let rawIPv6 = endpoint["ipv6"] as? String,
      let ipv6 = canonicalIPAddress(rawIPv6),
      isIPv6(ipv6),
      let port = positiveInteger(endpoint["port"]), port <= 65_535,
      let ipPolicy = profile["ip_policy"] as? String,
      ["auto", "prefer_ipv4", "prefer_ipv6", "ipv4_only", "ipv6_only"].contains(ipPolicy),
      vpnGate["enabled"] as? Bool == false
    else {
      return nil
    }
    let endpoints = [ipv4, ipv6]
    let preferred = (ipPolicy == "auto" || ipPolicy == "ipv6_only" || ipPolicy == "prefer_ipv6")
      ? ipv6
      : ipv4
    var normalizedSession = session
    normalizedSession["session_id"] = sessionUUID.uuidString.lowercased()
    guard let sessionJSON = try? JSONSerialization.data(withJSONObject: normalizedSession, options: [.sortedKeys]),
      revision > 0
    else {
      return nil
    }
    return ValidatedStart(
      session: normalizedSession,
      profileID: profileID.lowercased(),
      sessionJSON: sessionJSON,
      endpointAddresses: Set(endpoints),
      endpointPort: UInt16(port),
      preferredRemoteAddress: preferred
    )
  }

  private static func validWarpIdentity(_ value: String) -> Bool {
    var data = Data(value.utf8)
    defer { data.resetBytes(in: 0..<data.count) }
    guard !data.isEmpty, data.count <= 32 * 1024 else { return false }
    return data.withUnsafeBytes { raw -> Bool in
      let bytes = raw.bindMemory(to: UInt8.self)
      return usque_macos_validate_warp_identity(bytes.baseAddress, data.count) == 0
    }
  }

  private static func socketAddressTarget(_ value: String) -> IOSSocketTarget? {
    guard value.utf8.count <= 128 else { return nil }
    let host: String
    let portText: String
    if value.first == "[", let close = value.firstIndex(of: "]"),
      value.index(after: close) < value.endIndex,
      value[value.index(after: close)] == ":"
    {
      host = String(value[value.index(after: value.startIndex)..<close])
      portText = String(value[value.index(close, offsetBy: 2)...])
      guard isIPv6(host) else { return nil }
    } else if let colon = value.lastIndex(of: ":") {
      host = String(value[..<colon])
      portText = String(value[value.index(after: colon)...])
      guard isIPv4(host) else { return nil }
    } else {
      return nil
    }
    guard let canonicalHost = canonicalIPAddress(host),
      let port = UInt16(portText), port > 0
    else { return nil }
    return IOSSocketTarget(host: canonicalHost, port: port)
  }

  private static func socketFamilyMatches(
    descriptor: Int32,
    host: String,
    protocolNumber: Int
  ) -> Bool {
    var socketType: Int32 = 0
    var socketTypeLength = socklen_t(MemoryLayout<Int32>.size)
    guard getsockopt(
      descriptor,
      SOL_SOCKET,
      SO_TYPE,
      &socketType,
      &socketTypeLength
    ) == 0 else { return false }
    let expectedType: Int32 = protocolNumber == 6 ? SOCK_STREAM : SOCK_DGRAM
    guard socketType == expectedType else { return false }

    var localAddress = sockaddr_storage()
    var localAddressLength = socklen_t(MemoryLayout<sockaddr_storage>.size)
    let addressStatus = withUnsafeMutablePointer(to: &localAddress) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        getsockname(descriptor, $0, &localAddressLength)
      }
    }
    guard addressStatus == 0 else { return false }
    let expectedFamily: sa_family_t = isIPv4(host) ? sa_family_t(AF_INET) : sa_family_t(AF_INET6)
    return localAddress.ss_family == expectedFamily
  }

  fileprivate static func isIPv4(_ value: String) -> Bool {
    var address = in_addr()
    return value.withCString { inet_pton(AF_INET, $0, &address) == 1 }
  }

  fileprivate static func isIPv6(_ value: String) -> Bool {
    var address = in6_addr()
    return value.withCString { inet_pton(AF_INET6, $0, &address) == 1 }
  }

  fileprivate static func canonicalIPAddress(_ value: String) -> String? {
    var ipv4 = in_addr()
    if value.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 {
      var output = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
      guard inet_ntop(AF_INET, &ipv4, &output, socklen_t(output.count)) != nil else {
        return nil
      }
      return String(cString: output)
    }
    var ipv6 = in6_addr()
    if value.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1 {
      var output = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
      guard inet_ntop(AF_INET6, &ipv6, &output, socklen_t(output.count)) != nil else {
        return nil
      }
      return String(cString: output)
    }
    return nil
  }

  private static func isNull(_ value: Any?) -> Bool {
    value == nil || value is NSNull
  }

  private static func integer(_ value: Any?) -> Int? {
    guard let number = value as? NSNumber,
      CFGetTypeID(number) != CFBooleanGetTypeID(),
      number.doubleValue.isFinite,
      number.doubleValue.rounded() == number.doubleValue
    else { return nil }
    return number.intValue
  }

  fileprivate static func positiveInteger(_ value: Any?) -> UInt64? {
    guard let number = value as? NSNumber,
      CFGetTypeID(number) != CFBooleanGetTypeID(),
      number.doubleValue.isFinite,
      number.doubleValue >= 1,
      number.doubleValue.rounded() == number.doubleValue,
      number.doubleValue < Double(UInt64.max)
    else { return nil }
    return number.uint64Value
  }

  private static func error(_ code: Int, _ message: String, runtimeCode: Any? = nil) -> Error {
    var userInfo: [String: Any] = [NSLocalizedDescriptionKey: message]
    if let slug = diagnosticSlug(runtimeCode) {
      userInfo[runtimeErrorCodeKey] = slug
      userInfo[NSLocalizedDescriptionKey] = "\(message) [\(slug)]"
    }
    return NSError(domain: errorDomain, code: code, userInfo: userInfo)
  }

  /// Accepts only short lowercase identifiers such as `transport_failed`;
  /// anything else (addresses, free text) is dropped.
  static func diagnosticSlug(_ value: Any?) -> String? {
    guard let text = value as? String, !text.isEmpty, text.count <= 64,
      text.unicodeScalars.allSatisfy({ scalar in
        (scalar.value >= 0x61 && scalar.value <= 0x7A)
          || (scalar.value >= 0x30 && scalar.value <= 0x39)
          || scalar == "_"
      })
    else { return nil }
    return text
  }

  private static func timestamp() -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.string(from: Date())
  }

  private static func recordOutcome(_ values: [String: Any]) {
    var record = values
    record["at"] = timestamp()
    UserDefaults(suiteName: diagnosticsSuite)?.set(record, forKey: lastOutcomeKey)
  }

  private static func recordFailure(stage: String, _ error: Error) {
    let nsError = error as NSError
    var record: [String: Any] = [
      "outcome": "failed",
      "stage": stage,
      "provider_code": nsError.domain == errorDomain ? nsError.code : -1,
    ]
    if let slug = nsError.userInfo[runtimeErrorCodeKey] as? String {
      record["runtime_error_code"] = slug
    }
    recordOutcome(record)
  }

  private static func recordStop(_ reason: NEProviderStopReason) {
    UserDefaults(suiteName: diagnosticsSuite)?.set(
      ["reason": reason.rawValue, "at": timestamp()] as [String: Any],
      forKey: lastStopKey
    )
  }
}

private struct ValidatedStart {
  let session: [String: Any]
  let profileID: String
  let sessionJSON: Data
  let endpointAddresses: Set<String>
  let endpointPort: UInt16
  let preferredRemoteAddress: String
}

private final class NetworkSettingsRequest {
  let settings: NEPacketTunnelNetworkSettings?
  private let completion = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var result: Bool?
  private var expired = false

  init(settings: NEPacketTunnelNetworkSettings?) {
    self.settings = settings
  }

  var isExpired: Bool {
    lock.lock()
    defer { lock.unlock() }
    return expired
  }

  var succeeded: Bool {
    lock.lock()
    defer { lock.unlock() }
    return result == true
  }

  func wait(timeout: TimeInterval) -> DispatchTimeoutResult {
    completion.wait(timeout: .now() + timeout)
  }

  func expire() {
    lock.lock()
    if result == nil { expired = true }
    lock.unlock()
  }

  func complete(success: Bool) {
    lock.lock()
    guard result == nil else {
      lock.unlock()
      return
    }
    result = success
    lock.unlock()
    completion.signal()
  }
}

private struct IOSSocketTarget {
  let host: String
  let port: UInt16
}

private struct IOSNetworkSettings {
  let ipv4: String
  let ipv6: String
  let dnsServers: [String]
  let mtu: Int
  let requiresFullTunnel: Bool

  init?(json: [String: Any]) {
    guard let rawIPv4 = json["assigned_ipv4"] as? String,
      let ipv4 = PacketTunnelProvider.canonicalIPAddress(rawIPv4),
      let rawIPv6 = json["assigned_ipv6"] as? String,
      let ipv6 = PacketTunnelProvider.canonicalIPAddress(rawIPv6),
      let dns = json["dns_servers"] as? [String],
      !dns.isEmpty, dns.count <= 8,
      let mtu = PacketTunnelProvider.positiveInteger(json["mtu"]),
      (1280...9000).contains(mtu)
    else { return nil }
    guard dns.allSatisfy({ PacketTunnelProvider.isIPv4($0) || PacketTunnelProvider.isIPv6($0) }) else {
      return nil
    }
    let canonicalDNS = dns.compactMap(PacketTunnelProvider.canonicalIPAddress)
    guard canonicalDNS.count == dns.count else { return nil }
    self.ipv4 = ipv4
    self.ipv6 = ipv6
    dnsServers = canonicalDNS
    self.mtu = Int(mtu)
    requiresFullTunnel = json["enforce_routes"] as? Bool == true
  }

  func makeNetworkExtensionSettings(remoteAddress: String) -> NEPacketTunnelNetworkSettings? {
    guard PacketTunnelProvider.isIPv4(remoteAddress) || PacketTunnelProvider.isIPv6(remoteAddress) else {
      return nil
    }
    let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: remoteAddress)
    settings.mtu = NSNumber(value: mtu)

    let ipv4Settings = NEIPv4Settings(addresses: [ipv4], subnetMasks: ["255.255.255.255"])
    ipv4Settings.includedRoutes = [NEIPv4Route.default()]
    ipv4Settings.excludedRoutes = []
    settings.ipv4Settings = ipv4Settings
    let ipv6Settings = NEIPv6Settings(
      addresses: [ipv6],
      networkPrefixLengths: [NSNumber(value: 128)]
    )
    ipv6Settings.includedRoutes = [NEIPv6Route.default()]
    ipv6Settings.excludedRoutes = []
    settings.ipv6Settings = ipv6Settings
    let dns = NEDNSSettings(servers: dnsServers)
    dns.matchDomains = [""]
    dns.matchDomainsNoSearch = true
    settings.dnsSettings = dns
    return settings
  }
}

private enum IOSSharedIdentityKeychain {
  private static let service = "io.github.georgexie2333.usque.warp-identities"
  private static let suffix = ".io.github.georgexie2333.usque.shared"

  private static func baseQuery(profileID: String) -> [String: Any]? {
    guard let group = UsqueSharedKeychainGroup.resolve(),
      group.hasSuffix(suffix),
      UUID(uuidString: profileID) != nil
    else { return nil }
    return [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: profileID.lowercased(),
      kSecAttrAccessGroup as String: group,
    ]
  }

  static func replace(profileID: String, previous: Data, next: Data) -> Bool {
    guard !previous.isEmpty, !next.isEmpty, previous.count <= 32 * 1024, next.count <= 32 * 1024,
      let query = baseQuery(profileID: profileID)
    else { return false }
    var search = query
    search[kSecReturnData as String] = kCFBooleanTrue
    search[kSecMatchLimit as String] = kSecMatchLimitOne
    var existing: CFTypeRef?
    guard SecItemCopyMatching(search as CFDictionary, &existing) == errSecSuccess,
      let stored = existing as? Data,
      constantTimeEqual(stored, previous)
    else { return false }
    let status = SecItemUpdate(
      query as CFDictionary,
      [kSecValueData as String: next] as CFDictionary
    )
    return status == errSecSuccess
  }

  private static func constantTimeEqual(_ left: Data, _ right: Data) -> Bool {
    guard left.count == right.count else { return false }
    var difference: UInt8 = 0
    for index in left.indices { difference |= left[index] ^ right[index] }
    return difference == 0
  }
}

private func iosCredentialCallback(
  _ context: UnsafeMutableRawPointer?,
  _ bytes: UnsafePointer<UInt8>?,
  _ count: Int,
  _ response: UnsafeMutablePointer<UInt8>?,
  _ responseCapacity: Int,
  _ responseLength: UnsafeMutablePointer<Int>?
) -> Int32 {
  guard let context, let bytes, count > 0, count <= 2 * 1024 * 1024,
    let response, responseCapacity > 0, let responseLength
  else { return -1 }
  var request = Data(bytes: bytes, count: count)
  defer { request.resetBytes(in: 0..<request.count) }
  let provider = Unmanaged<PacketTunnelProvider>.fromOpaque(context).takeUnretainedValue()
  guard let reply = provider.handleCredentialRequest(request),
    !reply.isEmpty, reply.count <= responseCapacity
  else { return -1 }
  reply.withUnsafeBytes { buffer in
    guard let source = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
    response.update(from: source, count: reply.count)
  }
  responseLength.pointee = reply.count
  return 0
}

private func iosPlatformCallback(
  _ context: UnsafeMutableRawPointer?,
  _ bytes: UnsafePointer<UInt8>?,
  _ count: Int
) -> Int32 {
  guard let context, let bytes, count > 0, count <= 16 * 1024 else { return -1 }
  let provider = Unmanaged<PacketTunnelProvider>.fromOpaque(context).takeUnretainedValue()
  return provider.handlePlatformRequest(Data(bytes: bytes, count: count))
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
}
