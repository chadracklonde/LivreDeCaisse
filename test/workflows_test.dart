import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

/// Ce que les constructions de GitHub coûtent et ce qu'elles ont le droit de
/// lire : rien de payant ne part tout seul, et la clé reste à sa place.
void main() {
  final files = {
    for (final f in Directory('.github/workflows').listSync().whereType<File>())
      f.uri.pathSegments.last: f.readAsStringSync(),
  };
  final flows = files.map((name, text) => MapEntry(name, loadYaml(text)));

  YamlMap jobs(String file) => flows[file]['jobs'] as YamlMap;
  List<YamlMap> steps(String job) =>
      (jobs('installateurs.yml')[job]['steps'] as YamlList).cast<YamlMap>();
  String run(YamlMap step) => step['run'] as String? ?? '';
  int stepWith(String job, String text) {
    final found = steps(job).indexWhere((s) => run(s).contains(text));
    expect(found, isNonNegative, reason: '$job : « $text » absent');
    return found;
  }

  test("seul ci.yml part d'un envoi", () {
    expect(files.keys, unorderedEquals(['ci.yml', 'installateurs.yml']));
    expect((flows['ci.yml']['on'] as YamlMap).keys, ['push']);
    expect((flows['installateurs.yml']['on'] as YamlMap).keys, [
      'workflow_dispatch',
    ]);
  });

  test('ci.yml : ni pour un texte, ni deux fois pour la même branche', () {
    final ci = flows['ci.yml'];
    expect(ci['on']['push']['paths-ignore'], ['docs/**', '*.md']);
    expect(ci['concurrency']['group'], contains(r'${{ github.ref }}'));
    expect(ci['concurrency']['cancel-in-progress'], isTrue);
    // La même commande que pour une livraison.
    final flutter = (jobs('ci.yml')['flutter']['steps'] as YamlList)
        .cast<YamlMap>()
        .map(run);
    expect(flutter.last, 'dart tool/site.dart');
    for (final job in jobs('ci.yml').values) {
      expect(job['timeout-minutes'], 20);
    }
  });

  test('toute action est fixée à un commit, sa version à côté', () {
    var found = 0;
    for (final MapEntry(key: file, value: text) in files.entries) {
      for (final line in text.split('\n').where((l) => l.contains('uses:'))) {
        found++;
        expect(
          line,
          matches(
            RegExp(r'uses: [\w.-]+/[\w./-]+@[0-9a-f]{40} # v\d+\.\d+\.\d+$'),
          ),
          reason: file,
        );
      }
      // Écrite autrement, une action échapperait à la lecture ci-dessus.
      final read = [
        for (final job in jobs(file).values)
          for (final step in job['steps'] as YamlList) ?step['uses'],
      ];
      expect('uses:'.allMatches(text).length, read.length, reason: file);
    }
    expect(found, isPositive);
  });

  test('toute tâche a une durée limite', () {
    for (final file in flows.keys) {
      for (final MapEntry(key: name, value: job) in jobs(file).entries) {
        expect(job['timeout-minutes'], isA<int>(), reason: '$file, $name');
      }
    }
  });

  test('lecture seule du dépôt', () {
    for (final MapEntry(key: file, value: flow) in flows.entries) {
      expect(flow['permissions'], {'contents': 'read'}, reason: file);
      for (final job in jobs(file).values) {
        expect((job as YamlMap).containsKey('permissions'), isFalse);
      }
    }
  });

  test('fichiers gardés 5 jours', () {
    var uploads = 0;
    for (final file in flows.keys) {
      for (final job in jobs(file).values) {
        for (final step in job['steps'] as YamlList) {
          final uses = step['uses'] as String? ?? '';
          if (!uses.startsWith('actions/upload-artifact')) continue;
          uploads++;
          expect(step['with']['retention-days'], 5);
          expect(step['with']['if-no-files-found'], 'error');
        }
      }
    }
    expect(uploads, 5);
  });

  test("les secrets ne sont lus que par une étape d'Android", () {
    final secret = RegExp(r'\bsecrets\b');
    final all = files.values.expand(secret.allMatches).length;
    final readers = steps('android')
        .where((s) => secret.hasMatch(s.span.text))
        .toList();
    expect(readers, hasLength(1));
    expect(readers.single['env'], {
      for (final name in [
        'ANDROID_CLE_BASE64',
        'ANDROID_CLE_ALIAS',
        'ANDROID_CLE_MOT_DE_PASSE',
        'ANDROID_MAGASIN_MOT_DE_PASSE',
      ])
        name: '\${{ secrets.$name }}',
    });
    expect(all, 4);
  });

  test('la tâche qui reçoit la clé ne reprend aucun cache', () {
    for (final step in steps('android')) {
      final uses = '${step['uses']}';
      expect(uses, isNot(startsWith('actions/cache')));
      if (uses.startsWith('subosito/flutter-action')) {
        expect(step['with']['cache'], isFalse);
        expect((step['with'] as YamlMap).containsKey('pub-cache'), isFalse);
      } else if (uses.startsWith('actions/setup-java')) {
        expect((step['with'] as YamlMap).containsKey('cache'), isFalse);
      }
    }
  });

  test('le choix de la plateforme, et le numéro lu en premier', () {
    final input =
        flows['installateurs.yml']['on']['workflow_dispatch']['inputs']['plateforme'];
    expect(input['type'], 'choice');
    expect(input['options'], ['tout', 'android', 'mac', 'windows']);
    expect(jobs('installateurs.yml').keys, [
      'android',
      'mac',
      'windows',
      'versions',
    ]);
    for (final job in ['android', 'mac', 'windows']) {
      expect(
        jobs('installateurs.yml')[job]['if'],
        allOf(contains("'tout'"), contains("'$job'")),
      );
      expect(steps(job)[0]['uses'], startsWith('actions/checkout'));
      expect(run(steps(job)[1]), contains('pubspec.yaml'));
    }
  });

  test('Android : clé absente dite, contrôlée, effacée avant la remise', () {
    final key = stepWith('android', 'android/key.properties');
    expect(
      run(steps('android')[key]),
      contains('Clé de signature absente : APK non construit.'),
    );
    final build = stepWith('android', 'flutter build apk --release');
    final check = stepWith('android', 'apksigner');
    expect(
      steps('android')[check].span.text,
      contains(
        '035eaaf7b50f6a1cab57f10d238168040e4528f5ac466dadb5e0d016c6d65bd4',
      ),
    );
    final erase = stepWith('android', 'rm -f android/key.properties');
    expect(steps('android')[erase]['if'], 'always()');
    final upload = steps(
      'android',
    ).indexWhere((s) => '${s['uses']}'.startsWith('actions/upload-artifact'));
    expect([
      key,
      build,
      check,
      erase,
      upload,
    ], orderedEquals([key, build, check, erase, upload]..sort()));
  });

  test('Mac : trousseau corrigé et contrôlé avant toute compilation', () {
    // Le code à corriger n'est là qu'une fois les paquets téléchargés.
    final fetch = stepWith('mac', '--config-only');
    final fix = stepWith('mac', 'AuthKeychainServices.swift');
    expect(run(steps('mac')[fix]), contains('test -n "\$files"'));
    final login = stepWith('mac', 'grep -q "CONNEXION REUSSIE"');
    final build = steps('mac')
        .indexWhere((s) => run(s).trim() == 'flutter build macos --release');
    final start = stepWith('mac', 'kill -0');
    final sign = stepWith('mac', 'codesign --verify --deep --strict');
    final archs = stepWith('mac', 'lipo -archs');
    final order = [fetch, fix, login, build, start, sign, archs];
    expect(order, orderedEquals([...order]..sort()));
    // Le témoin, qui rejouait la panne, a disparu.
    expect(
      steps('mac').where((s) => s.containsKey('continue-on-error')),
      isEmpty,
    );
  });

  test("Windows : pas d'installateur sans essai hors ligne réussi", () {
    final job = jobs('installateurs.yml')['windows'];
    expect(job['runs-on'], 'windows-2025');
    expect(job['timeout-minutes'], 45);
    final offline = stepWith('windows', 'tool/essai_hors_ligne.ps1');
    expect(
      run(steps('windows')[offline]),
      allOf(contains('auth,firestore'), contains('demo-livre-de-caisse')),
    );
    final build = steps('windows')
        .indexWhere((s) => run(s).trim() == 'flutter build windows --release');
    final runtime = stepWith('windows', 'vcruntime140_1.dll');
    for (final dll in ['msvcp140.dll', 'vcruntime140.dll']) {
      expect(run(steps('windows')[runtime]), contains(dll));
    }
    final setup = stepWith('windows', 'ISCC.exe');
    expect(run(steps('windows')[setup]), contains(r'/DVersion=$env:VERSION'));
    final trial = stepWith('windows', 'essai_installateur.ps1');
    final order = [offline, build, runtime, setup, trial];
    expect(order, orderedEquals([...order]..sort()));
    expect(offline, isNonNegative);
    expect(
      steps('windows').where((s) => s.containsKey('continue-on-error')),
      isEmpty,
    );
  });

  test('versions.json : préparé pour les trois ensemble, jamais publié', () {
    final job = jobs('installateurs.yml')['versions'];
    expect(job['if'], "inputs.plateforme == 'tout'");
    expect(job['needs'], ['android', 'mac', 'windows']);
    final download = steps('versions').singleWhere(
      (s) => '${s['uses']}'.startsWith('actions/download-artifact'),
    );
    // L'essai de Windows n'est pas un fichier à remettre.
    expect(download['with'], {
      'pattern': 'livre-de-caisse-*',
      'path': 'remise',
      'merge-multiple': true,
    });
    stepWith('versions', 'tool/versions.dart --base-url "https://');
    final text = files['installateurs.yml']!;
    for (final publish in ['gh release', 'firebase deploy', 'git push']) {
      expect(text, isNot(contains(publish)));
    }
  });

  test('chaque fichier porte le numéro et son empreinte', () {
    stepWith('android', r'Livre-de-Caisse-$VERSION.apk');
    stepWith('mac', r'Livre-de-Caisse-$VERSION');
    stepWith('windows', r'Livre-de-Caisse-$env:VERSION-Setup.exe');
    stepWith('windows', '.sha256');
    stepWith('android', '.sha256');
    stepWith('mac', '.sha256');
  });
}
