import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/data/auth_service.dart';
import 'package:livre_de_caisse/data/member_session.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/auth_gate.dart';
import 'package:livre_de_caisse/ui/session_guard.dart';

import '../helpers/fake_auth_service.dart';

class _FakeSession implements MemberSession {
  final StreamController<Member?> controller =
      StreamController<Member?>.broadcast();
  int listeners = 0;

  @override
  Stream<Member?> watchMember(String workspaceId, String uid) {
    return Stream<Member?>.multi((multi) {
      listeners++;
      final sub = controller.stream.listen(multi.add, onError: multi.addError);
      multi.onCancel = () {
        listeners--;
        return sub.cancel();
      };
    });
  }
}

class _FakeWipe implements LocalWipe {
  _FakeWipe(this.log);
  final List<String> log;
  bool throws = false;
  Completer<void>? gate;
  int calls = 0;

  @override
  Future<void> wipe() async {
    calls++;
    log.add('wipe');
    await gate?.future;
    if (throws) throw StateError('wipe impossible');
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

Member _member(MemberStatus status) => Member(
  uid: 'u1',
  displayName: 'Awa',
  email: 'a@b.cd',
  role: Role.caissier,
  status: status,
);

void main() {
  const user = AuthUser(uid: 'u1', email: 'a@b.cd');

  late _FakeSession session;
  late List<String> log;
  late _LoggingAuth auth;
  late _FakeWipe wipe;
  var childBuilt = 0;
  var childBuiltForNonActive = 0;

  Widget app() => MaterialApp(
    home: Scaffold(
      body: AuthGate(
        auth: auth,
        signedOut: const Text('écran de connexion'),
        signedIn: (u) => SessionGuard(
          session: session,
          auth: auth,
          wipe: wipe,
          workspaceId: 'w1',
          user: u,
          retryDelay: const Duration(seconds: 1),
          onSignOut: () => log.add('demande'),
          child: (m) {
            childBuilt++;
            if (m.status != MemberStatus.active) childBuiltForNonActive++;
            return Text('contenu ${m.displayName}');
          },
        ),
      ),
    ),
  );

  setUp(() {
    session = _FakeSession();
    log = [];
    auth = _LoggingAuth(log);
    wipe = _FakeWipe(log);
    childBuilt = 0;
    childBuiltForNonActive = 0;
    auth.signedInUser = user;
  });

  Future<void> start(WidgetTester tester) async {
    await tester.pumpWidget(app());
    await tester.pump();
  }

  testWidgets(
    'avant le premier événement : indicateur neutre, pas de contenu',
    (tester) async {
      await start(tester);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(childBuilt, 0);
    },
  );

  testWidgets('membre actif : affiche child(member)', (tester) async {
    await start(tester);
    session.controller.add(_member(MemberStatus.active));
    await tester.pump();
    expect(find.text('contenu Awa'), findsOneWidget);
    expect(wipe.calls, 0);
    expect(auth.signOutCalls, 0);
  });

  testWidgets('actif puis révoqué : wipe puis signOut une fois chacun, '
      'et l\'écran de connexion revient', (tester) async {
    await start(tester);
    session.controller.add(_member(MemberStatus.active));
    await tester.pump();
    expect(find.text('contenu Awa'), findsOneWidget);

    wipe.gate = Completer<void>();
    session.controller.add(_member(MemberStatus.revoked));
    await tester.pump();
    expect(find.text('Fin de session…'), findsOneWidget);
    expect(auth.signOutCalls, 0);
    wipe.gate!.complete();
    await tester.pumpAndSettle();

    expect(log, ['wipe', 'signOut']);
    expect(wipe.calls, 1);
    expect(auth.signOutCalls, 1);
    expect(find.text('écran de connexion'), findsOneWidget);
    expect(childBuiltForNonActive, 0);
  });

  testWidgets('révoqué répété deux fois : wipe une seule fois', (tester) async {
    await start(tester);
    session.controller.add(_member(MemberStatus.revoked));
    await tester.pump();
    session.controller.add(_member(MemberStatus.revoked));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(wipe.calls, 1);
    expect(auth.signOutCalls, 1);
    expect(childBuilt, 0);
  });

  testWidgets('wipe qui échoue : signOut est tout de même appelé une fois', (
    tester,
  ) async {
    wipe.throws = true;
    await start(tester);
    session.controller.add(_member(MemberStatus.revoked));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(log, ['wipe', 'signOut']);
    expect(auth.signOutCalls, 1);
  });

  testWidgets('aucun document membre : accès non accordé + se déconnecter', (
    tester,
  ) async {
    await start(tester);
    session.controller.add(null);
    await tester.pump();
    expect(
      find.text('Votre accès n\'a pas encore été accordé.'),
      findsOneWidget,
    );
    expect(childBuilt, 0);
    expect(wipe.calls, 0);

    // Comme partout : l'application efface d'abord, puis déconnecte.
    await tester.tap(find.text('Se déconnecter'));
    await tester.pumpAndSettle();
    expect(log, ['demande']);
  });

  testWidgets('erreur du flux : écran neutre, ni contenu ni effacement', (
    tester,
  ) async {
    await start(tester);
    session.controller.addError(StateError('réseau'));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(childBuilt, 0);
    expect(wipe.calls, 0);
    expect(auth.signOutCalls, 0);
  });

  testWidgets('la garde annule son abonnement à la destruction', (
    tester,
  ) async {
    await start(tester);
    expect(session.listeners, 1);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    expect(session.listeners, 0);
  });

  testWidgets('erreur puis événement actif après la reprise : affiche child', (
    tester,
  ) async {
    await start(tester);
    session.controller.addError(StateError('réseau'));
    await tester.pump();
    expect(session.listeners, 0);
    await tester.pump(const Duration(seconds: 1));
    expect(session.listeners, 1);
    session.controller.add(_member(MemberStatus.active));
    await tester.pump();
    expect(find.text('contenu Awa'), findsOneWidget);
    expect(wipe.calls, 0);
    expect(auth.signOutCalls, 0);
  });

  testWidgets('erreurs répétées : un seul abonnement après la reprise', (
    tester,
  ) async {
    await start(tester);
    session.controller.addError(StateError('1'));
    await tester.pump();
    session.controller.addError(StateError('2'));
    await tester.pump(const Duration(seconds: 1));
    expect(session.listeners, 1);
    await tester.pump(const Duration(seconds: 5));
    expect(session.listeners, 1);
  });

  testWidgets('la destruction annule la reprise en attente', (tester) async {
    await start(tester);
    session.controller.addError(StateError('réseau'));
    await tester.pump();
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump(const Duration(seconds: 5));
    expect(session.listeners, 0);
  });

  testWidgets('sans fiche puis actif : reprise normale', (tester) async {
    await start(tester);
    session.controller.add(null);
    await tester.pump();
    expect(find.text('Se déconnecter'), findsOneWidget);
    session.controller.add(_member(MemberStatus.active));
    await tester.pump();
    expect(find.text('contenu Awa'), findsOneWidget);
    expect(find.text('Se déconnecter'), findsNothing);
  });

  testWidgets('autre espace : réabonnement et séquence de nouveau permise', (
    tester,
  ) async {
    var workspace = 'w1';
    late StateSetter set;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            set = setState;
            return SessionGuard(
              session: session,
              auth: auth,
              wipe: wipe,
              workspaceId: workspace,
              user: user,
              onSignOut: () {},
              child: (m) => const Text('contenu'),
            );
          },
        ),
      ),
    );
    await tester.pump();
    session.controller.add(_member(MemberStatus.revoked));
    await tester.pump();
    await tester.pump();
    expect(wipe.calls, 1);

    set(() => workspace = 'w2');
    await tester.pump();
    expect(session.listeners, 1);
    session.controller.add(_member(MemberStatus.revoked));
    await tester.pump();
    await tester.pump();
    expect(wipe.calls, 2);
    expect(auth.signOutCalls, 2);
  });
}
