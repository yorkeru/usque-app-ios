#!/usr/bin/env python3
"""Guard iOS control wiring, Packet Tunnel runtime, and conservative readiness."""

from __future__ import annotations

import plistlib
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
IOS = ROOT / "apps/usque_gui/ios"


def require(condition: bool, message: str) -> None:
    if not condition:
        raise SystemExit(f"iOS source contract failed: {message}")


def pbx_object_body(project: str, object_id: str) -> str | None:
    """Return one balanced PBX object body, ignoring braces in strings/comments."""
    match = re.search(
        rf"(?m)^\s*{re.escape(object_id)}(?:\s*/\*.*?\*/)?\s*=\s*\{{",
        project,
    )
    if match is None:
        return None

    depth = 1
    quoted = escaped = line_comment = block_comment = False
    index = match.end()
    while index < len(project):
        char = project[index]
        following = project[index + 1] if index + 1 < len(project) else ""
        if line_comment:
            if char == "\n":
                line_comment = False
        elif block_comment:
            if char == "*" and following == "/":
                block_comment = False
                index += 1
        elif quoted:
            if escaped:
                escaped = False
            elif char == "\\":
                escaped = True
            elif char == '"':
                quoted = False
        elif char == '"':
            quoted = True
        elif char == "/" and following == "/":
            line_comment = True
            index += 1
        elif char == "/" and following == "*":
            block_comment = True
            index += 1
        elif char == "{":
            depth += 1
        elif char == "}":
            depth -= 1
            if depth == 0:
                return project[match.end() : index]
        index += 1
    return None


def xcode_source_assignments(project: str) -> dict[str, set[str]]:
    """Resolve PBX target -> Sources phase -> build file -> source path."""
    native_targets = project.split("/* Begin PBXNativeTarget section */", 1)[1].split(
        "/* End PBXNativeTarget section */", 1
    )[0]
    assignments: dict[str, set[str]] = {}
    for target_id in re.findall(
        r"(?m)^\s*([A-F0-9]{24})(?:\s*/\*.*?\*/)?\s*=\s*\{", native_targets
    ):
        target = pbx_object_body(native_targets, target_id)
        if target is None:
            continue
        name_match = re.search(r"\bname\s*=\s*([^;]+);", target)
        if name_match is None:
            continue
        name = name_match.group(1).strip().strip('"')
        phases = re.search(r"\bbuildPhases\s*=\s*\((.*?)\);", target, re.S)
        if phases is None:
            continue
        sources: set[str] = set()
        for phase_id in re.findall(r"\b[A-F0-9]{24}\b", phases.group(1)):
            phase = pbx_object_body(project, phase_id)
            if phase is None or "isa = PBXSourcesBuildPhase;" not in phase:
                continue
            files = re.search(r"\bfiles\s*=\s*\((.*?)\);", phase, re.S)
            if files is None:
                continue
            for build_file_id in re.findall(r"\b[A-F0-9]{24}\b", files.group(1)):
                build_file = pbx_object_body(project, build_file_id)
                if build_file is None:
                    continue
                file_ref = re.search(
                    r"\bfileRef\s*=\s*([A-F0-9]{24})(?:\s*/\*.*?\*/)?\s*;",
                    build_file,
                )
                if file_ref is None:
                    continue
                reference = pbx_object_body(project, file_ref.group(1))
                if reference is None:
                    continue
                path = re.search(r"\b(?:path|name)\s*=\s*(?:\"([^\"]+)\"|([^;]+));", reference)
                if path is not None:
                    sources.add((path.group(1) or path.group(2)).strip())
        assignments[name] = sources
    return assignments


def main() -> int:
    app_delegate = (IOS / "Runner/AppDelegate.swift").read_text()
    control = (IOS / "Runner/IOSVPNControlPlane.swift").read_text()
    engine = (IOS / "Runner/IOSEngineControlPlane.swift").read_text()
    runner_bridge = (IOS / "Runner/Runner-Bridging-Header.h").read_text()
    dart_control = (ROOT / "apps/usque_gui/lib/services/ios_vpn_control_client.dart").read_text()
    provider = (IOS / "PacketTunnel/PacketTunnelProvider.swift").read_text()
    bridge = (IOS / "PacketTunnel/RustPacketFlowBridge.swift").read_text()
    profile_adapter = (ROOT / "crates/usque-macos-runtime/src/ios_profile.rs").read_text()
    runtime_ffi = (ROOT / "crates/usque-macos-runtime/src/ffi.rs").read_text()
    runtime_controller = (ROOT / "crates/usque-macos-runtime/src/controller.rs").read_text()
    runtime_protocol = (ROOT / "crates/usque-macos-runtime/src/protocol.rs").read_text()
    transport_netstack = (ROOT / "crates/usque-transport/src/netstack.rs").read_text()
    runtime_header = (ROOT / "crates/usque-macos-runtime/include/usque_macos_runtime.h").read_text()
    packet_bridge_header = (IOS / "PacketTunnel/PacketTunnel-Bridging-Header.h").read_text()
    project = (IOS / "Runner.xcodeproj/project.pbxproj").read_text()
    app_info = plistlib.loads((IOS / "Runner/Info.plist").read_bytes())
    extension_info = plistlib.loads((IOS / "PacketTunnel/Info.plist").read_bytes())
    docs = (ROOT / "docs/IOS_PORT.md").read_text()
    home_phone = (ROOT / "apps/usque_gui/lib/widgets/home/home_phone.dart").read_text()
    workflow = (ROOT / ".github/workflows/ios.yml").read_text()
    rust_build = (ROOT / "tool/build_ios_rust.sh").read_text()

    require(
        extension_info.get("CFBundleShortVersionString") == "$(FLUTTER_BUILD_NAME)"
        and extension_info.get("CFBundleVersion") == "$(FLUTTER_BUILD_NUMBER)",
        "Packet Tunnel Info.plist must directly use Flutter build version variables for install placeholders",
    )
    for config_id, xcconfig in (
        ("A1000000000000000000000C", "9740EEB21CF90195004384FC"),
        ("A1000000000000000000000D", "7AFA3C8E1D35360C0083082E"),
        ("A1000000000000000000000E", "7AFA3C8E1D35360C0083082E"),
    ):
        config_body = pbx_object_body(project, config_id) or ""
        require(
            re.search(rf"baseConfigurationReference\s*=\s*{xcconfig}\b", config_body) is not None,
            "Packet Tunnel build configurations must inherit Flutter's xcconfig "
            "so FLUTTER_BUILD_NAME and FLUTTER_BUILD_NUMBER expand",
        )
    require(
        "title: 'Usque-ios'" in (ROOT / "apps/usque_gui/lib/app.dart").read_text()
        and app_info.get("CFBundleDisplayName") == "Usque-ios"
        and app_info.get("CFBundleName") == "Usque-ios"
        and extension_info.get("CFBundleDisplayName") == "Usque-ios"
        and 'private static let displayName = "Usque-ios"' in control,
        "iOS app, tunnel extension, and VPN settings must display Usque-ios",
    )
    require(
        "IOSVPNControlPlane.register(with: registrar)" in app_delegate,
        "Flutter must register the iOS VPN control plugin",
    )
    require(
        "IOSEngineControlPlane.register(with: registrar)" in app_delegate,
        "Flutter must register the iOS engine control plugin",
    )
    require(
        '"io.github.georgexie2333.usque/engine"' in engine
        and '"io.github.georgexie2333.usque/engine_events"' in engine,
        "Runner must implement the Flutter engine and event channels",
    )
    for method in (
        'case "getCapabilities"',
        'case "snapshot"',
        'case "exportDiagnostics"',
        'case "connect"',
        'case "retry"',
        'case "initializeIdentity"',
        'case "provisionIdentity"',
        'case "createProfileWithIdentity"',
        'case "upsertProfile"',
        'case "renameProfile"',
        'case "deleteProfile"',
        'case "setActiveProfile"',
    ):
        require(method in engine, f"iOS engine control must implement {method}")
    require(
        "Self.flutterError(" in engine
        and "private static func flutterError(code: String, message: String) -> FlutterError"
        in engine,
        "IOSEngineControlPlane must define its own FlutterError helper",
    )
    require(
        "UIDocumentPickerDelegate" in engine
        and "UIDocumentPickerViewController(forExporting: [url], asCopy: true)" in engine
        and "IOSOnboardingDiagnosticsReport.make(supportContext: context, vpn: vpn)" in engine
        and "IOSVPNDiagnostics.collect" in engine
        and "allowedPhases: Set<String>" in engine
        and "allowedFailureCategories: Set<String>" in engine
        and 'code: "IOS_DIAGNOSTICS_EXPORT_IN_PROGRESS"' in engine
        and 'code: "IOS_DIAGNOSTICS_EXPORT_FAILED"' in engine
        and "func documentPickerWasCancelled" in engine
        and "finishDiagnosticsExport(path: nil)" in engine
        and "try? FileManager.default.removeItem(at: temporaryURL)" in engine
        and '"automatic_upload": false' in engine,
        "iOS diagnostics must export an allowlisted local file and handle repeat, failure, cancel, and cleanup paths",
    )
    require(
        '"vpn": IOSVPNControlPlane.runtimeActivationAllowed' in engine
        and "IOS_RUNTIME_UNVERIFIED" in engine
        and "usque_macos_register_ios_consumer_identity" in engine
        and "usque_macos_validate_warp_identity" in engine,
        "iOS VPN capability may open only through the explicit device-test gate while retaining secure identity onboarding",
    )
    require(
        'Bundle.main.object(forInfoDictionaryKey: "USQUEDeviceTestBuild") as? String == "YES"'
        in control
        and "builtInPlugInsURL" in control
        and 'appendingPathComponent("PacketTunnel.appex", isDirectory: true)' in control
        and 'extensionInfo["CFBundleIdentifier"] as? String == extensionBundleIdentifier' in control
        and 'extensionInfo["USQUEDeviceTestBuild"] as? String == "YES"' in control,
        "Runner must verify its own and the matching embedded Packet Tunnel test markers before activation",
    )
    require(
        "runtimeActivationAllowed else" in engine
        and 'Set(args.keys) == Set(["profile_id"])' in engine
        and "runtimeConfiguration(profile: profile)" in engine
        and "readIdentity(profileID: profileID)" in engine
        and "control.prepare" in engine
        and "control.start(envelopeData: envelope)" in engine
        and "control.stop" in engine
        and "pendingLifecycleOperations" in engine
        and "lifecycleOperationInFlight" in engine
        and "completeLifecycleOperation" in engine,
        "Engine connect/retry must build a native session configuration and use Network Extension lifecycle control",
    )
    require(
        "UserDefaults(suiteName:" in engine
        and "scrubSecrets" in engine
        and "kSecAttrService" in engine
        and "kSecAttrAccessGroup" in engine,
        "profiles must be sanitized in the App Group and identities stored in shared Keychain",
    )
    require(
        all(
            "enum UsqueSharedKeychainGroup" in source
            and "signedAppIdentifierPrefix()" in source
            and "kSecReturnAttributes" in source
            for source in (engine, provider)
        )
        and "UsqueSharedKeychainGroup.resolve()" in engine
        and "UsqueSharedKeychainGroup.resolve()" in provider
        and "IDENTITY_KEYCHAIN_UNAVAILABLE" in engine,
        "Runner and Packet Tunnel must resolve the re-signed Team ID prefix for the shared Keychain group",
    )
    require(
        "usque_macos_runtime.h" in runner_bridge,
        "Runner must import the Rust identity C ABI through its bridging header",
    )
    require(
        "usque_macos_ios_session_configuration_json" in runtime_header
        and "usque_macos_ios_session_configuration_json" in runtime_ffi
        and "session_configuration_with_stage" in runtime_ffi,
        "Runner must call the Rust iOS profile-to-session configuration adapter",
    )
    require(
        "request.session.is_valid()" in runtime_controller
        and "self.network_generation > 0" in runtime_protocol
        and "parse_packet_session(session)" in runtime_ffi,
        "Rust control and packet FFI admission must reject zero network generations",
    )
    require(
        '"custom"' in profile_adapter
        and '"connect_ip"' in profile_adapter
        and '"allow_lan": false' in profile_adapter
        and '"kill_switch": true' in profile_adapter
        and "validate_top_level_keys" in profile_adapter
        and "rejects_automatic_endpoint_and_unsupported_features" in profile_adapter,
        "Rust must strictly reject unsupported iOS profile settings rather than silently downgrade them",
    )
    for method in ('"status"', '"prepare"', '"start"', '"stop"'):
        require(method in control, f"control plugin must implement {method}")
    require(
        "loadAllFromPreferences" in control,
        "manager operations must reload persisted Network Extension preferences",
    )
    require(
        "startVPNTunnel(options:" in control and "stopVPNTunnel()" in control,
        "control plugin must pass a one-time envelope to Network Extension start/stop",
    )
    require(
        'Bundle.main.object(forInfoDictionaryKey: "USQUEDeviceTestBuild") as? String == "YES"'
        in control
        and "guard Self.runtimeActivationAllowed else" in control,
        "the lower-level iOS start channel must require the explicit device-test marker",
    )
    require(
        app_info.get("USQUEDeviceTestBuild") == "NO"
        and extension_info.get("USQUEDeviceTestBuild") == "NO"
        and 'Bundle.main.object(forInfoDictionaryKey: "USQUEDeviceTestBuild") as? String == "YES"'
        in provider
        and "guard Self.deviceTestBuildEnabled else" in provider,
        "normal Runner and Packet Tunnel builds must default closed and the extension must independently enforce test mode",
    )
    require(
        "IOS_FULL_TUNNEL_UNAVAILABLE" in control
        and "#available(iOS 14.0, *)" in control
        and "tunnelProtocol.includeAllNetworks = true" in control
        and "#available(iOS 14.2, *)" in control
        and "tunnelProtocol.enforceRoutes = false" in control,
        "VPN preparation must require Apple's includeAllNetworks full-tunnel mode",
    )
    require(
        'code: "IOS_VPN_STOP_INCOMPLETE"' in control
        and "status == .disconnected || status == .invalid" in control
        and "remainingChecks > 0" in control,
        "VPN stop must fail explicitly unless Network Extension confirms a terminal status",
    )
    require(
        'tunnelProtocol.providerConfiguration = ["config_schema": 1]' in control,
        "providerConfiguration must contain only the non-secret schema marker",
    )
    require(
        'Set(arguments.keys) == Set(["start_envelope_json"])' in control
        and 'arguments["start_envelope_json"] as? String' in control,
        "the control plugin must accept only the bounded one-shot Start JSON",
    )
    require(
        "sendProviderMessage" in control and 'request["type"] as? String == "snapshot"' in provider,
        "status must query the extension runtime snapshot over the provider message channel",
    )
    require(
        '"data_plane_ready": false' in control
        and '"ios_runtime_unverified"' in control
        and 'snapshot["production_capable"] as? Bool == true' in control,
        "the provider must not report readiness without a production-capable runtime snapshot",
    )
    require(
        "required String envelopeJson" in dart_control
        and "start_envelope_json" in dart_control
        and "_maximumStartBytes" in dart_control,
        "Dart Start must require bounded, explicit envelope JSON",
    )
    require(
        "runtimePhase != 'connected'" in dart_control
        and "runtimeProductionCapable != true" in dart_control
        and "runtimeNetworkSettingsInstalled != true" in dart_control
        and "runtimeBlocked != false" in dart_control,
        "Dart readiness must validate the Provider snapshot as well as NE status",
    )

    start_body = provider.split("override func startTunnel", 1)[1].split(
        "override func stopTunnel", 1
    )[0]
    socket_admission = provider.split('case "protect_socket":', 1)[1].split('case "allow":', 1)[0]
    stop_tunnel_body = provider.split("override func stopTunnel", 1)[1].split(
        "/// The containing app uses", 1
    )[0]
    require(
        "usque_macos_runtime_create_with_broker(" in start_body
        and "iosCredentialCallback" in start_body
        and "pollStartup" in start_body,
        "Packet Tunnel start must create the broker-enabled Rust runtime and observe startup",
    )
    require(
        "Self.validateStartEnvelope(payload)" in start_body and "maximumControlBytes" in start_body,
        "the extension must validate and bound one-time Start options",
    )
    require(
        "defer { payload.resetBytes(in: 0..<payload.count) }" in start_body
        and "defer { envelope.resetBytes(in: 0..<envelope.count) }" in start_body
        and "self.submit(envelope, to: handle)" in start_body,
        "the provider must clear its temporary Start envelope after Rust copies it",
    )
    require(
        "validWarpIdentity(warpIdentity)" in provider
        and "usque_macos_validate_warp_identity(bytes.baseAddress, data.count)" in provider
        and "data.resetBytes(in: 0..<data.count)" in provider,
        "Packet Tunnel must independently validate and clear its temporary identity bytes",
    )
    require(
        "!teardownInProgress" in start_body and "!teardownTimedOut" in start_body,
        "a new runtime must not start during or after a timed-out teardown",
    )
    require(
        'Set(root.keys) == Set(["version", "operation_id", "session", "command"])' in provider
        and 'Set(["profile", "geo_cache_dir"]).isSubset' in provider
        and 'let profileID = profile["id"] as? String' in provider
        and 'Set(["warp_identity"]).isSubset' in provider,
        "Start JSON must bind the versioned envelope to a profile and reject unknown secret/config fields",
    )
    require(
        "private func handleCredentialRequest" in provider
        and "IOSSharedIdentityKeychain.replace(" in provider
        and "persist_pin" in provider,
        "credential persistence must use the bounded broker and shared Keychain compare-and-swap",
    )
    shared_service = '"io.github.georgexie2333.usque.warp-identities"'
    require(
        shared_service in engine and shared_service in provider,
        "Runner and Packet Tunnel must use the same Keychain service",
    )
    require(
        "RustPacketFlowBridge(packetFlow: packetFlow)" in provider
        and "bridge.setForwardingEnabled(shouldForward)" in provider,
        "the provider must start packetFlow only after Rust reaches connected and allow is acknowledged",
    )
    require(
        'allowDuringStop: ["block", "clear_dns_routes", "release"].contains(type)' in provider,
        "Stop cleanup callbacks must remain admissible after lifecycle shutdown begins",
    )
    require(
        "bridge?.setForwardingEnabled(false)" in provider
        and "bridge?.setForwardingEnabled(true)" in provider,
        "Rust block/allow callbacks must gate actual packetFlow forwarding",
    )
    require(
        "getsockopt(" in provider and "getsockname(" in provider and "getpeername(" not in provider,
        "socket admission must check descriptor type/family and disclose no peer verification",
    )
    require(
        "packetBridgeDidFail(_ code: String)" in provider and "cancelTunnelWithError" in provider,
        "unexpected packet bridge failures must cancel the tunnel instead of reporting healthy state",
    )
    require(
        "allowedEndpoints.contains(target.host)" in provider
        and "target.port == expectedPort" in provider
        and "canonicalIPAddress" in provider,
        "outer socket admission must be limited to canonical numeric endpoint IPs and port",
    )
    require(
        "let selectedRemote = currentRemoteAddress" in socket_admission
        and "target.host == selectedRemote" in socket_admission
        and "apply(network: network, remoteAddress: target.host)" not in socket_admission,
        "outer endpoint admission must stay pinned to the address used to install full-tunnel routes",
    )
    require(
        'ipPolicy == "auto" || ipPolicy == "ipv6_only" || ipPolicy == "prefer_ipv6"' in provider
        and "IpPolicy::Auto | IpPolicy::PreferIpv6 | IpPolicy::Ipv6Only => (" in transport_netstack,
        "the pinned outer endpoint family must match the Rust transport's preferred family",
    )
    require(
        "stopping = true" in stop_tunnel_body
        and "blocked = true" in stop_tunnel_body
        and "bridge?.blockForwardingImmediately()" in stop_tunnel_body,
        "system Stop must immediately block packet forwarding before queued Rust teardown",
    )
    require(
        "NEIPv4Route.default()" in provider
        and "NEIPv6Route.default()" in provider
        and "ipv4Settings.excludedRoutes = []" in provider
        and "ipv6Settings.excludedRoutes = []" in provider
        and "network.requiresFullTunnel" in provider,
        "network settings must install dual-stack defaults and no endpoint-IP exclusions",
    )
    require(
        "excludedEndpoints" not in provider
        and "NEIPv4Route(destinationAddress:" not in provider
        and "NEIPv6Route(destinationAddress:" not in provider,
        "endpoint transport must rely on iOS VPN-server traffic handling, not broad IP exceptions",
    )
    require(
        "networkSettingsQueue.async" in provider
        and "startNextNetworkSettingsRequest()" in provider
        and "request.expire()" in provider
        and "pendingNetworkSettingsRequests.count < 8" in provider,
        "timed-out settings must not overtake cleanup or accumulate without bound",
    )
    require(
        'let rawIPv4 = endpoint["ipv4"] as? String' in provider
        and 'let rawIPv6 = endpoint["ipv6"] as? String' in provider,
        "network settings must require both IPv4 and IPv6 addresses",
    )

    stop_body = provider.split("private func stopRuntimeAndFinish(", 1)[1].split(
        "private func stopRuntimeAndFinishAfterBridge", 1
    )[0]
    require(
        "_ = submit(stopData, to: handle)" in stop_body
        and "bridge.stop(completion: afterBarrier)" in stop_body
        and stop_body.index("_ = submit(stopData, to: handle)")
        < stop_body.index("bridge.stop(completion: afterBarrier)"),
        "Stop must be submitted before the packet bridge barrier",
    )
    require(
        "if teardownInProgress" in stop_body
        and "pendingStopCompletions.append(completion)" in stop_body
        and "teardownInProgress = true" in stop_body
        and "if teardownTimedOut" in stop_body,
        "only one teardown may own the Rust handle; repeated Stop requests must not poll it twice",
    )
    complete_teardown = provider.split("private func completeTeardown(", 1)[1].split(
        "private func runtimeSnapshot", 1
    )[0]
    require(
        "teardownInProgress = false" in complete_teardown
        and "pendingStopCompletions.removeAll" in complete_teardown
        and "pending.forEach" in complete_teardown,
        "the teardown owner must drain queued Stop completions after the Rust barrier",
    )
    after_bridge = provider.split("private func stopRuntimeAndFinishAfterBridge", 1)[1].split(
        "private func pollStop", 1
    )[0]
    require(
        "pollStop(handle: handle" in after_bridge,
        "runtime destruction must wait for Rust Stop to reach its terminal phase",
    )
    destroy = provider.split("private func destroyRuntime", 1)[1].split(
        "private func runtimeSnapshot", 1
    )[0]
    require(
        "usque_macos_runtime_destroy(handle)" in destroy,
        "the runtime handle must be destroyed only after the stop barrier",
    )

    require(
        "forwardingEnabled = false" in bridge
        and "func setForwardingEnabled(_ enabled: Bool)" in bridge
        and "ioQueue.sync {}" in bridge
        and "DispatchQueue.getSpecific(key: ioQueueKey) == nil" in bridge
        and "func blockForwardingImmediately()" in bridge
        and "guard isActive, forwardingEnabled" in bridge,
        "the packet bridge must serialize forwarding pauses without self-deadlocking on its I/O queue",
    )
    require(
        "maximumPacketBytes = 65_535" in bridge,
        "packet bridge must bound every packet before allocating/copying",
    )
    bridge_metrics = (
        "flow_to_rust_queued_packets",
        "flow_to_rust_queued_bytes",
        "rust_to_flow_written_packets",
        "rust_to_flow_written_bytes",
    )
    require(
        all(
            metric in bridge and metric in control and metric in dart_control
            for metric in bridge_metrics
        )
        and "flowToRustQueuedPackets = Self.saturatingAdd" in bridge
        and "rustToFlowWrittenPackets = Self.saturatingAdd" in bridge
        and "private static func saturatingAdd" in bridge,
        "packet bridge success counters must be bounded and flow through Provider and Dart allowlists",
    )
    require(
        "packetProtocol(packet) != nil" in bridge,
        "outbound packets must pass IP family and length validation",
    )
    require(
        "outboundBackpressureDrops += 1" in bridge
        and 'reportFailure("runtime_session_unavailable")' in bridge
        and 'reportFailure("packet_flow_write_failed")' in bridge,
        "packet-flow backpressure must be visible and unexpected runtime/write errors must fail closed",
    )
    require(
        "buffer.len <= Self.maximumPacketBytes" in bridge,
        "received Rust buffers must be bounded before copying into Data",
    )
    require(
        "packetBytes == packet.count" in bridge and "40 + payloadBytes == packet.count" in bridge,
        "IPv4/IPv6 packet lengths must match their headers",
    )
    require(
        'Set(sessionObject.keys) == Set(["session_id", "config_revision", "network_generation"])'
        in bridge,
        "session JSON must reject unknown or missing fence fields",
    )
    require(
        "session.network_generation > 0" in bridge,
        "packet session fence must have a nonzero network generation",
    )
    require(
        "ioQueue.async" in bridge and "serialization barrier" in bridge,
        "runtime teardown must wait for serialized packet I/O to stop",
    )

    source_assignments = xcode_source_assignments(project)
    require(
        {"IOSVPNControlPlane.swift", "IOSEngineControlPlane.swift"}.issubset(
            source_assignments.get("Runner", set())
        ),
        "Runner target must compile both iOS Flutter control-plane sources",
    )
    require(
        {"PacketTunnelProvider.swift", "RustPacketFlowBridge.swift"}.issubset(
            source_assignments.get("PacketTunnel", set())
        ),
        "PacketTunnel target must compile its provider and Rust packetFlow bridge",
    )
    require(
        not {"PacketTunnelProvider.swift", "RustPacketFlowBridge.swift"}.intersection(
            source_assignments.get("Runner", set())
        ),
        "Packet Tunnel implementation must not be compiled into the Runner app target",
    )

    expected_group = "group.io.github.georgexie2333.usque"
    expected_keychain_suffix = "io.github.georgexie2333.usque.shared"
    expected_capability = "packet-tunnel-provider"
    for entitlement_path in (
        IOS / "Runner/Runner.entitlements",
        IOS / "PacketTunnel/PacketTunnel.entitlements",
    ):
        entitlements = plistlib.loads(entitlement_path.read_bytes())
        require(
            expected_group in entitlements.get("com.apple.security.application-groups", []),
            f"{entitlement_path.relative_to(ROOT)} lacks the shared App Group",
        )
        keychain_groups = entitlements.get("keychain-access-groups", [])
        require(
            any(group.endswith(expected_keychain_suffix) for group in keychain_groups),
            f"{entitlement_path.relative_to(ROOT)} lacks the shared Keychain group",
        )
        require(
            expected_capability
            in entitlements.get("com.apple.developer.networking.networkextension", []),
            f"{entitlement_path.relative_to(ROOT)} lacks Packet Tunnel entitlement",
        )

    for info_path in (IOS / "Runner/Info.plist", IOS / "PacketTunnel/Info.plist"):
        info = plistlib.loads(info_path.read_bytes())
        require(
            info.get("UsqueKeychainAccessGroup")
            == "$(AppIdentifierPrefix)io.github.georgexie2333.usque.shared",
            f"{info_path.relative_to(ROOT)} must resolve the shared Keychain group",
        )
    require(
        "USQUE_RUST_ARCHIVE" in project and "libusque_macos_runtime.a" in project,
        "Runner and Packet Tunnel targets must link the Rust static library",
    )
    require(
        '"-force_load"' not in project,
        "iOS targets must use normal archive extraction to avoid duplicate symbols from unused members",
    )
    require(
        project.count('"USQUE_RUST_ARCHIVE[sdk=iphonesimulator*]" =') == 6
        and not re.search(r"(?m)^\s*[A-Za-z_][A-Za-z0-9_]*\[sdk=[^]]+\]\s*=", project),
        "all simulator SDK-qualified Xcode build setting keys must be quoted",
    )
    require(
        all(
            target in rust_build
            for target in ("aarch64-apple-ios", "aarch64-apple-ios-sim", "x86_64-apple-ios")
        )
        and '"${IOS_RUST_TARGETS:-aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios}"'
        in rust_build,
        "iOS Rust builds must produce device, Apple Silicon simulator, and Intel simulator archives",
    )
    require(
        'lipo -create "$simulator_arm64_archive" "$simulator_x86_64_archive"' in rust_build
        and 'lipo "$simulator_universal_archive" -verify_arch arm64 x86_64' in rust_build,
        "iOS Rust build must create and verify a universal simulator archive",
    )
    require(
        workflow.count("_usque_macos_ios_session_configuration_json") >= 1
        and all(
            symbol in workflow
            for symbol in (
                "_usque_macos_protocol_version",
                "_usque_macos_runtime_create_with_broker",
                "_usque_macos_runtime_command",
                "_usque_macos_runtime_snapshot",
                "_usque_macos_runtime_send_session_packet",
                "_usque_macos_runtime_receive_packet",
                "_usque_macos_runtime_destroy",
                "_usque_macos_register_ios_consumer_identity",
                "_usque_macos_validate_warp_identity",
                "_usque_macos_ios_session_configuration_json",
            )
        )
        and '"$LLVM_NM" -g --defined-only "$archive" > "$SYMBOL_FILE"' in workflow
        and "usque_macos_runtime_create_with_broker(" in provider
        and "usque_ios_runtime_send_session_packet(" in bridge
        and "usque_macos_runtime_send_session_packet(" in packet_bridge_header
        and "usque_macos_runtime_receive_packet(" in packet_bridge_header
        and "usque_macos_ios_session_configuration_json(" in engine
        and "usque_macos_register_ios_consumer_identity(" in engine,
        "iOS CI must verify Rust ABI archive definitions and their direct native call sites",
    )
    require(
        "llvm-tools-preview" in workflow
        and '"$LLVM_NM" -g --defined-only "$archive" > "$SYMBOL_FILE"' in workflow
        and "Verify Packet Tunnel extension bundles are embedded" in workflow
        and "NSExtensionPointIdentifier" in workflow
        and '"$LLVM_NM" --defined-only "$extension/PacketTunnel"' not in workflow
        and '"$LLVM_NM" --defined-only "$app/Runner"' not in workflow
        and "-undefined dynamic_lookup" not in project,
        "iOS CI must verify Rust archives, strict Xcode link resolution, and embedded app/extension bundles",
    )
    require(
        "flutter build ios --simulator --debug --no-pub" in workflow
        and "flutter build ios --release --no-codesign --no-pub --build-number 33" in workflow,
        "iOS CI must use debug mode for simulator builds and release mode for device builds",
    )
    simulator_version_check = "Verify simulator app and Packet Tunnel version metadata"
    simulator_version_check_body = workflow.split(simulator_version_check, 1)[1].split(
        "Run iOS native unit tests on an available simulator", 1
    )[0]
    require(
        simulator_version_check in workflow
        and 'for key in ("CFBundleShortVersionString", "CFBundleVersion"):'
        in simulator_version_check_body
        and "if extension_value != app_value:" in simulator_version_check_body
        and "Simulator Runner and Packet Tunnel version metadata match."
        in simulator_version_check_body,
        "iOS CI must verify app-extension version metadata before simulator installation",
    )
    device_test_ipa_condition = (
        "if: ${{ (github.event_name == 'workflow_dispatch' && inputs.build_test_ipa) "
        "|| (github.event_name == 'push' && startsWith(github.ref, "
        "'refs/heads/release/ios-device-test-')) }}"
    )
    require(
        "build_test_ipa:" in workflow
        and workflow.count(device_test_ipa_condition) == 2
        and 'Set :CFBundleDisplayName "Usque-ios TEST"' in workflow
        and "Payload/Runner.app/PlugIns/PacketTunnel.appex/Info.plist" in workflow
        and 'app.get("USQUEDeviceTestBuild") != "YES"' in workflow
        and 'extension.get("USQUEDeviceTestBuild") != "YES"' in workflow
        and 'app.get("CFBundleDisplayName") != "Usque-ios TEST"' in workflow
        and 'for key in ("CFBundleShortVersionString", "CFBundleVersion"):' in workflow
        and "extension.get(key) != value" in workflow
        and 'for bundle in "$app" "$extension"; do' in workflow
        and '/usr/bin/codesign -dv --verbose=2 "$bundle"' in workflow
        and "Payload/Runner.app/_CodeSignature/" in workflow
        and "Payload/Runner.app/PlugIns/PacketTunnel.appex/_CodeSignature/" in workflow
        and "Usque-ios-device-test-unsigned-ipa" in workflow,
        "the explicit device-test workflow must validate test markers, matching version metadata and unsigned app/extension bundles while allowing nested framework signatures",
    )
    require(
        "app.snapshot.warning" in home_phone
        and "TEST BUILD ONLY:" in home_phone
        and "ios-device-test-warning" in home_phone,
        "the iPhone home card must visibly display the test-only warning from the runtime snapshot",
    )
    require(
        "plutil -lint apps/usque_gui/ios/Runner.xcodeproj/project.pbxproj" in workflow,
        "iOS CI must lint the Xcode OpenStep project before expensive build steps",
    )
    require(
        "Verify resolved Rust linker settings for simulator" in workflow
        and 'expected_suffix="/target/ios/iphonesimulator/release/libusque_macos_runtime.a"'
        in workflow
        and 'lipo "$simulator_archive" -verify_arch arm64 x86_64' in workflow
        and "for arch in arm64 x86_64; do" in workflow
        and '-arch "$arch"' in workflow
        and "USQUE_RUST_ARCHIVE = " in workflow
        and "OTHER_LDFLAGS = " in workflow,
        "iOS CI must verify both simulator architectures select and link matching Rust archives",
    )
    require(
        'PROVISIONING_PROFILE_SPECIFIER = "$(IOS_APP_PROFILE_NAME)";' in project
        and 'PROVISIONING_PROFILE_SPECIFIER = "$(IOS_EXTENSION_PROFILE_NAME)";' in project,
        "manual IPA signing must bind the app and Packet Tunnel to their own provisioning profiles",
    )
    signed_job = workflow.split("  export-ipa:", 1)[1]
    require(
        "bash tool/build_ios_rust.sh" in signed_job
        and signed_job.index("bash tool/build_ios_rust.sh") < signed_job.index("xcodebuild"),
        "the independent signed IPA runner must build Rust archives before Xcode archive/export",
    )

    require(
        "不是已验证可用的 iOS VPN" in docs
        and "getpeername" not in docs
        and "connect` 前" in docs
        and "includeAllNetworks" in docs
        and "直接与 VPN server 通信" in docs
        and "engine_events" in docs
        and "production_capable" in docs,
        "documentation must disclose product gaps and the unverified pre-connect peer limitation",
    )
    print("iOS runtime wiring and conservative readiness contract verified.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
