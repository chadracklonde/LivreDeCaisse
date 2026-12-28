import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/auth_service.dart';
import 'package:livre_de_caisse/data/team_repository.dart';
import 'package:livre_de_caisse/domain/link_state.dart';
import 'package:livre_de_caisse/ui/delete_account_page.dart';

import '../helpers/fake_auth_service.dart';

const _user = AuthUser(uid: 'cai', email: 'cai@radio.cd');
const _offline = 'La suppression du compte demande une connexion.';
const _half =
    'Votre accès est supprimé, mais pas encore votre compte. Réessayez.';

class _Auth extends FakeAuthService {
  _Auth(this.log);
  final List<String> log;
  Completer<void>? gate;

  @override
  Future<void> reauthenticate(String password) async {
    log.add('mot de passe $password');
    await gate?.future;
    return super.reauthenticate(password);
  }

  @override
  Future<void> deleteCurrentUser({String? uid}) {
    log.add('compte $uid');
    return super.deleteCurrentUser(uid: uid);
  }
}

class _Team extends TeamRepository {
  _Team(this.log) : super(FakeFirebaseFirestore());
  final List<String> log;
  Object? failure;

  @override
  Future<void> leave(String ws, String uid) async {
    log.add('fiche $ws/$uid');
    if (failure case final e?) throw e;
  }
}

void main() {
  late List<String> log;
  late _Auth auth;
  late _Team team;
  late LinkState link;
  late bool agrees;

  /// Compte supprimé : l'application remplace la page.
  late ValueNotifier<bool> gone;

  setUp(() {
    log = [];
    auth = _Auth(log)..signedInUser = _user;
    team = _Team(log);
    link = LinkState.online;
    agrees = true;
    gone = ValueNotifier(false);
  });

  Finder k(String key) => find.byKey(Key(key));

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: ValueListenableBuilder<bool>(
          valueListenable: gone,
          builder: (_, gone, page) => gone ? const SizedBox() : page!,
          child: DeleteAccountPage(
            user: _user,
            workspaceId: 'w1',
            auth: auth,
            team: team,
            link: () => Stream.value(link),
            confirmUnsent: (_) async {
              log.add('question');
              return agrees;
            },
            onBusy: (_) {},
            onDeleted: () {
              log.add('effacement');
              gone.value = true;
            },
            onClose: () => log.add('fermée'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  Future<void> submit(
    WidgetTester tester, {
    String password = 'secret',
    String word = 'SUPPRIMER',
    bool settle = true,
  }) async {
    await tester.enterText(k('delete-account-password'), password);
    await tester.enterText(k('delete-account-word'), word);
    await tester.ensureVisible(k('delete-account-yes'));
    await tester.pumpAndSettle();
    await tester.tap(k('delete-account-yes'));
    settle ? await tester.pumpAndSettle() : await tester.pump();
    expect(tester.takeException(), isNull);
  }

  testWidgets('dit ce qui part et ce qui reste, à 400 px et texte 1,6', (
    tester,
  ) async {
    await pump(tester);
    expect(find.textContaining('cai@radio.cd'), findsOneWidget);
    expect(
      find.text(
        'Votre nom reste sur les opérations que vous avez saisies : ce sont '
        'les comptes de la radio.',
      ),
      findsOneWidget,
    );
    expect(
      tester.getSize(k('delete-account-yes')).height,
      greaterThanOrEqualTo(48),
    );
    expect(log, isEmpty);
  });

  testWidgets('question, mot de passe, fiche, compte, puis effacement', (
    tester,
  ) async {
    await pump(tester);
    await submit(tester);
    expect(log, [
      'question',
      'mot de passe secret',
      'fiche w1/cai',
      'compte cai',
      'effacement',
    ]);
  });

  testWidgets('sans mot de passe, ou sans le mot exact : rien ne part', (
    tester,
  ) async {
    await pump(tester);
    await submit(tester, password: '');
    expect(find.text('Donnez votre mot de passe.'), findsOneWidget);
    for (final word in ['', 'supprimer', 'SUPPRIME']) {
      await submit(tester, word: word);
      expect(find.text('Tapez SUPPRIMER, en majuscules.'), findsOneWidget);
    }
    expect(log, isEmpty);
  });

  testWidgets('mot de passe faux : rien n\'est supprimé', (tester) async {
    auth.reauthenticateFailure = fromFirebaseCode('wrong-password');
    await pump(tester);
    await submit(tester, password: 'faux');
    expect(find.text('E-mail ou mot de passe incorrect.'), findsOneWidget);
    expect(log, ['question', 'mot de passe faux']);
  });

  testWidgets('saisies à garder : tout s\'arrête', (tester) async {
    agrees = false;
    await pump(tester);
    await submit(tester);
    expect(log, ['question']);
    expect(k('delete-account-problem'), findsNothing);
    expect(k('delete-account-yes'), findsOneWidget);
  });

  testWidgets('hors ligne : dit, sans rien demander', (tester) async {
    link = LinkState.offline;
    await pump(tester);
    await submit(tester);
    expect(find.text(_offline), findsOneWidget);
    expect(log, isEmpty);
  });

  testWidgets('réseau coupé au mot de passe : même message', (tester) async {
    auth.reauthenticateFailure = fromFirebaseCode('network-request-failed');
    await pump(tester);
    await submit(tester);
    expect(find.text(_offline), findsOneWidget);
    expect(log, ['question', 'mot de passe secret']);
  });

  for (final (code, text) in [
    ('permission-denied', "rien n'est supprimé"),
    ('unavailable', 'votre accès est peut-être supprimé'),
  ]) {
    testWidgets('fiche, erreur $code : le compte reste', (tester) async {
      team.failure = FirebaseException(plugin: 'cloud_firestore', code: code);
      await pump(tester);
      await submit(tester);
      expect(find.textContaining(text), findsOneWidget);
      expect(log.last, 'fiche w1/cai');
      expect(auth.deleteCurrentUserCalls, 0);
    });
  }

  testWidgets('Directeur malgré tout : refusé, le compte reste', (
    tester,
  ) async {
    team.failure = const CannotModifyDirector();
    await pump(tester);
    await submit(tester);
    expect(find.text(msgDirectorStays), findsOneWidget);
    expect(auth.deleteCurrentUserCalls, 0);
  });

  testWidgets('fiche effacée, compte non : dit, et réessayer finit', (
    tester,
  ) async {
    auth.deleteCurrentUserFails = true;
    await pump(tester);
    await submit(tester);
    expect(find.text(_half), findsOneWidget);
    expect(log, isNot(contains('effacement')));

    // La réponse a pu se perdre : le compte est alors déjà parti.
    auth.reauthenticateFailure = fromFirebaseCode('invalid-credential');
    await submit(tester);
    expect(find.textContaining('peut-être déjà supprimé'), findsOneWidget);
    auth.reauthenticateFailure = fromFirebaseCode('network-request-failed');
    await submit(tester);
    expect(find.text('$_half $_offline'), findsOneWidget);

    auth
      ..reauthenticateFailure = null
      ..deleteCurrentUserFails = false;
    await submit(tester);
    expect(log.last, 'effacement');
  });

  testWidgets('en cours : ni double envoi, ni retour', (tester) async {
    auth.gate = Completer<void>();
    await pump(tester);
    await submit(tester, settle: false);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(k('delete-account-yes'), warnIfMissed: false);
    await tester.tap(k('delete-account-back'));
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(log, ['question', 'mot de passe secret']);
    auth.gate!.complete();
    await tester.pumpAndSettle();
    expect(log.last, 'effacement');
    expect(log, isNot(contains('fermée')));
  });

  testWidgets('page partie pendant la vérification : rien n\'est supprimé', (
    tester,
  ) async {
    auth.gate = Completer<void>();
    await pump(tester);
    await submit(tester, settle: false);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpWidget(const SizedBox());
    auth.gate!.complete();
    await tester.pumpAndSettle();
    expect(log, ['question', 'mot de passe secret']);
  });

  testWidgets('retour : la page se ferme', (tester) async {
    await pump(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(log, ['fermée']);
  });
}
