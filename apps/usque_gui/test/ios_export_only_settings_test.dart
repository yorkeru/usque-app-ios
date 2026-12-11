import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:usque/app.dart';
import 'package:usque/core/app_strings.dart';
import 'package:usque/models/app_models.dart';
import 'package:usque/screens/advanced_settings_screen.dart';
import 'package:usque/screens/home_screen.dart';
import 'package:usque/services/engine_client.dart';
import 'package:usque/state/app_controller.dart';
import 'package:usque/widgets/save_changes_bar.dart';

import 'app_test.dart';

/// Mirrors the iOS bridge when the Packet Tunnel cannot run (free Apple ID
/// through SideStore): no VPN, no live network-settings channel, no TLS
/// fingerprints, and a Network Extension status read that fails.
class IosExportOnlyEngine extends FakeEngineClient {
  int reconfigureCalls = 0;
  int saveNetworkSettingsCalls = 0;

  @override
  Future<EngineCapabilities?> getCapabilities() async =>
      const EngineCapabilities();

  @override
  Future<EngineSnapshot> snapshot() async => const EngineSnapshot(
    phase: ConnectionPhase.error,
    errorCode: 'NEVPNErrorDomain',
    warning: 'The iOS Network Extension status could not be read.',
  );

  @override
  Future<void> reconfigureActiveProfile(UsqueProfile profile) {
    reconfigureCalls++;
    return super.reconfigureActiveProfile(profile);
  }

  @override
  Future<NetworkSettingsState> saveNetworkSettings(
    String operationId,
    String accountId,
    UsqueProfile values,
    List<String> fields,
  ) {
    saveNetworkSettingsCalls++;
    return super.saveNetworkSettings(operationId, accountId, values, fields);
  }
}

Future<AppController> _pumpHome(
  WidgetTester tester,
  IosExportOnlyEngine engine,
) async {
  SharedPreferences.setMockInitialValues(<String, Object>{
    'onboarding_complete': true,
    'update_checks_enabled': true,
    'locale': 'english',
  });
  await tester.pumpWidget(UsqueBootstrap(engine: engine));
  await tester.pumpAndSettle();
  return tester.widget<HomeScreen>(find.byType(HomeScreen)).controller;
}

void main() {
  testWidgets(
    'iOS export-only mode shows no Network Extension status errors',
    (tester) async {
      final engine = IosExportOnlyEngine();
      final controller = await _pumpHome(tester, engine);
      expect(controller.iosExportOnly, isTrue);
      await controller.refreshSnapshot();
      await tester.pumpAndSettle();
      expect(controller.lastError, isNull);

      controller.selectSection(AppSection.settings);
      await tester.pumpAndSettle();
      expect(find.text(controller.strings.get('error_generic')), findsNothing);
      // The startup update check is not attempted on iOS.
      expect(engine.updateCheckManualValues, isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'iOS Settings hides desktop-only items and the Proxy tab',
    (tester) async {
      final engine = IosExportOnlyEngine();
      final controller = await _pumpHome(tester, engine);
      expect(controller.availableSections, isNot(contains(AppSection.proxy)));
      expect(find.text(controller.strings.get('nav_proxy')), findsNothing);

      controller.selectSection(AppSection.settings);
      await tester.pumpAndSettle();
      expect(find.text(controller.strings.get('start_on_boot')), findsNothing);
      expect(find.text(controller.strings.get('check_updates')), findsNothing);
      expect(find.text(controller.strings.get('geo_direct')), findsNothing);
      expect(
        find.byKey(const ValueKey('settings-ios-releases')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('settings-ios-vpn-only-note')),
        findsOneWidget,
      );
      expect(find.text(controller.strings.get('kill_switch')), findsNothing);
      // Upstream's updater is never asked on iOS.
      await controller.checkForUpdates();
      expect(engine.updateCheckManualValues, isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'iOS Apply changes stores export settings without the runtime channel',
    (tester) async {
      final engine = IosExportOnlyEngine();
      final controller = await _pumpHome(tester, engine);
      final before = controller.activeProfile;
      // The default TLS fingerprint is not offered by the iOS engine; an
      // untouched default must not block saving other fields.
      expect(before.tlsFingerprint, TlsFingerprint.chrome155);

      final saved = await controller.saveNetwork(
        before.copyWith(
          sni: 'example.com',
          mtu: 1400,
          endpointPort: 2408,
          transport: TransportPolicy.http2,
          ipPolicy: IpPolicy.ipv4Only,
          dnsIpv4: '9.9.9.9',
        ),
        changedFields: const <String>[
          'endpoint.sni',
          'mtu',
          'endpoint.port',
          'transport',
          'ip_policy',
          'dns_servers',
        ],
      );
      await tester.pumpAndSettle();

      expect(saved, isTrue);
      expect(controller.lastError, isNull);
      expect(engine.reconfigureCalls, 1);
      expect(engine.saveNetworkSettingsCalls, 0);
      expect(engine.calls.where((call) => call == 'connect'), isEmpty);
      final active = controller.activeProfile;
      expect(active.sni, 'example.com');
      expect(active.mtu, 1400);
      expect(active.endpointPort, 2408);
      expect(active.transport, TransportPolicy.http2);
      expect(active.ipPolicy, IpPolicy.ipv4Only);
      expect(active.dnsIpv4, '9.9.9.9');
      // The native store that the exports read holds the same values, in the
      // flat map keys Rust's export parser reads.
      final stored = engine.storedProfiles
          .firstWhere((profile) => profile.id == active.id)
          .toMap();
      expect(stored['sni'], 'example.com');
      expect(stored['mtu'], 1400);
      expect(stored['endpoint_port'], 2408);
      expect(stored['transport'], 'http2');
      expect(stored['ip_policy'], 'ipv4Only');
      expect(stored['dns_v4'], '9.9.9.9');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'iOS Advanced settings explains export-only Apply and saves the MTU',
    (tester) async {
      final engine = IosExportOnlyEngine();
      final controller = await _pumpHome(tester, engine);
      controller.selectSection(AppSection.settings);
      await tester.pumpAndSettle();
      final advanced = find.text(controller.strings.get('advanced'));
      await tester.ensureVisible(advanced);
      await tester.tap(advanced);
      await tester.pumpAndSettle();
      expect(find.byType(AdvancedSettingsScreen), findsOneWidget);
      expect(
        find.byKey(const ValueKey('advanced-ios-export-only-note')),
        findsOneWidget,
      );

      final mtu = find.widgetWithText(
        TextFormField,
        controller.strings.get('mtu'),
      );
      await tester.ensureVisible(mtu);
      await tester.enterText(mtu, '1380');
      await tester.pump();
      tester.widget<SaveChangesBar>(find.byType(SaveChangesBar)).onSave!();
      await tester.pumpAndSettle();

      expect(engine.reconfigureCalls, 1);
      expect(engine.saveNetworkSettingsCalls, 0);
      expect(controller.activeProfile.mtu, 1380);
      expect(controller.lastError, isNull);
      expect(find.text(controller.strings.get('changes_failed')), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'iOS still rejects a newly chosen setting its engine cannot run',
    (tester) async {
      final engine = IosExportOnlyEngine();
      final controller = await _pumpHome(tester, engine);
      final saved = await controller.saveNetwork(
        controller.activeProfile.copyWith(
          tlsFingerprint: TlsFingerprint.defaultProfile,
        ),
        changedFields: const <String>['tls_fingerprint'],
      );
      expect(saved, isFalse);
      expect(engine.reconfigureCalls, 0);
      expect(
        controller.lastError,
        controller.strings.get('tls_fingerprint_unsupported'),
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  test('mobile platforms label the tunnel as VPN, not TUN', () {
    final strings = AppStrings(LocalePreference.english);
    expect(strings.tunnelOutputLabel(TargetPlatform.iOS), 'VPN');
    expect(
      AppStrings(
        LocalePreference.simplifiedChinese,
      ).tunnelOutputLabel(TargetPlatform.iOS),
      isNot('虚拟网卡'),
    );
  });
}
