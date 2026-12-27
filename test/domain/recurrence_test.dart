import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/recurrence.dart';

int _day(int y, int m, int d) => DateTime.utc(y, m, d).millisecondsSinceEpoch;

Recurrence _recurrence({
  int? startMs,
  Frequency frequency = Frequency.monthly,
  int nextIndex = 0,
  bool active = true,
}) => Recurrence(
  id: 'r1',
  bookId: 'b1',
  title: 'Loyer du studio',
  kind: OpKind.sortie,
  categoryId: 'loyerLocaux',
  currency: Currency.usd,
  amountCents: 12000,
  note: 'Bailleur',
  frequency: frequency,
  startMs: startMs ?? _day(2027, 1, 31),
  nextIndex: nextIndex,
  active: active,
  updatedByUid: 'fin',
  updatedByName: 'Nom',
  updatedAt: 1700000000000,
  rev: 1,
);

void main() {
  final start = _day(2027, 1, 31);

  group('occurrenceMs', () {
    test('mensuel : le 31 donne le dernier jour, puis revient au 31', () {
      expect(
        [for (var i = 0; i < 4; i++) occurrenceMs(start, Frequency.monthly, i)],
        [start, _day(2027, 2, 28), _day(2027, 3, 31), _day(2027, 4, 30)],
      );
    });

    test('mensuel : année suivante et 29 février', () {
      expect(occurrenceMs(start, Frequency.monthly, 12), _day(2028, 1, 31));
      expect(occurrenceMs(start, Frequency.monthly, 13), _day(2028, 2, 29));
    });

    test('trimestriel : 30 avril, puis 31 juillet', () {
      expect(occurrenceMs(start, Frequency.quarterly, 0), start);
      expect(occurrenceMs(start, Frequency.quarterly, 1), _day(2027, 4, 30));
      expect(occurrenceMs(start, Frequency.quarterly, 2), _day(2027, 7, 31));
    });

    test('hebdomadaire : sept jours de plus chaque fois', () {
      expect(occurrenceMs(start, Frequency.weekly, 0), start);
      expect(occurrenceMs(start, Frequency.weekly, 1), _day(2027, 2, 7));
      expect(occurrenceMs(start, Frequency.weekly, 5), _day(2027, 3, 7));
    });
  });

  group('occurrenceNote', () {
    final due = _day(2027, 1, 31);

    test('finit par l\'échéance, seule si la note est vide', () {
      expect(occurrenceNote('  ', due), 'Échéance du 31/01/2027');
      expect(
        occurrenceNote(' Bailleur ', due),
        'Bailleur\nÉchéance du 31/01/2027',
      );
    });

    test('note au maximum : raccourcie, jamais plus de 500', () {
      final exact = 'n' * (500 - '\nÉchéance du 31/01/2027'.length);
      expect(occurrenceNote(exact, due), '$exact\nÉchéance du 31/01/2027');
      for (final long in ['${exact}n', 'n' * 500, '🙂' * 250]) {
        final note = occurrenceNote(long, due);
        expect(note.length, lessThanOrEqualTo(500));
        expect(note.length, greaterThan(496));
        expect(note, endsWith('…\nÉchéance du 31/01/2027'));
        // Aucun émoji coupé en deux.
        expect(String.fromCharCodes(note.runes), note);
        expect(note.runes.any((c) => c >= 0xD800 && c < 0xE000), isFalse);
      }
    });
  });

  group('dueIndexes', () {
    test('oubliée depuis trois mois : trois rangs croissants', () {
      expect(dueIndexes(_recurrence(), _day(2027, 3, 31)), [0, 1, 2]);
      expect(dueIndexes(_recurrence(), _day(2027, 4, 29)), [0, 1, 2]);
    });

    test('commence au prochain rang à traiter', () {
      expect(dueIndexes(_recurrence(nextIndex: 2), _day(2027, 4, 30)), [2, 3]);
      expect(dueIndexes(_recurrence(nextIndex: 2), _day(2027, 3, 30)), isEmpty);
    });

    test('suspendue : rien', () {
      expect(
        dueIndexes(_recurrence(active: false), _day(2027, 3, 31)),
        isEmpty,
      );
    });

    test('départ demain : rien ; aujourd\'hui : une', () {
      expect(dueIndexes(_recurrence(), _day(2027, 1, 30)), isEmpty);
      expect(dueIndexes(_recurrence(), start), [0]);
    });

    test('24 rangs au plus, ou max', () {
      final weekly = _recurrence(frequency: Frequency.weekly, nextIndex: 3);
      final late = _day(2029, 1, 1);
      expect(dueIndexes(weekly, late), [for (var i = 3; i < 27; i++) i]);
      expect(dueIndexes(weekly, late, max: 2), [3, 4]);
    });
  });

  test('nextDueMs : l\'échéance du prochain rang', () {
    expect(_recurrence().nextDueMs, start);
    expect(_recurrence(nextIndex: 1).nextDueMs, _day(2027, 2, 28));
  });

  test('occurrenceOpId : un identifiant par récurrence et par rang', () {
    expect(occurrenceOpId('r1', 0), 'rec_r1_0');
    expect(occurrenceOpId('r1', 12), 'rec_r1_12');
  });

  test('libellés des fréquences', () {
    expect(
      [for (final f in Frequency.values) f.label],
      ['Chaque semaine', 'Chaque mois', 'Chaque trimestre'],
    );
  });

  group('Recurrence', () {
    test('toMap puis fromMap : rien ne se perd', () {
      for (final frequency in Frequency.values) {
        final map = _recurrence(
          frequency: frequency,
          nextIndex: 3,
          active: false,
        ).toMap();
        final back = Recurrence.fromMap('b1', 'r1', map);
        expect(back.toMap(), map);
        expect((back.id, back.bookId), ('r1', 'b1'));
        expect((back.kind, back.frequency), (OpKind.sortie, frequency));
      }
    });

    test('lecture stricte', () {
      final map = _recurrence().toMap();
      void refused(Map<String, Object?> wrong) => expect(
        () => Recurrence.fromMap('b1', 'r1', wrong),
        throwsArgumentError,
        reason: '$wrong',
      );
      refused({...map, 'autre': 1});
      for (final key in map.keys) {
        refused({...map}..remove(key));
      }
      refused({...map, 'kind': 'exchange'});
      refused({...map, 'frequency': 'daily'});
      refused({...map, 'categoryId': 'inconnue'});
      refused({...map, 'currency': 'EUR'});
      refused({...map, 'amountCents': 1.5});
      refused({...map, 'nextIndex': -1});
    });
  });
}
