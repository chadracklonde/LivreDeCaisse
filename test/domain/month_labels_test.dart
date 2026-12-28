import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/month_labels.dart';

import 'doc_fixtures.dart';

void main() {
  group('nextMonthLabel', () {
    test('avance le mois et l\'année', () {
      expect(
        nextMonthLabel('Diffusion pour le mois de décembre 2026'),
        'Diffusion pour le mois de janvier 2027',
      );
      expect(nextMonthLabel('octobre 2026'), 'novembre 2026');
    });

    test('garde la majuscule', () {
      expect(nextMonthLabel('Mai'), 'Juin');
    });

    test('sans année', () {
      expect(nextMonthLabel('décembre'), 'janvier');
    });

    test('texte sans mois ou mot contenant un mois', () {
      expect(nextMonthLabel('Spot publicitaire'), 'Spot publicitaire');
      expect(nextMonthLabel('maison'), 'maison');
    });
  });

  group('addMonthsUtc', () {
    test('ramène au dernier jour du mois', () {
      expect(addMonthsUtc(day(2026, 1, 31), 1), day(2026, 2, 28));
      expect(addMonthsUtc(day(2028, 1, 31), 1), day(2028, 2, 29));
    });

    test('passe l\'année', () {
      expect(addMonthsUtc(day(2026, 12, 15), 1), day(2027, 1, 15));
      expect(addMonthsUtc(day(2026, 1, 15), -1), day(2025, 12, 15));
    });
  });
}
