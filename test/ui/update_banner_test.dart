import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart' show LaunchMode;

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/app_lock.dart';
import 'package:livre_de_caisse/data/auth_service.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/member_session.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/team_repository.dart';
import 'package:livre_de_caisse/data/workspace_repository.dart';
import 'package:livre_de_caisse/domain/link_state.dart';
import 'package:livre_de_caisse/domain/release_info.dart';
import 'package:livre_de_caisse/ui/app_root.dart';
import 'package:livre_de_caisse/ui/home_shell.dart';
import 'package:livre_de_caisse/ui/lock_gate.dart';
import 'package:livre_de_caisse/ui/update_banner.dart';

import '../helpers/fake_auth_service.dart';
import '../helpers/fake_biometrics.dart';
import '../helpers/fake_reminders.dart';
import '../helpers/releases.dart';

const _said = 'La version 0.9.0 est disponible.';
const _save = "Enregistrez d'abord votre saisie en cours.";

class _NoWipe implements LocalWipe {
  @override
  Future<void> wipe() async {}
}

void main() {
  late FakeSite site;
  late List<(Uri, LaunchMode, String?)> opened;
  late bool opens;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    site = FakeSite(body: releaseBody());
    opened = [];
    opens = true;
  });

  Future<bool> open(
    Uri url, {
    LaunchMode mode = LaunchMode.platformDefault,
    String? webOnlyWindowName,
  }) async {
    opened.add((url, mode, webOnlyWindowName));
    return opens;
  }

  void screen(WidgetTester tester, {Size size = const Size(400, 800)}) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  Future<void> pumpBanner(
    WidgetTester tester, {
    AppPlatform platform = AppPlatform.android,
    int build = 8,
    Stream<LinkState>? link,
    Stream<int>? pending,
  }) async {
    screen(tester);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: Scaffold(
          body: UpdateBanner(
            updates: site.check(platform: platform, build: build),
            link: () => link ?? Stream.value(LinkState.online),
            pendingWrites: () => pending ?? Stream.value(0),
            open: open,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  group('ce que dit le bandeau', () {
    testWidgets('« Voir » ouvre la page, hors de l\'application', (
      tester,
    ) async {
      await pumpBanner(tester);
      expect(find.text(_said), findsOneWidget);
      expect(find.text(_save), findsNothing);
      expect(find.text('Recharger la page'), findsNothing);
      for (final label in ['Voir', 'Plus tard']) {
        final button = find.widgetWithText(TextButton, label);
        expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
      }
      await tester.tap(find.text('Voir'));
      await tester.pumpAndSettle();
      expect(opened, [
        (
          Uri.parse('https://livredecaissertcmali.web.app/telecharger'),
          LaunchMode.externalApplication,
          null,
        ),
      ]);
    });

    testWidgets("page impossible à ouvrir : l'adresse est dite", (
      tester,
    ) async {
      opens = false;
      await pumpBanner(tester);
      await tester.tap(find.text('Voir'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('livredecaissertcmali.web.app/telecharger'),
        findsOneWidget,
      );
    });

    testWidgets('sur le web : recharger, après avoir enregistré', (
      tester,
    ) async {
      await pumpBanner(tester, platform: AppPlatform.web);
      expect(find.textContaining(_said), findsOneWidget);
      expect(find.textContaining(_save), findsOneWidget);
      expect(find.text('Voir'), findsNothing);
      await tester.tap(find.text('Recharger la page'));
      await tester.pumpAndSettle();
      expect(opened, [(Uri.parse('/'), LaunchMode.platformDefault, '_self')]);
    });

    testWidgets('« Plus tard » le retire, et il ne revient pas', (
      tester,
    ) async {
      await pumpBanner(tester);
      await tester.tap(find.text('Plus tard'));
      await tester.pumpAndSettle();
      expect(find.text(_said), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await pumpBanner(tester);
      expect(find.text(_said), findsNothing);
    });

    testWidgets('à jour, ou inconnu : rien', (tester) async {
      await pumpBanner(tester, build: 9);
      expect(find.byType(TextButton), findsNothing);
      expect(find.byType(Text), findsNothing);
      await tester.pumpWidget(const SizedBox());
      site = FakeSite(body: '<!DOCTYPE html>');
      await pumpBanner(tester);
      expect(find.byType(Text), findsNothing);
    });

    testWidgets('sans fichier pour cet appareil : rien', (tester) async {
      site.body = releaseBody(platforms: ['macos', 'windows']);
      await pumpBanner(tester);
      expect(site.requests, hasLength(1));
      expect(find.byType(Text), findsNothing);
    });
  });

  group('sur le web, recharger est retenu', () {
    const offline = 'Attendez le retour du réseau pour recharger.';
    const waiting =
        "Des saisies attendent l'envoi : attendez avant de recharger.";
    late StreamController<LinkState> link;
    late StreamController<int> pending;

    setUp(() {
      link = StreamController.broadcast();
      pending = StreamController.broadcast();
      addTearDown(link.close);
      addTearDown(pending.close);
    });

    /// L'état du moment, puis chaque changement, comme les vrais flux.
    Stream<T> from<T>(T first, StreamController<T> then) => Stream.multi((out) {
      out.add(first);
      final sub = then.stream.listen(out.add);
      out.onCancel = sub.cancel;
    });

    Future<void> expectHeld(WidgetTester tester, String? why) async {
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining(_said), findsOneWidget);
      for (final text in [offline, waiting]) {
        expect(find.text(text), text == why ? findsOneWidget : findsNothing);
      }
      opened.clear();
      await tester.tap(find.text('Recharger la page'));
      await tester.pumpAndSettle();
      expect(opened, hasLength(why == null ? 1 : 0));
    }

    testWidgets('quand le réseau tombe, puis rendu à son retour', (
      tester,
    ) async {
      await pumpBanner(
        tester,
        platform: AppPlatform.web,
        link: from(LinkState.online, link),
      );
      await expectHeld(tester, null);
      link.add(LinkState.offline);
      await expectHeld(tester, offline);
      link.add(LinkState.online);
      await expectHeld(tester, null);
    });

    testWidgets("tant que des saisies attendent l'envoi", (tester) async {
      await pumpBanner(
        tester,
        platform: AppPlatform.web,
        link: from(LinkState.online, link),
        pending: from(2, pending),
      );
      await expectHeld(tester, waiting);
      pending.add(0);
      await expectHeld(tester, null);
      pending.add(1);
      await expectHeld(tester, waiting);
      // Hors ligne d'abord : sans réseau, rien ne partira.
      link.add(LinkState.offline);
      await expectHeld(tester, offline);
    });

    testWidgets('« Voir », lui, ne quitte pas la page', (tester) async {
      await pumpBanner(tester, pending: from(2, pending));
      await tester.tap(find.text('Voir'));
      await tester.pumpAndSettle();
      expect(opened, hasLength(1));
      expect(find.text(waiting), findsNothing);
    });
  });

  group('quand il demande', () {
    testWidgets('hors ligne, il attend le réseau', (tester) async {
      final link = StreamController<LinkState>();
      addTearDown(link.close);
      link.add(LinkState.offline);
      await pumpBanner(tester, link: link.stream);
      expect(site.requests, isEmpty);
      link.add(LinkState.online);
      await tester.pumpAndSettle();
      expect(site.requests, hasLength(1));
      expect(find.text(_said), findsOneWidget);
    });

    testWidgets('un onglet resté ouvert voit la version sortie depuis', (
      tester,
    ) async {
      site.body = releaseBody(version: '0.8.0', build: 8);
      await pumpBanner(tester, platform: AppPlatform.web);
      expect(find.byType(Text), findsNothing);
      site
        ..body = releaseBody()
        ..now = site.now.add(const Duration(days: 1));
      await tester.pump(const Duration(hours: 1));
      await tester.pumpAndSettle();
      expect(find.textContaining(_said), findsOneWidget);
    });

    testWidgets('au retour au premier plan aussi', (tester) async {
      site.body = releaseBody(version: '0.8.0', build: 8);
      await pumpBanner(tester);
      site
        ..body = releaseBody()
        ..now = site.now.add(const Duration(days: 1));
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpAndSettle();
      expect(find.text(_said), findsOneWidget);
    });
  });

  group("dans l'application", () {
    const awa = AuthUser(uid: 'awa', email: 'awa@radio.cd');
    late FakeFirebaseFirestore db;
    late FakeAuthService auth;
    late AppLock lock;

    setUp(() async {
      db = FakeFirebaseFirestore();
      auth = FakeAuthService();
      lock = AppLock(
        rounds: 2,
        compute: <M, R>(work, message) async => work(message),
      );
      await WorkspaceRepository(db)
          .createWorkspace(director: awa, name: 'Radio', displayName: 'Awa');
    });

    Future<void> pumpApp(
      WidgetTester tester, {
      Size size = const Size(400, 800),
      AppPlatform platform = AppPlatform.android,
    }) async {
      screen(tester, size: size);
      final cash = CashServices.fromFirestore(db);
      final biometrics = FakeBiometrics();
      await tester.pumpWidget(
        LivreDeCaisseApp(
          guard: (child) => LockLayer(
            auth: auth,
            lock: lock,
            biometrics: biometrics,
            child: child,
          ),
          home: AppRoot(
            services: AppServices(
              auth: auth,
              workspaces: WorkspaceRepository(db),
              session: FirestoreMemberSession(db),
              wipe: _NoWipe(),
              organizations: OrganizationRepository(db),
              team: TeamRepository(db),
              cash: cash,
              lock: lock,
              biometrics: biometrics,
              reminders: noReminders(cash),
              updates: site.check(platform: platform),
              link: () => Stream.value(LinkState.online),
              pendingWrites: () => Stream.value(0),
              waitForPendingWrites: () async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    for (final platform in [AppPlatform.android, AppPlatform.web]) {
      for (final size in const [Size(400, 800), Size(1200, 800)]) {
        testWidgets("${platform.name}, ${size.width.toInt()} px : à l'accueil "
            'seulement', (tester) async {
          auth.signedInUser = awa;
          await pumpApp(tester, size: size, platform: platform);
          expect(find.byType(HomeShell), findsOneWidget);
          expect(find.textContaining(_said), findsOneWidget);
          await tester.tap(find.text('Journal'));
          await tester.pumpAndSettle();
          expect(find.textContaining(_said), findsNothing);
          await tester.tap(find.text('Accueil').last);
          await tester.pumpAndSettle();
          expect(find.textContaining(_said), findsOneWidget);
          expect(site.requests, hasLength(1));
        });
      }
    }

    testWidgets('rien avant la connexion', (tester) async {
      auth.signedInUser = null;
      await pumpApp(tester);
      expect(find.byType(HomeShell), findsNothing);
      expect(find.textContaining('est disponible'), findsNothing);
      expect(site.requests, isEmpty);
    });

    testWidgets('rien sous le verrou', (tester) async {
      await lock.enable('awa', '482915');
      auth.signedInUser = awa;
      await pumpApp(tester);
      expect(find.byType(HomeShell, skipOffstage: false), findsOneWidget);
      expect(find.textContaining(_said), findsNothing);
      expect(find.text('Voir'), findsNothing);
    });

    testWidgets('« Réglages » a la même vérification', (tester) async {
      auth.signedInUser = awa;
      await pumpApp(tester);
      await tester.tap(find.byTooltip('Réglages'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Vérifier les mises à jour'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('Vérifier les mises à jour'), findsOneWidget);
    });
  });
}
