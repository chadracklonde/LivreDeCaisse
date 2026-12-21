import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/data/auth_service.dart';
import 'package:livre_de_caisse/ui/auth_gate.dart';
import 'package:livre_de_caisse/ui/sign_in_page.dart';

import '../helpers/fake_auth_service.dart';

Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  const user = AuthUser(uid: 'u1', email: 'a@b.cd');

  testWidgets('chargement neutre avant le premier événement', (tester) async {
    final auth = FakeAuthService();
    var signedInBuilt = 0;
    await tester.pumpWidget(
      _wrap(
        AuthGate(
          auth: auth,
          signedIn: (u) {
            signedInBuilt++;
            return const Text('dedans');
          },
          signedOut: const Text('dehors'),
        ),
      ),
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('dedans'), findsNothing);
    expect(find.text('dehors'), findsNothing);
    expect(signedInBuilt, 0);
  });

  testWidgets('sans utilisateur : seul signedOut est construit', (
    tester,
  ) async {
    final auth = FakeAuthService()..signedInUser = null;
    var signedInBuilt = 0;
    await tester.pumpWidget(
      _wrap(
        AuthGate(
          auth: auth,
          signedIn: (u) {
            signedInBuilt++;
            return const Text('dedans');
          },
          signedOut: const Text('dehors'),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('dehors'), findsOneWidget);
    expect(signedInBuilt, 0);
  });

  testWidgets('connexion puis déconnexion', (tester) async {
    final auth = FakeAuthService()..signedInUser = user;
    var signedInBuilt = 0;
    await tester.pumpWidget(
      _wrap(
        AuthGate(
          auth: auth,
          signedIn: (u) {
            signedInBuilt++;
            return Text('dedans ${u.email}');
          },
          signedOut: const Text('dehors'),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('dedans a@b.cd'), findsOneWidget);

    auth.signedInUser = null;
    await tester.pump();
    expect(find.text('dehors'), findsOneWidget);
    expect(find.text('dedans a@b.cd'), findsNothing);
    expect(signedInBuilt, 1);
  });

  group('SignInPage', () {
    testWidgets(
      'sans rappels : ni code d\'invitation ni première installation',
      (tester) async {
        await tester.pumpWidget(_wrap(SignInPage(auth: FakeAuthService())));
        expect(find.text('Se connecter'), findsWidgets);
        expect(find.text('Mot de passe oublié ?'), findsOneWidget);
        expect(find.text("J'ai un code d'invitation"), findsNothing);
        expect(find.text('Première installation de la radio'), findsNothing);
      },
    );

    testWidgets('avec rappels : les deux boutons apparaissent et réagissent', (
      tester,
    ) async {
      var joined = 0, setup = 0;
      await tester.pumpWidget(
        _wrap(
          SignInPage(
            auth: FakeAuthService(),
            onJoin: () => joined++,
            onSetup: () => setup++,
          ),
        ),
      );
      // L'en-tête (logo, titre) pousse les boutons sous le bas de l'écran de test.
      await tester.ensureVisible(find.text("J'ai un code d'invitation"));
      await tester.tap(find.text("J'ai un code d'invitation"));
      await tester.ensureVisible(
        find.text('Première installation de la radio'),
      );
      await tester.tap(find.text('Première installation de la radio'));
      expect(joined, 1);
      expect(setup, 1);
    });

    testWidgets('connexion avec les champs saisis', (tester) async {
      final auth = FakeAuthService();
      await tester.pumpWidget(_wrap(SignInPage(auth: auth)));
      await tester.enterText(find.byType(TextField).at(0), 'a@b.cd');
      await tester.enterText(find.byType(TextField).at(1), 'motdepasse1');
      await tester.tap(find.widgetWithText(FilledButton, 'Se connecter'));
      await tester.pump();
      final u = await auth.authStateChanges().first;
      expect(u?.email, 'a@b.cd');
    });

    testWidgets('mot de passe oublié : demande l\'e-mail s\'il est vide', (
      tester,
    ) async {
      final auth = FakeAuthService();
      await tester.pumpWidget(_wrap(SignInPage(auth: auth)));
      await tester.tap(find.text('Mot de passe oublié ?'));
      await tester.pump();
      expect(auth.passwordResets, isEmpty);
      expect(
        find.text("Saisissez d'abord votre adresse e-mail."),
        findsOneWidget,
      );
    });

    testWidgets('mot de passe oublié : envoie et confirme', (tester) async {
      final auth = FakeAuthService();
      await tester.pumpWidget(_wrap(SignInPage(auth: auth)));
      await tester.enterText(find.byType(TextField).at(0), 'a@b.cd');
      await tester.tap(find.text('Mot de passe oublié ?'));
      await tester.pump();
      expect(auth.passwordResets, ['a@b.cd']);
      expect(
        find.textContaining('Un e-mail de réinitialisation'),
        findsOneWidget,
      );
    });
  });
}
