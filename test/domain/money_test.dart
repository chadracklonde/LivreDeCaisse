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
}
