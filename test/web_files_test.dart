import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

import 'helpers/installed_packages.dart';

/// Le site reprend à la main des versions choisies par les paquets : une montée
/// de paquet doit faire échouer ces tests, pas le site.
void main() {
  final start = File('web/demarrage.js').readAsStringSync();

  test(
    'Firebase : la version attendue par le paquet, et ses trois parties',
    () {
      expect(
        found(RegExp(r"const FIREBASE = '([\d.]+)';"), start),
        found(
          RegExp(r"supportedFirebaseJsSdkVersion = '([\d.]+)'"),
          packageSource('firebase_core_web', 'src/firebase_sdk_version.dart'),
        ),
      );
      // `firebase_core_web` sert Firestore par ce fichier-là.
      const firestore = 'firebase-firestore-pipelines.js';
      expect(
        packageSource('firebase_core_web', 'src/firebase_core_web.dart'),
        contains(firestore),
      );
      expect(start, contains("'$firestore'"));
      for (final part in [
        'firebase_core',
        'firebase_auth',
        'firebase_firestore',
      ]) {
        expect(start, contains('window.$part = '));
      }
      // Un service Firebase de plus serait injecté en ligne, donc bloqué.
      final lock = loadYaml(File('pubspec.lock').readAsStringSync()) as YamlMap;
      expect(
        (lock['packages'] as YamlMap).keys.where(
          (name) => RegExp(r'^(firebase|cloud)_\w+_web$').hasMatch('$name'),
        ),
        unorderedEquals([
          'firebase_core_web',
          'firebase_auth_web',
          'cloud_firestore_web',
        ]),
      );
    },
  );

  test('lecteur de PDF : la version attendue par le paquet, sur ce site', () {
    final version = found(
      RegExp(r"_pdfJsVersion = '([\d.]+)'"),
      packageSource('printing', 'printing_web.dart'),
    );
    expect(start, contains("window.dartPdfJsBaseUrl = '/pdfjs/$version/';"));
    final kept = [
      for (final e in Directory('web/pdfjs').listSync())
        e.uri.pathSegments.lastWhere((s) => s.isNotEmpty),
    ];
    expect(kept, contains(version));
    // Un onglet resté ouvert demande encore le lecteur de la version d'avant :
    // son dossier peut rester, un seul.
    expect(kept.length, lessThanOrEqualTo(2), reason: '$kept');
    for (final version in kept) {
      for (final file in ['pdf.min.mjs', 'pdf.worker.min.mjs']) {
        expect(
          File('web/pdfjs/$version/$file').readAsStringSync(),
          contains('pdfjsVersion = $version'),
        );
      }
      expect(
        File('web/pdfjs/$version/LICENSE').readAsStringSync(),
        contains('Apache License'),
      );
    }
  });

  test("la page n'a qu'un script, servi par le site", () {
    final html = File('web/index.html').readAsStringSync();
    expect('<script'.allMatches(html), hasLength(1));
    expect(
      html,
      contains('<script type="module" src="demarrage.js"></script>'),
    );
    expect(html, isNot(contains(RegExp(r'\son\w+='))));
    expect(start, contains("'flutter_bootstrap.js'"));
  });

  test('un chargement manqué se dit en français', () {
    expect(
      start,
      contains(
        "L'application n'a pas pu se charger. Vérifiez la connexion, puis "
        'rechargez la page.',
      ),
    );
  });

  test("« Chargement… » jusqu'à la première image, ou l'échec après 30 s", () {
    final html = File('web/index.html').readAsStringSync();
    expect(html, matches(RegExp(r'<p id="chargement"[^>]*>Chargement…</p>')));
    expect(start, contains("getElementById('chargement')"));
    expect(start, contains("addEventListener('flutter-first-frame'"));
    expect(start, contains('const LIMIT_MS = 30000;'));
    expect(start, contains('setTimeout(fail, LIMIT_MS)'));
  });

  test('rien ne vient plus de unpkg', () {
    for (final file in Directory('web').listSync(recursive: true)) {
      if (file is! File || file.path.endsWith('.png')) continue;
      expect(
        file.readAsStringSync(),
        isNot(contains('unpkg')),
        reason: file.path,
      );
    }
  });

  test("l'écran d'un ordinateur n'est pas vertical", () {
    final manifest = jsonDecode(
      File('web/manifest.json').readAsStringSync(),
    ) as Map<String, Object?>;
    expect(manifest['orientation'], 'any');
  });
}
