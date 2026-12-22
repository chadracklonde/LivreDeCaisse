import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/money.dart';

String norm(String s) => s.replaceAll(RegExp(r'\s'), ' ');

void main() {
  group('Currency', () {
    test('codes et symboles', () {
      expect(Currency.usd.code, 'USD');
      expect(Currency.cdf.code, 'CDF');
      expect(Currency.usd.symbol, r'$');
      expect(Currency.cdf.symbol, 'FC');
      expect(Currency.fromCode('USD'), Currency.usd);
      expect(Currency.fromCode('CDF'), Currency.cdf);
      expect(() => Currency.fromCode('EUR'), throwsArgumentError);
    });
  });

  group('convertCents', () {
    const rate = 280000;
    test('USD vers CDF et inverse', () {
      expect(
        convertCents(
          1000,
          from: Currency.usd,
          to: Currency.cdf,
          rateX100: rate,
        ),
        2800000,
      );
      expect(
        convertCents(
          2800000,
          from: Currency.cdf,
          to: Currency.usd,
          rateX100: rate,
        ),
        1000,
      );
    });
    test('même devise inchangé', () {
      expect(
        convertCents(
          1234,
          from: Currency.usd,
          to: Currency.usd,
          rateX100: rate,
        ),
        1234,
      );
    });
    test('arrondi à la moitié supérieure', () {
      expect(
        convertCents(
          1399,
          from: Currency.cdf,
          to: Currency.usd,
          rateX100: rate,
        ),
        0,
      );
      expect(
        convertCents(
          1400,
          from: Currency.cdf,
          to: Currency.usd,
          rateX100: rate,
        ),
        1,
      );
      expect(
        convertCents(
          -1400,
          from: Currency.cdf,
          to: Currency.usd,
          rateX100: rate,
        ),
        -1,
      );
    });
    test('grand montant sans débordement', () {
      expect(
        convertCents(
          maxAmountCents,
          from: Currency.usd,
          to: Currency.cdf,
          rateX100: maxRateX100,
        ),
        100000000000 * 10000000 ~/ 100,
      );
    });
    test('négatif symétrique du positif', () {
      for (final v in [1, 7, 1399, 1400, 123457]) {
        expect(
          convertCents(
            -v,
            from: Currency.cdf,
            to: Currency.usd,
            rateX100: rate,
          ),
          -convertCents(
            v,
            from: Currency.cdf,
            to: Currency.usd,
            rateX100: rate,
          ),
        );
      }
    });
  });

  group('parseAmount', () {
    test('formats valides', () {
      expect(parseAmount('1250,50', Currency.usd), 125050);
      expect(parseAmount('1 250.5', Currency.usd), 125050);
      expect(parseAmount('1250', Currency.usd), 125000);
      expect(parseAmount(' 7 ', Currency.usd), 700);
      expect(parseAmount('1\u202f250,50', Currency.cdf), 125050);
    });
    test('formats invalides', () {
      for (final s in ['', '0', '-5', '1,234', 'abc', '1,2,3', '0,00']) {
        expect(parseAmount(s, Currency.usd), isNull, reason: s);
      }
      expect(parseAmount('1000000000,01', Currency.usd), isNull);
      expect(parseAmount('1000000000', Currency.usd), maxAmountCents);
    });
  });

  group('formatMoney', () {
    test('USD', () {
      expect(norm(formatMoney(125050, Currency.usd)), r'1 250,50 $');
    });
    test('CDF', () {
      expect(norm(formatMoney(280000000, Currency.cdf)), '2 800 000 FC');
      expect(norm(formatMoney(280000050, Currency.cdf)), '2 800 000,50 FC');
    });
    test('négatif', () {
      expect(norm(formatMoney(-125050, Currency.usd)), r'-1 250,50 $');
    });
  });

  group('consolidateCents', () {
    test('vers USD et CDF', () {
      expect(
        consolidateCents(
          usdCents: 1000,
          cdfCents: 2800000,
          into: Currency.usd,
          rateX100: 280000,
        ),
        2000,
      );
      expect(
        consolidateCents(
          usdCents: 1000,
          cdfCents: 2800000,
          into: Currency.cdf,
          rateX100: 280000,
        ),
        5600000,
      );
    });
  });

  group('taux effectif', () {
    test('FC pour 1 USD, ×100, arrondi', () {
      expect(effectiveRateX100(usdCents: 1000, cdfCents: 2800000), 280000);
      expect(effectiveRateX100(usdCents: 100, cdfCents: 284550), 284550);
      // 28 000 FC pour 10,03 $ : 2 791,6251… FC, arrondi à 2 791,63
      expect(effectiveRateX100(usdCents: 1003, cdfCents: 2800000), 279163);
      expect(effectiveRateX100(usdCents: 3, cdfCents: 1), 33);
    });

    test('exact aux bornes, sans dérive flottante', () {
      expect(
        effectiveRateX100(usdCents: 1, cdfCents: maxAmountCents),
        maxAmountCents * 100,
      );
      expect(
        effectiveRateX100(usdCents: maxAmountCents, cdfCents: maxAmountCents),
        100,
      );
    });

    test('un montant nul ou négatif n\'a pas de taux', () {
      expect(effectiveRateX100(usdCents: 0, cdfCents: 100), isNull);
      expect(effectiveRateX100(usdCents: 100, cdfCents: 0), isNull);
      expect(effectiveRateX100(usdCents: -1, cdfCents: 100), isNull);
    });

    test('écart de plus de 5 %, comparé sur des entiers', () {
      expect(differsByMoreThan(294000, 280000, 5), isFalse); // 5 % pile
      expect(differsByMoreThan(294001, 280000, 5), isTrue);
      expect(differsByMoreThan(266000, 280000, 5), isFalse);
      expect(differsByMoreThan(265999, 280000, 5), isTrue);
      expect(differsByMoreThan(280000, 280000, 5), isFalse);
    });
  });

  group('parseUnitPrice', () {
    test('accepte zéro, la virgule, le point et les espaces', () {
      expect(parseUnitPrice('0', Currency.usd), 0);
      expect(parseUnitPrice('0,00', Currency.usd), 0);
      expect(parseUnitPrice('12,5', Currency.usd), 1250);
      expect(parseUnitPrice('1 250.05', Currency.cdf), 125005);
      expect(parseUnitPrice('1000000000', Currency.usd), maxAmountCents);
    });

    test(
      'refuse le vide, le négatif, le texte, 3 décimales, le trop grand',
      () {
        for (final bad in ['', '-1', 'abc', '1,234', '1000000000,01']) {
          expect(parseUnitPrice(bad, Currency.usd), isNull, reason: bad);
        }
      },
    );

    test(
      'unitPriceTooHigh ne vise que les nombres bien formés trop grands',
      () {
        expect(unitPriceTooHigh('1000000000,01'), isTrue);
        expect(unitPriceTooHigh('1 000 000 001'), isTrue);
        expect(unitPriceTooHigh('1000000000'), isFalse);
        expect(unitPriceTooHigh('abc'), isFalse);
        expect(unitPriceTooHigh(''), isFalse);
      },
    );
  });
}
