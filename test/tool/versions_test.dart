import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/domain/release_info.dart';

import '../../tool/versions.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('versions'));
  tearDown(() => dir.deleteSync(recursive: true));

  void put(String name, {String content = 'contenu', String? hash}) {
    File('${dir.path}/$name').writeAsStringSync(content);
    hash ??= '${sha256.convert(utf8.encode(content))}';
    File('${dir.path}/$name.sha256').writeAsStringSync('$hash  $name\n');
  }

  String prepare({
    String version = '1.2.3+45',
    String published = '1.2.3',
    int build = 45,
    String base = 'https://exemple.test/v1.2.3',
  }) => prepareVersions(
    pubspec: 'name: essai\nversion: $version\n',
    published: jsonEncode({
      'format': 1,
      'version': published,
      'build': build,
      'date': '2026-12-01',
      'notes': ['Une note écrite à la main.'],
      'files': <String, Object?>{},
    }),
    dir: dir,
    base: Uri.parse(base),
    today: DateTime(2027, 1, 5),
  );

  Matcher refused(String why) => throwsA(
    isA<FormatException>().having((e) => e.message, 'message', contains(why)),
  );

  test('les trois fichiers, leur adresse, leur empreinte et leur taille', () {
    put('Livre-de-Caisse-1.2.3.apk', content: 'android');
    put('Livre-de-Caisse-1.2.3-arm64.dmg', content: 'mac');
    put('Livre-de-Caisse-1.2.3-Setup.exe', content: 'windows');
    final release = ReleaseInfo.parse(prepare())!;
    expect(release.version, '1.2.3');
    expect(release.build, 45);
    expect(release.date, '2027-01-05');
    expect(release.notes, ['Une note écrite à la main.']);
    expect(release.files.map((p, f) => MapEntry(p, ('${f.url}', f.bytes))), {
      AppPlatform.android: (
        'https://exemple.test/v1.2.3/Livre-de-Caisse-1.2.3.apk',
        7,
      ),
      AppPlatform.macos: (
        'https://exemple.test/v1.2.3/Livre-de-Caisse-1.2.3-arm64.dmg',
        3,
      ),
      AppPlatform.windows: (
        'https://exemple.test/v1.2.3/Livre-de-Caisse-1.2.3-Setup.exe',
        7,
      ),
    });
    expect(
      release.files[AppPlatform.macos]!.sha256,
      '${sha256.convert(utf8.encode('mac'))}',
    );
  });

  test('plateforme sans fichier : null, écrit noir sur blanc', () {
    put('Livre-de-Caisse-1.2.3.apk');
    final files = jsonDecode(prepare())['files'] as Map<String, Object?>;
    expect(files.keys, ['android', 'macos', 'windows']);
    expect(files['macos'], isNull);
    expect(files['windows'], isNull);
  });

  test("un autre numéro que celui de pubspec.yaml est refusé", () {
    put('Livre-de-Caisse-1.2.2.apk');
    expect(prepare, refused('Livre-de-Caisse-1.2.2.apk'));
  });

  test('versions différentes : refusées ensemble', () {
    put('Livre-de-Caisse-1.2.3.apk');
    put('Livre-de-Caisse-1.2.4-Setup.exe');
    expect(prepare, refused('Livre-de-Caisse-1.2.4-Setup.exe'));
  });

  test('nom inconnu, ou deux fichiers pour une plateforme', () {
    put('Livre-de-Caisse-1.2.3.apk');
    put('app-release.apk');
    expect(prepare, refused('app-release.apk'));
    File('${dir.path}/app-release.apk').deleteSync();
    File('${dir.path}/app-release.apk.sha256').deleteSync();
    put('Livre-de-Caisse-1.2.3-arm64.dmg');
    put('Livre-de-Caisse-1.2.3-x86_64.dmg');
    expect(prepare, refused('macos'));
  });

  test('empreinte absente ou différente : fichier abîmé en route', () {
    put('Livre-de-Caisse-1.2.3.apk', hash: 'a1' * 32);
    expect(prepare, refused('Empreinte'));
    File('${dir.path}/Livre-de-Caisse-1.2.3.apk.sha256').deleteSync();
    expect(prepare, refused('Empreinte'));
  });

  test(
    'ni dossier vide, ni adresse sans https, ni versions.json en retard',
    () {
      expect(prepare, refused('Aucun'));
      put('Livre-de-Caisse-1.2.3.apk');
      expect(() => prepare(base: 'http://exemple.test'), refused('https'));
      expect(() => prepare(published: '1.2.2'), refused('versions.json'));
      expect(() => prepare(build: 44), refused('versions.json'));
      expect(() => prepare(version: '1.2.3'), refused('pubspec.yaml'));
    },
  );
}
