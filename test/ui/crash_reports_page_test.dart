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
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/member_session.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/team_repository.dart';
import 'package:livre_de_caisse/data/workspace_repository.dart';
import 'package:livre_de_caisse/domain/crash_report.dart';
import 'package:livre_de_caisse/domain/link_state.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/release_info.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/app_root.dart';
import 'package:livre_de_caisse/ui/crash_reports_page.dart';
import 'package:livre_de_caisse/ui/settings_page.dart';

import '../helpers/fake_auth_service.dart';
import '../helpers/fake_reminders.dart';
import '../helpers/flaky_prefs.dart';

const _ws = 'w1';
const _none = 'Aucun plantage signalé.';
final _now = DateTime(2026, 12, 28, 9);

CrashReport _r(
  String id, {
  String type = 'StateError',
  String version = '0.8.0',
  String platform = 'web',
  int count = 1,
  int hour = 8,
}) => CrashReport(
  id: id,
  atMs: DateTime(2026, 12, 28, hour).millisecondsSinceEpoch,
  version: version,
  platform: platform,
  type: type,
  stack: 'package:livre_de_caisse/app.dart:12:5\ndart:async/zone.dart:1:1',
  count: count,
);

/// Dépôt dont le test dicte les réponses.
class _FakeReports extends CrashReportRepository {
  _FakeReports() : super(FakeFirebaseFirestore());

  final answers = StreamController<Loaded<List<CrashReport>>>();
  final deleted = <String>[];
  final swept = <DateTime>[];
  bool fails = false;

  @override
  Stream<Loaded<List<CrashReport>>> watch(String ws) => answers.stream;

  @override
  Future<void> delete(String ws, String id) async {
    if (fails) throw StateError('hors ligne');
    deleted.add(id);
  }

  @override
  Future<void> sweep(String ws, DateTime now) async {
    swept.add(now);
    if (fails) throw StateError('hors ligne');
  }
}

Member _member(String uid, String name, Role role) =>
    Member(uid: uid, displayName: name, email: '$uid@radio.cd', role: role);

void main() {
  void screen(WidgetTester tester) {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  group('page', () {
    late _FakeReports reports;
    setUp(() => reports = _FakeReports());

    Future<void> pump(
      WidgetTester tester, [
      Loaded<List<CrashReport>>? first,
    ]) async {
      screen(tester);
      await tester.pumpWidget(
        LivreDeCaisseApp(
          home: CrashReportsPage(
            workspaceId: _ws,
            reports: reports,
            members: () =>
                Stream.value([_member('awa', 'Awa Essai', Role.caissier)]),
            now: () => _now,
          ),
        ),
      );
      if (first != null) reports.answers.add(first);
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
    }

    testWidgets('« aucun » seulement si le serveur a répondu', (tester) async {
      await pump(tester);
      expect(find.text(_none), findsNothing);
      reports.answers.add(const Loaded([], fromCache: true));
      await tester.pump();
      await tester.pump();
      expect(find.text(_none), findsNothing);
      expect(find.textContaining('En attente du réseau'), findsOneWidget);
      reports.answers.add(const Loaded([]));
      await tester.pump();
      await tester.pump();
      expect(find.text(_none), findsOneWidget);
    });

    testWidgets('illisibles : pas « aucun »', (tester) async {
      await pump(tester, const Loaded([], skipped: 2));
      expect(find.text(_none), findsNothing);
      expect(find.textContaining('illisible'), findsOneWidget);
    });

    testWidgets('lecture refusée : dit, pas « aucun »', (tester) async {
      await pump(tester);
      reports.answers.addError(StateError('refusé'));
      await tester.pump();
      await tester.pump();
      expect(find.text(_none), findsNothing);
      expect(find.textContaining('Impossible'), findsOneWidget);
    });

    testWidgets('groupés par signature et version, avec qui, où et quand', (
      tester,
    ) async {
      await pump(
        tester,
        Loaded([
          _r('awa_0', count: 3),
          _r('parti_0', platform: 'windows', count: 2, hour: 7),
          _r('awa_1', version: '0.9.0', hour: 6),
        ]),
      );
      expect(find.byKey(const Key('crash-group-0')), findsOneWidget);
      expect(find.text('StateError'), findsWidgets);
      expect(find.text('Version 0.8.0, 5 fois'), findsOneWidget);
      expect(
        find.text('Awa Essai, web, 28/12/2026 à 08:00, 3 fois'),
        findsOneWidget,
      );
      expect(
        find.text('Personne inconnue, Windows, 28/12/2026 à 07:00, 2 fois'),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(find.text('Version 0.9.0, 1 fois'), 200);
      expect(tester.takeException(), isNull);
    });

    testWidgets('ménage des anciennes à l\'ouverture, une fois', (
      tester,
    ) async {
      reports.fails = true;
      await pump(tester, Loaded([_r('awa_0')]));
      expect(reports.swept, [_now]);
    });

    testWidgets('« Copier » : de quoi réparer, sans le nom', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await pump(tester, Loaded([_r('awa_0', count: 3)]));
      final button = find.byKey(const Key('crash-copy-0'));
      await tester.ensureVisible(button);
      expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
      await tester.tap(button);
      await tester.pump();
      expect(copied, contains('StateError'));
      expect(copied, contains('0.8.0'));
      expect(copied, contains('package:livre_de_caisse/app.dart:12:5'));
      expect(copied, isNot(contains('Awa')));
      expect(copied, isNot(contains('awa')));
      expect(find.text('Plantage copié.'), findsOneWidget);
    });

    testWidgets('« Supprimer » : toutes les fiches du groupe', (tester) async {
      await pump(
        tester,
        Loaded([_r('awa_0'), _r('b_3'), _r('c_0', version: '0.7.0')]),
      );
      final button = find.byKey(const Key('crash-delete-0'));
      await tester.ensureVisible(button);
      expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
      await tester.tap(button);
      await tester.pump();
      expect(reports.deleted, unorderedEquals(['awa_0', 'b_3']));
    });

    testWidgets('suppression manquée : dite', (tester) async {
      await pump(tester, Loaded([_r('awa_0')]));
      reports.fails = true;
      final button = find.byKey(const Key('crash-delete-0'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('pas été supprimé'), findsOneWidget);
    });
  });

  group('réglage', () {
    late FlakyPrefs prefs;
    late CrashReporter crashes;
    setUp(() {
      prefs = FlakyPrefs();
      crashes = CrashReporter(
        platform: AppPlatform.android,
        db: FakeFirebaseFirestore.new,
        prefs: () async => prefs,
      );
    });

    Future<void> pump(WidgetTester tester) async {
      screen(tester);
      await tester.pumpWidget(
        LivreDeCaisseApp(
          home: SettingsPage(sections: [CrashSection(crashes: crashes)]),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    bool value(WidgetTester tester) => tester
        .widget<SwitchListTile>(find.byKey(const Key('crash-switch')))
        .value;

    testWidgets('actif d\'office ; coupé, il le reste', (tester) async {
      await pump(tester);
      expect(find.text('Envoyer les rapports de plantage'), findsOneWidget);
      expect(
        find.text(
          "Ni montant, ni nom de client : l'endroit du programme, la version "
          'et votre compte.',
        ),
        findsOneWidget,
      );
      expect(value(tester), isTrue);
      await tester.tap(find.byKey(const Key('crash-switch')));
      await tester.pumpAndSettle();
      expect(value(tester), isFalse);
      expect(await crashes.isOn(), isFalse);
      expect(find.text('Voir les plantages'), findsNothing);
    });

    testWidgets('refusé par l\'appareil : dit, et rien ne change', (
      tester,
    ) async {
      await pump(tester);
      prefs.refuses = true;
      await tester.tap(find.byKey(const Key('crash-switch')));
      await tester.pumpAndSettle();
      expect(value(tester), isTrue);
      expect(find.textContaining("n'a pas pu être enregistré"), findsOneWidget);
    });
  });

  group('dans l\'application', () {
    late FakeFirebaseFirestore db;
    late FakeAuthService auth;
    late CrashReporter crashes;
    late String ws;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      db = FakeFirebaseFirestore();
      auth = FakeAuthService();
      final prefs = FlakyPrefs();
      crashes = CrashReporter(
        platform: AppPlatform.web,
        db: () => db,
        prefs: () async => prefs,
        now: () => _now,
      );
      ws = await WorkspaceRepository(db).createWorkspace(
        director: const AuthUser(uid: 'dir', email: 'd@radio.cd'),
        name: 'Radio',
        displayName: 'Le Directeur',
      );
      await db
          .doc('workspaces/$ws/members/awa')
          .set(_member('awa', 'Awa Essai', Role.caissier).toMap());
    });

    Future<void> pumpApp(
      WidgetTester tester,
      String? uid, {
      LinkState link = LinkState.online,
    }) async {
      auth.signedInUser = uid == null
          ? null
          : AuthUser(uid: uid, email: '$uid@radio.cd');
      final cash = CashServices.fromFirestore(db);
      await tester.pumpWidget(
        LivreDeCaisseApp(
          home: AppRoot(
            services: AppServices(
              auth: auth,
              workspaces: WorkspaceRepository(db),
              session: FirestoreMemberSession(db),
              wipe: _NoWipe(),
              organizations: OrganizationRepository(db),
              team: TeamRepository(db),
              cash: cash,
              lock: AppLock(),
              reminders: noReminders(cash),
              crashes: crashes,
              crashReports: CrashReportRepository(db),
              link: () => Stream.value(link),
              pendingWrites: () => Stream.value(0),
              waitForPendingWrites: () async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    Future<List<String>> sent() async => [
      for (final d
          in (await db.collection('workspaces/$ws/crashReports').get()).docs)
        d.id,
    ];

    /// Un plantage déjà gardé par l'appareil.
    Future<void> crash(WidgetTester tester) => tester.runAsync(() async {
      crashes.record(StateError('x'), StackTrace.empty);
      await crashes.flush();
    });

    testWidgets('envoyé une fois la personne connectée', (tester) async {
      await crash(tester);
      await pumpApp(tester, 'awa');
      expect((await sent()).single, startsWith('awa_'));
    });

    testWidgets('ni sans connexion à un compte, ni hors ligne', (tester) async {
      await crash(tester);
      await pumpApp(tester, null);
      expect(await sent(), isEmpty);
      await tester.pumpWidget(const SizedBox());
      await pumpApp(tester, 'awa', link: LinkState.offline);
      expect(await sent(), isEmpty);
    });

    Future<void> openSettings(WidgetTester tester) async {
      await tester.tap(find.byTooltip('Réglages'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('crash-switch')),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
    }

    testWidgets('le Directeur ouvre « Plantages »', (tester) async {
      await pumpApp(tester, 'dir');
      await openSettings(tester);
      final entry = find.byKey(const Key('settings-crashes'));
      await tester.ensureVisible(entry);
      await tester.pumpAndSettle();
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(find.text('Plantages'), findsOneWidget);
      expect(find.text(_none), findsOneWidget);
    });

    testWidgets('les autres : l\'interrupteur seulement', (tester) async {
      await pumpApp(tester, 'awa');
      await openSettings(tester);
      expect(find.byKey(const Key('settings-crashes')), findsNothing);
    });
  });
}

class _NoWipe implements LocalWipe {
  @override
  Future<void> wipe() async {}
}
