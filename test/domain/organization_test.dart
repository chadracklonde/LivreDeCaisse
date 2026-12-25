import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/domain/organization.dart';

void main() {
  test('aller-retour toMap/fromMap complet', () {
    final o = Organization(
      legalName: 'Radio',
      country: 'RDC',
      province: 'Maniema',
      city: 'Kindu',
      frequency: '105.1 MHz',
      slogan: 'Slogan',
      address: 'Av. 1\nKindu',
      postalBox: 'B.P. 1',
      website: 'https://radio.cd',
      rccm: 'R1',
      taxId: 'T1',
      idNat: 'N1',
      footerNote: 'Merci',
      phones: ['+243 81 000 0001', '+243 81 000 0002'],
      emails: ['a@radio.cd', 'b@radio.cd'],
      signatories: [
        Signatory(name: 'Jean', title: 'Directeur'),
        Signatory(name: 'Marie', title: 'Comptable'),
      ],
    );
    final back = Organization.fromMap(o.toMap());
    expect(back.toMap(), o.toMap());
    expect(back.phones, ['+243 81 000 0001', '+243 81 000 0002']);
    expect(back.emails, ['a@radio.cd', 'b@radio.cd']);
    expect(back.signatories.map((s) => s.name), ['Jean', 'Marie']);
    expect(back.signatories[1].title, 'Comptable');
    expect(back.footerNote, 'Merci');
    expect(back.address, 'Av. 1\nKindu');
    expect(back.postalBox, 'B.P. 1');
    expect(o.toMap()['postalBox'], 'B.P. 1');
  });

  test('trois signataires : ArgumentError (constructeur et fromMap)', () {
    const s = Signatory(name: 'A', title: 'B');
    expect(
      () => Organization(
        legalName: '',
        country: '',
        province: '',
        city: '',
        frequency: '',
        signatories: [s, s, s],
      ),
      throwsArgumentError,
    );
    expect(
      () => Organization.fromMap({
        'signatories': [
          {'name': 'A', 'title': 'B'},
          {'name': 'A', 'title': 'B'},
          {'name': 'A', 'title': 'B'},
        ],
      }),
      throwsArgumentError,
    );
  });

  test('fromMap tolère les clés manquantes', () {
    final o = Organization.fromMap({});
    expect(o.legalName, '');
    expect(o.slogan, '');
    expect(o.postalBox, '');
    expect(o.phones, isEmpty);
    expect(o.emails, isEmpty);
    expect(o.signatories, isEmpty);
    final p = Organization.fromMap({
      'city': 'Kindu',
      'phones': ['1'],
    });
    expect(p.city, 'Kindu');
    expect(p.phones, ['1']);
  });

  test('initial() donne les valeurs de départ', () {
    final o = Organization.initial();
    expect(
      o.legalName,
      'Radio Télé Communautaire Maniema Libertés « RTC-MALI » asbl',
    );
    expect(o.country, 'République Démocratique du Congo');
    expect(o.province, 'Maniema');
    expect(o.city, 'Kindu');
    expect(o.frequency, '105.1 MHz');
    for (final v in [
      o.slogan,
      o.address,
      o.postalBox,
      o.website,
      o.rccm,
      o.taxId,
      o.idNat,
      o.footerNote,
    ]) {
      expect(v, '');
    }
    expect(o.phones, isEmpty);
    expect(o.emails, isEmpty);
    expect(o.signatories, isEmpty);
  });
}
