import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/alert_settings.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/money.dart';

Book _book({int usd = 0, int cdf = 0, bool archived = false}) => Book(
  id: 'b1',
  name: 'Caisse',
  type: BookType.caisseEspeces,
  color: 1,
  archived: archived,
  openingUsdCents: 0,
  openingCdfCents: 0,
  balanceUsdCents: usd,
  balanceCdfCents: cdf,
  createdAt: DateTime.utc(2026),
);

BookThresholds _low({int? usd, int? cdf}) =>
    BookThresholds(bookId: 'b1', lowUsdCents: usd, lowCdfCents: cdf);

void main() {
  group('lowBalances', () {
    test('au seuil : rien ; un centime dessous : alerte', () {
      expect(lowBalances(_book(usd: 5000), _low(usd: 5000)), isEmpty);
      expect(lowBalances(_book(usd: 4999), _low(usd: 5000)), [Currency.usd]);
      expect(lowBalances(_book(cdf: 5000), _low(cdf: 5000)), isEmpty);
      expect(lowBalances(_book(cdf: 4999), _low(cdf: 5000)), [Currency.cdf]);
    });

    test('chaque devise a son seuil', () {
      final b = _book(usd: 10, cdf: 10);
      expect(lowBalances(b, _low(usd: 11, cdf: 10)), [Currency.usd]);
      expect(lowBalances(b, _low(usd: 11, cdf: 11)), Currency.values);
    });

    test('sans seuil : jamais, même en négatif', () {
      final b = _book(usd: -1, cdf: -1);
      expect(lowBalances(b, null), isEmpty);
      expect(lowBalances(b, _low()), isEmpty);
    });

    test('seuil zéro : seulement en négatif', () {
      expect(lowBalances(_book(), _low(usd: 0)), isEmpty);
      expect(lowBalances(_book(usd: -1), _low(usd: 0)), [Currency.usd]);
    });

    test('livre archivé : jamais', () {
      expect(lowBalances(_book(archived: true), _low(usd: 1, cdf: 1)), isEmpty);
    });
  });

  group('fromMap', () {
    const full = {
      'lowUsdCents': 5000,
      'lowCdfCents': null,
      'updatedByUid': 'dir',
      'updatedByName': 'Awa',
      'updatedAt': 1,
    };

    test('valeurs, vide et devise jamais fixée', () {
      final t = BookThresholds.fromMap('b1', full);
      expect(t.bookId, 'b1');
      expect(t.lowIn(Currency.usd), 5000);
      expect(t.lowIn(Currency.cdf), isNull);
      final partial = BookThresholds.fromMap(
        'b1',
        {...full}..remove('lowUsdCents'),
      );
      expect(partial.lowUsdCents, isNull);
    });

    test('clé inconnue, clé manquante ou mauvais type : refusé', () {
      for (final map in <Map<String, Object?>>[
        {...full, 'autre': 1},
        {...full}..remove('updatedAt'),
        {...full, 'lowCdfCents': '12'},
        {...full, 'lowUsdCents': 1.5},
        {},
      ]) {
        expect(
          () => BookThresholds.fromMap('b1', map),
          throwsArgumentError,
          reason: '$map',
        );
      }
    });
  });
}
