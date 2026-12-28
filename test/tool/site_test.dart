import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/site.dart';

void main() {
  late Directory dir, build, kept;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('site');
    build = Directory('${dir.path}/web')..createSync();
    kept = Directory('${dir.path}/plans');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  void put(String name, String content) => File('${build.path}/$name')
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(content);

  void site({
    String code = 'code',
    String bootstrap = '"useLocalCanvasKit":true',
  }) {
    put('main.dart.js', code);
    put('main.dart.js.map', 'plan de $code');
    put('flutter.js.map', 'plan de Flutter');
    put('flutter_bootstrap.js', bootstrap);
  }

  test('la construction : moteur servi par le site, et plans du code', () {
    expect(siteBuild, [
      'build',
      'web',
      '--release',
      '--no-web-resources-cdn',
      '--source-maps',
    ]);
  });

  test('le plan est rangé par version, et aucun ne reste à publier', () {
    site();
    final to = keepMaps(build: build, kept: kept, version: '1.2.3+45');

    expect(
      to.uri.pathSegments[to.uri.pathSegments.length - 2],
      matches(RegExp(r'^1\.2\.3\+45-[0-9a-f]{12}$')),
    );
    expect(
      File('${to.path}/main.dart.js.map').readAsStringSync(),
      'plan de code',
    );
    expect(
      build.listSync(recursive: true).where((f) => f.path.endsWith('.map')),
      isEmpty,
    );
    expect(File('${build.path}/main.dart.js').existsSync(), isTrue);
  });

  test("le même numéro reconstruit autrement n'efface pas l'ancien plan", () {
    site();
    final first = keepMaps(build: build, kept: kept, version: '1.2.3+45');
    site(code: 'autre code');
    final second = keepMaps(build: build, kept: kept, version: '1.2.3+45');
    expect(second.path, isNot(first.path));
    expect(
      File('${first.path}/main.dart.js.map').readAsStringSync(),
      'plan de code',
    );
  });

  test('sans plan, ou avec le moteur de Google, rien ne passe pour prêt', () {
    site();
    File('${build.path}/main.dart.js.map').deleteSync();
    expect(
      () => keepMaps(build: build, kept: kept, version: '1.2.3+45'),
      throwsFormatException,
    );
    site(bootstrap: '{}');
    expect(
      () => keepMaps(build: build, kept: kept, version: '1.2.3+45'),
      throwsFormatException,
    );
  });

  group('avant de publier', () {
    const link = {
      'url': 'https://exemple.test/Livre-de-Caisse-1.2.3.apk',
      'sha256':
          'a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1',
      'bytes': 7,
    };

    void ready({
      String version = '1.2.3',
      int build = 45,
      Object? android = link,
      String bootstrap = '"useLocalCanvasKit":true',
    }) {
      put('flutter_bootstrap.js', bootstrap);
      put(
        'versions.json',
        jsonEncode({
          'format': 1,
          'version': version,
          'build': build,
          'date': '2027-01-05',
          'notes': <String>[],
          'files': {'android': android, 'macos': null, 'windows': null},
        }),
      );
    }

    String? check() => checkSite(build: build, version: '1.2.3+45');
    Matcher refused(String why) => throwsA(
      isA<FormatException>().having((e) => e.message, 'message', contains(why)),
    );

    test('un site complet passe, sans avertissement', () {
      ready();
      expect(check(), isNull);
    });

    test('aucun installateur : averti, pas arrêté', () {
      ready(android: null);
      expect(check(), contains('aucun installateur'));
    });

    test('dossier vide ou absent', () {
      expect(check, refused('incomplet'));
      build.deleteSync();
      expect(check, refused('incomplet'));
      build.createSync();
    });

    test("moteur d'affichage pris chez Google", () {
      ready(bootstrap: '"useLocalCanvasKit":false');
      expect(check, refused('Google'));
    });

    test('un plan du code est resté', () {
      ready();
      put('canvaskit/canvaskit.js.map', 'plan');
      expect(check, refused('canvaskit.js.map'));
    });

    test('versions.json absent, illisible ou à un autre numéro', () {
      ready();
      put('versions.json', '<!DOCTYPE html>');
      expect(check, refused('illisible'));
      File('${build.path}/versions.json').deleteSync();
      expect(check, refused('absent'));
      ready(version: '1.2.2');
      expect(check, refused('1.2.2+45'));
      ready(build: 44);
      expect(check, refused('1.2.3+44'));
    });

    test('un lien abîmé ne passe pas pour une absence', () {
      ready(android: {...link, 'url': 'http://exemple.test/a.apk'});
      expect(check, refused('illisible'));
    });

    test('Firebase le lance de lui-même', () {
      final config =
          jsonDecode(File('firebase.json').readAsStringSync()) as Map;
      expect((config['hosting'] as Map)['predeploy'], [
        'dart tool/site.dart --verifier',
      ]);
    });
  });

  test('les plans rangés ne vont ni en ligne ni dans le dépôt', () {
    expect(keptMaps, 'plans-du-site');
    expect(File('.gitignore').readAsLinesSync(), contains('/$keptMaps/'));
  });
}
