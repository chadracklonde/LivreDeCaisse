import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/data/device_reminders.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/reminders.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../helpers/fake_reminders.dart';
import '../helpers/flaky_prefs.dart';

Member _member(
  String uid, {
  Role role = Role.caissier,
  List<String> books = const ['b1'],
  DateTime? until,
}) => Member(
  uid: uid,
  displayName: uid,
  email: '$uid@radio.cd',
  role: role,
  bookIds: books,
  interimUntil: until,
);

void main() {
  late FlakyPrefs prefs;
  late FakeNotifications platform;
  late FakeReminderSource source;
  late DeviceReminders reminders;

  final awa = _member('awa'), bob = _member('bob');
  final start = DateTime(2026, 12, 27, 9);

  /// L'application rouverte : seul ce que l'appareil a gardé reste.
  DeviceReminders reopen() => DeviceReminders(
    source: source,
    platform: platform,
    prefs: () async => prefs,
  );

  setUp(() {
    prefs = FlakyPrefs();
    platform = FakeNotifications();
    source = FakeReminderSource();
    reminders = reopen();
  });

  Future<void> refresh(
    Member me, {
    Duration after = Duration.zero,
    bool force = false,
  }) => reminders.refresh('ws', me, start.add(after), force: force);

  group('activer', () {
    test('éteints par défaut : rien de demandé, lu ni programmé', () async {
      expect(await reminders.isOn('awa'), isFalse);
      await refresh(awa);
      expect(platform.requests, 0);
      expect(source.reads, isEmpty);
      expect(platform.replaced, isEmpty);
    });

    test('accordé : activé pour cette personne seulement', () async {
      expect(await reminders.turnOn('awa'), ReminderAccess.granted);
      expect(platform.requests, 1);
      expect(await reminders.isOn('awa'), isTrue);
      expect(await reminders.isOn('bob'), isFalse);
      reminders = reopen();
      expect(await reminders.isOn('awa'), isTrue);
    });

    for (final no in [ReminderAccess.denied, ReminderAccess.unsupported]) {
      test('$no : reste éteint', () async {
        platform.answer = no;
        expect(await reminders.turnOn('awa'), no);
        expect(await reminders.isOn('awa'), isFalse);
      });
    }

    test("l'appareil ne garde pas le choix : dit, et éteint", () async {
      prefs.refuses = true;
      await expectLater(
        reminders.turnOn('awa'),
        throwsA(isA<RemindersException>()),
      );
      expect(await reopen().isOn('awa'), isFalse);
    });

    test('éteindre retire tout', () async {
      await reminders.turnOn('awa');
      await refresh(awa);
      expect(platform.scheduled, hasLength(1));
      await reminders.turnOff('awa');
      expect(platform.scheduled, isEmpty);
      expect(await reminders.isOn('awa'), isFalse);
      await refresh(awa, after: const Duration(days: 1));
      expect(platform.scheduled, isEmpty);
    });
  });

  group('recalculer', () {
    setUp(() => reminders.turnOn('awa'));

    test('au plus toutes les 6 heures, même après un redémarrage', () async {
      await refresh(awa);
      await refresh(awa, after: const Duration(hours: 5, minutes: 59));
      reminders = reopen();
      await refresh(awa, after: const Duration(hours: 5, minutes: 59));
      expect(source.reads, hasLength(1));
      await refresh(awa, after: const Duration(hours: 6));
      expect(source.reads, hasLength(2));
      expect(platform.replaced, hasLength(2));
    });

    test('horloge reculée : recalculé', () async {
      await refresh(awa);
      await refresh(awa, after: const Duration(days: -1));
      expect(source.reads, hasLength(2));
    });

    test('demandé dans les réglages : tout de suite', () async {
      await refresh(awa);
      await refresh(awa, after: const Duration(minutes: 1), force: true);
      expect(source.reads, hasLength(2));
    });

    test('deux demandes ensemble : une seule lecture', () async {
      source.gate = Completer();
      final both = [refresh(awa), refresh(awa)];
      source.gate!.complete();
      await Future.wait(both);
      expect(source.reads, hasLength(1));
    });

    test('rien de sûr : les anciens restent, et le bilan le dit', () async {
      await refresh(awa);
      source.answer = null;
      const later = Duration(hours: 7);
      await refresh(awa, after: later);
      expect(platform.scheduled, hasLength(1));
      final s = await reminders.status('awa');
      expect(s.computedAt, start);
      expect(s.failedAt, start.add(later));

      source.answer = const [];
      await refresh(awa, after: const Duration(hours: 8));
      expect((await reminders.status('awa')).failedAt, isNull);
    });

    test(
      'rien de sûr : réessayé après 15 minutes, pas à chaque retour',
      () async {
        source.answer = null;
        await refresh(awa);
        await refresh(awa, after: const Duration(minutes: 14));
        expect(source.reads, hasLength(1));
        await refresh(awa, after: const Duration(minutes: 15));
        expect(source.reads, hasLength(2));
        expect((await reminders.status('awa')).computedAt, isNull);
      },
    );

    test('liste vide : tout est retiré', () async {
      await refresh(awa);
      source.answer = const [];
      await refresh(awa, after: const Duration(hours: 6));
      expect(platform.scheduled, isEmpty);
      expect(
        (await reminders.status('awa')).computedAt,
        start.add(const Duration(hours: 6)),
      );
    });

    test('accès refusé : ni lecture ni erreur', () async {
      platform.now = ReminderAccess.denied;
      await refresh(awa);
      expect(source.reads, isEmpty);
      final s = await reminders.status('awa');
      expect((s.on, s.access), (true, ReminderAccess.denied));
    });

    test('programmation refusée : jamais donnée pour faite', () async {
      await refresh(awa);
      platform.replaceFails = true;
      await refresh(awa, after: const Duration(hours: 6));
      final s = await reminders.status('awa');
      expect(s.computedAt, isNull);
      expect(s.failedAt, isNotNull);
      expect(platform.scheduled, isEmpty);
    });

    test(
      "l'appareil ne garde rien : rien n'est programmé à son insu",
      () async {
        prefs.refuses = true;
        await refresh(awa);
        expect(platform.scheduled, isEmpty);
        expect((await reminders.status('awa')).failedAt, isNotNull);
      },
    );

    test('en cours : dit, puis fini', () async {
      source.gate = Completer();
      final done = refresh(awa);
      await pumpEventQueue();
      expect((await reminders.status('awa')).computing, isTrue);
      source.gate!.complete();
      await done;
      expect((await reminders.status('awa')).computing, isFalse);
    });

    final changes = {
      'un livre de moins': _member('awa', books: const []),
      'un autre livre': _member('awa', books: const ['b2']),
      'un autre rôle': _member('awa', role: Role.chargeFinances),
      'une autre période': _member('awa', until: DateTime.utc(2027)),
    };
    for (final MapEntry(key: name, value: next) in changes.entries) {
      test('$name : les anciens retirés, recalculé sans attendre', () async {
        await refresh(awa);
        source.answer = null;
        await refresh(next, after: const Duration(minutes: 1));
        expect(platform.scheduled, isEmpty);
        expect(source.reads, hasLength(2));
        expect((await reminders.status('awa')).computedAt, isNull);
      });

      test('$name pendant la lecture : sa réponse est jetée', () async {
        source.gate = Completer();
        final old = refresh(awa);
        await pumpEventQueue();
        final gate = source.gate!;
        source
          ..gate = null
          ..answer = [reminder(1), reminder(2)];
        await refresh(next);
        gate.complete();
        await old;
        expect(platform.replaced.single, hasLength(2));
      });
    }

    test('mêmes livres dans un autre ordre : rien à refaire', () async {
      final two = _member('awa', books: const ['b1', 'b2']);
      await refresh(two);
      await refresh(_member('awa', books: const ['b2', 'b1']));
      expect(source.reads, hasLength(1));
      expect(platform.clears, 0);
    });
  });

  group('fin de session et autre personne', () {
    setUp(() async {
      await reminders.turnOn('awa');
      await refresh(awa);
    });

    test(
      'effacer, puis la même personne revient : recalculé aussitôt',
      () async {
        await reminders.clear();
        expect(platform.scheduled, isEmpty);
        expect((await reminders.status('awa')).computedAt, isNull);
        await refresh(awa, after: const Duration(minutes: 1));
        expect(platform.scheduled, hasLength(1));
      },
    );

    test('effacé pendant la lecture : rien ne revient', () async {
      source.gate = Completer();
      final late = refresh(awa, force: true);
      await pumpEventQueue();
      await reminders.clear();
      source.gate!.complete();
      await late;
      expect(platform.scheduled, isEmpty);
    });

    test('effacé pendant la programmation : rien ne reste', () async {
      platform.replaceGate = Completer();
      final late = refresh(awa, force: true);
      await pumpEventQueue();
      final cleared = reminders.clear();
      platform.replaceGate!.complete();
      await Future.wait([late, cleared]);
      expect(platform.scheduled, isEmpty);
      expect((await reminders.status('awa')).computedAt, isNull);
    });

    test("l'effacement refusé ne lève rien, et se refait à l'ouverture "
        'suivante', () async {
      platform.clearFails = true;
      await reminders.clear();
      expect(platform.scheduled, hasLength(1));
      platform.clearFails = false;
      reminders = reopen();
      await reminders.keepOnlyFor(null);
      expect(platform.scheduled, isEmpty);
    });

    test("l'effacement bloqué ne retient pas la déconnexion", () async {
      platform.clearGate = Completer();
      reminders = DeviceReminders(
        source: source,
        platform: platform,
        prefs: () async => prefs,
        clearLimit: const Duration(milliseconds: 20),
      );
      await reminders.clear();
    });

    test('une autre personne : éteints, et aucun de la précédente', () async {
      reminders = reopen();
      await refresh(bob);
      expect(platform.scheduled, isEmpty);
      final s = await reminders.status('bob');
      expect((s.on, s.computedAt), (false, null));
      expect(source.reads, hasLength(1));
    });

    test('garder pour la même personne ne touche à rien', () async {
      final clears = platform.clears;
      await reminders.keepOnlyFor('awa');
      expect(platform.clears, clears);
      await reminders.keepOnlyFor('bob');
      expect(platform.scheduled, isEmpty);
      // Plus rien de personne : rien à refaire.
      final after = platform.clears;
      await reminders.keepOnlyFor(null);
      expect(platform.clears, after);
    });
  });

  test('bilan illisible sur l’appareil : tout est refait', () async {
    prefs.device['reminders.state'] = '{oups';
    await prefs.reload();
    await reminders.turnOn('awa');
    await refresh(awa);
    expect(platform.clears, 1);
    expect(platform.scheduled, hasLength(1));
  });

  group('LocalNotifications', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('dexterous.com/flutter/local_notifications');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<MethodCall> calls;
    late Map<String, Object?> answers;

    void on(TargetPlatform target) {
      debugDefaultTargetPlatformOverride = target;
      if (target == TargetPlatform.android) {
        AndroidFlutterLocalNotificationsPlugin.registerWith();
      } else {
        MacOSFlutterLocalNotificationsPlugin.registerWith();
      }
    }

    setUp(() {
      calls = [];
      answers = {'initialize': true};
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return answers[call.method];
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        debugDefaultTargetPlatformOverride = null;
      });
    });

    List<String> names() => [for (final c in calls) c.method];
    const notifications = LocalNotifications();

    test(
      'Android : remplace tout, à la bonne heure, sans alarme exacte',
      () async {
        on(TargetPlatform.android);
        final soon = DateTime.now().add(const Duration(days: 2));
        final at = DateTime(soon.year, soon.month, soon.day, 8);
        await notifications.replaceAll([
          Reminder(id: 1, kind: ReminderKind.debtDue, at: at, text: 'Rappel.'),
          // Passé pendant la lecture : ignoré, sans perdre les autres.
          Reminder(
            id: 2,
            kind: ReminderKind.debtDue,
            at: DateTime.now().subtract(const Duration(minutes: 1)),
            text: 'Trop tard.',
          ),
        ]);
        expect(names(), [
          'initialize',
          'cancelAllPendingNotifications',
          'zonedSchedule',
        ]);
        expect((calls.first.arguments as Map)['defaultIcon'], notificationIcon);
        final a = calls.last.arguments as Map;
        expect(
          (a['id'], a['title'], a['body']),
          (1, 'Livre de Caisse', 'Rappel.'),
        );
        expect(DateTime.parse('${a['scheduledDateTime']}Z'), at.toUtc());
        expect(a['timeZoneName'], 'Etc/UTC');
        expect(
          (a['platformSpecifics'] as Map)['scheduleMode'],
          'inexactAllowWhileIdle',
        );
      },
    );

    test('effacer retire aussi ce qui est affiché', () async {
      on(TargetPlatform.android);
      await notifications.clear();
      expect(names(), ['cancelAll']);
    });

    test('Android : autorisation lue, puis demandée', () async {
      on(TargetPlatform.android);
      answers['areNotificationsEnabled'] = false;
      expect(await notifications.access(), ReminderAccess.denied);
      expect(names(), isNot(contains('requestNotificationsPermission')));
      answers['areNotificationsEnabled'] = true;
      expect(await notifications.request(), ReminderAccess.granted);
      expect(names(), contains('requestNotificationsPermission'));
    });

    test('Android : la catégorie « Rappels » coupée vaut un refus', () async {
      on(TargetPlatform.android);
      answers['areNotificationsEnabled'] = true;
      Map<String, Object?> category(int importance) => {
        'id': 'reminders',
        'name': 'Rappels',
        'showBadge': true,
        'importance': importance,
        'bypassDnd': false,
        'playSound': true,
        'enableLights': false,
        'enableVibration': true,
        'ledColor': 0,
        'audioAttributesUsage': 5,
      };
      answers['getNotificationChannels'] = [category(0)];
      expect(await notifications.access(), ReminderAccess.denied);
      answers['getNotificationChannels'] = [category(3)];
      expect(await notifications.access(), ReminderAccess.granted);
    });

    test(
      "Mac : ouvrir ne demande rien, et le refus se relit après la demande",
      () async {
        on(TargetPlatform.macOS);
        // Le paquet répond « oui » même si macOS a refusé.
        answers['requestPermissions'] = true;
        Map<String, bool> settings(bool on) => {
          'isEnabled': on,
          'isSoundEnabled': on,
          'isAlertEnabled': on,
          'isBadgeEnabled': on,
          'isProvisionalEnabled': false,
          'isCriticalEnabled': false,
          'isProvidesAppNotificationSettingsEnabled': false,
        };
        answers['checkPermissions'] = settings(false);
        expect(await notifications.access(), ReminderAccess.denied);
        expect(names(), isNot(contains('requestPermissions')));
        expect(await notifications.request(), ReminderAccess.denied);
        answers['checkPermissions'] = settings(true);
        expect(await notifications.request(), ReminderAccess.granted);

        calls.clear();
        await notifications.replaceAll(const []);
        final a = jsonEncode(calls.first.arguments);
        expect(calls.first.method, 'initialize');
        expect(a, contains('"requestAlertPermission":false'));
        expect(a, contains('"requestSoundPermission":false'));
        expect(a, contains('"requestBadgePermission":false'));
      },
    );

    test('erreur du système : refusé, jamais une erreur', () async {
      on(TargetPlatform.android);
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(code: 'non'),
      );
      expect(await notifications.access(), ReminderAccess.denied);
      expect(await notifications.request(), ReminderAccess.denied);
    });

    test('ailleurs : impossible, et rien ne lui est demandé', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(await notifications.access(), ReminderAccess.unsupported);
      expect(await notifications.request(), ReminderAccess.unsupported);
      await notifications.clear();
      await notifications.replaceAll([reminder()]);
      expect(calls, isEmpty);
    });
  });
}
