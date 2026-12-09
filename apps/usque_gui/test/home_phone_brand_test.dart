import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:usque/models/app_models.dart';
import 'package:usque/state/app_controller.dart';
import 'package:usque/widgets/home/home_phone.dart';

import 'app_test.dart' show FakeEngineClient;
import 'ui_workflow_test.dart' show workflowHost;

void main() {
  for (final locale in [
    LocalePreference.english,
    LocalePreference.simplifiedChinese,
    LocalePreference.persian,
  ]) {
    for (final width in [272.0, 312.0]) {
      testWidgets(
        'phone brand and account fit $width at 200% in ${locale.name}',
        (tester) async {
          final app = AppController(FakeEngineClient())
            ..localePreference = locale;
          addTearDown(app.dispose);
          final semantics = tester.ensureSemantics();
          try {
            await tester.pumpWidget(
              workflowHost(
                app,
                scale: 2,
                home: Scaffold(
                  body: Align(
                    alignment: Alignment.topCenter,
                    child: SizedBox(
                      width: width,
                      child: HomePhoneHeader(controller: app),
                    ),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            final brand = find.text('Usque-ios');
            final account = find.byKey(const ValueKey('home-account-chip'));
            expect(brand, findsOneWidget);
            expect(find.bySemanticsLabel('Usque-ios'), findsOneWidget);
            expect(
              tester.renderObject<RenderParagraph>(brand).didExceedMaxLines,
              isFalse,
            );
            expect(account.hitTestable(), findsOneWidget);
            expect(
              tester.getRect(brand).bottom,
              lessThanOrEqualTo(tester.getRect(account).top),
            );
            await tester.tap(account);
            expect(app.takeProfilesDestination(), ProfilesDestination.accounts);
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox.shrink());
          } finally {
            semantics.dispose();
          }
        },
      );
    }
  }
}
