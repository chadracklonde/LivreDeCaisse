import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/auth_service.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/member_session.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/team_repository.dart';
import 'package:livre_de_caisse/data/workspace_repository.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/app_root.dart';
import 'package:livre_de_caisse/ui/claim_invite_page.dart';
import 'package:livre_de_caisse/domain/link_state.dart';
import 'package:livre_de_caisse/ui/home_shell.dart';
import 'package:livre_de_caisse/ui/join_page.dart';
import 'package:livre_de_caisse/ui/setup_page.dart';
import 'package:livre_de_caisse/ui/sign_in_page.dart';

import '../helpers/fake_auth_service.dart';

const _director = AuthUser(uid: 'dir', email: 'directeur@radio.cd');

class _FakeWipe implements LocalWipe {
  _FakeWipe(this.log);
  final List<String> log;
  int calls = 0;

  @override
  Future<void> wipe() async {
    calls++;
    log.add('wipe');
  }
}

class _LoggingAuth extends FakeAuthService {
  _LoggingAuth(this.log);
  final List<String> log;

  @override
  Future<void> signOut() {
    log.add('signOut');
    return super.signOut();
  }
}

/// Dépôt dont l'adhésion attend un signal du test.
class _GatedRepo extends WorkspaceRepository {
  _GatedRepo(super.db);

  final Completer<void> claimGate = Completer<void>();
  int claimCalls = 0;

  /// Si renseigné, la création de l'espace attend ce signal.
  Completer<void>? createGate;

  @override
  Future<String> createWorkspace({
    required AuthUser director,
    required String name,
    required String displayName,
  }) async {
    await createGate?.future;
    return super.createWorkspace(
      director: director,
      name: name,
      displayName: displayName,
    );
  }

  @override
  Future<Member> claimInvite({
    required String workspaceId,
    required AuthUser user,
    required String code,
    required String displayName,
  }) async {
    claimCalls++;
    await claimGate.future;
    return super.claimInvite(
      workspaceId: workspaceId,
      user: user,
      code: code,
      displayName: displayName,
    );
  }
}

void main() {
  late FakeFirebaseFirestore db;
  late FakeAuthService auth;
  late WorkspaceRepository workspaces;
  late _FakeWipe wipe;
  late List<String> log;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    log = [];
    db = FakeFirebaseFirestore();
    auth = _LoggingAuth(log);
    workspaces = WorkspaceRepository(db);
    wipe = _FakeWipe(log);
  });

  Future<void> pumpApp(
    WidgetTester tester, {
    LinkState link = LinkState.online,
    Size size = const Size(1000, 900),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: AppRoot(
          services: AppServices(
            auth: auth,
            workspaces: workspaces,
            session: FirestoreMemberSession(db),
            wipe: wipe,
            organizations: OrganizationRepository(db),
            team: TeamRepository(db),
            cash: CashServices.fromFirestore(db),
            link: () => Stream.value(link),
            pendingWrites: () => Stream.value(0),
            waitForPendingWrites: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Espace créé par le Directeur ; renvoie son identifiant.
  Future<String> makeWorkspace() => workspaces.createWorkspace(
    director: _director,
    name: 'Radio',
    displayName: 'Le Directeur',
  );

  Future<void> addMember(
    String ws,
    AuthUser user,
    Role role, {
    DateTime? from,
    DateTime? until,
  }) => db
      .doc('workspaces/$ws/members/${user.uid}')
      .set(
        Member(
          uid: user.uid,
          displayName: 'Membre ${user.uid}',
          email: user.email,
          role: role,
          interimFrom: from,
          interimUntil: until,
        ).toMap(),
      );

  /// Connecte un membre du rôle donné et renvoie les entrées visibles.
  Future<void> signInAs(
    WidgetTester tester,
    Role role, {
    DateTime? from,
    DateTime? until,
    Size size = const Size(1000, 900),
  }) async {
    final ws = await makeWorkspace();
    final user = AuthUser(uid: role.name, email: '${role.name}@radio.cd');
    await addMember(ws, user, role, from: from, until: until);
    auth.signedInUser = user;
    await pumpApp(tester, size: size);
    expect(find.byType(HomeShell), findsOneWidget);
  }

  testWidgets("non connecté : seulement l'écran de connexion", (tester) async {
    await makeWorkspace();
    auth.signedInUser = null;
    await pumpApp(tester);

    expect(find.byType(SignInPage), findsOneWidget);
    expect(find.byType(HomeShell), findsNothing);
    expect(find.text('Accueil'), findsNothing);
    expect(find.text('Équipe'), findsNothing);
    expect(find.text('Profil de la radio'), findsNothing);
  });

  testWidgets('membre actif (Directeur) : accueil, équipe et bandeau', (
    tester,
  ) async {
    await makeWorkspace();
    auth.signedInUser = _director;
    await pumpApp(tester, link: LinkState.offline);

    expect(find.byType(HomeShell), findsOneWidget);
    expect(find.byType(SignInPage), findsNothing);
    expect(find.text('Accueil'), findsWidgets);
    expect(find.text('Équipe'), findsOneWidget);
    expect(find.text('Profil de la radio'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1500));
    expect(find.textContaining('Hors ligne'), findsOneWidget);
    expect(find.text('Se déconnecter'), findsOneWidget);

    await tester.tap(find.text('Équipe'));
    await tester.pumpAndSettle();
    expect(find.text('Inviter une personne'), findsOneWidget);
    expect(find.text('Le Directeur'), findsOneWidget);
  });

  group('navigation selon le rôle (cahier §3)', () {
    final now = DateTime.now();
    final cases = <String, Future<void> Function(WidgetTester)>{
      'Caissier': (t) => signInAs(t, Role.caissier),
      'Caissier par intérim dans sa période': (t) => signInAs(
        t,
        Role.caissierInterim,
        from: now.subtract(const Duration(days: 1)),
        until: now.add(const Duration(days: 1)),
      ),
      'Caissier par intérim hors période': (t) => signInAs(
        t,
        Role.caissierInterim,
        from: now.subtract(const Duration(days: 10)),
        until: now.subtract(const Duration(days: 1)),
      ),
    };
    for (final entry in cases.entries) {
      testWidgets('${entry.key} : « Accueil » et « Documents »', (
        tester,
      ) async {
        await entry.value(tester);
        expect(find.text('Accueil'), findsWidgets);
        expect(find.text('Documents'), findsWidgets);
        expect(find.text('Équipe'), findsNothing);
        expect(find.text('Profil de la radio'), findsNothing);
        expect(find.text('Journal'), findsNothing);
      });
    }

    testWidgets('Chargé des finances : accueil et profil en lecture seule', (
      tester,
    ) async {
      await signInAs(tester, Role.chargeFinances);
      expect(find.text('Équipe'), findsNothing);
      await tester.tap(find.text('Profil de la radio'));
      await tester.pumpAndSettle();
      expect(find.text('Enregistrer'), findsNothing);
      final fields = tester.widgetList<TextField>(find.byType(TextField));
      expect(fields, isNotEmpty);
      expect(fields.every((f) => f.enabled == false), isTrue);
    });

    testWidgets('Directeur : les trois entrées', (tester) async {
      await makeWorkspace();
      auth.signedInUser = _director;
      await pumpApp(tester);
      expect(find.text('Accueil'), findsWidgets);
      expect(find.text('Équipe'), findsOneWidget);
      expect(find.text('Profil de la radio'), findsOneWidget);
    });
  });

  testWidgets("le Chargé des finances n'a pas l'entrée « Équipe »", (
    tester,
  ) async {
    final ws = await makeWorkspace();
    const fin = AuthUser(uid: 'fin', email: 'fin@radio.cd');
    await addMember(ws, fin, Role.chargeFinances);
    auth.signedInUser = fin;
    await pumpApp(tester, size: const Size(400, 800));

    expect(find.byType(HomeShell), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.text('Équipe'), findsNothing);
    expect(find.text('Profil de la radio'), findsOneWidget);
  });

  testWidgets('révocation affichée : effacement, déconnexion, avis neutre', (
    tester,
  ) async {
    final ws = await makeWorkspace();
    const cai = AuthUser(uid: 'cai', email: 'cai@radio.cd');
    await addMember(ws, cai, Role.caissier);
    auth.signedInUser = cai;
    await pumpApp(tester);
    expect(find.byType(HomeShell), findsOneWidget);

    await db.doc('workspaces/$ws/members/cai').update({'status': 'revoked'});
    await tester.pumpAndSettle();

    expect(wipe.calls, 1);
    expect(auth.signOutCalls, 1);
    expect(find.byType(HomeShell), findsNothing);
    expect(
      find.text("Votre accès a été retiré. Fermez puis rouvrez l'application."),
      findsOneWidget,
    );
    // L'écran de connexion reste inaccessible jusqu'au redémarrage.
    expect(find.byType(SignInPage), findsNothing);
    auth.signedInUser = null;
    await tester.pumpAndSettle();
    expect(find.byType(SignInPage), findsNothing);
  });

  testWidgets('« Se déconnecter » efface puis déconnecte, puis avis neutre', (
    tester,
  ) async {
    await makeWorkspace();
    auth.signedInUser = _director;
    await pumpApp(tester);
    expect(find.byType(HomeShell), findsOneWidget);

    await tester.tap(find.text('Se déconnecter'));
    await tester.pumpAndSettle();

    expect(log, ['wipe', 'signOut']);
    expect(find.byType(HomeShell), findsNothing);
    expect(find.byType(SignInPage), findsNothing);
    expect(
      find.text(
        "Vous êtes déconnecté. Fermez puis rouvrez l'application pour vous "
        'reconnecter.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('connecté sans fiche : code d\'invitation puis accueil', (
    tester,
  ) async {
    final ws = await makeWorkspace();
    final invite = await workspaces.createInvite(
      workspaceId: ws,
      createdByUid: _director.uid,
      email: 'awa@radio.cd',
      role: Role.caissier,
    );
    auth.signedInUser = const AuthUser(uid: 'awa', email: 'awa@radio.cd');
    await pumpApp(tester);
    expect(
      find.text("Votre accès n'a pas encore été accordé."),
      findsOneWidget,
    );

    await tester.tap(find.text("J'ai un code d'invitation"));
    await tester.pumpAndSettle();
    expect(find.byType(ClaimInvitePage), findsOneWidget);
    final fields = find.descendant(
      of: find.byType(ClaimInvitePage),
      matching: find.byType(TextField),
    );
    await tester.enterText(fields.at(0), 'Awa');
    await tester.enterText(fields.at(1), 'ZZZZZZZZZZ');
    await tester.tap(find.text('Rejoindre'));
    await tester.pumpAndSettle();
    expect(
      find.text("Code d'invitation invalide ou déjà utilisé."),
      findsOneWidget,
    );
    expect(auth.signOutCalls, 0);

    await tester.enterText(fields.at(1), invite.code.toLowerCase());
    await tester.tap(find.text('Rejoindre'));
    await tester.pumpAndSettle();

    expect(find.byType(ClaimInvitePage), findsNothing);
    expect(find.byType(HomeShell), findsOneWidget);
    expect(
      (await db.doc('workspaces/$ws/members/awa').get()).data()!['role'],
      'caissier',
    );
    expect(auth.createAccountWithEmailCalls, 0);
  });

  testWidgets("installation non configurée : message et déconnexion", (
    tester,
  ) async {
    auth.signedInUser = _director;
    await pumpApp(tester);

    expect(
      find.text("Cette installation n'est pas encore configurée."),
      findsOneWidget,
    );
    expect(find.byType(HomeShell), findsNothing);
    await tester.tap(find.text('Se déconnecter'));
    await tester.pumpAndSettle();
    expect(auth.signOutCalls, 1);
    expect(find.byType(SignInPage), findsOneWidget);
  });

  testWidgets(
    "l'adhésion n'est pas démontée par la connexion émise en cours de route",
    (tester) async {
      final gated = _GatedRepo(db);
      workspaces = gated;
      final ws = await makeWorkspace();
      final invite = await gated.createInvite(
        workspaceId: ws,
        createdByUid: _director.uid,
        email: 'awa@radio.cd',
        role: Role.caissier,
      );
      auth.signedInUser = null;
      await pumpApp(tester);

      await tester.tap(find.text("J'ai un code d'invitation"));
      await tester.pumpAndSettle();
      expect(find.byType(JoinPage), findsOneWidget);
      final joinState = tester.state(find.byType(JoinPage));

      final fields = find.descendant(
        of: find.byType(JoinPage),
        matching: find.byType(TextField),
      );
      await tester.enterText(fields.at(0), 'Awa');
      await tester.enterText(fields.at(1), 'awa@radio.cd');
      await tester.enterText(fields.at(2), 'motdepasse');
      await tester.enterText(fields.at(3), invite.code);
      await tester.tap(find.text('Rejoindre'));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      // Le compte est créé (connexion émise) et l'adhésion attend.
      expect(auth.createAccountWithEmailCalls, 1);
      expect(gated.claimCalls, 1);
      expect(find.byType(JoinPage), findsOneWidget);
      expect(tester.state(find.byType(JoinPage)), same(joinState));
      expect(find.text('Awa'), findsOneWidget);
      expect(find.byType(HomeShell), findsNothing);

      gated.claimGate.complete();
      await tester.pumpAndSettle();

      expect(find.byType(JoinPage), findsNothing);
      expect(find.byType(HomeShell), findsOneWidget);
      expect(find.text('Équipe'), findsNothing);
      expect(auth.deleteCurrentUserCalls, 0);
    },
  );

  testWidgets('première installation : mène au Directeur dans son espace', (
    tester,
  ) async {
    final gated = _GatedRepo(db)..createGate = Completer<void>();
    workspaces = gated;
    auth.signedInUser = null;
    await pumpApp(tester);

    await tester.tap(find.text('Première installation de la radio'));
    await tester.pumpAndSettle();
    expect(find.byType(SetupPage), findsOneWidget);
    final fields = find.descendant(
      of: find.byType(SetupPage),
      matching: find.byType(TextField),
    );
    await tester.enterText(fields.at(0), 'Radio');
    await tester.enterText(fields.at(1), 'Le Directeur');
    await tester.enterText(fields.at(2), 'directeur@radio.cd');
    await tester.enterText(fields.at(3), 'motdepasse');
    await tester.tap(find.text("Créer l'espace de la radio"));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    // Compte créé et connecté, espace pas encore créé : la page reste.
    expect(auth.createAccountWithEmailCalls, 1);
    expect(find.byType(SetupPage), findsOneWidget);
    expect(
      find.text("Cette installation n'est pas encore configurée."),
      findsNothing,
    );

    gated.createGate!.complete();
    await tester.pumpAndSettle();

    expect(find.byType(SetupPage), findsNothing);
    expect(find.byType(HomeShell), findsOneWidget);
    expect(find.text('Équipe'), findsOneWidget);
  });
}
