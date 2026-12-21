import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/data/auth_service.dart';
import 'package:livre_de_caisse/data/workspace_repository.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/setup_page.dart';

import '../helpers/fake_auth_service.dart';
import '../helpers/flaky_workspace_repository.dart';

void main() {
  late FakeFirebaseFirestore db;
  late WorkspaceRepository repo;
  late FakeAuthService auth;

  setUp(() {
    db = FakeFirebaseFirestore();
    repo = WorkspaceRepository(db);
    auth = FakeAuthService();
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    VoidCallback? onDone,
    WorkspaceRepository? withRepo,
  }) => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SetupPage(auth: auth, repo: withRepo ?? repo, onDone: onDone),
      ),
    ),
  );

  Future<void> fillAndSubmit(WidgetTester tester) async {
    await tester.enterText(
      find.widgetWithText(TextField, 'Nom de la radio'),
      'Radio Mani',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Nom du Directeur'),
      'Le Directeur',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Adresse e-mail'),
      'directeur@radio.cd',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Mot de passe'),
      'motdepasse1',
    );
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
  }

  testWidgets('crée l\'espace et le membre Directeur', (tester) async {
    var done = 0;
    await pumpPage(tester, onDone: () => done++);
    await fillAndSubmit(tester);

    expect(auth.createAccountWithEmailCalls, 1);
    expect(auth.deleteCurrentUserCalls, 0);
    final id = await repo.currentWorkspaceId();
    expect(id, isNotNull);
    final ws = (await db.doc('workspaces/$id').get()).data()!;
    expect(ws['name'], 'Radio Mani');
    expect(ws['ownerId'], 'uid-directeur@radio.cd');
    final m =
        (await db.doc('workspaces/$id/members/uid-directeur@radio.cd').get())
            .data()!;
    expect(m['role'], Role.directeur.name);
    expect(m['displayName'], 'Le Directeur');
    expect(done, 1);
  });

  group('compte déjà existant (essai précédent interrompu)', () {
    setUp(() {
      auth.createAccountFailure = fromFirebaseCode('email-already-in-use');
    });

    testWidgets("connexion puis création de l'espace s'il n'existe pas", (
      tester,
    ) async {
      var done = 0;
      await pumpPage(tester, onDone: () => done++);
      await fillAndSubmit(tester);

      expect(auth.signInWithEmailCalls, 1);
      expect(auth.deleteCurrentUserCalls, 0);
      final id = await repo.currentWorkspaceId();
      expect(id, isNotNull);
      final ws = (await db.doc('workspaces/$id').get()).data()!;
      expect(ws['ownerId'], 'uid-directeur@radio.cd');
      expect(done, 1);
    });

    testWidgets('espace déjà créé : message et déconnexion, sans suppression', (
      tester,
    ) async {
      final existing = await repo.createWorkspace(
        director: const AuthUser(uid: 'dir0', email: 'ancien@radio.cd'),
        name: 'Radio existante',
        displayName: 'Ancien',
      );
      await pumpPage(tester);
      await fillAndSubmit(tester);

      expect(
        find.text('Cette installation est déjà configurée.'),
        findsOneWidget,
      );
      expect(auth.deleteCurrentUserCalls, 0);
      expect(auth.signOutCalls, 1);
      expect(await repo.currentWorkspaceId(), existing);
    });

    testWidgets("mauvais mot de passe : message habituel, rien d'autre", (
      tester,
    ) async {
      auth.signInFailure = fromFirebaseCode('invalid-credential');
      var done = 0;
      await pumpPage(tester, onDone: () => done++);
      await fillAndSubmit(tester);

      expect(find.text('E-mail ou mot de passe incorrect.'), findsOneWidget);
      expect(auth.deleteCurrentUserCalls, 0);
      expect(auth.signOutCalls, 0);
      expect(await repo.currentWorkspaceId(), isNull);
      expect(done, 0);
    });
  });

  testWidgets('déjà configuré : message, compte supprimé, espace intact', (
    tester,
  ) async {
    final existing = await repo.createWorkspace(
      director: const AuthUser(uid: 'dir0', email: 'ancien@radio.cd'),
      name: 'Radio existante',
      displayName: 'Ancien',
    );
    await pumpPage(tester);
    await fillAndSubmit(tester);

    expect(
      find.text('Cette installation est déjà configurée.'),
      findsOneWidget,
    );
    expect(auth.deleteCurrentUserCalls, 1);
    expect(await repo.currentWorkspaceId(), existing);
    final ws = (await db.doc('workspaces/$existing').get()).data()!;
    expect(ws['name'], 'Radio existante');
    expect(ws['ownerId'], 'dir0');
    final members = await db.collection('workspaces/$existing/members').get();
    expect(members.docs.map((d) => d.id), ['dir0']);
  });

  testWidgets('échec de création de compte : message, rien créé', (
    tester,
  ) async {
    auth.createAccountFailure = const AuthFailure(
      'Le mot de passe doit contenir au moins 8 caractères.',
    );
    await pumpPage(tester);
    await fillAndSubmit(tester);

    expect(
      find.text('Le mot de passe doit contenir au moins 8 caractères.'),
      findsOneWidget,
    );
    expect(auth.deleteCurrentUserCalls, 0);
    expect(await repo.currentWorkspaceId(), isNull);
  });

  testWidgets('champs vides : message, aucun appel', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();

    expect(find.text('Renseignez tous les champs.'), findsOneWidget);
    expect(auth.createAccountWithEmailCalls, 0);
  });

  const keep =
      'Une erreur est survenue. Vérifiez votre connexion, puis connectez-vous avec cet e-mail pour continuer.';

  testWidgets(
    'course perdue (WorkspaceAlreadyExists) : message, compte supprimé',
    (tester) async {
      await pumpPage(
        tester,
        withRepo: FlakyWorkspaceRepository(
          db,
          createThrows: const WorkspaceAlreadyExists(),
        ),
      );
      await fillAndSubmit(tester);

      expect(
        find.text('Cette installation est déjà configurée.'),
        findsOneWidget,
      );
      expect(auth.deleteCurrentUserCalls, 1);
    },
  );

  testWidgets('erreur inconnue à la création : compte conservé, message', (
    tester,
  ) async {
    await pumpPage(
      tester,
      withRepo: FlakyWorkspaceRepository(
        db,
        createThrows: FirebaseException(plugin: 'x', code: 'unavailable'),
      ),
    );
    await fillAndSubmit(tester);

    expect(find.text(keep), findsOneWidget);
    expect(auth.deleteCurrentUserCalls, 0);
    expect(auth.signOutCalls, 0);
  });

  testWidgets('exception inattendue : compte conservé, bouton réactivé', (
    tester,
  ) async {
    await pumpPage(
      tester,
      withRepo: FlakyWorkspaceRepository(db, createThrows: StateError('x')),
    );
    await fillAndSubmit(tester);

    expect(find.text(keep), findsOneWidget);
    expect(auth.deleteCurrentUserCalls, 0);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNotNull,
    );
  });

  testWidgets('échec de lecture de l\'espace : compte supprimé une fois', (
    tester,
  ) async {
    await pumpPage(
      tester,
      withRepo: FlakyWorkspaceRepository(db, readFails: true),
    );
    await fillAndSubmit(tester);

    expect(find.text('Une erreur est survenue. Réessayez.'), findsOneWidget);
    expect(auth.deleteCurrentUserCalls, 1);
  });

  testWidgets('suppression impossible : déconnexion, message de la cause', (
    tester,
  ) async {
    await repo.createWorkspace(
      director: const AuthUser(uid: 'dir0', email: 'ancien@radio.cd'),
      name: 'Radio existante',
      displayName: 'Ancien',
    );
    auth.deleteCurrentUserFails = true;
    await pumpPage(tester);
    await fillAndSubmit(tester);

    expect(
      find.text('Cette installation est déjà configurée.'),
      findsOneWidget,
    );
    expect(auth.deleteCurrentUserCalls, 1);
    expect(auth.signOutCalls, 1);
  });

  testWidgets('double envoi : un seul compte créé', (tester) async {
    final gate = Completer<void>();
    auth.createAccountGate = gate;
    await pumpPage(tester);
    await tester.enterText(
      find.widgetWithText(TextField, 'Nom de la radio'),
      'R',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Nom du Directeur'),
      'D',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Adresse e-mail'),
      'd@r.cd',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Mot de passe'),
      'motdepasse1',
    );
    await tester.tap(find.byType(FilledButton));
    await tester.tap(find.byType(FilledButton), warnIfMissed: false);
    gate.complete();
    await tester.pumpAndSettle();

    expect(auth.createAccountWithEmailCalls, 1);
  });
}
