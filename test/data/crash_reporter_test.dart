import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
// ignore: depend_on_referenced_packages
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/data/crash_reporter.dart';
import 'package:livre_de_caisse/domain/crash_report.dart';
import 'package:livre_de_caisse/domain/release_info.dart';
import 'package:livre_de_caisse/startup.dart';

import '../helpers/flaky_prefs.dart';
import '../helpers/import_firestore.dart';

const _ws = 'w1';

/// Compte les écritures locales.
class _CountingPrefs extends FlakyPrefs {
  int writes = 0;

  @override
  Future<bool> setString(String key, String value) {
    writes++;
    return super.setString(key, value);
  }
}

StackTrace _at(int line) =>
    StackTrace.fromString('#0 f (package:livre_de_caisse/a.dart:$line:1)');

void main() {
  late ImportFirestore db;
  late _CountingPrefs prefs;
  late DateTime now;

  setUp(() {
    db = ImportFirestore();
    prefs = _CountingPrefs();
    now = DateTime(2026, 12, 28, 9);
  });

  /// L'application ouverte : seul ce que l'appareil a gardé reste.
  CrashReporter open() => CrashReporter(
    platform: AppPlatform.windows,
    db: () => db,
    prefs: () async => prefs,
    now: () => now,
  );

  Future<Map<String, Map<String, dynamic>>> sent() async => {
    for (final d
        in (await db.collection('workspaces/$_ws/crashReports').get()).docs)
      d.id: d.data(),
  };

  String device() => prefs.device.values.join('\n');

  group('sur l\'appareil', () {
    test('1 000 erreurs en une seconde : une écriture, une fiche', () {
      fakeAsync((async) {
        final crashes = open();
        for (var i = 0; i < 1000; i++) {
          crashes.record(StateError('Client Dupont $i'), _at(1));
          async.elapse(const Duration(milliseconds: 1));
        }
        async.elapse(const Duration(seconds: 1));
        expect(prefs.writes, 1);
        // Rien ne tourne pour rien, et rien n'est perdu.
        async.elapse(const Duration(hours: 1));
        expect(prefs.writes, 1);
        expect(async.pendingTimers, isEmpty);
        unawaited(crashes.send(_ws, 'awa'));
        async.elapse(const Duration(minutes: 1));
        late Map<String, Map<String, dynamic>> docs;
        unawaited(sent().then((d) => docs = d));
        async.flushMicrotasks();
        expect(docs.values.single['count'], 1000);
        expect(device(), isNot(contains('Dupont')));
      });
    });

    test('la même à chaque image pendant dix minutes : deux par minute', () {
      fakeAsync((async) {
        final crashes = open();
        for (var i = 0; i < 6000; i++) {
          crashes.record(StateError(''), _at(1));
          async.elapse(const Duration(milliseconds: 100));
        }
        expect(prefs.writes, lessThanOrEqualTo(21));
      });
    });

    test('une erreur différente à chaque image : dix, puis plus rien', () {
      fakeAsync((async) {
        final crashes = open();
        for (var i = 0; i < 5000; i++) {
          crashes.record(StateError(''), _at(i));
          async.elapse(const Duration(milliseconds: 100));
        }
        async.elapse(const Duration(minutes: 5));
        expect(prefs.writes, lessThanOrEqualTo(12));
        unawaited(crashes.send(_ws, 'awa'));
        async.elapse(const Duration(minutes: 1));
        expect(db.transactions, 10);
      });
    });

    test('mémoire refusée : rien, sans erreur', () async {
      for (final broken in <void Function()>[
        () => prefs.refuses = true,
        () => prefs.throws = true,
      ]) {
        prefs = _CountingPrefs();
        broken();
        final crashes = open()..record(StateError(''), _at(1));
        await crashes.send(_ws, 'awa');
        expect(await sent(), isEmpty);
        expect(db.transactions, 0);
      }
      final none = CrashReporter(
        platform: AppPlatform.web,
        db: () => db,
        prefs: () async => throw StateError('interdit'),
        now: () => now,
      )..record(StateError(''), _at(1));
      await none.send(_ws, 'awa');
      expect(await none.isOn(), isFalse);
      expect(await sent(), isEmpty);
    });

    test('contenu illisible : oublié, puis tout marche', () async {
      prefs.device[crashReportsKey] = '{"reports": 3';
      final crashes = open()..record(StateError(''), _at(1));
      await crashes.send(_ws, 'awa');
      expect(await sent(), hasLength(1));
    });

    test('panne attendue : rien', () async {
      final crashes = open()
        ..record(TimeoutException('x'), _at(1))
        ..record(FirebaseException(plugin: 'p', code: 'unavailable'), _at(1));
      await crashes.send(_ws, 'awa');
      expect(prefs.writes, 0);
      expect(db.transactions, 0);
    });

    test('une erreur qui casse le rapport lui-même est avalée', () async {
      final crashes = open()..record(StateError(''), _BrokenStack());
      await crashes.send(_ws, 'awa');
      expect(await sent(), isEmpty);
    });
  });

  group('envoi', () {
    test('gardé avant la connexion, envoyé à la prochaine ouverture', () async {
      fakeAsync((async) {
        open().record(StateError(''), _at(1));
        async.elapse(const Duration(seconds: 2));
      });
      await open().send(_ws, 'awa');
      final doc = (await sent()).entries.single;
      expect(doc.key, matches(r'^awa_[0-9]$'));
      expect(doc.value, {
        'at': now.millisecondsSinceEpoch,
        'version': isA<String>(),
        'platform': 'windows',
        'type': 'StateError',
        'stack': 'package:livre_de_caisse/a.dart:1:1',
        'count': 1,
      });
    });

    test('dix fiches au plus : la plus ancienne laisse sa place', () async {
      for (var i = 0; i < 12; i++) {
        now = now.add(const Duration(minutes: 1));
        final crashes = open()..record(StateError(''), _at(i));
        await crashes.isOn();
        await crashes.flush();
      }
      await open().send(_ws, 'awa');
      final docs = await sent();
      expect(docs.keys, {for (var i = 0; i < 10; i++) 'awa_$i'});
      expect(
        {for (final d in docs.values) d['stack']},
        {for (var i = 2; i < 12; i++) 'package:livre_de_caisse/a.dart:$i:1'},
      );
    });

    test('même signature après l\'envoi : la même fiche remplacée', () async {
      final crashes = open()..record(StateError(''), _at(1));
      await crashes.send(_ws, 'awa');
      now = now.add(const Duration(hours: 1));
      crashes.record(StateError(''), _at(1));
      await crashes.send(_ws, 'awa');
      final doc = (await sent()).values.single;
      expect(doc['count'], 2);
      expect(doc['at'], now.millisecondsSinceEpoch);
    });

    test('rien de nouveau : aucun envoi, et rien de décompté', () async {
      final crashes = open()..record(StateError(''), _at(1));
      for (var i = 0; i < 5; i++) {
        await crashes.send(_ws, 'awa');
      }
      expect(db.transactions, 1);
      crashes.record(StateError(''), _at(2));
      await crashes.send(_ws, 'awa');
      expect(db.transactions, 2);
    });

    test('trois envois par jour, échecs et redémarrages compris', () async {
      db.beforeCommit = () => throw FirebaseException(
        plugin: 'cloud_firestore',
        code: 'unavailable',
      );
      for (var i = 0; i < 6; i++) {
        final crashes = open()
          ..record(StateError(''), _at(i))
          ..record(StateError(''), _at(100 + i));
        await crashes.send(_ws, 'awa');
      }
      // Le premier échec arrête l'envoi : inutile d'essayer les suivantes.
      expect(db.transactions, 3);
      db.beforeCommit = null;
      await open().send(_ws, 'awa');
      expect(db.transactions, 3);
      now = now.add(const Duration(days: 1));
      await open().send(_ws, 'awa');
      expect(await sent(), hasLength(10));
    });

    test('le service absent ou muet : avalé, gardé pour plus tard', () async {
      final crashes = CrashReporter(
        platform: AppPlatform.web,
        db: () => throw StateError('pas encore prêt'),
        prefs: () async => prefs,
        now: () => now,
      )..record(StateError(''), _at(1));
      await crashes.send(_ws, 'awa');
      fakeAsync((async) {
        db.beforeCommit = () => Completer<void>().future;
        var done = false;
        unawaited(open().send(_ws, 'awa').then((_) => done = true));
        async.elapse(const Duration(minutes: 1));
        expect(done, isTrue);
      });
      db.beforeCommit = null;
      await open().send(_ws, 'awa');
      expect(await sent(), hasLength(1));
    });

    test('deux envois à la fois : un seul', () async {
      final crashes = open()..record(StateError(''), _at(1));
      await Future.wait([crashes.send(_ws, 'awa'), crashes.send(_ws, 'awa')]);
      expect(db.transactions, 1);
    });

    test('un plantage pendant l\'envoi part au suivant', () async {
      final crashes = open()..record(StateError(''), _at(1));
      db.beforeCommit = () async => crashes.record(StateError(''), _at(1));
      await crashes.send(_ws, 'awa');
      db.beforeCommit = null;
      expect((await sent()).values.single['count'], 1);
      await crashes.send(_ws, 'awa');
      expect((await sent()).values.single['count'], 2);
    });

    test(
      'autre personne : ni les fiches ni les comptes de la première',
      () async {
        final crashes = open()
          ..record(StateError(''), _at(1))
          ..record(StateError(''), _at(2));
        await crashes.send(_ws, 'awa');
        crashes.record(StateError(''), _at(1));
        await crashes.send(_ws, 'jean');
        final his = {
          for (final e in (await sent()).entries)
            if (e.key.startsWith('jean_')) e.key: e.value,
        };
        expect(his.values.single['count'], 1);
      },
    );

    test('trop ancien pour être gardé : jamais envoyé', () async {
      final crashes = open()..record(StateError(''), _at(1));
      await crashes.flush();
      now = now.add(crashReportsKept + const Duration(days: 1));
      await open().send(_ws, 'awa');
      expect(db.transactions, 0);
    });
  });

  group('interrupteur', () {
    test('actif d\'office, et retenu', () async {
      expect(await open().isOn(), isTrue);
      await open().setOn(false);
      expect(await open().isOn(), isFalse);
      await open().setOn(true);
      expect(await open().isOn(), isTrue);
    });

    test('coupé : rien de gardé ni d\'envoyé, l\'attente effacée', () async {
      final crashes = open()..record(StateError(''), _at(1));
      await crashes.flush();
      crashes.record(StateError(''), _at(2));
      await crashes.setOn(false);
      crashes.record(StateError(''), _at(3));
      await crashes.flush();
      expect(device(), isNot(contains('package:')));
      await crashes.send(_ws, 'awa');
      await crashes.setOn(true);
      await crashes.send(_ws, 'awa');
      expect(db.transactions, 0);
    });

    test('coupé pendant un envoi : la suite ne part pas', () async {
      final crashes = open()
        ..record(StateError(''), _at(1))
        ..record(StateError(''), _at(2));
      db.afterCommit = () => crashes.setOn(false);
      await crashes.send(_ws, 'awa');
      expect(db.transactions, 1);
      expect(device(), isNot(contains('package:')));
    });

    test('couper et rallumer ne rend pas les envois du jour', () async {
      for (var i = 0; i < 5; i++) {
        final crashes = open()..record(StateError(''), _at(i));
        await crashes.send(_ws, 'awa');
        await crashes.setOn(false);
        await crashes.setOn(true);
      }
      expect(db.transactions, 3);
    });

    test('réglage refusé par l\'appareil : dit', () async {
      prefs.refuses = true;
      await expectLater(open().setOn(false), throwsA(isA<StateError>()));
    });

    test('effacer : ce qui attend part, le réglage reste', () async {
      final crashes = open()..record(StateError(''), _at(1));
      await crashes.flush();
      await crashes.erase();
      expect(device(), isNot(contains('package:')));
      expect(await crashes.isOn(), isTrue);
    });
  });

  test('erreurs de Flutter et de Dart : notées, l\'affichage gardé', () async {
    final flutterBefore = FlutterError.onError;
    final dartBefore = PlatformDispatcher.instance.onError;
    final shown = <Object>[];
    FlutterError.onError = (d) => shown.add(d.exception);
    PlatformDispatcher.instance.onError = (e, _) {
      shown.add(e);
      return true;
    };
    final crashes = open();
    try {
      installCrashHandlers(crashes);
      FlutterError.onError!(
        FlutterErrorDetails(exception: StateError('a'), stack: _at(1)),
      );
      // Attendue par qui l'a levée : ni montrée, ni notée.
      FlutterError.onError!(
        FlutterErrorDetails(
          exception: ArgumentError('image'),
          stack: _at(9),
          silent: true,
        ),
      );
      expect(
        PlatformDispatcher.instance.onError!(ArgumentError('b'), _at(2)),
        isTrue,
      );
      PlatformDispatcher.instance.onError = null;
      installCrashHandlers(crashes);
      // Personne d'autre : le système continue de l'afficher.
      expect(
        PlatformDispatcher.instance.onError!(ArgumentError('b'), _at(2)),
        isFalse,
      );
    } finally {
      FlutterError.onError = flutterBefore;
      PlatformDispatcher.instance.onError = dartBefore;
    }
    expect(shown, hasLength(3));
    await crashes.send(_ws, 'awa');
    expect(
      {for (final d in (await sent()).values) d['type']: d['count']},
      {'StateError': 1, 'ArgumentError': 2},
    );
  });

  test(
    'site : une erreur que rien n\'attend est notée, puis affichée',
    () async {
      final shown = <Object>[];
      final crashes = open();
      await runZonedGuarded(() async {
        startCaught(crashes, isWeb: true, () async {
          unawaited(Future<void>.error(StateError('a'), _at(1)));
        });
        await pumpEventQueue();
      }, (e, _) => shown.add(e));
      expect(shown, hasLength(1));
      await crashes.send(_ws, 'awa');
      expect(await sent(), hasLength(1));
    },
  );

  group('fiches de l\'espace', () {
    late CrashReportRepository repo;
    setUp(() => repo = CrashReportRepository(db));

    Future<void> put(String id, DateTime at, [Map<String, Object?>? data]) => db
        .doc('workspaces/$_ws/crashReports/$id')
        .set(
          data ??
              CrashReport(
                atMs: at.millisecondsSinceEpoch,
                version: '0.8.0',
                platform: 'web',
                type: 'StateError',
                stack: '',
                count: 1,
              ).toMap(),
        );

    test('la plus récente d\'abord ; illisibles comptées', () async {
      await put('a_0', now);
      await put('b_0', now.add(const Duration(hours: 1)));
      await put('c_0', now, {'at': 5, 'count': 'x'});
      final l = await repo.watch(_ws).first;
      expect([for (final r in l.value) r.id], ['b_0', 'a_0']);
      expect(l.skipped, 1);
    });

    test('plus de 90 jours : supprimées, les autres restent', () async {
      await put('a_0', now.subtract(const Duration(days: 91)));
      await put('a_1', now.subtract(const Duration(days: 89)));
      await repo.sweep(_ws, now);
      expect((await sent()).keys, ['a_1']);
    });

    test(
      'supprimer passe par une transaction : hors ligne, une erreur',
      () async {
        await put('a_0', now);
        db.beforeCommit = () => throw FirebaseException(
          plugin: 'cloud_firestore',
          code: 'unavailable',
        );
        await expectLater(
          repo.delete(_ws, 'a_0'),
          throwsA(isA<FirebaseException>()),
        );
        db.beforeCommit = null;
        await repo.delete(_ws, 'a_0');
        expect(await sent(), isEmpty);
      },
    );
  });
}

/// Pile qui ne se lit pas.
class _BrokenStack implements StackTrace {
  @override
  String toString() => throw StateError('non');
}
