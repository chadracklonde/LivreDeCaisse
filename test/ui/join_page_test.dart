import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/data/auth_service.dart';
import 'package:livre_de_caisse/data/workspace_repository.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/join_page.dart';

import '../helpers/fake_auth_service.dart';
import '../helpers/flaky_workspace_repository.dart';

const _director = AuthUser(uid: 'dir1', email: 'directeur@radio.cd');

/// Dépôt dont l'adhésion est perdue au dernier moment (invitation prise).
class _RacyRepo extends WorkspaceRepository {
  _RacyRepo(super.db);

  @override
  Future<Member> claimInvite({
    required String workspaceId,
    required AuthUser user,
    required String code,
    required String displayName,
  }) => throw FirebaseException(
    plugin: 'cloud_firestore',
    code: 'permission-denied',
  );
}

void main() {
  late FakeFirebaseFirestore db;
  late WorkspaceRepository repo;
  late FakeAuthService auth;

  setUp(() {
    db = FakeFirebaseFirestore();
    repo = WorkspaceRepository(db);
    auth = FakeAuthService();
  });

  Future<String> makeWorkspace() => repo.createWorkspace(
    director: _director,
    name: 'Radio',
    displayName: 'Le Directeur',
  );

  Future<void> pumpPage(
    WidgetTester tester, {
    WorkspaceRepository? withRepo,
    VoidCallback? onDone,
  }) => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: JoinPage(auth: auth, repo: withRepo ?? repo, onDone: onDone),
      ),
    ),
  );

  Future<void> fillAndSubmit(
    WidgetTester tester, {
    String name = 'Alice',
    String email = 'alice@radio.cd',
    String password = 'motdepasse1',
    String code = ' abcd234567 ',
  }) async {
    await tester.enterText(find.widgetWithText(TextField, 'Votre nom'), name);
    await tester.enterText(
      find.widgetWithText(TextField, 'Adresse e-mail'),
      email,
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Mot de passe'),
      password,
    );
    await tester.enterText(
      find.widgetWithText(TextField, "Code d'invitation"),
      code,
    );
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
  }

  Future<void> invite(String wsId, {String email = 'alice@radio.cd'}) async {
    await db.doc('workspaces/$wsId/invites/ABCD234567').set({
      'email': email,
      'createdByUid': 'dir1',
      'role': Role.caissier.name,
      'status': 'pending',
      'bookIds': <String>[],
      'interimFrom': null,
      'interimUntil': null,
      'claimedByUid': null,
    });
  }

  testWidgets('code valide : compte créé, membre créé, invitation utilisée', (
    tester,
  ) async {
    final ws = await makeWorkspace();
    await invite(ws);
    var done = 0;
    await pumpPage(tester, onDone: () => done++);
    await fillAndSubmit(tester);

    expect(auth.createAccountWithEmailCalls, 1);
    expect(auth.deleteCurrentUserCalls, 0);
    final member = await db
        .doc('workspaces/$ws/members/uid-alice@radio.cd')
        .get();
    expect(member.exists, isTrue);
    expect(member.data()!['displayName'], 'Alice');
    expect(member.data()!['role'], Role.caissier.name);
    final inv = (await db.doc('workspaces/$ws/invites/ABCD234567').get())
        .data()!;
    expect(inv['status'], 'used');
    expect(inv['claimedByUid'], 'uid-alice@radio.cd');
    expect(done, 1);
  });

  group('compte déjà existant (essai précédent interrompu)', () {
    setUp(() {
      auth.createAccountFailure = fromFirebaseCode('email-already-in-use');
    });

    testWidgets('connexion avec le mot de passe saisi puis adhésion', (
      tester,
    ) async {
      final ws = await makeWorkspace();
      await invite(ws);
      var done = 0;
      await pumpPage(tester, onDone: () => done++);
      await fillAndSubmit(tester);

      expect(auth.signInWithEmailCalls, 1);
      expect(auth.deleteCurrentUserCalls, 0);
      final member = await db
          .doc('workspaces/$ws/members/uid-alice@radio.cd')
          .get();
      expect(member.exists, isTrue);
      expect(done, 1);
      expect(
        find.text('Cette adresse e-mail est déjà utilisée.'),
        findsNothing,
      );
    });

    testWidgets('mauvais mot de passe : message habituel, rien d\'autre', (
      tester,
    ) async {
      final ws = await makeWorkspace();
      await invite(ws);
      auth.signInFailure = fromFirebaseCode('invalid-credential');
      var done = 0;
      await pumpPage(tester, onDone: () => done++);
      await fillAndSubmit(tester);

      expect(find.text('E-mail ou mot de passe incorrect.'), findsOneWidget);
      expect(auth.deleteCurrentUserCalls, 0);
      expect(auth.signOutCalls, 0);
      expect(done, 0);
      final inv = (await db.doc('workspaces/$ws/invites/ABCD234567').get())
          .data()!;
      expect(inv['status'], 'pending');
    });

    testWidgets('code refusé : déconnexion, le compte existant est gardé', (
      tester,
    ) async {
      await makeWorkspace();
      await pumpPage(tester);
      await fillAndSubmit(tester, code: 'ZZZZZZZZZZ');

      expect(
        find.text("Code d'invitation invalide ou déjà utilisé."),
        findsOneWidget,
      );
      expect(auth.deleteCurrentUserCalls, 0);
      expect(auth.signOutCalls, 1);
    });
  });

  testWidgets(
    'code invalide : message, compte supprimé une fois, pas de membre',
    (tester) async {
      final ws = await makeWorkspace();
      await pumpPage(tester);
      await fillAndSubmit(tester, code: 'ZZZZZZZZZZ');

      expect(
        find.text("Code d'invitation invalide ou déjà utilisé."),
        findsOneWidget,
      );
      expect(auth.createAccountWithEmailCalls, 1);
      expect(auth.deleteCurrentUserCalls, 1);
      final members = await db.collection('workspaces/$ws/members').get();
      expect(members.docs.map((d) => d.id), ['dir1']);
    },
  );

  testWidgets('invitation déjà utilisée : refusée, compte supprimé', (
    tester,
  ) async {
    final ws = await makeWorkspace();
    await invite(ws);
    await db.doc('workspaces/$ws/invites/ABCD234567').update({
      'status': 'used',
    });
    await pumpPage(tester);
    await fillAndSubmit(tester);

    expect(
      find.text("Code d'invitation invalide ou déjà utilisé."),
      findsOneWidget,
    );
    expect(auth.deleteCurrentUserCalls, 1);
  });

  testWidgets('autre adresse e-mail : message, compte supprimé une fois', (
    tester,
  ) async {
    final ws = await makeWorkspace();
    await invite(ws, email: 'bob@radio.cd');
    await pumpPage(tester);
    await fillAndSubmit(tester);

    expect(
      find.text('Cette invitation est réservée à une autre adresse e-mail.'),
      findsOneWidget,
    );
    expect(auth.deleteCurrentUserCalls, 1);
    final members = await db.collection('workspaces/$ws/members').get();
    expect(members.docs.map((d) => d.id), ['dir1']);
    final inv = (await db.doc('workspaces/$ws/invites/ABCD234567').get())
        .data()!;
    expect(inv['status'], 'pending');
  });

  testWidgets('installation non configurée : message, compte supprimé', (
    tester,
  ) async {
    await pumpPage(tester);
    await fillAndSubmit(tester);

    expect(
      find.text("Cette installation n'est pas encore configurée."),
      findsOneWidget,
    );
    expect(auth.createAccountWithEmailCalls, 1);
    expect(auth.deleteCurrentUserCalls, 1);
  });

  testWidgets('permission refusée (course perdue) : message, compte supprimé', (
    tester,
  ) async {
    await makeWorkspace();
    await pumpPage(tester, withRepo: _RacyRepo(db));
    await fillAndSubmit(tester);

    expect(
      find.text("Code d'invitation invalide ou déjà utilisé."),
      findsOneWidget,
    );
    expect(auth.deleteCurrentUserCalls, 1);
  });

  testWidgets('échec de création de compte : message, rien supprimé ni écrit', (
    tester,
  ) async {
    final ws = await makeWorkspace();
    await invite(ws);
    auth.createAccountFailure = const AuthFailure(
      'Cette adresse e-mail est déjà utilisée.',
    );
    await pumpPage(tester);
    await fillAndSubmit(tester);

    expect(
      find.text('Cette adresse e-mail est déjà utilisée.'),
      findsOneWidget,
    );
    expect(auth.deleteCurrentUserCalls, 0);
    final members = await db.collection('workspaces/$ws/members').get();
    expect(members.docs.map((d) => d.id), ['dir1']);
    final inv = (await db.doc('workspaces/$ws/invites/ABCD234567').get())
        .data()!;
    expect(inv['status'], 'pending');
  });

  testWidgets('champs vides : message, aucun appel', (tester) async {
    await makeWorkspace();
    await pumpPage(tester);
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();

    expect(find.text('Renseignez tous les champs.'), findsOneWidget);
    expect(auth.createAccountWithEmailCalls, 0);
    expect(auth.deleteCurrentUserCalls, 0);
  });

  const keep =
      'Une erreur est survenue. Vérifiez votre connexion, puis connectez-vous avec cet e-mail pour continuer.';

  testWidgets('erreur inconnue à l\'adhésion : compte conservé, message', (
    tester,
  ) async {
    await makeWorkspace();
    await pumpPage(
      tester,
      withRepo: FlakyWorkspaceRepository(
        db,
        claimThrows: FirebaseException(plugin: 'x', code: 'deadline-exceeded'),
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
    await makeWorkspace();
    await pumpPage(
      tester,
      withRepo: FlakyWorkspaceRepository(db, claimThrows: StateError('x')),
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
    await makeWorkspace();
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
    await makeWorkspace();
    auth.deleteCurrentUserFails = true;
    await pumpPage(tester);
    await fillAndSubmit(tester, code: 'ZZZZZZZZZZ');

    expect(
      find.text("Code d'invitation invalide ou déjà utilisé."),
      findsOneWidget,
    );
    expect(auth.deleteCurrentUserCalls, 1);
    expect(auth.signOutCalls, 1);
  });

  testWidgets('double envoi : un seul compte créé', (tester) async {
    final ws = await makeWorkspace();
    await invite(ws);
    final gate = Completer<void>();
    auth.createAccountGate = gate;
    await pumpPage(tester);
    await tester.enterText(
      find.widgetWithText(TextField, 'Votre nom'),
      'Alice',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Adresse e-mail'),
      'alice@radio.cd',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Mot de passe'),
      'motdepasse1',
    );
    await tester.enterText(
      find.widgetWithText(TextField, "Code d'invitation"),
      'ABCD234567',
    );
    await tester.tap(find.byType(FilledButton));
    await tester.tap(find.byType(FilledButton), warnIfMissed: false);
    gate.complete();
    await tester.pumpAndSettle();

    expect(auth.createAccountWithEmailCalls, 1);
  });
}
