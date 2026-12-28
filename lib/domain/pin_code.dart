import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Nombre de chiffres du code.
const pinLength = 6;

/// Taille du sel et de l'empreinte, en octets.
const pinSaltBytes = 16, _hashBytes = 32;

/// Au-delà, des données abîmées figeraient l'écran pendant le calcul.
const _maxRounds = 1000000;

/// Empreinte d'un code : lui-même n'est jamais gardé.
class PinHash {
  const PinHash({
    required this.saltBase64,
    required this.hashBase64,
    required this.rounds,
  });

  /// Lève [FormatException] si les données sont abîmées.
  factory PinHash.fromMap(Map<String, Object?> m) {
    if (m
        case {
          'salt': final String salt,
          'hash': final String hash,
          'rounds': final int rounds,
        }
        when rounds > 0 && rounds <= _maxRounds) {
      if (base64Decode(salt).isNotEmpty &&
          base64Decode(hash).length == _hashBytes) {
        return PinHash(saltBase64: salt, hashBase64: hash, rounds: rounds);
      }
    }
    throw const FormatException('Empreinte de code illisible');
  }

  final String saltBase64, hashBase64;
  final int rounds;

  Map<String, Object?> toMap() => {
    'salt': saltBase64,
    'hash': hashBase64,
    'rounds': rounds,
  };
}

/// PBKDF2-HMAC-SHA256, un seul bloc de 32 octets. Lent exprès : à calculer hors
/// du fil de l'écran.
PinHash hashPin(String pin, Uint8List salt, {int rounds = 50000}) {
  final hmac = Hmac(sha256, utf8.encode(pin));
  var u = hmac.convert([...salt, 0, 0, 0, 1]).bytes;
  final out = Uint8List.fromList(u);
  for (var i = 1; i < rounds; i++) {
    u = hmac.convert(u).bytes;
    for (var j = 0; j < _hashBytes; j++) {
      out[j] ^= u[j];
    }
  }
  return PinHash(
    saltBase64: base64Encode(salt),
    hashBase64: base64Encode(out),
    rounds: rounds,
  );
}

/// Compare à temps constant.
bool verifyPin(String pin, PinHash h) {
  final again = hashPin(pin, base64Decode(h.saltBase64), rounds: h.rounds);
  final a = base64Decode(again.hashBase64), b = base64Decode(h.hashBase64);
  var gap = a.length ^ b.length;
  for (var i = 0; i < a.length && i < b.length; i++) {
    gap |= a[i] ^ b[i];
  }
  return gap == 0;
}

/// Ce qui ne va pas dans la forme du code, ou `null`.
String? pinShapeProblem(String pin) =>
    RegExp('^[0-9]{$pinLength}\$').hasMatch(pin)
    ? null
    : 'Le code a $pinLength chiffres.';

/// Pourquoi ce code ne peut pas être choisi, ou `null`.
String? pinProblem(String pin) {
  if (pinShapeProblem(pin) case final problem?) return problem;
  final digits = pin.codeUnits;
  // Un seul chiffre répété, ou une suite montante ou descendante.
  final step = digits[1] - digits[0];
  if (step.abs() > 1) return null;
  for (var i = 2; i < digits.length; i++) {
    if (digits[i] - digits[i - 1] != step) return null;
  }
  return 'Ce code est trop facile à deviner.';
}

/// Erreurs permises avant la première attente.
const pinFreeFailures = 5;

/// Attente due après [failures] erreurs de suite.
Duration waitAfter(int failures) {
  if (failures < pinFreeFailures) return Duration.zero;
  final doubled = failures - pinFreeFailures;
  return doubled >= 5
      ? const Duration(minutes: 15)
      : Duration(seconds: 30 << doubled);
}
