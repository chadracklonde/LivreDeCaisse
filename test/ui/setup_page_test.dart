import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/data/auth_service.dart';
import 'package:livre_de_caisse/data/workspace_repository.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/setup_page.dart';

import '../helpers/fake_auth_service.dart';

void main() {
  late FakeFirebaseFirestore db;
  late WorkspaceRepository repo;
  late FakeAuthService auth;

  setUp(() {
    db = FakeFirebaseFirestore();
    repo = WorkspaceRepository(db);
    auth = FakeAuthService();
  });

  Future<void> pumpPage(WidgetTester tester, {VoidCallback? onDone}) =>
      tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SetupPage(auth: auth, repo: repo, onDone: onDone),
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
}
