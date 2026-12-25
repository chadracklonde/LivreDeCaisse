import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/amount_words.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/money.dart';

void main() {
  test('numberToFrench', () {
    const cases = {
      0: 'zéro',
      21: 'vingt et un',
      71: 'soixante et onze',
      80: 'quatre-vingts',
      81: 'quatre-vingt-un',
      91: 'quatre-vingt-onze',
      100: 'cent',
      180: 'cent quatre-vingts',
      200: 'deux cents',
      201: 'deux cent un',
      1000: 'mille',
      2000: 'deux mille',
      80000: 'quatre-vingt mille',
      200000: 'deux cent mille',
      1000000: 'un million',
      2000000: 'deux millions',
    };
    cases.forEach((n, words) => expect(numberToFrench(n), words, reason: '$n'));
  });

  test('numberToFrench refuse un négatif', () {
    expect(() => numberToFrench(-1), throwsArgumentError);
  });

  group('amountInWords', () {
    test('dollars', () {
      expect(
        amountInWords(749500, Currency.usd),
        'sept mille quatre cent quatre-vingt-quinze dollars américains',
      );
      expect(
        amountInWords(150, Currency.usd),
        'un dollar américain et cinquante cents',
      );
      expect(
        amountInWords(200000000, Currency.usd),
        'deux millions de dollars américains',
      );
      expect(
        amountInWords(18000, Currency.usd),
        'cent quatre-vingts dollars américains',
      );
      expect(amountInWords(101, Currency.usd), contains('un cent'));
    });

    test('francs', () {
      expect(amountInWords(100, Currency.cdf), 'un franc congolais');
      expect(amountInWords(500, Currency.cdf), 'cinq francs congolais');
      expect(
        amountInWords(501, Currency.cdf),
        'cinq francs congolais et un centime',
      );
      expect(
        amountInWords(502, Currency.cdf),
        'cinq francs congolais et deux centimes',
      );
    });

    test('moins d\'une unité', () {
      expect(amountInWords(50, Currency.usd), 'cinquante cents');
    });
  });

  test('amountWordsLine : majuscule au début, point à la fin', () {
    expect(
      amountWordsLine(18000, Currency.usd),
      'Cent quatre-vingts dollars américains.',
    );
    expect(
      amountWordsLine(12050, Currency.usd),
      'Cent vingt dollars américains et cinquante cents.',
    );
    expect(
      amountWordsLine(100000000, Currency.cdf),
      'Un million de francs congolais.',
    );
    expect(
      amountWordsLine(28455050, Currency.cdf),
      'Deux cent quatre-vingt-quatre mille cinq cent cinquante francs '
      'congolais et cinquante centimes.',
    );
  });

  group('amountInWordsSentence', () {
    test('selon le type', () {
      expect(
        amountInWordsSentence(DocType.invoice, 18000, Currency.usd),
        'Arrêtée la présente facture à la somme de '
        'cent quatre-vingts dollars américains.',
      );
      expect(
        amountInWordsSentence(DocType.proforma, 18000, Currency.usd),
        'Arrêtée la présente facture pro forma à la somme de '
        'cent quatre-vingts dollars américains.',
      );
      expect(
        amountInWordsSentence(DocType.quote, 18000, Currency.usd),
        'Arrêté le présent état de besoin à la somme de '
        'cent quatre-vingts dollars américains.',
      );
    });
  });
}
