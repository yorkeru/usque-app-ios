import 'dart:convert';

import 'package:flutter/services.dart';

/// iOS Network Extension control client. Start JSON is supplied once and is
/// forwarded only to startVPNTunnel(options:), never to saved preferences.
class IOSVPNControlClient {
  IOSVPNControlClient({MethodChannel? channel})
    : _channel = channel ?? _defaultChannel;

  static const MethodChannel _defaultChannel = MethodChannel(
    'io.github.georgexie2333.usque/ios_vpn',
  );
  static const int _maximumStartBytes = 2 * 1024 * 1024;

  final MethodChannel _channel;

  Future<IOSVPNControlStatus> status() => _invoke('status');

  /// Saves the Network Extension profile and may prompt for iOS user approval.
  Future<IOSVPNControlStatus> prepare() => _invoke('prepare');

  /// Submits a bounded Start envelope exactly once; acceptance is not readiness.
  Future<IOSVPNControlStatus> start({required String envelopeJson}) {
    final bytes = utf8.encode(envelopeJson);
    if (bytes.isEmpty || bytes.length > _maximumStartBytes) {
      throw const FormatException(
        'iOS VPN start envelope is empty or too large.',
      );
    }
    final decoded = jsonDecode(envelopeJson);
    if (decoded is! Map<String, dynamic> ||
        decoded['version'] != 1 ||
        decoded['command'] is! Map<String, dynamic> ||
        (decoded['command'] as Map<String, dynamic>)['type'] != 'start') {
      throw const FormatException(
        'iOS VPN start envelope is not a Start request.',
      );
    }
    return _invoke('start', arguments: {'start_envelope_json': envelopeJson});
  }

  Future<IOSVPNControlStatus> stop() => _invoke('stop');

  Future<IOSVPNControlStatus> _invoke(
    String method, {
    Object? arguments,
  }) async {
    final value = await _channel.invokeMapMethod<Object?, Object?>(
      method,
      arguments,
    );
    if (value == null) {
      throw const FormatException('iOS VPN control returned no status map.');
    }
    return IOSVPNControlStatus.fromMap(value);
  }
}

class IOSVPNControlStatus {
  const IOSVPNControlStatus({
    required this.configured,
    required this.enabled,
    required this.status,
    required this.requestAccepted,
    required this.dataPlaneReady,
    this.readinessReason,
    this.runtimePhase,
    this.runtimeProductionCapable,
    this.runtimeProtectionActive,
    this.runtimeNetworkSettingsInstalled,
    this.runtimeBlocked,
    this.packetBridgeMetrics,
  });

  final bool configured;
  final bool enabled;
  final String status;
  final bool requestAccepted;

  /// True only when the extension reports a verified, operational data plane.
  final bool dataPlaneReady;
  final String? readinessReason;
  final String? runtimePhase;
  final bool? runtimeProductionCapable;
  final bool? runtimeProtectionActive;
  final bool? runtimeNetworkSettingsInstalled;
  final bool? runtimeBlocked;
  final Map<String, int>? packetBridgeMetrics;

  factory IOSVPNControlStatus.fromMap(Map<Object?, Object?> map) {
    const booleanFields = [
      'configured',
      'enabled',
      'request_accepted',
      'data_plane_ready',
    ];
    for (final field in booleanFields) {
      if (map[field] is! bool) {
        throw FormatException(
          'iOS VPN control field $field is missing or invalid.',
        );
      }
    }

    final status = map['status'];
    const validStatuses = {
      'invalid',
      'disconnected',
      'connecting',
      'connected',
      'reasserting',
      'disconnecting',
      'unknown',
    };
    if (status is! String || !validStatuses.contains(status)) {
      throw const FormatException('iOS VPN control status is missing.');
    }
    final readinessReason = map['readiness_reason'];
    if (readinessReason != null && readinessReason is! String) {
      throw const FormatException('iOS VPN readiness reason is invalid.');
    }
    final providerSnapshot = map['provider_snapshot'];
    String? runtimePhase;
    bool? runtimeProductionCapable;
    bool? runtimeProtectionActive;
    bool? runtimeNetworkSettingsInstalled;
    bool? runtimeBlocked;
    Map<String, int>? packetBridgeMetrics;
    if (providerSnapshot != null) {
      if (providerSnapshot is! Map<Object?, Object?> ||
          providerSnapshot['phase'] is! String ||
          providerSnapshot['production_capable'] is! bool ||
          providerSnapshot['protection_active'] is! bool ||
          providerSnapshot['network_settings_installed'] is! bool ||
          providerSnapshot['blocked'] is! bool) {
        throw const FormatException('iOS VPN provider snapshot is invalid.');
      }
      runtimePhase = providerSnapshot['phase'] as String;
      runtimeProductionCapable = providerSnapshot['production_capable'] as bool;
      runtimeProtectionActive = providerSnapshot['protection_active'] as bool;
      runtimeNetworkSettingsInstalled =
          providerSnapshot['network_settings_installed'] as bool;
      runtimeBlocked = providerSnapshot['blocked'] as bool;
      final rawMetrics = providerSnapshot['packet_bridge_metrics'];
      if (rawMetrics != null) {
        const metricNames = {
          'invalid_packet_drops',
          'outbound_backpressure_drops',
          'inbound_write_failures',
          'flow_to_rust_queued_packets',
          'flow_to_rust_queued_bytes',
          'rust_to_flow_written_packets',
          'rust_to_flow_written_bytes',
        };
        if (rawMetrics is! Map<Object?, Object?> ||
            rawMetrics.keys.toSet().difference(metricNames).isNotEmpty ||
            rawMetrics.keys.any((key) => key is! String) ||
            rawMetrics.values.any((value) => value is! int || value < 0)) {
          throw const FormatException(
            'iOS packet bridge metrics are invalid.',
          );
        }
        packetBridgeMetrics = {
          for (final entry in rawMetrics.entries)
            entry.key as String: entry.value as int,
        };
      }
    }
    final dataPlaneReady = map['data_plane_ready'] as bool;
    if (dataPlaneReady &&
        (status != 'connected' ||
            map['configured'] != true ||
            map['enabled'] != true ||
            readinessReason != null ||
            runtimePhase != 'connected' ||
            runtimeProductionCapable != true ||
            runtimeProtectionActive != true ||
            runtimeNetworkSettingsInstalled != true ||
            runtimeBlocked != false)) {
      throw const FormatException('iOS VPN readiness state is inconsistent.');
    }
    return IOSVPNControlStatus(
      configured: map['configured'] as bool,
      enabled: map['enabled'] as bool,
      status: status,
      requestAccepted: map['request_accepted'] as bool,
      dataPlaneReady: dataPlaneReady,
      readinessReason: readinessReason is String ? readinessReason : null,
      runtimePhase: runtimePhase,
      runtimeProductionCapable: runtimeProductionCapable,
      runtimeProtectionActive: runtimeProtectionActive,
      runtimeNetworkSettingsInstalled: runtimeNetworkSettingsInstalled,
      runtimeBlocked: runtimeBlocked,
      packetBridgeMetrics: packetBridgeMetrics,
    );
  }
}
