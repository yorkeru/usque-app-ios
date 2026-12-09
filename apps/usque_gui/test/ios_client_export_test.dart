import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:usque/core/usque_theme.dart';
import 'package:usque/models/app_models.dart';
import 'package:usque/services/ios_client_export.dart';
import 'package:usque/widgets/ios_export_panel.dart';

const _channel = MethodChannel('test/ios_client_export');
const _secretLookalike = 'MHcCAQEEIPRIVATEKEYMATERIAL==';

class _FakeExporter implements IosClientExport {
  _FakeExporter({this.identityReady = true});

  bool identityReady;
  final List<String> calls = <String>[];
  Object? exportError;
  bool registerFails = false;

  @override
  Future<IosExportAvailability> availability() async => IosExportAvailability(
    vpnAvailable: false,
    identityReady: identityReady,
    profileId: UsqueProfile.defaultProfileId,
  );

  @override
  Future<IosExportResult> exportClient(
    IosClientExportKind kind,
    IosExportAction action,
  ) async {
    calls.add('${kind.wireName}:${action.wireName}');
    if (exportError case final error?) throw error;
    return action == IosExportAction.copy
        ? IosExportResult.copied
        : IosExportResult.shared;
  }

  @override
  Future<IosExportResult> exportWireguard({bool followProfile = true}) async {
    calls.add('wireguard:$followProfile');
    return IosExportResult.shared;
  }

  @override
  Future<void> registerIdentity({
    required String profileId,
    required String locale,
  }) async {
    calls.add('register:$profileId');
    if (registerFails) {
      throw PlatformException(code: 'IDENTITY_REGISTRATION_FAILED');
    }
    identityReady = true;
  }
}

Widget _host(Widget child) => MaterialApp(
  theme: UsqueTheme.light(),
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('IosClientExport channel contract', () {
    late List<MethodCall> calls;
    Object? Function(MethodCall call)? reply;

    setUp(() {
      calls = <MethodCall>[];
      reply = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, (call) async {
            calls.add(call);
            return reply?.call(call);
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, null);
    });

    test('client exports send only the kind and the action', () async {
      reply = (_) => 'copied';
      const exporter = IosClientExport(channel: _channel);
      final result = await exporter.exportClient(
        IosClientExportKind.shadowrocket,
        IosExportAction.copy,
      );
      expect(result, IosExportResult.copied);
      expect(calls.single.method, 'exportClientConfig');
      expect(calls.single.arguments, <String, Object?>{
        'kind': 'shadowrocket',
        'action': 'copy',
      });
    });

    test('stash, hiddify and dismissed shares map to stable results', () async {
      const exporter = IosClientExport(channel: _channel);
      reply = (_) => 'shared';
      expect(
        await exporter.exportClient(
          IosClientExportKind.stash,
          IosExportAction.share,
        ),
        IosExportResult.shared,
      );
      reply = (_) => null;
      expect(
        await exporter.exportClient(
          IosClientExportKind.hiddify,
          IosExportAction.share,
        ),
        IosExportResult.dismissed,
      );
      expect(calls.map((call) => (call.arguments as Map)['kind']), [
        'stash',
        'hiddify',
      ]);
    });

    test('WireGuard export follows the profile by default', () async {
      reply = (_) => 'shared';
      const exporter = IosClientExport(channel: _channel);
      expect(await exporter.exportWireguard(), IosExportResult.shared);
      expect(calls.single.method, 'exportWarpWireguardConfig');
      expect(calls.single.arguments, <String, Object?>{'follow_profile': true});
    });

    test('availability reads flags only and ignores anything else', () async {
      reply = (_) => <String, Object?>{
        'vpn_available': false,
        'identity_ready': true,
        'profile_id': UsqueProfile.defaultProfileId,
        'private_key': _secretLookalike,
      };
      const exporter = IosClientExport(channel: _channel);
      final availability = await exporter.availability();
      expect(availability.vpnAvailable, isFalse);
      expect(availability.identityReady, isTrue);
      expect(availability.profileId, UsqueProfile.defaultProfileId);
    });

    test('registration sends the accepted-terms Consumer request', () async {
      const exporter = IosClientExport(channel: _channel);
      await exporter.registerIdentity(
        profileId: UsqueProfile.defaultProfileId,
        locale: 'zh-CN',
      );
      expect(calls.single.method, 'provisionIdentity');
      expect(calls.single.arguments, <String, Object?>{
        'profile_id': UsqueProfile.defaultProfileId,
        'method': 'register',
        'terms_accepted': true,
        'locale': 'zh-CN',
      });
    });
  });

  group('settings carried by exports', () {
    test('only WARP WireGuard ports carry over from the MASQUE port', () {
      for (final port in [500, 1701, 2408, 4500]) {
        expect(wireguardPortForMasquePort(port), port);
      }
      for (final port in [443, 4443, 8443, 8095, 0]) {
        expect(wireguardPortForMasquePort(port), isNull);
      }
    });

    test('MASQUE summary follows endpoint, SNI, MTU, DNS and transport', () {
      final profile = UsqueProfile.defaultProfile().copyWith(
        endpointPort: 8443,
        sni: 'example.com',
        mtu: 1400,
        transport: TransportPolicy.http2,
        ipPolicy: IpPolicy.preferIpv6,
      );
      final summary = IosExportSummary.masque(profile);
      expect(summary, contains('[${profile.endpointIpv6}]:8443'));
      expect(summary, contains('SNI example.com'));
      expect(summary, contains('MTU 1400'));
      expect(summary, contains('HTTP/2'));
      expect(summary, contains(profile.dnsIpv6));
    });

    test(
      'WireGuard summary keeps 2408 for 443 and drops IPv6 for IPv4 only',
      () {
        final profile = UsqueProfile.defaultProfile().copyWith(
          endpointPort: 443,
          mtu: 9000,
          ipPolicy: IpPolicy.ipv4Only,
        );
        final summary = IosExportSummary.wireguard(profile);
        expect(summary, contains(':2408'));
        expect(summary, contains('MTU 1500'));
        expect(summary, isNot(contains(profile.dnsIpv6)));
        expect(summary, contains('IPv4'));
        expect(summary, isNot(contains('IPv6')));
      },
    );

    test('both languages explain what WireGuard ignores', () {
      for (final chinese in [false, true]) {
        final text = IosExportText(chinese: chinese).wireguardIgnored;
        expect(text, contains('SNI'));
        expect(text, contains('HTTP/3'));
        expect(text, contains('MASQUE'));
      }
    });
  });

  group('IosExportPanel', () {
    testWidgets('copy runs natively and confirms without showing the value', (
      tester,
    ) async {
      final exporter = _FakeExporter();
      await tester.pumpWidget(
        _host(
          IosExportPanel(
            chinese: false,
            profile: UsqueProfile.defaultProfile(),
            vpnUnavailable: true,
            exporter: exporter,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('ios-export-vpn-unavailable')),
        findsOne,
      );

      final copy = find.byKey(const ValueKey('ios-export-shadowrocket-copy'));
      await tester.ensureVisible(copy);
      await tester.tap(copy);
      await tester.pumpAndSettle();
      expect(exporter.calls, ['shadowrocket:copy']);
      expect(find.text('Copied. It expires in 5 minutes.'), findsOneWidget);
    });

    testWidgets('native errors show a fixed message, never their text', (
      tester,
    ) async {
      final exporter = _FakeExporter()
        ..exportError = PlatformException(
          code: 'EXPORT_FAILED',
          message: 'boom $_secretLookalike',
        );
      await tester.pumpWidget(
        _host(
          IosExportPanel(
            chinese: true,
            profile: UsqueProfile.defaultProfile(),
            exporter: exporter,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final share = find.byKey(const ValueKey('ios-export-stash-share'));
      await tester.ensureVisible(share);
      await tester.tap(share);
      await tester.pumpAndSettle();
      expect(find.text('导出失败，请检查设置和网络后重试。'), findsOneWidget);
      expect(find.textContaining(_secretLookalike), findsNothing);
      expect(find.textContaining('boom'), findsNothing);
    });

    testWidgets(
      'a missing identity offers registration before MASQUE exports',
      (tester) async {
        final exporter = _FakeExporter(identityReady: false);
        await tester.pumpWidget(
          _host(
            IosExportPanel(
              chinese: false,
              profile: UsqueProfile.defaultProfile(),
              exporter: exporter,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final copy = tester.widget<OutlinedButton>(
          find.byKey(const ValueKey('ios-export-hiddify-copy')),
        );
        expect(copy.onPressed, isNull);

        final register = find.byKey(const ValueKey('ios-export-register'));
        await tester.ensureVisible(register);
        await tester.tap(register);
        await tester.pumpAndSettle();
        expect(exporter.calls, ['register:${UsqueProfile.defaultProfileId}']);
        expect(find.byKey(const ValueKey('ios-export-register')), findsNothing);
        expect(
          tester
              .widget<OutlinedButton>(
                find.byKey(const ValueKey('ios-export-hiddify-copy')),
              )
              .onPressed,
          isNotNull,
        );
      },
    );

    testWidgets('WireGuard export confirms what does not apply first', (
      tester,
    ) async {
      final exporter = _FakeExporter();
      await tester.pumpWidget(
        _host(
          IosExportPanel(
            chinese: false,
            profile: UsqueProfile.defaultProfile(),
            exporter: exporter,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final button = find.byKey(const ValueKey('ios-export-wireguard-profile'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.textContaining('Not supported by WireGuard'), findsWidgets);
      await tester.tap(
        find.widgetWithText(FilledButton, 'Generate and share .conf'),
      );
      await tester.pumpAndSettle();
      expect(exporter.calls, ['wireguard:true']);
    });
  });
}
