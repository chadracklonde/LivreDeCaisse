import 'organization.dart';
import 'phone.dart';
import 'strict_reader.dart';
import 'truncate.dart';

/// Longueurs maximales, les mêmes que dans les règles.
const maxPublicNameLength = 120;
const maxPublicEmailLength = 120;
const maxPublicAddressLength = 300;

/// RCCM et identification nationale.
const maxPublicIdLength = 60;

/// Formats des deux numéros, les mêmes que dans les règles : la page de
/// vérification en fait des liens. Aucun indicatif de pays ne commence par 0.
const publicPhonePattern = r'^([+][1-9][0-9]{7,14})?$';
const publicWhatsappPattern = r'^([1-9][0-9]{7,14})?$';

/// Sans `+`, un numéro plus court est presque sûrement un numéro local tapé
/// sans indicatif : l'application le refuse, les règles en acceptent 8.
const minPublicWhatsappLength = 10;

final _phone = RegExp(publicPhonePattern);
final _whatsapp = RegExp(publicWhatsappPattern);
final _email = RegExp(r'^[^\s@]+@[^\s@]+$');

/// Coordonnées de la radio montrées, sans compte, à quiconque scanne un code
/// QR (`publicProfiles/{ws}`). Tout ce qui est ici est public.
class PublicProfile {
  const PublicProfile({
    required this.name,
    required this.phone,
    required this.whatsapp,
    required this.email,
    required this.address,
    required this.rccm,
    required this.idNat,
  });

  /// Lecture stricte : une clé absente ou inconnue lève un [ArgumentError].
  factory PublicProfile.fromMap(Map<String, Object?> map) {
    final r = StrictReader(map, 'Coordonnées publiques');
    final profile = PublicProfile(
      name: r.read('name'),
      phone: r.read('phone'),
      whatsapp: r.read('whatsapp'),
      email: r.read('email'),
      address: r.read('address'),
      rccm: r.read('rccm'),
      idNat: r.read('idNat'),
    );
    r.done();
    return profile;
  }

  /// Proposition tirée du profil de la radio, que le Directeur relit avant de
  /// publier. Premier téléphone exploitable, première adresse e-mail, siège sur
  /// une seule ligne. Seuls le nom et le siège sont coupés : un numéro
  /// d'enregistrement coupé serait faux.
  factory PublicProfile.suggestedFrom(Organization org) {
    final phone = org.phones
        .map(publicPhone)
        .firstWhere(
          (p) => p.isNotEmpty && _phone.hasMatch(p),
          orElse: () => '',
        );
    return PublicProfile(
      name: truncate(org.legalName.trim(), maxPublicNameLength).trimRight(),
      phone: phone,
      whatsapp: publicWhatsapp(phone),
      email: org.emails
          .map((e) => e.trim())
          .firstWhere((e) => e.isNotEmpty, orElse: () => ''),
      address: truncate(
        _oneLine(org.address),
        maxPublicAddressLength,
      ).replaceFirst(RegExp(r'[\s,]+$'), ''),
      rccm: org.rccm.trim(),
      idNat: org.idNat.trim(),
    );
  }

  /// [phone] : `+` et l'indicatif. [whatsapp] : le même genre de numéro, sans
  /// `+`, comme le veulent les liens WhatsApp.
  final String name, phone, whatsapp, email, address, rccm, idNat;

  Map<String, Object?> toMap() => {
    'name': name,
    'phone': phone,
    'whatsapp': whatsapp,
    'email': email,
    'address': address,
    'rccm': rccm,
    'idNat': idNat,
  };
}

/// Lignes de [text] à la suite, séparées par des virgules.
String _oneLine(String text) => text
    .split(RegExp(r'[\r\n]+'))
    .map((l) => l.trim().replaceFirst(RegExp(r'[\s,]+$'), ''))
    .where((l) => l.isNotEmpty)
    .join(', ');

/// [raw] au format publié (`+243…`) ; tel quel s'il est inexploitable, pour que
/// [publicProfileProblem] le signale.
String publicPhone(String raw) {
  try {
    return normalizePhone(raw);
  } on FormatException catch (_) {
    return raw.trim();
  }
}

/// Comme [publicPhone], sans `+`. Accepte aussi un numéro déjà sans `+`.
String publicWhatsapp(String raw) {
  final digits = raw.replaceAll(RegExp(r'[\s.\-]'), '');
  if (RegExp(r'^[1-9]\d{9,14}$').hasMatch(digits)) return digits;
  final phone = publicPhone(raw);
  return phone.startsWith('+') ? phone.substring(1) : phone;
}

/// Ce qui empêche de publier [p], ou `null`. Au moins aussi strict que les
/// règles.
String? publicProfileProblem(PublicProfile p) {
  if (p.name.trim().isEmpty) return 'Indiquez le nom de la radio.';
  for (final (label, value, max) in [
    ('Le nom', p.name, maxPublicNameLength),
    ('L\'adresse e-mail', p.email, maxPublicEmailLength),
    ('L\'adresse', p.address, maxPublicAddressLength),
    ('Le RCCM', p.rccm, maxPublicIdLength),
    ('L\'identification nationale', p.idNat, maxPublicIdLength),
  ]) {
    if (value.length > max) return '$label dépasse $max caractères.';
  }
  if (!_phone.hasMatch(p.phone)) {
    return 'Téléphone invalide, à écrire avec l\'indicatif. '
        'Exemple : +243812345678.';
  }
  if (!_whatsapp.hasMatch(p.whatsapp) ||
      (p.whatsapp.isNotEmpty && p.whatsapp.length < minPublicWhatsappLength)) {
    return 'Numéro WhatsApp invalide, à écrire avec l\'indicatif. '
        'Exemple : 243812345678.';
  }
  if (p.email.isNotEmpty && !_email.hasMatch(p.email)) {
    return 'Adresse e-mail invalide.';
  }
  return null;
}
