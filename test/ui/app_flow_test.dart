import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/app_lock.dart';
import 'package:livre_de_caisse/data/auth_service.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/crash_reporter.dart';
import 'package:livre_de_caisse/data/device_reminders.dart';
import 'package:livre_de_caisse/data/document_outbox.dart';
import 'package:livre_de_caisse/data/member_session.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/data/team_repository.dart';
import 'package:livre_de_caisse/data/workspace_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/release_info.dart' show AppPlatform;
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/app_root.dart';
import 'package:livre_de_caisse/ui/cancelled_payments_page.dart';
import 'package:livre_de_caisse/ui/claim_invite_page.dart';
import 'package:livre_de_caisse/domain/link_state.dart';
import 'package:livre_de_caisse/ui/backup_page.dart';
import 'package:livre_de_caisse/ui/delete_account_page.dart';
import 'package:livre_de_caisse/ui/home_shell.dart';
import 'package:livre_de_caisse/ui/join_page.dart';
import 'package:livre_de_caisse/ui/lock_gate.dart';
import 'package:livre_de_caisse/ui/receipts_page.dart';
import 'package:livre_de_caisse/ui/setup_page.dart';
import 'package:livre_de_caisse/ui/sign_in_page.dart';

import '../helpers/fake_auth_service.dart';
import '../helpers/fake_biometrics.dart';
import '../helpers/fake_reminders.dart';
import '../helpers/flaky_prefs.dart';

const _director = AuthUser(uid: 'dir', email: 'directeur@radio.cd');

class _FakeWipe implements LocalWipe {
  _FakeWipe(this.log);
  final List<String> log;
  int calls = 0;
  bool fails = false;

  /// Si renseigné, l'effacement attend ce signal.
  Completer<void>? gate;

  @override
  Future<void> wipe() async {
    calls++;
    log.add('wipe');
    await gate?.future;
    if (fails) throw StateError('un autre onglet');
  }
}

class _LoggingAuth extends FakeAuthService {
  _LoggingAuth(this.log);
  final List<String> log;
  bool signOutFails = false;

  @override
  Future<void> reauthenticate(String password) {
    log.add('mot de passe');
    return super.reauthenticate(password);
  }

  @override
  Future<void> deleteCurrentUser({String? uid}) async {
    await super.deleteCurrentUser(uid: uid);
    log.add('compte');
  }

  @override
  Future<void> signOut() async {
    log.add('signOut');
    if (signOutFails) throw const AuthFailure('Une erreur est survenue.');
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
  late _LoggingAuth auth;
  late WorkspaceRepository workspaces;
  late _FakeWipe wipe;
  late List<String> log;
  late FlakyPrefs reminderPrefs;
  late FakeNotifications notifications;
  late FakeReminderSource reminderSource;
  late DeviceReminders reminders;

  /// L'application rouverte : seul ce que l'appareil a gardé reste.
  DeviceReminders reopenReminders() => DeviceReminders(
    source: reminderSource,
    platform: notifications,
    prefs: () async => reminderPrefs,
  );

  setUp(() {
    reminderPrefs = FlakyPrefs();
    notifications = FakeNotifications();
    reminderSource = FakeReminderSource();
    reminders = reopenReminders();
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
    CashServices? cash,
    CrashReporter? crashes,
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
            cash: cash ?? CashServices.fromFirestore(db),
            lock: AppLock(),
            reminders: reminders,
            crashes: crashes,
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
    List<String> bookIds = const ['b1'],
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
          bookIds: bookIds,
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
    expect(log, ['wipe', 'signOut']);
    expect(find.textContaining('Vous êtes déconnecté.'), findsOneWidget);
    expect(find.byType(SignInPage), findsNothing);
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

  testWidgets(
    'facture, paiement, reçu en un geste, puis paiement annulé par le '
    'Caissier : reçu et fiche annulés, argent ressorti, Directeur averti',
    (tester) async {
      // Aucune imprimante ici : l'aperçu du PDF échoue tout de suite.
      const printing = MethodChannel('net.nfet.printing');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        printing,
        (_) async => throw PlatformException(code: 'absent'),
      );
      addTearDown(() => messenger.setMockMethodCallHandler(printing, null));

      final ws = await makeWorkspace();
      for (final (uid, name, role) in [
        ('fin', 'Fatou', Role.chargeFinances),
        ('cai', 'Bob', Role.caissier),
      ]) {
        await db
            .doc('workspaces/$ws/members/$uid')
            .set(
              Member(
                uid: uid,
                displayName: name,
                email: '$uid@radio.cd',
                role: role,
                bookIds: const ['b1'],
              ).toMap(),
            );
      }
      await db
          .doc('workspaces/$ws/books/b1')
          .set(
            Book(
              id: 'b1',
              name: 'Caisse principale',
              type: BookType.caisseEspeces,
              color: 0xFF1565C0,
              archived: false,
              openingUsdCents: 10000,
              openingCdfCents: 0,
              balanceUsdCents: 10000,
              balanceCdfCents: 0,
              createdAt: DateTime.utc(2026),
            ).toCreateMap(lastAuditId: 'a'),
          );

      await db.collection('workspaces/$ws/rates').add({
        'at': DateTime.utc(2026, 1, 2),
        'rateX100': 284550,
        'setByUid': 'dir',
        'setByName': 'Le Directeur',
        'note': '',
        'lastAuditId': 'a',
      });

      Finder k(String key) => find.byKey(Key(key));
      Future<Map<String, dynamic>> one(String path) async =>
          (await db.doc(path).get()).data()!;
      Future<List<Map<String, dynamic>>> all(String collection) async => [
        for (final d
            in (await db.collection('workspaces/$ws/$collection').get()).docs)
          {...d.data(), 'id': d.id},
      ];
      Future<int> balance() async =>
          (await one('workspaces/$ws/books/b1'))['balanceUsdCents'] as int;

      // L'aperçu du PDF peut s'animer sans fin : on avance le temps simulé d'une
      // durée fixe, sans attendre la fin des animations ni aucune durée réelle.
      Future<void> flow() async {
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      Future<void> tap(Finder target) async {
        await tester.ensureVisible(target);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(target);
        await flow();
      }

      Future<void> go(String label) => tap(
        find.descendant(
          of: find.byType(NavigationRail),
          matching: find.text(label),
        ),
      );

      Finder inside(Finder of, String text) =>
          find.descendant(of: of, matching: find.textContaining(text));

      // Chaque personne ouvre l'application à son nom.
      Future<void> openAs(AuthUser user) async {
        await tester.pumpWidget(const SizedBox());
        auth = _LoggingAuth(log)..signedInUser = user;
        final prefs = await SharedPreferences.getInstance();
        await pumpApp(
          tester,
          size: const Size(1200, 2400),
          cash: CashServices.fromFirestore(
            db,
            outbox: Outbox(prefs),
            documentOutbox: DocumentOutbox(prefs),
          ),
        );
        expect(find.byType(HomeShell), findsOneWidget);
      }

      const cashier = AuthUser(uid: 'cai', email: 'cai@radio.cd');

      // Le Directeur saisit le dernier numéro de reçu du carnet.
      final year = DateTime.now().year;
      await openAs(_director);
      await go('Documents');
      await tap(k('menu-receipts'));
      expect(find.byType(ReceiptsPage), findsOneWidget);
      await tap(k('receipts-first-number'));
      await tester.enterText(k('seed-receipt'), '0150/DR-RTC-MALI/$year');
      await tap(k('numbering-save'));

      // Le Chargé des finances crée la facture : sa fiche publique part avec elle.
      await openAs(const AuthUser(uid: 'fin', email: 'fin@radio.cd'));
      await go('Documents');
      await tap(k('new-document'));
      await tap(k('new-invoice'));
      await tester.enterText(k('doc-number'), '0145/DR-RTC-MALI/$year');
      await tester.enterText(k('doc-client'), 'WCS/PNKB');
      await tap(
        find.descendant(of: k('doc-currency'), matching: find.text('USD')),
      );
      await tester.enterText(k('line-qty-0'), '60');
      await tester.enterText(k('line-designation-0'), 'Diffusion');
      await tester.enterText(k('line-price-0'), '3');
      await tester.pump();
      await tap(k('doc-save'));
      final docId = (await all('documents')).single['id'] as String;
      expect((await one('verifications/$docId'))['status'], 'valid');

      // Le Caissier encaisse, puis émet le reçu d'un seul geste.
      await openAs(cashier);
      await go('Documents');
      await tap(k('document-$docId'));
      await tap(k('payment-add'));
      await tap(k('pay-save'));
      expect(await balance(), 10000 + 18000);
      await tap(k('receipt-offer-issue'));

      final number = '0151/DR-RTC-MALI/$year';
      final paid = (await all('payments')).single;
      final payId = paid['id'] as String, receiptId = '$payId-1';
      final receiptPath = 'workspaces/$ws/receipts/$receiptId';
      expect(paid['receiptId'], receiptId);
      expect((await all('receipts')).single['id'], receiptId);
      final receipt = await one(receiptPath);
      expect((receipt['number'], receipt['status']), (number, 'active'));
      expect((receipt['amountCents'], receipt['currency']), (18000, 'USD'));
      expect((receipt['payer'], receipt['docId']), ('WCS/PNKB', docId));
      expect(receipt['createdByUid'], 'cai');
      final fiche = await one('verifications/$receiptId');
      expect((fiche['number'], fiche['status']), (number, 'valid'));
      expect(find.text('Reçu n° $number'), findsOneWidget);

      // Il est dans la liste des reçus, actif.
      await tap(find.byType(BackButton).last);
      await tap(k('menu-receipts'));
      final row = k('receipt-$receiptId');
      expect(inside(row, 'Reçu n° $number'), findsOneWidget);
      expect(inside(row, 'ANNULÉ'), findsNothing);
      await tap(find.byType(BackButton).last);

      // Le même Caissier annule le paiement : son reçu suit, dans le même lot.
      await tap(k('document-$docId'));
      await tap(k('payment-cancel-$payId'));
      await tester.enterText(k('payment-cancel-reason'), 'Billet refusé');
      await tap(k('payment-cancel-yes'));

      final cancelled = await one('workspaces/$ws/payments/$payId');
      expect(cancelled['status'], 'cancelled');
      expect(await all('receipts'), hasLength(1));
      final kept = await one(receiptPath);
      expect((kept['number'], kept['status']), (number, 'cancelled'));
      expect(
        (kept['cancelledByUid'], kept['cancelReason']),
        ('cai', 'Billet refusé'),
      );
      expect((await one('verifications/$receiptId'))['status'], 'cancelled');
      // La facture, elle, reste valide pour qui la vérifie.
      expect((await one('verifications/$docId'))['status'], 'valid');
      // Contre-écriture : les deux lignes restent, le solde revient.
      expect(
        {
          for (final o in await all('books/b1/operations'))
            o['id']: (o['kind'], o['amountCents'], o['status']),
        },
        {
          paid['opId']: ('in', 18000, 'active'),
          cancelled['cancelOpId']: ('out', 18000, 'active'),
        },
      );
      expect(await balance(), 10000);
      expect(find.text('Reçu n° $number (annulé)'), findsOneWidget);

      await tap(find.byType(BackButton).last);
      await tap(k('menu-receipts'));
      expect(inside(row, 'ANNULÉ'), findsOneWidget);

      // Le Directeur est averti à l'accueil, et retrouve le reçu annulé.
      await openAs(_director);
      expect(inside(k('nav-home-badge'), '1'), findsOneWidget);
      await tap(k('alert-cancelled-payments'));
      expect(find.byType(CancelledPaymentsPage), findsOneWidget);
      final alert = k('cancelled-$payId');
      expect(inside(alert, 'Annulé par Bob'), findsOneWidget);
      expect(inside(alert, 'Motif : Billet refusé'), findsOneWidget);
      await tap(find.byType(BackButton).last);
      await go('Documents');
      await tap(k('menu-receipts'));
      await tap(row);
      expect(find.text('ANNULÉ'), findsOneWidget);
      expect(find.text('Billet refusé'), findsOneWidget);
    },
  );

  group('déconnexion en cours', () {
    Future<void> start(WidgetTester tester) async {
      await makeWorkspace();
      auth.signedInUser = _director;
      await pumpApp(tester, size: const Size(400, 800));
      wipe.gate = Completer();
      await tester.ensureVisible(find.byTooltip('Se déconnecter'));
      await tester.tap(find.byTooltip('Se déconnecter'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }

    testWidgets('dite, avec un indicateur et sans bouton', (tester) async {
      await start(tester);
      expect(find.text('Déconnexion en cours…'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byType(HomeShell), findsNothing);
      expect(find.byType(FilledButton), findsNothing);
      expect(log, ['wipe']);

      wipe.gate!.complete();
      await tester.pumpAndSettle();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.textContaining('Vous êtes déconnecté.'), findsOneWidget);
      expect(log, ['wipe', 'signOut']);
    });

    testWidgets('un second appui ne relance rien', (tester) async {
      await makeWorkspace();
      auth.signedInUser = _director;
      await pumpApp(tester);
      wipe.gate = Completer();
      final again = tester.widget<HomeShell>(find.byType(HomeShell)).onSignOut;
      await tester.tap(find.text('Se déconnecter'));
      await tester.pump();
      again();
      await tester.pump();
      wipe.gate!.complete();
      await tester.pumpAndSettle();
      expect(log, ['wipe', 'signOut']);
    });
  });

  group('rappels', () {
    const cai = AuthUser(uid: 'cai', email: 'cai@radio.cd');
    late String ws;

    /// L'accueil d'un Caissier, un rappel programmé.
    Future<void> open(WidgetTester tester) async {
      ws = await makeWorkspace();
      await addMember(ws, cai, Role.caissier);
      auth.signedInUser = cai;
      await reminders.turnOn('cai');
      await pumpApp(tester);
      expect(find.byType(HomeShell), findsOneWidget);
      expect(notifications.scheduled, hasLength(1));
    }

    testWidgets("éteints : rien n'est demandé ni lu à l'ouverture", (
      tester,
    ) async {
      await makeWorkspace();
      auth.signedInUser = _director;
      await pumpApp(tester);
      expect(notifications.requests, 0);
      expect(reminderSource.reads, isEmpty);
    });

    testWidgets("l'accueil n'attend pas le calcul", (tester) async {
      ws = await makeWorkspace();
      await addMember(ws, cai, Role.caissier);
      auth.signedInUser = cai;
      await reminders.turnOn('cai');
      reminderSource.gate = Completer();
      await pumpApp(tester);
      expect(find.byType(HomeShell), findsOneWidget);
      reminderSource.gate!.complete();
      await tester.pumpAndSettle();
      expect(notifications.scheduled, hasLength(1));
    });

    testWidgets("accès retiré : aucune erreur à l'accueil", (tester) async {
      ws = await makeWorkspace();
      await addMember(ws, cai, Role.caissier);
      auth.signedInUser = cai;
      await reminders.turnOn('cai');
      notifications.now = ReminderAccess.denied;
      await pumpApp(tester);
      expect(tester.takeException(), isNull);
      expect(find.byType(SnackBar), findsNothing);
      expect(find.textContaining('notifications'), findsNothing);
      expect(reminderSource.reads, isEmpty);
    });

    testWidgets('au retour au premier plan, recalculés si besoin', (
      tester,
    ) async {
      reminderSource.answer = null;
      ws = await makeWorkspace();
      await addMember(ws, cai, Role.caissier);
      auth.signedInUser = cai;
      await reminders.turnOn('cai');
      await pumpApp(tester);
      expect(reminderSource.reads, hasLength(1));
      // Un vieil échec : la reprise du premier plan suffit à réessayer.
      reminderPrefs.device['reminders.state'] =
          (reminderPrefs.device['reminders.state']! as String).replaceFirst(
            RegExp(r'"failedMs":\d+'),
            '"failedMs":1',
          );
      await reminderPrefs.reload();
      reminders = reopenReminders();
      await tester.pumpWidget(const SizedBox());
      reminderSource.answer = [reminder()];
      notifications.now = ReminderAccess.denied;
      await pumpApp(tester);
      expect(reminderSource.reads, hasLength(1));
      notifications.now = ReminderAccess.granted;
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpAndSettle();
      expect(reminderSource.reads, hasLength(2));
      expect(notifications.scheduled, hasLength(1));
    });

    testWidgets('depuis « Réglages » : activés avec les droits du moment', (
      tester,
    ) async {
      await makeWorkspace();
      auth.signedInUser = _director;
      await pumpApp(tester);
      await tester.tap(find.byTooltip('Réglages'));
      await tester.pumpAndSettle();
      final button = find.byKey(const Key('reminders-on'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(reminderSource.reads.single.uid, 'dir');
      expect(notifications.scheduled, hasLength(1));
    });

    testWidgets('« Réglages » du Directeur : la sauvegarde', (tester) async {
      await makeWorkspace();
      auth.signedInUser = _director;
      await pumpApp(tester);
      await tester.tap(find.byTooltip('Réglages'));
      await tester.pumpAndSettle();
      final entry = find.byKey(const Key('settings-backup'));
      await tester.ensureVisible(entry);
      await tester.pumpAndSettle();
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(find.byType(BackupPage), findsOneWidget);
      expect(find.byKey(const Key('backup-start')), findsOneWidget);
    });

    testWidgets("« Réglages » d'un caissier : pas de sauvegarde", (
      tester,
    ) async {
      await open(tester);
      await tester.tap(find.byTooltip('Réglages'));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView).last, const Offset(0, -2000));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('settings-backup')), findsNothing);
    });

    for (final fails in [false, true]) {
      final how = fails ? ', même effacement manqué' : '';
      testWidgets('déconnexion : retirés$how', (tester) async {
        await open(tester);
        wipe.fails = fails;
        await tester.tap(find.text('Se déconnecter'));
        await tester.pumpAndSettle();
        expect(notifications.scheduled, isEmpty);
        expect(auth.signOutCalls, 1);
      });

      testWidgets('révocation : retirés$how', (tester) async {
        await open(tester);
        wipe.fails = fails;
        await db.doc('workspaces/$ws/members/cai').update({
          'status': 'revoked',
        });
        await tester.pumpAndSettle();
        expect(notifications.scheduled, isEmpty);
        expect(auth.signOutCalls, 1);
      });
    }

    testWidgets("retrait bloqué : la déconnexion n'attend pas sans fin", (
      tester,
    ) async {
      await open(tester);
      notifications.clearGate = Completer();
      await tester.tap(find.text('Se déconnecter'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(find.textContaining('Vous êtes déconnecté.'), findsOneWidget);
      // Tenté encore une fois à la fermeture de la session, sans plus attendre.
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('dernier livre perdu : retirés', (tester) async {
      await open(tester);
      reminderSource.answer = null;
      await db.doc('workspaces/$ws/members/cai').update({
        'bookIds': <String>[],
      });
      await tester.pumpAndSettle();
      expect(find.byType(HomeShell), findsOneWidget);
      expect(notifications.scheduled, isEmpty);
    });

    testWidgets('fiche supprimée : retirés', (tester) async {
      await open(tester);
      await db.doc('workspaces/$ws/members/cai').delete();
      await tester.pumpAndSettle();
      expect(notifications.scheduled, isEmpty);
    });

    testWidgets('session finie ailleurs, puis une autre personne', (
      tester,
    ) async {
      await open(tester);
      await tester.pumpWidget(const SizedBox());
      reminders = reopenReminders();
      auth.signedInUser = null;
      await pumpApp(tester);
      expect(find.byType(SignInPage), findsOneWidget);
      expect(notifications.scheduled, isEmpty);

      auth.signedInUser = _director;
      await tester.pumpAndSettle();
      expect(find.byType(HomeShell), findsOneWidget);
      expect(notifications.scheduled, isEmpty);
      expect(await reminders.isOn('dir'), isFalse);
    });
  });

  group('supprimer son compte', () {
    const cai = AuthUser(uid: 'cai', email: 'cai@radio.cd');
    const half =
        'Votre accès est supprimé, mais pas encore votre compte. Réessayez.';
    late String ws;
    late CashServices cash;
    late Outbox outbox;

    Finder k(String key) => find.byKey(Key(key));

    setUp(() async {
      ws = await makeWorkspace();
      await addMember(ws, cai, Role.caissier);
      outbox = Outbox(await SharedPreferences.getInstance());
      cash = CashServices.fromFirestore(db, outbox: outbox);
      auth.signedInUser = cai;
    });

    Future<bool> hasFile() async =>
        (await db.doc('workspaces/$ws/members/cai').get()).exists;

    Future<void> tap(WidgetTester tester, Finder target) async {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    /// Sans attendre que l'écran se fige : l'indicateur tourne sous la question.
    Future<void> tapAsked(WidgetTester tester, Finder target) async {
      await tester.ensureVisible(target);
      await tester.pump();
      await tester.tap(target);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 250));
      }
      expect(tester.takeException(), isNull);
    }

    Future<void> openSettings(WidgetTester tester) async {
      await tap(tester, find.byTooltip('Réglages'));
      await tester.drag(find.byType(ListView).last, const Offset(0, -3000));
      await tester.pumpAndSettle();
    }

    Future<void> open(WidgetTester tester) async {
      await pumpApp(tester, cash: cash);
      await openSettings(tester);
      await tap(tester, k('settings-delete-account'));
      expect(find.byType(DeleteAccountPage), findsOneWidget);
    }

    Future<void> submit(WidgetTester tester, {bool asked = false}) async {
      await tester.enterText(k('delete-account-password'), 'secret');
      await tester.enterText(k('delete-account-word'), 'SUPPRIMER');
      await (asked ? tapAsked : tap)(tester, k('delete-account-yes'));
    }

    testWidgets('des réglages à la fin : fiche, compte, puis appareil', (
      tester,
    ) async {
      await AppLock(
        rounds: 2,
        compute: <M, R>(work, message) async => work(message),
      ).enable('cai', '482915');
      await open(tester);
      // Plus rien de l'accueil dessous : aucune saisie ne peut partir.
      expect(find.byType(HomeShell, skipOffstage: false), findsNothing);
      wipe.gate = Completer<void>();
      await tester.enterText(k('delete-account-password'), 'secret');
      await tester.enterText(k('delete-account-word'), 'SUPPRIMER');
      await tester.ensureVisible(k('delete-account-yes'));
      await tester.tap(k('delete-account-yes'));
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byType(SignInPage), findsNothing);
        expect(find.byType(HomeShell), findsNothing);
      }
      expect(log, ['mot de passe', 'compte', 'wipe']);
      expect(await hasFile(), isFalse);
      expect(
        find.text('Effacement des données de cet appareil…'),
        findsOneWidget,
      );
      wipe.gate!.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining('Votre compte est supprimé'), findsOneWidget);
      expect(find.text('Réessayer'), findsNothing);
      expect(await AppLock().status('cai'), LockStatus.off);
      expect(find.byType(SignInPage), findsNothing);
    });

    testWidgets('les plantages notés sur l\'appareil partent aussi', (
      tester,
    ) async {
      final prefs = FlakyPrefs();
      final crashes = CrashReporter(
        platform: AppPlatform.web,
        db: () => throw StateError('service absent'),
        prefs: () async => prefs,
      );
      await pumpApp(tester, cash: cash, crashes: crashes);
      crashes.record(StateError('x'), StackTrace.empty);
      await crashes.flush();
      expect(prefs.device[crashReportsKey], contains('StateError'));
      await openSettings(tester);
      await tap(tester, k('settings-delete-account'));
      await submit(tester);
      expect(find.textContaining('Votre compte est supprimé'), findsOneWidget);
      expect(prefs.device[crashReportsKey], isNot(contains('StateError')));
    });

    testWidgets('retour : accueil rendu, rien de supprimé', (tester) async {
      await open(tester);
      await tap(tester, k('delete-account-back'));
      expect(find.byType(HomeShell), findsOneWidget);
      expect(await hasFile(), isTrue);
      expect(log, isEmpty);
    });

    testWidgets('le Directeur : pas de bouton, une adresse', (tester) async {
      auth.signedInUser = _director;
      await pumpApp(tester, cash: cash);
      await openSettings(tester);
      expect(k('settings-delete-account'), findsNothing);
      expect(
        find.text(
          "Vous êtes le Directeur : sans vous, l'espace n'aurait plus de "
          'responsable. Écrivez à radio@maniemalibertes.org.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('saisie refusée gardée ici : la question avant tout', (
      tester,
    ) async {
      await outbox.add(
        const OutboxEntry(
          bookName: 'Caisse',
          bookId: 'b1',
          opId: 'o1',
          label: 'Entrée fictive',
          dateLabel: '21/12/2026',
          firedAtMs: 1,
          byUid: 'cai',
        ),
      );
      await outbox.refuse('o1');
      await open(tester);
      await submit(tester, asked: true);
      expect(find.text('Des saisies seront perdues'), findsOneWidget);
      expect(log, isEmpty);
      await tapAsked(tester, find.text('Garder mon compte'));
      expect(log, isEmpty);
      expect(await hasFile(), isTrue);
      await tapAsked(tester, k('delete-account-yes'));
      await tapAsked(tester, find.text('Supprimer quand même'));
      expect(log, ['mot de passe', 'compte', 'wipe']);
    });

    testWidgets('écriture sans réponse du serveur : la question', (
      tester,
    ) async {
      await open(tester);
      unawaited(cash.pendingWrites.track(Completer<void>().future));
      await submit(tester, asked: true);
      expect(find.textContaining('pas encore été envoyées'), findsOneWidget);
      expect(find.textContaining('supprimez votre compte'), findsOneWidget);
      expect(log, isEmpty);
    });

    testWidgets('à moitié : à la reconnexion, on peut finir', (tester) async {
      auth.deleteCurrentUserFails = true;
      await open(tester);
      await submit(tester);
      expect(find.text(half), findsOneWidget);
      expect(await hasFile(), isFalse);
      expect(wipe.calls, 0);

      // L'application rouverte.
      await tester.pumpWidget(const SizedBox());
      await pumpApp(tester, cash: cash);
      expect(k('no-member-delete-account'), findsOneWidget);
      await tap(tester, find.text("J'ai un code d'invitation"));
      await tap(tester, k('claim-delete-account'));
      expect(find.byType(ClaimInvitePage), findsNothing);
      auth.deleteCurrentUserFails = false;
      log.clear();
      await submit(tester);
      expect(log, ['mot de passe', 'compte', 'wipe']);
      expect(find.textContaining('Votre compte est supprimé'), findsOneWidget);
    });

    testWidgets('effacement manqué : dit, et refait sur place', (tester) async {
      wipe.fails = true;
      await open(tester);
      await submit(tester);
      expect(
        find.textContaining("des données n'ont pas pu être effacées"),
        findsOneWidget,
      );
      wipe.fails = false;
      await tap(tester, find.text('Réessayer'));
      expect(wipe.calls, 2);
      expect(
        find.textContaining('les données de la radio sont effacées'),
        findsOneWidget,
      );
      expect(find.text('Réessayer'), findsNothing);
    });

    group('saisies gardées sur cet appareil', () {
      late FlakyPrefs prefs;

      OutboxEntry entry(String id, String by) => OutboxEntry(
        bookName: 'Caisse',
        bookId: 'b1',
        opId: id,
        label: 'Entrée fictive',
        dateLabel: '21/12/2026',
        firedAtMs: 1,
        byUid: by,
      );
      DocumentOutboxEntry document(String id, String by) => DocumentOutboxEntry(
        workspaceId: ws,
        docId: id,
        byUid: by,
        byName: 'Awa',
        action: DocumentOutboxEntry.create,
        snapshot: const {},
        label: 'Facture fictive',
        firedAtMs: 1,
      );

      setUp(() async {
        prefs = FlakyPrefs();
        outbox = Outbox(prefs);
        final documents = DocumentOutbox(prefs);
        cash = CashServices.fromFirestore(
          db,
          outbox: outbox,
          documentOutbox: documents,
        );
        for (final by in ['cai', 'fin']) {
          await outbox.add(entry('o-$by', by));
          await outbox.refuse('o-$by');
          await documents.add(document('d-$by', by));
          await documents.refuse('d-$by', 'motif');
        }
      });

      Iterable<String> left(String uid) =>
          prefs.device.keys.where((k) => k.contains('-$uid'));

      Future<void> delete(WidgetTester tester) async {
        await open(tester);
        await submit(tester, asked: true);
        await tapAsked(tester, find.text('Supprimer quand même'));
        await tester.pumpAndSettle();
      }

      testWidgets('effacées avec le compte, celles des autres gardées', (
        tester,
      ) async {
        await delete(tester);
        expect(left('cai'), isEmpty);
        expect(left('fin'), hasLength(2));
        expect(
          find.textContaining('les données de la radio sont effacées'),
          findsOneWidget,
        );
      });

      testWidgets("l'appareil refuse : dit, et refait sur place", (
        tester,
      ) async {
        prefs.keeps = true;
        await delete(tester);
        expect(
          find.textContaining("des données n'ont pas pu être effacées"),
          findsOneWidget,
        );
        prefs.keeps = false;
        await tap(tester, find.text('Réessayer'));
        // Le reste était effacé : seules les saisies sont refaites.
        expect(wipe.calls, 1);
        expect(left('cai'), isEmpty);
        expect(left('fin'), hasLength(2));
        expect(
          find.textContaining('les données de la radio sont effacées'),
          findsOneWidget,
        );
        expect(find.text('Réessayer'), findsNothing);
      });

      testWidgets('déconnexion : tout reste, comme avant', (tester) async {
        await pumpApp(tester, cash: cash);
        await tap(tester, find.text('Se déconnecter'));
        expect(wipe.calls, 1);
        expect(left('cai'), hasLength(2));
        expect(left('fin'), hasLength(2));
      });
    });

    testWidgets('session finie ailleurs : la page part', (tester) async {
      await open(tester);
      auth.signedInUser = null;
      await tester.pumpAndSettle();
      expect(find.byType(DeleteAccountPage), findsNothing);
      expect(find.byType(SignInPage), findsOneWidget);
      expect(await hasFile(), isTrue);
    });
  });

  group('verrou', () {
    const pin = '482915';
    late FlakyPrefs prefs;
    late AppLock lock;
    late DateTime now;
    late CashServices cash;
    late Future<void> Function() waitForServer;

    setUp(() {
      prefs = FlakyPrefs();
      now = DateTime(2026, 12, 27, 9);
      lock = AppLock(
        prefs: () async => prefs,
        now: () => now,
        rounds: 2,
        compute: <M, R>(work, message) async => work(message),
      );
      cash = CashServices.fromFirestore(db);
      waitForServer = () async {};
    });

    Finder k(String key) => find.byKey(Key(key));

    Future<void> pumpLocked(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final biometrics = FakeBiometrics()..isAvailable = false;
      await tester.pumpWidget(
        LivreDeCaisseApp(
          guard: (child) => LockLayer(
            auth: auth,
            lock: lock,
            biometrics: biometrics,
            now: () => now,
            child: child,
          ),
          home: AppRoot(
            services: AppServices(
              auth: auth,
              workspaces: workspaces,
              session: FirestoreMemberSession(db),
              wipe: wipe,
              organizations: OrganizationRepository(db),
              team: TeamRepository(db),
              cash: cash,
              lock: lock,
              biometrics: biometrics,
              reminders: reminders,
              link: () => Stream.value(LinkState.online),
              pendingWrites: () => Stream.value(0),
              waitForPendingWrites: () => waitForServer(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    Future<void> tap(WidgetTester tester, Finder target) async {
      await tester.tap(target);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    Future<void> openDirector(WidgetTester tester) async {
      await makeWorkspace();
      auth.signedInUser = _director;
      await lock.enable('dir', pin);
      await pumpLocked(tester);
      expect(k('lock-screen'), findsOneWidget);
      expect(find.byType(HomeShell), findsNothing);
    }

    Future<void> forgot(WidgetTester tester) async {
      await tap(tester, k('lock-forgotten'));
      await tap(tester, k('forgotten-yes'));
    }

    testWidgets('le bon code ouvre l\'accueil', (tester) async {
      await openDirector(tester);
      await tester.enterText(k('lock-pin'), pin);
      await tap(tester, k('lock-open'));
      expect(find.byType(HomeShell), findsOneWidget);
    });

    testWidgets("sans connexion : l'écran de connexion, sans verrou", (
      tester,
    ) async {
      await makeWorkspace();
      await lock.enable('dir', pin);
      auth.signedInUser = null;
      await pumpLocked(tester);
      expect(k('lock-screen'), findsNothing);
      expect(find.byType(SignInPage), findsOneWidget);
    });

    testWidgets("connecté à l'instant par mot de passe : pas de code en plus", (
      tester,
    ) async {
      final ws = await makeWorkspace();
      const user = AuthUser(uid: 'uid-awa@radio.cd', email: 'awa@radio.cd');
      await addMember(ws, user, Role.caissier);
      await lock.enable(user.uid, pin);
      auth.signedInUser = null;
      await pumpLocked(tester);
      await tester.enterText(find.byType(TextField).at(0), user.email);
      await tester.enterText(find.byType(TextField).at(1), 'secret-2026');
      await tap(tester, find.widgetWithText(FilledButton, 'Se connecter'));
      expect(k('lock-screen'), findsNothing);
      expect(find.byType(HomeShell), findsOneWidget);
    });

    testWidgets('« Code oublié » : efface, déconnecte, puis retire le code', (
      tester,
    ) async {
      await openDirector(tester);
      await forgot(tester);
      expect(log, ['wipe', 'signOut']);
      expect(k('lock-screen'), findsNothing);
      expect(find.textContaining('Vous êtes déconnecté.'), findsOneWidget);
      expect(prefs.device, isEmpty);
    });

    testWidgets('« Code oublié » avec des saisies non envoyées : la question', (
      tester,
    ) async {
      waitForServer = () async => throw StateError('hors ligne');
      await openDirector(tester);
      await forgot(tester);
      expect(find.text('Se déconnecter ?'), findsOneWidget);
      expect(find.textContaining('perdues définitivement'), findsOneWidget);
      await tap(tester, find.text('Rester connecté'));
      expect(log, isEmpty);
      expect(k('lock-screen'), findsOneWidget);
      expect(await lock.isEnabled('dir'), isTrue);

      await forgot(tester);
      await tap(tester, find.text('Me déconnecter quand même'));
      expect(log, ['wipe', 'signOut']);
      expect(await lock.isEnabled('dir'), isFalse);
    });

    testWidgets("déconnexion refusée : le code reste, et on peut refaire", (
      tester,
    ) async {
      await openDirector(tester);
      auth.signOutFails = true;
      await forgot(tester);
      expect(k('lock-screen'), findsOneWidget);
      expect(
        find.text("La déconnexion n'a pas abouti. Réessayez."),
        findsOneWidget,
      );
      expect(await lock.isEnabled('dir'), isTrue);
      expect(
        find.textContaining('Vous êtes déconnecté', skipOffstage: false),
        findsNothing,
      );

      auth.signOutFails = false;
      await forgot(tester);
      // Les données sont déjà effacées : pas une seconde fois.
      expect(log, ['wipe', 'signOut', 'signOut']);
      expect(k('lock-screen'), findsNothing);
      expect(await lock.isEnabled('dir'), isFalse);
    });

    testWidgets("code que l'appareil refuse d'effacer : dit", (tester) async {
      await openDirector(tester);
      prefs.keeps = true;
      await forgot(tester);
      expect(auth.signOutCalls, 1);
      expect(k('lock-screen'), findsNothing);
      expect(
        find.textContaining("code n'a pas pu être retiré"),
        findsOneWidget,
      );
    });

    testWidgets('page ouverte sous le verrou : rien n\'en ressort', (
      tester,
    ) async {
      await openDirector(tester);
      await tester.enterText(k('lock-pin'), pin);
      await tap(tester, k('lock-open'));
      await tap(tester, find.byTooltip('Réglages'));
      expect(find.text('Réglages'), findsOneWidget);
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      now = now.add(const Duration(seconds: 61));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      await tester.tap(k('lock-forgotten'));
      await tester.pumpAndSettle();
      await tester.tap(k('forgotten-yes'));
      // Dès la première image sans verrou, la page n'y est plus.
      for (var i = 0; i < 40 && k('lock-screen').evaluate().isNotEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(k('lock-screen'), findsNothing);
      expect(find.text('Réglages'), findsNothing);
      expect(find.textContaining('Vous êtes déconnecté.'), findsOneWidget);
      await tester.pumpAndSettle();
    });

    /// La page « Réglages » ouverte au-dessus de l'accueil, déverrouillé.
    Future<void> openSettings(WidgetTester tester) async {
      await openDirector(tester);
      await tester.enterText(k('lock-pin'), pin);
      await tap(tester, k('lock-open'));
      await tap(tester, find.byTooltip('Réglages'));
      expect(find.text('Réglages'), findsOneWidget);
    }

    for (final locked in [true, false]) {
      testWidgets('session fermée ailleurs, ${locked ? 'verrouillé' : 'caché'} '
          ': la page dessous ne se montre jamais', (tester) async {
        await openSettings(tester);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        addTearDown(
          () => tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          ),
        );
        if (locked) {
          now = now.add(const Duration(seconds: 61));
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
        }
        await tester.pumpAndSettle();
        expect(k(locked ? 'lock-screen' : 'lock-cover'), findsOneWidget);

        auth.signedInUser = null;
        for (var i = 0; i < 60; i++) {
          await tester.pump(const Duration(milliseconds: 10));
          expect(find.text('Réglages'), findsNothing, reason: 'image $i');
          expect(find.byType(HomeShell), findsNothing, reason: 'image $i');
        }
        await tester.pumpAndSettle();
        expect(find.byType(SignInPage), findsOneWidget);
      });
    }

    testWidgets("adhésion manquée : sa page reste, avec le motif", (
      tester,
    ) async {
      await makeWorkspace();
      auth.signedInUser = null;
      await pumpLocked(tester);
      await tap(tester, find.text("J'ai un code d'invitation"));
      final fields = find.descendant(
        of: find.byType(JoinPage),
        matching: find.byType(TextField),
      );
      await tester.enterText(fields.at(0), 'Awa');
      await tester.enterText(fields.at(1), 'awa@radio.cd');
      await tester.enterText(fields.at(2), 'motdepasse');
      await tester.enterText(fields.at(3), 'ZZZZZZZZ');
      await tap(tester, find.text('Rejoindre'));
      // Le compte créé pour rien est supprimé : une déconnexion, elle aussi.
      expect(auth.deleteCurrentUserCalls, 1);
      expect(find.byType(JoinPage), findsOneWidget);
      expect(find.text('Awa'), findsOneWidget);
    });

    testWidgets("sans verrou, déconnexion manquée : dite, et à refaire", (
      tester,
    ) async {
      await makeWorkspace();
      auth.signedInUser = _director;
      await pumpLocked(tester);
      auth.signOutFails = true;
      await tap(tester, find.text('Se déconnecter'));
      expect(find.textContaining('Vous êtes déconnecté'), findsNothing);
      expect(
        find.textContaining("la déconnexion n'a pas abouti"),
        findsOneWidget,
      );
      expect(find.byType(HomeShell), findsNothing);

      auth.signOutFails = false;
      await tap(tester, find.text('Réessayer'));
      expect(find.textContaining('Vous êtes déconnecté.'), findsOneWidget);
      expect(log, ['wipe', 'signOut', 'signOut']);
    });
  });
}
