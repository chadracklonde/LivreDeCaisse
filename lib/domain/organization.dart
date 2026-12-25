import 'dart:typed_data';

/// Nombre maximal de signataires (et donc de signatures).
const maxSignatories = 2;

/// Taille maximale d'une image du profil, en octets.
const maxImageBytes = 250 * 1024;

class Signatory {
  const Signatory({required this.name, required this.title});

  final String name;

  /// Fonction libre, sans lien avec le rôle dans l'application.
  final String title;

  Map<String, Object?> toMap() => {'name': name, 'title': title};

  factory Signatory.fromMap(Map<String, Object?> map) => Signatory(
    name: map['name'] as String? ?? '',
    title: map['title'] as String? ?? '',
  );
}

/// Coordonnées du modèle de la radio, proposées à la saisie du profil. Ce ne
/// sont pas des valeurs par défaut : rien ne s'imprime sans être enregistré.
const footerModel = (
  address: 'MALI ONGDH\nN° 7, Av. Okenge\nCommune de Kasuku\nKINDU/MANIEMA',
  postalBox: 'B.P. 47',
  phones: ['+243 814479335', '852881888', '975979689'],
  emails: ['rtcmali@yahoo.fr', 'radio@maniemalibertes.org'],
  website: 'fm.maniemalibertes.org',
);

List<String> _strings(Object? v) => List<String>.from(v as List? ?? const []);

class Organization {
  Organization({
    required this.legalName,
    required this.country,
    required this.province,
    required this.city,
    required this.frequency,
    this.slogan = '',
    this.address = '',
    this.postalBox = '',
    this.website = '',
    this.rccm = '',
    this.taxId = '',
    this.idNat = '',
    this.footerNote = '',
    this.phones = const [],
    this.emails = const [],
    this.signatories = const [],
  }) {
    if (signatories.length > maxSignatories) {
      throw ArgumentError.value(
        signatories.length,
        'signatories',
        'Au plus $maxSignatories signataires',
      );
    }
  }

  /// Valeurs de départ ; les coordonnées restent vides.
  factory Organization.initial() => Organization(
    legalName: 'Radio Télé Communautaire Maniema Libertés « RTC-MALI » asbl',
    country: 'République Démocratique du Congo',
    province: 'Maniema',
    city: 'Kindu',
    frequency: '105.1 MHz',
  );

  final String legalName, country, province, city, frequency;
  final String slogan, website, rccm, taxId, idNat, footerNote;

  /// Siège, une ligne par ligne du pied de page, et boîte postale.
  final String address, postalBox;
  final List<String> phones, emails;
  final List<Signatory> signatories;

  Map<String, Object?> toMap() => {
    'legalName': legalName,
    'country': country,
    'province': province,
    'city': city,
    'frequency': frequency,
    'slogan': slogan,
    'address': address,
    'postalBox': postalBox,
    'website': website,
    'rccm': rccm,
    'taxId': taxId,
    'idNat': idNat,
    'footerNote': footerNote,
    'phones': phones,
    'emails': emails,
    'signatories': [for (final s in signatories) s.toMap()],
  };

  factory Organization.fromMap(Map<String, Object?> map) {
    String s(String k) => map[k] as String? ?? '';
    return Organization(
      legalName: s('legalName'),
      country: s('country'),
      province: s('province'),
      city: s('city'),
      frequency: s('frequency'),
      slogan: s('slogan'),
      address: s('address'),
      postalBox: s('postalBox'),
      website: s('website'),
      rccm: s('rccm'),
      taxId: s('taxId'),
      idNat: s('idNat'),
      footerNote: s('footerNote'),
      phones: _strings(map['phones']),
      emails: _strings(map['emails']),
      signatories: [
        for (final e in map['signatories'] as List? ?? const [])
          Signatory.fromMap(Map<String, Object?>.from(e as Map)),
      ],
    );
  }
}

/// Images du profil : logo, cachet et au plus deux signatures.
class Branding {
  const Branding({this.logo, this.stamp, this.signatures = const []});

  final Uint8List? logo, stamp;

  /// Une case par signataire (au plus [maxSignatories]), `null` si absente :
  /// la signature du second signataire reste à l'indice 1 même sans la
  /// première. Les cases vides de la fin ne sont pas gardées.
  final List<Uint8List?> signatures;
}

/// Une image dépasse la taille permise (250 Ko).
class BrandingTooLarge implements Exception {
  const BrandingTooLarge();

  @override
  String toString() => 'BrandingTooLarge';
}
