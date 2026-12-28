import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/domain/privacy_text.dart';
import 'package:livre_de_caisse/ui/privacy_page.dart';
import 'package:livre_de_caisse/ui/settings_page.dart';
import 'package:livre_de_caisse/ui/sign_in_page.dart';

import '../helpers/fake_auth_service.dart';

void main() {
  Future<void> pump(WidgetTester tester, Widget home) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(LivreDeCaisseApp(home: home));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  Future<void> open(WidgetTester tester, String key) async {
    final button = find.byKey(Key(key));
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
    await tester.tap(button);
    // Un double appui n'ouvre pas deux pages.
    await tester.tap(button, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(PrivacyPage, skipOffstage: false), findsOneWidget);
  }

  testWidgets('tout le texte, à 400 px et texte 1,6', (tester) async {
    await pump(tester, const PrivacyPage());
    expect(find.text('Confidentialité'), findsOneWidget);
    for (final s in privacySections) {
      for (final text in [s.title, s.body]) {
        await tester.scrollUntilVisible(find.text(text), 200);
        expect(find.text(text), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('sans être connecté', (tester) async {
    await pump(
      tester,
      Scaffold(
        body: SafeArea(child: SignInPage(auth: FakeAuthService())),
      ),
    );
    await open(tester, 'sign-in-privacy');
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byType(SignInPage), findsOneWidget);
  });

  testWidgets('depuis les réglages', (tester) async {
    await pump(tester, const SettingsPage(sections: []));
    await open(tester, 'settings-privacy');
  });
}
