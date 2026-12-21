import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/phone.dart';

void main() {
  test('formats congolais donnent le même identifiant', () {
    for (final raw in [
      '0812 34 56 78',
      '+243 812 345 678',
      '00243812345678',
      '812345678',
    ]) {
      expect(normalizePhone(raw), '+243812345678', reason: raw);
    }
  });
  test('numéro étranger conservé', () {
    expect(normalizePhone('+33 6 12 34 56 78'), '+33612345678');
  });
  test('numéros invalides', () {
    expect(() => normalizePhone('abc'), throwsFormatException);
    expect(() => normalizePhone('123'), throwsFormatException);
  });
}
