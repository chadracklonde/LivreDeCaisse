/// Normalise un numéro de téléphone au format E.164 (ex. `+243812345678`).
/// Lève [FormatException] si le numéro est inexploitable.
String normalizePhone(String raw) {
  var s = raw.replaceAll(RegExp(r'[\s.\-]'), '');
  if (s.startsWith('00')) s = '+${s.substring(2)}';
  if (RegExp(r'^0\d{9}$').hasMatch(s)) {
    s = '+243${s.substring(1)}';
  } else if (RegExp(r'^\d{9}$').hasMatch(s)) {
    s = '+243$s';
  }
  if (!RegExp(r'^\+\d{8,15}$').hasMatch(s)) {
    throw FormatException('Numéro de téléphone invalide', raw);
  }
  return s;
}
