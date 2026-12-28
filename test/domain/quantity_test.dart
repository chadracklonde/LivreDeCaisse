import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/domain/quantity.dart';

void main() {
  group('parseQuantity', () {
    test('quantité et unité', () {
      final q = parseQuantity('150 kg')!;
      expect(q.qtyHundredths, 15000);
      expect(q.unit, 'kg');
    });

    test('virgule décimale', () {
      final q = parseQuantity('2,5 m')!;
      expect(q.qtyHundredths, 250);
      expect(q.unit, 'm');
    });

    test('point décimal accepté, sans unité', () {
      final q = parseQuantity('2.5')!;
      expect(q.qtyHundredths, 250);
      expect(q.unit, '');
    });

    test('entier seul, espaces autour ignorés', () {
      final q = parseQuantity('  12  ')!;
      expect(q.qtyHundredths, 1200);
      expect(q.unit, '');
    });

    test('unité collée au nombre', () {
      final q = parseQuantity('150kg')!;
      expect(q.qtyHundredths, 15000);
      expect(q.unit, 'kg');
    });

    test('unité de plusieurs mots : espaces réduits', () {
      final q = parseQuantity(' 3  sacs   de riz ')!;
      expect(q.qtyHundredths, 300);
      expect(q.unit, 'sacs de riz');
    });

    test('séparateur de milliers par espace', () {
      expect(parseQuantity('1 000,5 kg')!.qtyHundredths, 100050);
      expect(parseQuantity('2 500 g')!.qtyHundredths, 250000);
      expect(parseQuantity('2\u00a0500 g')!.unit, 'g');
    });

    test('une et deux décimales', () {
      expect(parseQuantity('0,05')!.qtyHundredths, 5);
      expect(parseQuantity('1,25 m')!.qtyHundredths, 125);
      expect(parseQuantity('1,5')!.qtyHundredths, 150);
    });

    test('zéro, vide, texte : null', () {
      expect(parseQuantity('0'), isNull);
      expect(parseQuantity('0,00 kg'), isNull);
      expect(parseQuantity(''), isNull);
      expect(parseQuantity('   '), isNull);
      expect(parseQuantity('abc'), isNull);
      expect(parseQuantity('kg 5'), isNull);
    });

    test('négatif : null', () {
      expect(parseQuantity('-3'), isNull);
      expect(parseQuantity('-0,5 m'), isNull);
      expect(parseQuantity('+3'), isNull);
    });

    test('plus de deux décimales : null, jamais arrondi', () {
      expect(parseQuantity('2,555'), isNull);
      expect(parseQuantity('0,001 kg'), isNull);
    });

    test('plafond de la quantité', () {
      expect(parseQuantity('99999999,99')!.qtyHundredths, 9999999999);
      expect(parseQuantity('100000000'), isNull);
      expect(parseQuantity('99999999,99 kg')!.unit, 'kg');
      expect(parseQuantity('99999999999999999999'), isNull);
    });

    test('unité de 20 caractères au plus', () {
      expect(parseQuantity('1 ${'a' * 20}')!.unit, 'a' * 20);
      expect(parseQuantity('1 ${'a' * 21}'), isNull);
    });

    test('nombres mal formés : null', () {
      expect(parseQuantity('2 3 kg'), isNull);
      expect(parseQuantity('2,5,5'), isNull);
      expect(parseQuantity('2, kg'), isNull);
    });
  });

  group('quantityError', () {
    test('null si la saisie est valide', () {
      expect(quantityError('150 kg'), isNull);
      expect(quantityError('2,5'), isNull);
    });

    test('messages précis', () {
      expect(quantityError(''), 'Saisissez la quantité.');
      expect(quantityError('0'), 'La quantité doit être supérieure à zéro.');
      expect(quantityError('-2'), 'La quantité doit être supérieure à zéro.');
      expect(quantityError('2,555'), 'Deux décimales au maximum.');
      expect(
        quantityError('1 ${'a' * 21}'),
        "L'unité ne peut pas dépasser 20 caractères.",
      );
      expect(quantityError('100000000'), startsWith('La quantité est trop'));
      expect(quantityError('abc'), startsWith('Quantité invalide'));
    });
  });

  group('formatQuantity', () {
    test('affiche comme on saisit', () {
      expect(formatQuantity(250, 'm'), '2,5 m');
      expect(formatQuantity(15000, ''), '150');
      expect(formatQuantity(15000, 'kg'), '150 kg');
      expect(formatQuantity(5, ''), '0,05');
      expect(formatQuantity(125, ' m '), '1,25 m');
      expect(formatQuantity(100, ''), '1');
    });

    test('relisible par parseQuantity', () {
      for (final h in [1, 5, 99, 100, 101, 250, 15000, 9999999999]) {
        final q = parseQuantity(formatQuantity(h, 'kg'))!;
        expect(q.qtyHundredths, h);
        expect(q.unit, 'kg');
      }
    });
  });
}
