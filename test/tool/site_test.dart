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

  test('les plans rangés ne vont ni en ligne ni dans le dépôt', () {
    expect(keptMaps, 'plans-du-site');
    expect(File('.gitignore').readAsLinesSync(), contains('/$keptMaps/'));
  });
}
