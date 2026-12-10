import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:usque/app.dart';
import 'package:usque/core/app_strings.dart';
import 'package:usque/core/chain_strings.dart';
import 'package:usque/core/l10n/ios_edition.dart';
import 'package:usque/models/app_models.dart';
import 'package:usque/screens/advanced_settings_screen.dart';
import 'package:usque/screens/home_screen.dart';
import 'package:usque/services/engine_client.dart';
import 'package:usque/state/app_controller.dart';
import 'package:usque/widgets/save_changes_bar.dart';

import 'ios_export_only_settings_test.dart' show IosExportOnlyEngine;

/// Mirrors the iOS bridge when the Packet Tunnel can run (a signature that
/// keeps the Network Extension entitlement): congestion control and TLS
/// fingerprints are passed to the shared Rust data plane; nothing else is.
class IosVpnEngine extends IosExportOnlyEngine {
  @override
  Future<EngineCapabilities?> getCapabilities() async =>
      const EngineCapabilities(
        vpn: true,
        h3CongestionControlAlgorithms: CongestionControlAlgorithm.values,
        tlsFingerprints: TlsFingerprint.values,
      );

  @override
  Future<EngineSnapshot> snapshot() async =>
      const EngineSnapshot(phase: ConnectionPhase.disconnected);
}

Future<AppController> _openAdvanced(
  WidgetTester tester,
  IosExportOnlyEngine engine, {
  String locale = 'english',
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{
    'onboarding_complete': true,
    'locale': locale,
  });
  await tester.pumpWidget(UsqueBootstrap(engine: engine));
  await tester.pumpAndSettle();
  final controller = tester
      .widget<HomeScreen>(find.byType(HomeScreen))
      .controller;
  controller.selectSection(AppSection.settings);
  await tester.pumpAndSettle();
  final advanced = find.text(controller.strings.get('advanced'));
  await tester.ensureVisible(advanced);
  await tester.tap(advanced);
  await tester.pumpAndSettle();
  expect(find.byType(AdvancedSettingsScreen), findsOneWidget);
  return controller;
}

Iterable<String> _visibleTexts(WidgetTester tester) => tester
    .widgetList<Text>(find.byType(Text))
    .map((text) => text.data ?? text.textSpan?.toPlainText() ?? '');

Finder _labelled(String label) => find.byWidgetPredicate(
  (widget) => widget is InputDecorator && widget.decoration.labelText == label,
);

void main() {
  testWidgets(
    'export-only Advanced hides tunnel-only options and still applies',
    (tester) async {
      final engine = IosExportOnlyEngine();
      final controller = await _openAdvanced(tester, engine);
      final strings = controller.strings;
      expect(controller.iosExportOnly, isTrue);

      for (final label in <String>[
        strings.get('cc_label'),
        strings.get('masque_connections'),
        strings.get('tls_fingerprint'),
      ]) {
        expect(_labelled(label), findsNothing, reason: label);
      }
      expect(find.text(strings.get('allow_lan')), findsNothing);
      expect(find.text(strings.get('disable_quic')), findsNothing);
      expect(_labelled(strings.get('nq_direct_dns')), findsNothing);
      expect(find.text(strings.get('l4_mode')), findsNothing);
      // Options the exports read stay.
      expect(_labelled(strings.get('mtu')), findsOneWidget);
      expect(_labelled(strings.get('sni')), findsOneWidget);
      expect(
        _visibleTexts(tester).where((text) => text.contains('Update Usque')),
        isEmpty,
      );

      final before = controller.activeProfile;
      final mtu = find.widgetWithText(TextFormField, strings.get('mtu'));
      await tester.ensureVisible(mtu);
      await tester.enterText(mtu, '1360');
      await tester.pump();
      tester.widget<SaveChangesBar>(find.byType(SaveChangesBar)).onSave!();
      await tester.pumpAndSettle();

      expect(controller.lastError, isNull);
      expect(engine.reconfigureCalls, 1);
      final after = controller.activeProfile;
      expect(after.mtu, 1360);
      // Hidden values are submitted unchanged.
      expect(after.congestionControl, before.congestionControl);
      expect(after.tlsFingerprint, before.tlsFingerprint);
      expect(after.masqueConnections, before.masqueConnections);
      expect(after.allowLan, before.allowLan);
      expect(after.disableQuic, before.disableQuic);
      expect(after.directDns, before.directDns);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'export-only Advanced in Simplified Chinese has no update hints',
    (tester) async {
      await _openAdvanced(
        tester,
        IosExportOnlyEngine(),
        locale: 'simplifiedChinese',
      );
      final texts = _visibleTexts(tester).toList();
      expect(texts.where((text) => text.contains('更新 Usque')), isEmpty);
      expect(texts.where((text) => text.contains('拥塞控制')), isEmpty);
      expect(texts.where((text) => text.contains('TLS 指纹')), isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'iOS with the built-in VPN offers wired options and locks the rest',
    (tester) async {
      final engine = IosVpnEngine();
      final controller = await _openAdvanced(tester, engine);
      final strings = controller.strings;
      expect(controller.iosExportOnly, isFalse);

      final cc = tester
          .widget<DropdownButtonFormField<CongestionControlAlgorithm>>(
            find.byKey(const ValueKey('congestion-control')),
          );
      expect(cc.onChanged, isNotNull);
      final tls = tester.widget<DropdownButtonFormField<TlsFingerprint>>(
        find.byType(DropdownButtonFormField<TlsFingerprint>),
      );
      expect(tls.onChanged, isNotNull);

      // MASQUE multiplexing is not offered by the iOS bridge: shown locked.
      final masque = find.descendant(
        of: find.byKey(const ValueKey('masque-connections')),
        matching: find.byType(TextField),
      );
      expect(tester.widget<TextField>(masque).enabled, isFalse);
      final note = strings.iosVpnOptionUnsupported;
      expect(
        note,
        'The built-in VPN in the iOS version does not support '
        'this option yet.',
      );
      expect(find.text(note), findsWidgets);
      // The Packet Tunnel ignores allow_lan: locked with the same note.
      final allowLan = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('allow-lan-switch')),
      );
      expect(allowLan.onChanged, isNull);
      expect(
        _visibleTexts(tester).where(
          (text) =>
              text.contains('Update Usque') ||
              text.contains('check for updates'),
        ),
        isEmpty,
      );

      final saved = await controller.saveNetwork(
        controller.activeProfile.copyWith(
          congestionControl: CongestionControlAlgorithm.bbr,
          tlsFingerprint: TlsFingerprint.defaultProfile,
        ),
        changedFields: const <String>['congestion_control', 'tls_fingerprint'],
      );
      expect(saved, isTrue);
      expect(controller.lastError, isNull);
      final stored = engine.storedProfiles
          .firstWhere((profile) => profile.id == controller.activeProfile.id)
          .toMap();
      expect(stored['congestion_control'], 'bbr');
      expect(stored['tls_fingerprint'], 'default');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  group('iOS notes replace upstream update hints', () {
    test('every hint key reads as an iOS note in every language', () {
      for (final preference in LocalePreference.values) {
        final strings = AppStrings(preference);
        expect(
          kIosNotesCatalogs.containsKey(strings.catalogId) ||
              strings.catalogId == 'en',
          isTrue,
          reason: strings.catalogId,
        );
        for (final entry in kIosUnsupportedHintKeys.entries) {
          final ios = strings.get(entry.key, platform: TargetPlatform.iOS);
          expect(ios, iosUnsupportedNote(strings.catalogId, entry.value));
          expect(ios, contains('iOS'));
          expect(ios, isNot(contains('Usque')));
        }
        for (final key in kIosUnsupportedChainKeys.keys) {
          expect(
            strings.chain(key, platform: TargetPlatform.iOS),
            contains('iOS'),
          );
        }
      }
    });

    test('catalogs cover every language and differ from English', () {
      final ids = LocalePreference.values
          .map((preference) => AppStrings(preference).catalogId)
          .toSet();
      expect(kIosNotesCatalogs.keys.toSet(), containsAll(ids));
      for (final id in ids.where((id) => id != 'en')) {
        final notes = kIosNotesCatalogs[id]!;
        expect(notes.option, isNot(kIosNotesEn.option), reason: id);
        expect(notes.vpnOption, isNot(kIosNotesEn.vpnOption), reason: id);
      }
      expect(kIosNotesCatalogs['zh_CN']!.vpnOption, 'iOS 版内置 VPN 暂不支持此选项。');
    });

    test('other platforms keep upstream wording', () {
      final strings = AppStrings(LocalePreference.english);
      expect(
        strings.get('cc_upgrade', platform: TargetPlatform.android),
        isNot(contains('iOS')),
      );
      expect(
        strings.chain('unsupported', platform: TargetPlatform.android),
        isNot(contains('iOS')),
      );
    });

    test('rename kept the upstream Usque attribution', () {
      expect(
        AppStrings(LocalePreference.english).get('unofficial'),
        contains('based on the upstream Usque project'),
      );
      expect(
        AppStrings(LocalePreference.simplifiedChinese).get('unofficial'),
        contains('基于上游 Usque 项目'),
      );
      for (final preference in LocalePreference.values) {
        final text = AppStrings(preference).get('unofficial');
        expect(text, isNot(contains('Usque-ioss')));
        expect(text, isNot(contains('上游 Usque-ios')));
        expect(text, isNot(contains('upstream Usque-ios')));
      }
    });
  });

  test('debug platform override is restored', () {
    expect(debugDefaultTargetPlatformOverride, isNull);
  });
}
