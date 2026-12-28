import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/app_lock.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/device_reminders.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/team_repository.dart';
import 'package:livre_de_caisse/data/update_check.dart';
import 'package:livre_de_caisse/data/workspace_repository.dart';
import 'package:livre_de_caisse/domain/app_version.dart';
import 'package:livre_de_caisse/domain/link_state.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/release_info.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/home_shell.dart';
import 'package:livre_de_caisse/ui/settings_page.dart';
import 'package:livre_de_caisse/ui/update_banner.dart';

import '../helpers/fake_biometrics.dart';
import '../helpers/fake_reminders.dart';
import '../helpers/flaky_prefs.dart';
import '../helpers/releases.dart';

const _pin = '482915', _other = '730264', _bad = '905731';

/// Le calcul, sans autre isolat : un test de page ne l'attendrait pas.
Future<R> _here<M, R>(FutureOr<R> Function(M) work, M message) async =>
    work(message);

void main() {
  late FlakyPrefs prefs;
  late AppLock lock;
  late FakeBiometrics biometrics;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    prefs = FlakyPrefs();
    biometrics = FakeBiometrics();
    lock = AppLock(prefs: () async => prefs, rounds: 2, compute: _here);
  });

  void screen(WidgetTester tester, Size size, double textScale) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  Future<void> pumpPage(
    WidgetTester tester, {
    Size size = const Size(400, 800),
    double textScale = 1.6,
  }) async {
    screen(tester, size, textScale);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: SettingsPage(
          sections: [
            LockSection(uid: 'awa', lock: lock, biometrics: biometrics),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  Finder k(String key) => find.byKey(Key(key));

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.ensureVisible(k(key));
    await tester.pumpAndSettle();
    await tester.tap(k(key));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  Future<void> type(WidgetTester tester, String key, String text) async {
    await tester.enterText(k(key), text);
    await tester.pump();
  }

  group('Code de l\'application', () {
    testWidgets('sans code : ce qu\'il vaut, et le choisir', (tester) async {
      await pumpPage(tester);
      expect(find.text('Réglages'), findsOneWidget);
      expect(find.text("Code de l'application"), findsOneWidget);
      expect(
        find.text(
          'Ce code arrête un curieux. Il ne protège pas un appareil volé et '
          'déverrouillé par un spécialiste.',
        ),
        findsOneWidget,
      );
      expect(k('lock-enable'), findsOneWidget);
      expect(k('lock-change'), findsNothing);
      expect(k('lock-remove'), findsNothing);
      expect(tester.getSize(k('lock-enable')).height, greaterThanOrEqualTo(48));
    });

    testWidgets('activer : saisi deux fois', (tester) async {
      await pumpPage(tester);
      await tap(tester, 'lock-enable');
      expect(k('pin-current'), findsNothing);

      await type(tester, 'pin-new', '123456');
      await type(tester, 'pin-repeat', '123456');
      await tap(tester, 'pin-ok');
      expect(find.text('Ce code est trop facile à deviner.'), findsOneWidget);

      await type(tester, 'pin-new', _pin);
      await type(tester, 'pin-repeat', _other);
      await tap(tester, 'pin-ok');
      expect(find.text('Les deux codes sont différents.'), findsOneWidget);
      expect(await lock.isEnabled('awa'), isFalse);

      await type(tester, 'pin-repeat', _pin);
      await tap(tester, 'pin-ok');
      expect(k('pin-dialog'), findsNothing);
      expect(find.text('Code actif sur cet appareil.'), findsOneWidget);
      expect(k('lock-change'), findsOneWidget);
      expect(k('lock-remove'), findsOneWidget);
      expect(k('lock-enable'), findsNothing);
      expect(await lock.tryPin('awa', _pin), isA<Unlocked>());
    });

    testWidgets('champs masqués, chiffres seulement, six au plus', (
      tester,
    ) async {
      await pumpPage(tester);
      await tap(tester, 'lock-enable');
      await type(tester, 'pin-new', '48a29 1577');
      final field = tester.widget<TextField>(k('pin-new'));
      expect(field.controller!.text, '482915');
      expect(field.obscureText, isTrue);
      expect(field.enableSuggestions, isFalse);
      expect(field.autocorrect, isFalse);
      expect(field.keyboardType, TextInputType.number);
    });

    testWidgets('stockage refusé : dit pourquoi, pas de verrou', (
      tester,
    ) async {
      prefs.refuses = true;
      await pumpPage(tester);
      await tap(tester, 'lock-enable');
      await type(tester, 'pin-new', _pin);
      await type(tester, 'pin-repeat', _pin);
      await tap(tester, 'pin-ok');
      expect(
        find.text("Cet appareil ne permet pas d'enregistrer un code."),
        findsOneWidget,
      );
      await tap(tester, 'pin-cancel');
      expect(k('lock-enable'), findsOneWidget);
      expect(await lock.isEnabled('awa'), isFalse);
    });

    testWidgets('changer : demande le code actuel', (tester) async {
      await lock.enable('awa', _pin);
      await pumpPage(tester);
      await tap(tester, 'lock-change');
      await type(tester, 'pin-current', _bad);
      await type(tester, 'pin-new', _other);
      await type(tester, 'pin-repeat', _other);
      await tap(tester, 'pin-ok');
      expect(
        find.text('Code incorrect. Encore 4 essais avant une attente.'),
        findsOneWidget,
      );
      // À retaper : masqué, il ne se corrige pas.
      expect(tester.widget<TextField>(k('pin-current')).controller!.text, '');

      await type(tester, 'pin-current', _pin);
      await tap(tester, 'pin-ok');
      expect(k('pin-dialog'), findsNothing);
      expect(find.text('Code changé.'), findsOneWidget);
      expect(await lock.tryPin('awa', _other), isA<Unlocked>());
    });

    testWidgets('retirer : demande le code, incomplet ne compte pas', (
      tester,
    ) async {
      await lock.enable('awa', _pin);
      await pumpPage(tester);
      await tap(tester, 'lock-remove');
      expect(k('pin-new'), findsNothing);
      await type(tester, 'pin-current', '4829');
      await tap(tester, 'pin-ok');
      expect(find.text('Le code a 6 chiffres.'), findsOneWidget);
      await type(tester, 'pin-current', _bad);
      await tap(tester, 'pin-ok');
      expect(find.textContaining('Encore 4 essais'), findsOneWidget);
      await type(tester, 'pin-current', _pin);
      await tap(tester, 'pin-ok');
      expect(k('lock-enable'), findsOneWidget);
      expect(await lock.isEnabled('awa'), isFalse);
    });

    testWidgets("pendant l'enregistrement, la fenêtre ne se ferme pas", (
      tester,
    ) async {
      final gate = Completer<void>();
      Future<R> slow<M, R>(FutureOr<R> Function(M) work, M message) async {
        await gate.future;
        return work(message);
      }

      lock = AppLock(prefs: () async => prefs, rounds: 2, compute: slow);
      await pumpPage(tester);
      await tap(tester, 'lock-enable');
      await type(tester, 'pin-new', _pin);
      await type(tester, 'pin-repeat', _pin);
      await tester.tap(k('pin-ok'));
      await tester.pump();
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.tapAt(const Offset(2, 2));
      await tester.pump(const Duration(seconds: 1));
      expect(k('pin-dialog'), findsOneWidget);
      expect(tester.widget<FilledButton>(k('pin-ok')).onPressed, isNull);
      gate.complete();
      await tester.pumpAndSettle();
      expect(k('pin-dialog'), findsNothing);
      expect(k('lock-change'), findsOneWidget);
    });

    testWidgets('illisible : le dit, sans proposer de le changer', (
      tester,
    ) async {
      prefs.device['lock.awa'] = 'abîmé';
      await pumpPage(tester);
      expect(
        find.textContaining(
          'Le code enregistré sur cet appareil est illisible.',
        ),
        findsOneWidget,
      );
      expect(k('lock-enable'), findsNothing);
      expect(k('lock-change'), findsNothing);
      expect(k('lock-remove'), findsNothing);
    });
  });

  testWidgets('le numéro de version, tout en bas', (tester) async {
    screen(tester, const Size(400, 800), 1.6);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: SettingsPage(
          sections: [
            LockSection(uid: 'awa', lock: lock, biometrics: biometrics),
          ],
          last: const Text('Dernière partie'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final version = find.text(
      'Livre de Caisse, version $appVersion ($appBuild)',
    );
    await tester.scrollUntilVisible(version, 200);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(
      tester.getTopLeft(version).dy,
      greaterThan(tester.getBottomLeft(find.text('Dernière partie')).dy),
    );
    expect(tester.getRect(version).right, lessThanOrEqualTo(400));
  });

  testWidgets("mémoire inaccessible : invérifiable, jamais « aucun code »", (
    tester,
  ) async {
    var broken = true;
    lock = AppLock(
      prefs: () async => broken ? throw StateError('refusé') : prefs,
      rounds: 2,
      compute: _here,
    );
    await pumpPage(tester);
    expect(
      find.textContaining("n'a pas pu être vérifié sur cet appareil"),
      findsOneWidget,
    );
    expect(k('lock-enable'), findsNothing);
    expect(k('lock-change'), findsNothing);

    broken = false;
    await lock.enable('awa', _pin);
    await tester.pumpAndSettle();
    await pumpPage(tester);
    expect(k('lock-change'), findsOneWidget);
  });

  testWidgets('mémoire revenue : « Réessayer » relit', (tester) async {
    var broken = true;
    lock = AppLock(
      prefs: () async => broken ? throw StateError('refusé') : prefs,
    );
    await pumpPage(tester);
    broken = false;
    await tap(tester, 'lock-retry');
    expect(k('lock-enable'), findsOneWidget);
  });

  group('Empreinte', () {
    testWidgets('sans code ou sans capteur : pas proposée', (tester) async {
      await pumpPage(tester);
      expect(k('lock-biometrics-switch'), findsNothing);
      await lock.enable('awa', _pin);
      biometrics.isAvailable = false;
      await tester.pumpWidget(const SizedBox());
      await pumpPage(tester);
      expect(k('lock-biometrics-switch'), findsNothing);
    });

    testWidgets("allumée après un essai réussi, puis éteinte", (tester) async {
      await lock.enable('awa', _pin);
      await pumpPage(tester);
      bool on() =>
          tester.widget<SwitchListTile>(k('lock-biometrics-switch')).value;
      expect(on(), isFalse);

      biometrics.answers = [false];
      await tap(tester, 'lock-biometrics-switch');
      expect(on(), isFalse);
      expect(await lock.biometricsWanted('awa'), isFalse);
      expect(find.textContaining("n'a pas été reconnue"), findsOneWidget);

      biometrics.answers = [true];
      await tap(tester, 'lock-biometrics-switch');
      expect(on(), isTrue);
      expect(await lock.biometricsWanted('awa'), isTrue);
      expect(find.textContaining("n'a pas été reconnue"), findsNothing);

      await tap(tester, 'lock-biometrics-switch');
      expect(on(), isFalse);
      expect(biometrics.asked, 2);
      expect(await lock.biometricsWanted('awa'), isFalse);
    });

    testWidgets("réglage que l'appareil refuse : dit, et inchangé", (
      tester,
    ) async {
      await lock.enable('awa', _pin);
      await pumpPage(tester);
      prefs.refuses = true;
      biometrics.answers = [true];
      await tap(tester, 'lock-biometrics-switch');
      expect(
        find.text("Cet appareil n'a pas pu enregistrer ce réglage."),
        findsOneWidget,
      );
      expect(
        tester.widget<SwitchListTile>(k('lock-biometrics-switch')).value,
        isFalse,
      );
    });
  });

  group('Rappels', () {
    const refused =
        'Les notifications sont coupées pour cette application dans les '
        "réglages de l'appareil.";
    const always =
        "Les rappels datent de la dernière ouverture de l'application avec "
        'une connexion.';
    const me = Member(
      uid: 'awa',
      displayName: 'Awa',
      email: 'awa@radio.cd',
      role: Role.directeur,
    );
    late FakeNotifications platform;
    late FakeReminderSource source;
    late DeviceReminders reminders;
    late DateTime now;

    setUp(() {
      platform = FakeNotifications();
      source = FakeReminderSource();
      now = DateTime(2026, 12, 27, 9, 5);
      reminders = DeviceReminders(
        source: source,
        platform: platform,
        prefs: () async => prefs,
      );
    });

    Future<void> compute() => reminders.refresh('ws', me, now, force: true);

    Future<void> pumpReminders(
      WidgetTester tester, {
      bool isWeb = false,
    }) async {
      screen(tester, const Size(400, 800), 1.6);
      await tester.pumpWidget(
        LivreDeCaisseApp(
          home: SettingsPage(
            sections: [
              ReminderSection(
                uid: 'awa',
                reminders: reminders,
                compute: compute,
                isWeb: isWeb,
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    /// La personne passe par les réglages du téléphone, puis revient.
    Future<void> comeBack(WidgetTester tester) async {
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpAndSettle();
    }

    testWidgets("éteints : rien n'est demandé avant « Activer les rappels »", (
      tester,
    ) async {
      await pumpReminders(tester);
      expect(platform.requests, 0);
      expect(find.text(refused), findsNothing);
      expect(find.text(always), findsOneWidget);
      expect(find.textContaining('150 documents les plus'), findsOneWidget);
      expect(find.textContaining('Rappels activés'), findsNothing);
      expect(
        tester.getSize(k('reminders-on')).height,
        greaterThanOrEqualTo(48),
      );

      await tap(tester, 'reminders-on');
      expect(platform.requests, 1);
      expect(platform.scheduled, hasLength(1));
      expect(
        find.text('Rappels activés. Calculés le 27/12/2026 à 09:05.'),
        findsOneWidget,
      );
    });

    testWidgets('désactiver : tout est retiré', (tester) async {
      await pumpReminders(tester);
      await tap(tester, 'reminders-on');
      await tap(tester, 'reminders-off');
      expect(platform.scheduled, isEmpty);
      expect(k('reminders-on'), findsOneWidget);
      expect(find.textContaining('Rappels activés'), findsNothing);
    });

    testWidgets('refusés : dit, et toujours éteints', (tester) async {
      platform.answer = ReminderAccess.denied;
      await pumpReminders(tester);
      await tap(tester, 'reminders-on');
      expect(find.text(refused), findsOneWidget);
      expect(k('reminders-on'), findsOneWidget);
      expect(await reminders.isOn('awa'), isFalse);
      expect(source.reads, isEmpty);

      // Rendus dans les réglages du téléphone : le message part.
      platform.now = ReminderAccess.granted;
      await comeBack(tester);
      expect(find.text(refused), findsNothing);
    });

    testWidgets('autorisation retirée ensuite : dit au retour', (tester) async {
      await pumpReminders(tester);
      await tap(tester, 'reminders-on');
      platform.now = ReminderAccess.denied;
      await comeBack(tester);
      expect(find.text(refused), findsOneWidget);
      expect(find.textContaining('Rappels activés'), findsNothing);
      expect(k('reminders-off'), findsOneWidget);

      platform.now = ReminderAccess.granted;
      await comeBack(tester);
      expect(find.text(refused), findsNothing);
      expect(find.textContaining('Rappels activés'), findsOneWidget);
    });

    testWidgets('jamais calculés : dit, jamais donnés pour actifs', (
      tester,
    ) async {
      source.answer = null;
      await pumpReminders(tester);
      await tap(tester, 'reminders-on');
      expect(find.textContaining('Rappels activés'), findsNothing);
      expect(find.textContaining("n'ont pas pu être calculés"), findsOneWidget);
      expect(
        find.textContaining("Aucun n'est programmé sur cet appareil."),
        findsOneWidget,
      );

      source.answer = [reminder()];
      await tap(tester, 'reminders-retry');
      expect(find.textContaining('Rappels activés'), findsOneWidget);
      expect(k('reminders-retry'), findsNothing);
    });

    testWidgets('recalcul manqué : la date des derniers, et réessayer', (
      tester,
    ) async {
      await pumpReminders(tester);
      await tap(tester, 'reminders-on');
      source.answer = null;
      now = DateTime(2026, 12, 29, 18, 40);
      await compute();
      await tester.pumpAndSettle();
      expect(find.textContaining('Rappels activés'), findsNothing);
      expect(
        find.textContaining(
          "n'ont pas pu être recalculés le 29/12/2026 à "
          '18:40.',
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining('datent du 27/12/2026 à 09:05'),
        findsOneWidget,
      );
      expect(k('reminders-retry'), findsOneWidget);
    });

    testWidgets('calcul en cours : indiqué, sans second bouton', (
      tester,
    ) async {
      source.gate = Completer();
      await pumpReminders(tester);
      await tester.ensureVisible(k('reminders-on'));
      await tester.pumpAndSettle();
      await tester.tap(k('reminders-on'));
      await tester.pump();
      await tester.pump();
      expect(
        find.textContaining('Calcul des rappels en cours'),
        findsOneWidget,
      );
      expect(k('reminders-on'), findsNothing);
      expect(k('reminders-retry'), findsNothing);
      source.gate!.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining('Rappels activés'), findsOneWidget);
    });

    testWidgets("réglage que l'appareil refuse : dit, et éteint", (
      tester,
    ) async {
      prefs.refuses = true;
      await pumpReminders(tester);
      await tap(tester, 'reminders-on');
      expect(
        find.text("Cet appareil n'a pas pu enregistrer ce réglage."),
        findsOneWidget,
      );
      expect(k('reminders-on'), findsOneWidget);
    });

    testWidgets('navigateur : impossible, sans bouton', (tester) async {
      platform.now = ReminderAccess.unsupported;
      await pumpReminders(tester, isWeb: true);
      expect(
        find.text(
          'Les rappels ne sont pas possibles dans un navigateur. Installez '
          "l'application Android.",
        ),
        findsOneWidget,
      );
      expect(find.text(always), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
      expect(find.byType(OutlinedButton), findsNothing);
    });

    testWidgets(
      'autre appareil sans rappels : dit, sans parler de navigateur',
      (tester) async {
        platform.now = ReminderAccess.unsupported;
        await pumpReminders(tester);
        expect(
          find.textContaining('ne sont pas possibles sur cet appareil'),
          findsOneWidget,
        );
        expect(find.textContaining('navigateur'), findsNothing);
        expect(find.byType(FilledButton), findsNothing);
      },
    );
  });

  group('Mises à jour', () {
    late FakeSite site;
    setUp(() => site = FakeSite(body: releaseBody()));

    Future<void> verify(
      WidgetTester tester, {
      int build = 8,
      AppPlatform platform = AppPlatform.android,
      LinkState link = LinkState.online,
      int pending = 0,
    }) async {
      screen(tester, const Size(400, 800), 1.6);
      await tester.pumpWidget(
        LivreDeCaisseApp(
          key: UniqueKey(),
          home: SettingsPage(
            sections: [
              UpdateSection(
                updates: site.check(build: build, platform: platform),
                link: () => Stream.value(link),
                pendingWrites: () => Stream.value(pending),
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(site.requests, isEmpty);
      expect(
        tester.getSize(k('update-check')).height,
        greaterThanOrEqualTo(48),
      );
      await tap(tester, 'update-check');
      expect(site.requests, hasLength(1));
    }

    const latest = 'Vous avez la dernière version.';
    const unknown = 'Impossible de vérifier. Réessayez avec une connexion.';

    testWidgets('à jour', (tester) async {
      await verify(tester, build: 9);
      expect(find.text(latest), findsOneWidget);
      // Demandé par la personne : chaque appui vérifie.
      await tap(tester, 'update-check');
      expect(site.requests, hasLength(2));
    });

    testWidgets('impossible à vérifier : jamais « à jour »', (tester) async {
      site.offline = true;
      await verify(tester, build: 9);
      expect(find.text(unknown), findsOneWidget);
      expect(find.text(latest), findsNothing);
      site
        ..offline = false
        ..body = '<!DOCTYPE html><html></html>';
      await tap(tester, 'update-check');
      expect(find.text(unknown), findsOneWidget);
      expect(find.text(latest), findsNothing);
    });

    testWidgets('disponible, même après « Plus tard »', (tester) async {
      final check = site.check();
      final state = await check.check() as UpdateReady;
      await check.later(state.release);
      site.requests.clear();
      await verify(tester);
      expect(find.text('La version 0.9.0 est disponible.'), findsOneWidget);
      expect(find.text('Voir'), findsOneWidget);
      expect(find.text(latest), findsNothing);
    });

    testWidgets('sans fichier pour cet appareil : dit, jamais « à jour »', (
      tester,
    ) async {
      site.body = releaseBody(platforms: ['macos', 'windows']);
      await verify(tester);
      expect(
        find.text(
          "La version 0.9.0 est sortie, mais son fichier n'est pas en ligne "
          'pour cet appareil. Demandez-le au Directeur.',
        ),
        findsOneWidget,
      );
      expect(find.text(latest), findsNothing);
      expect(find.text('Voir'), findsNothing);
    });

    testWidgets(
      'sur le web : retenu hors ligne ou avec des saisies à envoyer',
      (tester) async {
        for (final (link, pending) in [
          (LinkState.offline, 0),
          (LinkState.online, 1),
        ]) {
          site.requests.clear();
          await verify(
            tester,
            platform: AppPlatform.web,
            link: link,
            pending: pending,
          );
          expect(tester.widget<TextButton>(k('update-get')).enabled, isFalse);
          await tester.pumpWidget(const SizedBox());
          site = FakeSite(body: releaseBody());
        }
      },
    );

    testWidgets('sur le web : recharger', (tester) async {
      await verify(tester, platform: AppPlatform.web);
      expect(
        find.textContaining("Enregistrez d'abord votre saisie en cours."),
        findsOneWidget,
      );
      expect(find.text('Recharger la page'), findsOneWidget);
    });
  });

  group("depuis l'accueil", () {
    Future<void> pumpHome(
      WidgetTester tester, {
      required Member me,
      required Size size,
      required double textScale,
    }) async {
      screen(tester, size, textScale);
      final db = FakeFirebaseFirestore();
      await tester.pumpWidget(
        LivreDeCaisseApp(
          home: HomeShell(
            me: me,
            workspaceId: 'ws',
            onSignOut: () {},
            organizations: OrganizationRepository(db),
            team: TeamRepository(db),
            cash: CashServices.fromFirestore(db),
            workspaces: WorkspaceRepository(db),
            lock: lock,
            link: () => Stream.value(LinkState.online),
            pendingWrites: () => Stream.value(0),
            waitForPendingWrites: () async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    const director = Member(
      uid: 'awa',
      displayName: 'Awa',
      email: 'awa@radio.cd',
      role: Role.directeur,
    );
    const noBook = Member(
      uid: 'awa',
      displayName: 'Bob',
      email: 'bob@radio.cd',
      role: Role.caissier,
    );

    for (final (name, me) in [
      ('Directeur', director),
      ('Caissier sans livre', noBook),
    ]) {
      for (final (size, scale) in [
        (const Size(400, 800), 1.6),
        (const Size(400, 800), 1.0),
        (const Size(400, 800), 1.4),
        (const Size(1200, 800), 1.0),
      ]) {
        testWidgets(
          '$name, ${size.width.toInt()} px, texte $scale : engrenage',
          (tester) async {
            await pumpHome(tester, me: me, size: size, textScale: scale);
            final gear = find.descendant(
              of: find.byType(AppBar),
              matching: find.byIcon(Icons.settings_outlined),
            );
            final button = find.ancestor(
              of: gear,
              matching: find.byType(IconButton),
            );
            expect(find.byTooltip('Réglages'), findsOneWidget);
            expect(
              tester.getSize(button).shortestSide,
              greaterThanOrEqualTo(48),
            );
            // Le titre de l'onglet reste lisible en entier.
            final title = find.descendant(
              of: find.byType(AppBar),
              matching: find.text('Accueil'),
            );
            final paragraph = tester.renderObject<RenderParagraph>(
              find.descendant(of: title, matching: find.byType(RichText)),
            );
            expect(paragraph.didExceedMaxLines, isFalse);

            await tester.tap(gear);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            expect(find.byType(SettingsPage), findsOneWidget);
            expect(k('lock-enable'), findsOneWidget);
          },
        );
      }
    }
  });
}
