import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/app_lock.dart';
import 'package:livre_de_caisse/data/auth_service.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/member_session.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/team_repository.dart';
import 'package:livre_de_caisse/data/workspace_repository.dart';
import 'package:livre_de_caisse/domain/link_state.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/app_root.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/ui/home_shell.dart';
import 'package:livre_de_caisse/ui/operation_form.dart';

import '../helpers/fake_auth_service.dart';
import '../helpers/fake_reminders.dart';
import '../helpers/gated_firestore.dart';

const _dir = AuthUser(uid: 'dir', email: 'directeur@radio.cd');
const _director = Member(
  uid: 'dir',
  displayName: 'Awa',
  email: 'directeur@radio.cd',
  role: Role.directeur,
);

const _warning =
    "Des opérations n'ont pas encore été envoyées. Si vous vous déconnectez "
    'maintenant, elles seront perdues définitivement.';

const _notWiped =
    "Déconnecté, mais des données n'ont pas pu être effacées de cet appareil. "
    "Fermez les autres onglets de l'application, puis reconnectez-vous et "
    'déconnectez-vous.';
const _revokedNotWiped =
    "Votre accès a été retiré, mais des données n'ont pas pu être effacées de "
    "cet appareil. Fermez les autres onglets de l'application, puis "
    "reconnectez-vous : l'effacement sera tenté de nouveau.";

const _notWipedApp =
    "Déconnecté, mais des données n'ont pas pu être effacées de cet appareil. "
    "Fermez puis rouvrez l'application, puis reconnectez-vous et "
    'déconnectez-vous.';
const _revokedNotWipedApp =
    "Votre accès a été retiré, mais des données n'ont pas pu être effacées de "
    "cet appareil. Fermez puis rouvrez l'application, puis reconnectez-vous : "
    "l'effacement sera tenté de nouveau.";

/// L'adresse de l'espace ne se lit pas : service injoignable.
class _Unreachable extends WorkspaceRepository {
  _Unreachable(super.db);

  @override
  Future<String?> currentWorkspaceId() async => throw StateError('réseau');
}

class _FakeWipe implements LocalWipe {
  int calls = 0;
  bool fails = false, hangs = false;

  @override
  Future<void> wipe() async {
    calls++;
    if (hangs) await Completer<void>().future;
    if (fails) throw StateError('autre onglet');
  }
}

void main() {
  late GatedFirestore db;
  late FakeAuthService auth;
  late CashServices cash;
  late _FakeWipe wipe;
  late String ws;
  late Future<void> Function() waitForServer;
  late WorkspaceRepository workspaces;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GatedFirestore();
    auth = FakeAuthService()..signedInUser = _dir;
    cash = CashServices.fromFirestore(db);
    wipe = _FakeWipe();
    waitForServer = () async {};
    workspaces = WorkspaceRepository(db);
    ws = await workspaces.createWorkspace(
      director: _dir,
      name: 'Radio',
      displayName: 'Awa',
    );
  });

  Future<void> pumpApp(
    WidgetTester tester, {
    LinkState link = LinkState.online,
    Size size = const Size(1000, 900),
    double textScale = 1,
    bool home = true,
    bool isWeb = true,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: AppRoot(
          isWeb: isWeb,
          services: AppServices(
            auth: auth,
            workspaces: workspaces,
            session: FirestoreMemberSession(db),
            wipe: wipe,
            organizations: OrganizationRepository(db),
            team: TeamRepository(db),
            cash: cash,
            lock: AppLock(),
            reminders: noReminders(cash),
            link: () => Stream.value(link),
            pendingWrites: () => cash.pendingWrites.count,
            waitForPendingWrites: () => waitForServer(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(HomeShell), home ? findsOneWidget : findsNothing);
  }

  /// Lance une écriture que le serveur ne confirme pas.
  Completer<void> startWrite() {
    final gate = db.gate = Completer<void>();
    unawaited(cash.rates.setRate(ws, _director, 280000).catchError((_) {}));
    return gate;
  }

  Future<void> tapSignOut(WidgetTester tester) async {
    await tester.tap(find.text('Se déconnecter'));
    await tester.pumpAndSettle();
  }

  void expectSignedIn() {
    expect(find.byType(HomeShell), findsOneWidget);
    expect(wipe.calls, 0);
    expect(auth.signOutCalls, 0);
  }

  void expectSignedOut() {
    expect(find.byType(HomeShell), findsNothing);
    expect(wipe.calls, 1);
    expect(auth.signOutCalls, 1);
  }

  testWidgets('bandeau en ligne : 1, 2, puis plus rien', (tester) async {
    await pumpApp(tester);
    expect(find.textContaining('en attente'), findsNothing);
    final first = startWrite();
    await tester.pumpAndSettle();
    expect(
      find.text('Synchronisation en cours… 1 opération en attente.'),
      findsOneWidget,
    );
    final second = startWrite();
    await tester.pumpAndSettle();
    expect(
      find.text('Synchronisation en cours… 2 opérations en attente.'),
      findsOneWidget,
    );
    first.complete();
    second.completeError(
      FirebaseException(plugin: 'firestore', code: 'permission-denied'),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('en attente'), findsNothing);
  });

  testWidgets('bandeau hors ligne : avec le nombre', (tester) async {
    await pumpApp(tester, link: LinkState.offline);
    startWrite();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 1500));
    expect(
      find.text(
        'Hors ligne — vos saisies seront synchronisées dès le retour du '
        'réseau. 1 opération en attente.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('rien en attente : déconnexion sans question', (tester) async {
    await pumpApp(tester);
    await tapSignOut(tester);
    expect(find.text(_warning), findsNothing);
    expectSignedOut();
  });

  for (final fails in [false, true]) {
    testWidgets(
      'effacement ${fails ? 'impossible : déconnecté, et dit' : 'réussi : '
                'le message normal'}',
      (tester) async {
        wipe.fails = fails;
        await pumpApp(tester);
        await tapSignOut(tester);
        expectSignedOut();
        expect(find.text(_notWiped), fails ? findsOneWidget : findsNothing);
        expect(
          find.textContaining('Vous êtes déconnecté.'),
          fails ? findsNothing : findsOneWidget,
        );
      },
    );
  }

  testWidgets('effacement sans fin : déconnecté quand même, et dit', (
    tester,
  ) async {
    wipe.hangs = true;
    await pumpApp(tester);
    await tester.tap(find.text('Se déconnecter'));
    // Sans attendre que l'écran se fige : l'indicateur tourne.
    for (var i = 0; i < 9; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(auth.signOutCalls, 0);
    expect(find.text('Déconnexion en cours…'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expectSignedOut();
    expect(find.text(_notWiped), findsOneWidget);
  });

  testWidgets('application installée : fermer et rouvrir, pas d\'onglets', (
    tester,
  ) async {
    wipe.fails = true;
    await pumpApp(tester, isWeb: false);
    await tapSignOut(tester);
    expectSignedOut();
    expect(find.text(_notWipedApp), findsOneWidget);
  });

  testWidgets('application installée, accès retiré : même consigne', (
    tester,
  ) async {
    wipe.fails = true;
    await pumpApp(tester, isWeb: false);
    await db.doc('workspaces/$ws/members/dir').update({'status': 'revoked'});
    await tester.pumpAndSettle();
    expectSignedOut();
    expect(find.text(_revokedNotWipedApp), findsOneWidget);
  });

  for (final (label, set) in [
    ('impossible', () => wipe.fails = true),
    ('sans fin', () => wipe.hangs = true),
  ]) {
    testWidgets('accès retiré, effacement $label : dit', (tester) async {
      await pumpApp(tester);
      set();
      await db.doc('workspaces/$ws/members/dir').update({'status': 'revoked'});
      await tester.pump();
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expectSignedOut();
      expect(find.text(_revokedNotWiped), findsOneWidget);
    });
  }

  group('sans accueil : « Se déconnecter » efface aussi', () {
    final screens = <String, Future<void> Function()>{
      'service injoignable': () async => workspaces = _Unreachable(db),
      'installation non configurée': () async =>
          (await db.collection('config').get()).docs.first.reference.delete(),
      'accès pas encore accordé': () =>
          db.doc('workspaces/$ws/members/dir').delete(),
    };
    for (final MapEntry(key: label, value: prepare) in screens.entries) {
      testWidgets(label, (tester) async {
        await prepare();
        await pumpApp(tester, home: false);
        await tapSignOut(tester);
        expectSignedOut();
        expect(find.textContaining('Vous êtes déconnecté.'), findsOneWidget);
      });

      testWidgets('$label : des saisies attendent, on demande', (tester) async {
        waitForServer = () => Completer<void>().future;
        await prepare();
        await pumpApp(tester, home: false);
        await tester.tap(find.text('Se déconnecter'));
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect(find.text(_warning), findsOneWidget);
        await tester.tap(find.text('Rester connecté'));
        await tester.pumpAndSettle();
        expect((wipe.calls, auth.signOutCalls), (0, 0));
        await tester.tap(find.text('Se déconnecter'));
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Me déconnecter quand même'));
        await tester.pumpAndSettle();
        expectSignedOut();
      });
    }
  });

  testWidgets('après la déconnexion, aucune barre de message ne reste', (
    tester,
  ) async {
    await pumpApp(tester);
    final messenger = ScaffoldMessenger.of(
      tester.element(find.byType(HomeShell)),
    );
    // Un échec de saisie reste affiché jusqu'à ce qu'on le ferme.
    messenger.showSnackBar(
      SnackBar(
        content: const Text('Vente : action refusée.'),
        persist: true,
        action: SnackBarAction(label: 'Fermer', onPressed: () {}),
      ),
    );
    // Et une autre attend derrière.
    messenger.showSnackBar(const SnackBar(content: Text('En file.')));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsOneWidget);
    await tapSignOut(tester);
    expectSignedOut();
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('Vente : action refusée.'), findsNothing);
    await tester.pump(const Duration(seconds: 10));
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('échec non lu et confirmation en cours : rien ne ressort', (
    tester,
  ) async {
    await pumpApp(tester);
    final messenger = ScaffoldMessenger.of(
      tester.element(find.byType(HomeShell)),
    );
    // Chemin réel : un échec tardif, puis une confirmation qui lui passe devant.
    reportOperationFailure(
      Future<void>.error(const OperationException('Motif.')),
      messenger,
      label: 'Vente',
      done: 'enregistrée',
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Vente : motif'), findsOneWidget);
    showOperationConfirmation(messenger, 'Vente ajoutée.');
    await tester.pump();
    await tapSignOut(tester);
    expectSignedOut();
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    expect(find.textContaining('Vente : motif'), findsNothing);
  });

  testWidgets('en attente : « Rester connecté » garde tout', (tester) async {
    await pumpApp(tester);
    final gate = startWrite();
    await tapSignOut(tester);
    expect(find.text(_warning), findsOneWidget);
    expectSignedIn();
    final stay = find.widgetWithText(FilledButton, 'Rester connecté');
    expect(tester.widget<FilledButton>(stay).autofocus, isTrue);
    await tester.tap(stay);
    await tester.pumpAndSettle();
    expect(find.text(_warning), findsNothing);
    expectSignedIn();

    // L'écriture arrive ensuite, et la déconnexion ne demande plus rien.
    gate.complete();
    await tester.pumpAndSettle();
    expect((await db.collection('workspaces/$ws/rates').get()).size, 1);
    await tapSignOut(tester);
    expect(find.text(_warning), findsNothing);
    expectSignedOut();
  });

  testWidgets('en attente : toucher à côté garde la session', (tester) async {
    await pumpApp(tester);
    startWrite();
    await tapSignOut(tester);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.text(_warning), findsNothing);
    expectSignedIn();
  });

  testWidgets('en attente : « Me déconnecter quand même »', (tester) async {
    await pumpApp(tester);
    startWrite();
    await tapSignOut(tester);
    await tester.tap(find.text('Me déconnecter quand même'));
    await tester.pumpAndSettle();
    expectSignedOut();
  });

  testWidgets("écritures d'avant un redémarrage : question après 2 s", (
    tester,
  ) async {
    waitForServer = () => Completer<void>().future;
    await pumpApp(tester);
    await tester.tap(find.text('Se déconnecter'));
    await tester.pump(const Duration(milliseconds: 1900));
    expect(find.text(_warning), findsNothing);
    expectSignedIn();
    // Un second appui pendant l'attente ne double pas la question.
    await tester.tap(find.text('Se déconnecter'));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(find.text(_warning), findsOneWidget);
    expectSignedIn();
  });

  testWidgets('révocation : jamais de question, la question se ferme', (
    tester,
  ) async {
    await pumpApp(tester);
    startWrite();
    await tapSignOut(tester);
    expect(find.text(_warning), findsOneWidget);
    await db.doc('workspaces/$ws/members/dir').update({'status': 'revoked'});
    await tester.pumpAndSettle();
    expect(find.text(_warning), findsNothing);
    expectSignedOut();
  });

  testWidgets('question lisible à 360×640, texte ×1,5', (tester) async {
    await pumpApp(tester, size: const Size(360, 640), textScale: 1.5);
    startWrite();
    await tester.pumpAndSettle();
    // Fenêtre étroite : l'icône seule.
    await tester.tap(find.byTooltip('Se déconnecter'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Rester connecté').hitTestable(), findsOneWidget);
    expect(
      find.text('Me déconnecter quand même').hitTestable(),
      findsOneWidget,
    );
  });
}
