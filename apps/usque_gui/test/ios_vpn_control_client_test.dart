import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:usque/services/ios_vpn_control_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('io.github.georgexie2333.usque/ios_vpn');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final startEnvelopeJson = jsonEncode({
    'version': 1,
    'operation_id': '00000000-0000-4000-8000-000000000001',
    'session': {
      'session_id': '00000000-0000-4000-8000-000000000002',
      'config_revision': 1,
      'network_generation': 1,
    },
    'command': {'type': 'start'},
  });

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'forwards one-shot Start JSON without claiming tunnel readiness',
    () async {
      final methods = <String>[];
      Object? startArguments;
      messenger.setMockMethodCallHandler(channel, (call) async {
        methods.add(call.method);
        if (call.method == 'start') startArguments = call.arguments;
        return <String, Object>{
          'configured': true,
          'enabled': true,
          'status': call.method == 'status' ? 'disconnected' : 'connecting',
          'request_accepted': call.method == 'start' || call.method == 'stop',
          'data_plane_ready': false,
          'readiness_reason': 'ios_runtime_unverified',
        };
      });

      final client = IOSVPNControlClient();
      final status = await client.status();
      final prepared = await client.prepare();
      final started = await client.start(envelopeJson: startEnvelopeJson);
      final stopped = await client.stop();

      expect(status.status, 'disconnected');
      expect(prepared.configured, isTrue);
      expect(started.requestAccepted, isTrue);
      expect(started.dataPlaneReady, isFalse);
      expect(started.readinessReason, 'ios_runtime_unverified');
      expect(stopped.requestAccepted, isTrue);
      expect(methods, ['status', 'prepare', 'start', 'stop']);
      expect(startArguments, {'start_envelope_json': startEnvelopeJson});
    },
  );

  test('rejects incomplete iOS VPN status maps', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      return <String, Object>{
        'configured': true,
        'enabled': true,
        'status': 'disconnected',
        'request_accepted': false,
      };
    });

    await expectLater(IOSVPNControlClient().status(), throwsFormatException);
  });

  test(
    'rejects invalid Start JSON before calling the native channel',
    () async {
      var called = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        called = true;
        return <String, Object>{
          'configured': true,
          'enabled': true,
          'status': 'disconnected',
          'request_accepted': false,
          'data_plane_ready': false,
          'readiness_reason': 'ios_runtime_unverified',
        };
      });

      expect(
        () => IOSVPNControlClient().start(envelopeJson: '{"version":1}'),
        throwsFormatException,
      );
      expect(called, isFalse);
    },
  );

  test('rejects data-plane readiness unless the tunnel is connected', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      return <String, Object?>{
        'configured': true,
        'enabled': true,
        'status': 'connecting',
        'request_accepted': true,
        'data_plane_ready': true,
        'readiness_reason': null,
      };
    });

    await expectLater(IOSVPNControlClient().status(), throwsFormatException);
  });

  test(
    'accepts data-plane readiness only with a consistent connected state',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        return <String, Object?>{
          'configured': true,
          'enabled': true,
          'status': 'connected',
          'request_accepted': true,
          'data_plane_ready': true,
          'readiness_reason': null,
          'provider_snapshot': {
            'phase': 'connected',
            'production_capable': true,
            'protection_active': true,
            'network_settings_installed': true,
            'blocked': false,
            'packet_bridge_metrics': {
              'invalid_packet_drops': 0,
              'outbound_backpressure_drops': 3,
              'inbound_write_failures': 0,
              'flow_to_rust_queued_packets': 17,
              'flow_to_rust_queued_bytes': 2048,
              'rust_to_flow_written_packets': 16,
              'rust_to_flow_written_bytes': 1900,
            },
          },
        };
      });

      final status = await IOSVPNControlClient().status();

      expect(status.status, 'connected');
      expect(status.dataPlaneReady, isTrue);
      expect(status.packetBridgeMetrics?['outbound_backpressure_drops'], 3);
      expect(status.packetBridgeMetrics?['flow_to_rust_queued_packets'], 17);
      expect(status.packetBridgeMetrics?['flow_to_rust_queued_bytes'], 2048);
      expect(status.packetBridgeMetrics?['rust_to_flow_written_packets'], 16);
      expect(status.packetBridgeMetrics?['rust_to_flow_written_bytes'], 1900);
    },
  );

  test('rejects malformed packet bridge metrics', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      return <String, Object?>{
        'configured': true,
        'enabled': true,
        'status': 'connected',
        'request_accepted': true,
        'data_plane_ready': false,
        'readiness_reason': 'ios_runtime_unverified',
        'provider_snapshot': {
          'phase': 'connected',
          'production_capable': false,
          'protection_active': true,
          'network_settings_installed': true,
          'blocked': false,
          'packet_bridge_metrics': {'outbound_backpressure_drops': -1},
        },
      };
    });

    await expectLater(IOSVPNControlClient().status(), throwsFormatException);
  });
}
