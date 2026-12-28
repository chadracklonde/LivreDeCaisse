import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/domain/organization.dart';
import 'package:livre_de_caisse/domain/public_profile.dart';

Organization _org({
  String legalName = 'Radio X',
  List<String> phones = const [],
  List<String> emails = const [],
  String address = ' Av. du 4 Janvier ',
}) => Organization(
  legalName: legalName,
  country: 'RDC',
  province: 'Maniema',
  city: 'Kindu',
  frequency: 'F',
  address: address,
  rccm: 'CD/KIN/1',
  taxId: 'IMPOT',
  idNat: '01-93',
  footerNote: 'Note interne',
  phones: phones,
  emails: emails,
);

const _full = PublicProfile(
  name: 'Radio X',
  phone: '+243812345678',
  whatsapp: '243812345678',
  email: 'a@radio.cd',
  address: 'Kindu',
  rccm: 'R',
  idNat: 'N',
);

void main() {
  test('toMap : sept textes, relus à l\'identique', () {
    expect(_full.toMap(), {
      'name': 'Radio X',
      'phone': '+243812345678',
      'whatsapp': '243812345678',
      'email': 'a@radio.cd',
      'address': 'Kindu',
      'rccm': 'R',
      'idNat': 'N',
    });
    expect(PublicProfile.fromMap(_full.toMap()).toMap(), _full.toMap());
  });

  test('fromMap refuse une clé absente, inconnue ou d\'un autre type', () {
    for (final map in [
      {..._full.toMap()}..remove('rccm'),
      {..._full.toMap(), 'uid': 'x'},
      {..._full.toMap(), 'phone': null},
    ]) {
      expect(() => PublicProfile.fromMap(map), throwsArgumentError);
    }
  });

  group('suggestedFrom', () {
    test('coordonnées du profil, et rien d\'autre', () {
      final p = PublicProfile.suggestedFrom(
        _org(
          phones: ['081 234 56 78', '+243990000000'],
          emails: ['  ', ' a@radio.cd ', 'b@radio.cd'],
        ),
      );
      expect(p.toMap(), {
        'name': 'Radio X',
        'phone': '+243812345678',
        'whatsapp': '243812345678',
        'email': 'a@radio.cd',
        'address': 'Av. du 4 Janvier',
        'rccm': 'CD/KIN/1',
        'idNat': '01-93',
      });
      expect(publicProfileProblem(p), isNull);
    });

    test('un téléphone inexploitable est passé, faute de mieux vide', () {
      final next = PublicProfile.suggestedFrom(
        _org(phones: ['081 / 099', '0990000000']),
      );
      expect(next.phone, '+243990000000');
      final none = PublicProfile.suggestedFrom(_org(phones: ['poste 12']));
      expect((none.phone, none.whatsapp, none.email), ('', '', ''));
      expect(publicProfileProblem(none), isNull);
    });

    test('adresse sur plusieurs lignes : une seule, avec des virgules', () {
      String address(String a) =>
          PublicProfile.suggestedFrom(_org(address: a)).address;
      expect(
        address(footerModel.address),
        'MALI ONGDH, N° 7, Av. Okenge, Commune de Kasuku, KINDU/MANIEMA',
      );
      // Lignes vides, virgule déjà là, retours de Windows.
      expect(address(' Av. 1, \r\n\r\n Kindu\n'), 'Av. 1, Kindu');
      // Les virgules ajoutées ne font pas dépasser la limite.
      final long = PublicProfile.suggestedFrom(
        _org(address: List.filled(100, 'ab').join('\n')),
      );
      expect(long.address.length, lessThanOrEqualTo(maxPublicAddressLength));
      expect(long.address, startsWith('ab, ab, '));
      expect(long.address, endsWith('ab'));
      expect(publicProfileProblem(long), isNull);
    });

    test('nom coupé à 120 ; le nom d\'origine passe', () {
      final p = PublicProfile.suggestedFrom(_org(legalName: 'n' * 130));
      expect(p.name, 'n' * 120);
      final initial = PublicProfile.suggestedFrom(Organization.initial());
      expect(initial.name, Organization.initial().legalName);
      expect(publicProfileProblem(initial), isNull);
    });
  });

  test('numéros saisis, ramenés au format publié', () {
    expect(publicPhone(' 0812345678 '), '+243812345678');
    expect(publicPhone(''), '');
    expect(publicPhone('javascript:x'), 'javascript:x');
    expect(publicWhatsapp('+243 812 345 678'), '243812345678');
    expect(publicWhatsapp('0812345678'), '243812345678');
    expect(publicWhatsapp('243 812-345-678'), '243812345678');
    expect(publicWhatsapp(''), '');
    expect(publicWhatsapp('poste 12'), 'poste 12');
  });

  test('un numéro local mal tapé n\'est jamais publiable', () {
    String? typed({String phone = '', String whatsapp = ''}) =>
        publicProfileProblem(
          PublicProfile.fromMap({
            ..._full.toMap(),
            'phone': publicPhone(phone),
            'whatsapp': publicWhatsapp(whatsapp),
          }),
        );
    expect(typed(whatsapp: '08123456789'), contains('WhatsApp'));
    expect(typed(whatsapp: '12345678'), contains('WhatsApp'));
    expect(typed(whatsapp: '+0812345678'), contains('WhatsApp'));
    expect(typed(phone: '08123456789'), contains('Téléphone'));
    expect(typed(phone: '12345678'), contains('Téléphone'));
    expect(typed(phone: '+0812345678'), contains('Téléphone'));
    expect(typed(phone: '+243812345678', whatsapp: '243812345678'), isNull);
    expect(typed(phone: '0812345678', whatsapp: '0812345678'), isNull);
  });

  group('publicProfileProblem', () {
    PublicProfile change(String key, String value) =>
        PublicProfile.fromMap({..._full.toMap(), key: value});

    test('tout champ peut être vide, sauf le nom', () {
      for (final key in _full.toMap().keys) {
        final problem = publicProfileProblem(change(key, ''));
        expect(problem, key == 'name' ? isNotNull : isNull, reason: key);
      }
      expect(publicProfileProblem(change('name', '   ')), isNotNull);
    });

    test('longueurs aux bornes', () {
      for (final (key, max) in [
        ('name', 120),
        ('address', 300),
        ('rccm', 60),
        ('idNat', 60),
      ]) {
        expect(publicProfileProblem(change(key, 'x' * max)), isNull);
        expect(
          publicProfileProblem(change(key, 'x' * (max + 1))),
          contains('$max'),
          reason: key,
        );
      }
      final email = '${'e' * 111}@radio.cd';
      expect(email, hasLength(120));
      expect(publicProfileProblem(change('email', email)), isNull);
      expect(publicProfileProblem(change('email', 'e$email')), contains('120'));
    });

    test('numéros et adresse e-mail', () {
      for (final (key, value, ok) in [
        ('phone', '+12345678', true),
        ('phone', '+${'1' * 15}', true),
        ('phone', '+1234567', false),
        ('phone', '+${'1' * 16}', false),
        ('phone', '243812345678', false),
        ('phone', 'javascript:x', false),
        ('phone', '+243812345678\n', false),
        ('phone', '+0812345678', false),
        ('whatsapp', '243812345678', true),
        ('whatsapp', '1234567890', true),
        ('whatsapp', '12345678', false),
        ('whatsapp', '08123456789', false),
        ('whatsapp', '1' * 16, false),
        ('whatsapp', '+243812345678', false),
        ('email', 'radio', false),
        ('email', 'a b@radio.cd', false),
      ]) {
        expect(
          publicProfileProblem(change(key, value)),
          ok ? isNull : isNotNull,
          reason: '$key : $value',
        );
      }
    });
  });
}
