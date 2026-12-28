import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/domain/release_info.dart';

final _hash = 'a1' * 32;

Map<String, Object?> _file([Map<String, Object?> over = const {}]) => {
  'url': 'https://exemple.test/Livre-de-Caisse-0.9.0.apk',
  'sha256': _hash,
  'bytes': 72000000,
  ...over,
};

String _body([Map<String, Object?> over = const {}]) => jsonEncode({
  'format': 1,
  'version': '0.9.0',
  'build': 9,
  'date': '2027-01-05',
  'notes': ['Plus rapide.'],
  'files': {'android': _file(), 'macos': null, 'windows': null},
  ...over,
});

String _android(Map<String, Object?> over) => _body({
  'files': {'android': _file(over), 'macos': null, 'windows': null},
});

void main() {
  test('un fichier complet se lit en entier', () {
    final r = ReleaseInfo.parse(_body())!;
    expect(r.version, '0.9.0');
    expect(r.build, 9);
    expect(r.date, '2027-01-05');
    expect(r.notes, ['Plus rapide.']);
    expect(r.files.keys, [AppPlatform.android]);
    final file = r.files[AppPlatform.android]!;
    expect(
      file.url,
      Uri.parse('https://exemple.test/Livre-de-Caisse-0.9.0.apk'),
    );
    expect(file.sha256, _hash);
    expect(file.bytes, 72000000);
  });

  test('tout le reste est refusé en entier', () {
    final bad = {
      'page HTML': '<!DOCTYPE html><html lang="fr"></html>',
      'vide': '',
      'liste': '[]',
      'format inconnu': _body({'format': 2}),
      'format absent': _body({'format': null}),
      'numéro négatif': _body({'build': -1}),
      'numéro nul': _body({'build': 0}),
      'numéro en texte': _body({'build': '9'}),
      'version bizarre': _body({'version': '0.9'}),
      'version en balise': _body({'version': '<b>0.9.0</b>'}),
      'jour impossible': _body({'date': '2027-02-31'}),
      'jour absent': _body({'date': null}),
      'notes en texte': _body({'notes': 'Plus rapide.'}),
      'note en nombre': _body({
        'notes': [1],
      }),
      'fichiers absents': _body({'files': null}),
      'fichier en texte': _body({
        'files': {'android': 'https://exemple.test/a.apk'},
      }),
      'http': _android({'url': 'http://exemple.test/a.apk'}),
      'javascript': _android({'url': 'javascript:alert(1)'}),
      'sans serveur': _android({'url': 'https:///a.apk'}),
      'relatif': _android({'url': '/a.apk'}),
      'autre serveur masqué': _android({'url': 'https://web.app@mal.test/a'}),
      'empreinte courte': _android({'sha256': 'a1' * 31}),
      'empreinte non hexadécimale': _android({'sha256': 'g1' * 32}),
      'taille négative': _android({'bytes': -1}),
      'taille absente': _android({'bytes': null}),
    };
    for (final MapEntry(key: why, value: body) in bad.entries) {
      expect(ReleaseInfo.parse(body), isNull, reason: why);
    }
  });

  test('nouvelle : par le numéro de construction seul', () {
    final r = ReleaseInfo.parse(_body({'version': '0.1.0'}))!;
    expect(r.isNewFor(AppPlatform.android, 8), isTrue);
    expect(r.isNewFor(AppPlatform.android, 9), isFalse);
    expect(r.isNewFor(AppPlatform.android, 10), isFalse);
  });

  test(
    "sans fichier, une plateforme n'est pas prévenue ; le web s'en passe",
    () {
      final r = ReleaseInfo.parse(_body())!;
      expect(r.isNewFor(AppPlatform.macos, 8), isFalse);
      expect(r.isNewFor(AppPlatform.windows, 8), isFalse);
      expect(r.isNewFor(AppPlatform.web, 8), isTrue);
      expect(r.isNewFor(AppPlatform.web, 9), isFalse);
    },
  );
}
