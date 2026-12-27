import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/domain/pin_code.dart';

Uint8List _salt(String s) => Uint8List.fromList(utf8.encode(s));

String _hex(String b64) =>
    [for (final b in base64Decode(b64)) b.toRadixString(16).padLeft(2, '0')]
        .join();

void main() {
  group('hashPin', () {
    test('valeurs connues de PBKDF2-HMAC-SHA256', () {
      expect(
        _hex(hashPin('password', _salt('salt'), rounds: 1).hashBase64),
        '120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b',
      );
      expect(
        _hex(hashPin('password', _salt('salt'), rounds: 4096).hashBase64),
        'c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a',
      );
    });

    test('50 000 tours par défaut', () {
      expect(hashPin('482915', _salt('a')).rounds, 50000);
    });

    test('deux sels, deux empreintes', () {
      final a = hashPin('482915', _salt('a'), rounds: 2);
      final b = hashPin('482915', _salt('b'), rounds: 2);
      expect(a.hashBase64, isNot(b.hashBase64));
    });

    test("le code n'apparaît pas dans ce qui est enregistré", () {
      final h = hashPin('482915', _salt('sel'), rounds: 2);
      expect(jsonEncode(h.toMap()), isNot(contains('482915')));
      expect('$h', isNot(contains('482915')));
    });
  });

  test('verifyPin après un aller-retour par toMap', () {
    final h = PinHash.fromMap(
      (jsonDecode(
        jsonEncode(hashPin('482915', _salt('s'), rounds: 3).toMap()),
      ) as Map).cast(),
    );
    expect(verifyPin('482915', h), isTrue);
    expect(verifyPin('482916', h), isFalse);
    expect(verifyPin('', h), isFalse);
  });

  test('fromMap refuse des données abîmées', () {
    final good = hashPin('482915', _salt('s'), rounds: 3).toMap();
    for (final bad in <Map<String, Object?>>[
      {},
      {...good, 'salt': '***'},
      {...good, 'salt': ''},
      {...good, 'hash': 'AAAA'},
      {...good, 'rounds': 0},
      {...good, 'rounds': '3'},
      // Un nombre de tours énorme figerait l'écran de verrouillage.
      {...good, 'rounds': 1 << 40},
    ]) {
      expect(() => PinHash.fromMap(bad), throwsFormatException, reason: '$bad');
    }
  });

  test('pinProblem', () {
    for (final pin in ['', '12345', '1234567', '12345a', '48 915']) {
      expect(pinProblem(pin), 'Le code a 6 chiffres.', reason: pin);
    }
    for (final pin in ['111111', '123456', '654321', '012345']) {
      expect(
        pinProblem(pin),
        'Ce code est trop facile à deviner.',
        reason: pin,
      );
    }
    expect(pinProblem('482915'), isNull);
    expect(pinProblem('123457'), isNull);
  });

  test('waitAfter', () {
    expect(waitAfter(0), Duration.zero);
    expect(waitAfter(4), Duration.zero);
    expect(waitAfter(5), const Duration(seconds: 30));
    expect(waitAfter(6), const Duration(minutes: 1));
    expect(waitAfter(9), const Duration(minutes: 8));
    expect(waitAfter(10), const Duration(minutes: 15));
    expect(waitAfter(20), const Duration(minutes: 15));
    expect(waitAfter(1000000), const Duration(minutes: 15));
  });
}
