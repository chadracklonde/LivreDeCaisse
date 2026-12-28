import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/data/alert_settings_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/domain/alert_settings.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../helpers/gated_firestore.dart';
import '../helpers/receipt_screens.dart' show member, root, ws;
import '../helpers/scripted_firestore.dart';

String _path(String b) => '$root/alertSettings/$b';

Map<String, dynamic> _doc({int? usd, int? cdf}) => {
  'lowUsdCents': usd,
  'lowCdfCents': cdf,
  'updatedByUid': 'directeur',
  'updatedByName': 'Awa',
  'updatedAt': 1,
};

BookThresholds _low({String id = 'b1', int? usd, int? cdf}) =>
    BookThresholds(bookId: id, lowUsdCents: usd, lowCdfCents: cdf);

void main() {
  final dir = member(Role.directeur);
  final now = DateTime.utc(2026, 12, 22, 12);

  group('lecture', () {
    late ScriptedFirestore db;
    late List<Loaded<Map<String, BookThresholds>>> seen;
    late List<Object> errors;
    late StreamSubscription<Object?> sub;

    void listen(List<String> ids) {
      sub = AlertSettingsRepository(
        db,
        PendingWrites(),
      ).watch(ws, ids).listen(seen.add, onError: errors.add);
    }

    setUp(() {
      db = ScriptedFirestore();
      seen = [];
      errors = [];
    });

    test('une lecture suivie par livre, fermée avec l’écoute', () async {
      listen(['b1', 'b2', 'b1']);
      expect(db.listening, [_path('b1'), _path('b2')]);
      expect(db.gets, isEmpty);
      await sub.cancel();
      expect(db.listening, isEmpty);
    });

    test('aucun livre : aucune lecture, réponse vide', () async {
      listen([]);
      await pumpEventQueue();
      expect(seen.single.value, isEmpty);
      expect(seen.single.incomplete, isFalse);
      expect(db.listening, isEmpty);
    });

    test('incomplet tant qu’un livre n’a pas répondu', () async {
      listen(['b1', 'b2']);
      db.emitDoc(_path('b1'), _doc(usd: 5));
      await pumpEventQueue();
      expect(seen.last.value.keys, ['b1']);
      expect(seen.last.value['b1']!.lowIn(Currency.usd), 5);
      expect(seen.last.incomplete, isTrue);
      db.emitDoc(_path('b2'), null);
      await pumpEventQueue();
      expect(seen.last.incomplete, isFalse);
      // Absence confirmée : connue, sans seuil.
      expect(seen.last.value['b2']!.lowIn(Currency.usd), isNull);
      await sub.cancel();
    });

    test('absent du cache : inconnu, pas « aucun seuil »', () async {
      listen(['b1']);
      db.emitDoc(_path('b1'), null, cache: true);
      await pumpEventQueue();
      expect(seen.last.value, isEmpty);
      expect(seen.last.incomplete, isTrue);
      expect(seen.last.fromCache, isTrue);
      await sub.cancel();
    });

    test('cache et écriture en attente sont dits', () async {
      listen(['b1']);
      db.emitDoc(_path('b1'), _doc(usd: 5), cache: true, pending: true);
      db.emitDoc(_path('b1'), _doc(usd: 5), pending: true);
      db.emitDoc(_path('b1'), _doc(usd: 5));
      await pumpEventQueue();
      expect([for (final l in seen) l.fromCache], [true, false, false]);
      expect([for (final l in seen) l.pending], [true, true, false]);
      await sub.cancel();
    });

    test('illisible : compté, jamais montré comme sans seuil', () async {
      listen(['b1']);
      db.emitDoc(_path('b1'), _doc(usd: 5));
      db.emitDoc(_path('b1'), {'lowUsdCents': 'x'});
      await pumpEventQueue();
      expect(seen.last.value, isEmpty);
      expect(seen.last.skipped, 1);
      await sub.cancel();
    });

    test('un livre en échec : dit, oublié, les autres continuent', () async {
      listen(['b1', 'b2']);
      db
        ..emitDoc(_path('b1'), _doc(usd: 5))
        ..emitDoc(_path('b2'), _doc(usd: 6));
      await pumpEventQueue();
      db.emitDocError(_path('b1'), StateError('refusé'));
      await pumpEventQueue();
      expect(errors, hasLength(1));
      db.emitDoc(_path('b2'), _doc(usd: 7));
      await pumpEventQueue();
      expect(seen.last.value.keys, ['b2']);
      expect(seen.last.incomplete, isTrue);
      await sub.cancel();
    });
  });

  group('enregistrer', () {
    late GatedFirestore db;
    late PendingWrites pending;
    late AlertSettingsRepository repo;

    setUp(() {
      db = GatedFirestore();
      pending = PendingWrites();
      repo = AlertSettingsRepository(db, pending, now: () => now);
    });

    Future<Map<String, dynamic>?> read() async =>
        (await db.doc(_path('b1')).get()).data();

    test('porte son auteur et l’heure, vide compris', () async {
      await repo.save(ws, dir, _low(usd: 5000));
      expect(await read(), {
        'lowUsdCents': 5000,
        'lowCdfCents': null,
        'updatedByUid': dir.uid,
        'updatedByName': 'Awa',
        'updatedAt': now.millisecondsSinceEpoch,
      });
    });

    test('seule la devise changée est écrite', () async {
      // Un autre appareil a fixé les francs entre-temps.
      await db.doc(_path('b1')).set(_doc(cdf: 900));
      await repo.save(ws, dir, _low(usd: 5), before: _low());
      expect((await read())!['lowUsdCents'], 5);
      expect((await read())!['lowCdfCents'], 900);
      await repo.save(ws, dir, _low(cdf: 900), before: _low(usd: 5, cdf: 900));
      expect((await read())!['lowUsdCents'], isNull);
      expect((await read())!['lowCdfCents'], 900);
    });

    test('rien de changé : rien d’écrit', () async {
      var sent = false;
      await repo.save(
        ws,
        dir,
        _low(usd: 5),
        before: _low(usd: 5),
        onSent: () => sent = true,
      );
      expect(await read(), isNull);
      expect(sent, isFalse);
    });

    test('hors ligne : remis sans attendre, et compté', () async {
      final scripted = ScriptedFirestore();
      var sent = false;
      unawaited(
        AlertSettingsRepository(
          scripted,
          pending,
        ).save(ws, dir, _low(usd: 5), onSent: () => sent = true),
      );
      expect(sent, isTrue);
      expect(scripted.commits, [
        [_path('b1')],
      ]);
      expect(pending.current, 1);
    });

    test('réservé au Directeur, de zéro au plafond', () async {
      for (final role in Role.values.where((r) => r != Role.directeur)) {
        await expectLater(
          repo.save(ws, member(role), _low(usd: 5)),
          throwsA(isA<OperationException>()),
          reason: role.name,
        );
      }
      for (final bad in [
        _low(usd: -1),
        _low(cdf: -1),
        _low(usd: maxAmountCents + 1),
      ]) {
        await expectLater(
          repo.save(ws, dir, bad),
          throwsA(isA<OperationException>()),
        );
      }
      expect(await read(), isNull);
      await repo.save(ws, dir, _low(usd: 0, cdf: maxAmountCents));
      expect((await read())!['lowCdfCents'], maxAmountCents);
    });
  });
}
