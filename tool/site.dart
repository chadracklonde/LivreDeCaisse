import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:yaml/yaml.dart';

/// Construit le site dans `build/web/`, sans rien publier :
///
///     dart tool/site.dart
///
/// Un rapport de plantage venu du site n'est lisible qu'avec le plan du code
/// (`main.dart.js.map`) de la construction exacte : il est rangé à part, dans
/// [keptMaps], à garder ailleurs que sur cet ordinateur.
Future<void> main() async {
  final pubspec = loadYaml(File('pubspec.yaml').readAsStringSync()) as YamlMap;
  final build = Directory('build/web');
  // Un fichier d'une ancienne construction serait publié avec les autres.
  if (build.existsSync()) build.deleteSync(recursive: true);
  final flutter = await Process.start(
    'flutter',
    siteBuild,
    mode: ProcessStartMode.inheritStdio,
    // Sous Windows, `flutter` est un fichier `.bat`.
    runInShell: Platform.isWindows,
  );
  exitCode = await flutter.exitCode;
  if (exitCode != 0) return;
  try {
    final kept = keepMaps(
      build: build,
      kept: Directory(keptMaps),
      version: '${pubspec['version']}',
    );
    stdout.writeln('build/web est prêt. Plan du code à garder : ${kept.path}');
  } on FormatException catch (e) {
    stderr.writeln(e.message);
    exitCode = 1;
  }
}

/// `--no-web-resources-cdn` : le moteur d'affichage vient du site lui-même ; la
/// politique de contenu de `firebase.json` refuse celui de Google.
const siteBuild = [
  'build',
  'web',
  '--release',
  '--no-web-resources-cdn',
  '--source-maps',
];

/// Dossier des plans, ignoré par git et hors de `build/web/`.
const keptMaps = 'plans-du-site';

/// Range le plan du code de [build] dans [kept], sous la version et l'empreinte
/// du code, puis retire tous les plans de ce qui sera publié. Rend le dossier
/// rempli. Lève une [FormatException] si la construction n'est pas la bonne.
Directory keepMaps({
  required Directory build,
  required Directory kept,
  required String version,
}) {
  final code = File('${build.path}/main.dart.js');
  final map = File('${code.path}.map');
  if (!code.existsSync() || !map.existsSync()) {
    throw const FormatException('Plan du code absent : --source-maps manque.');
  }
  final bootstrap = File('${build.path}/flutter_bootstrap.js');
  if (!bootstrap.readAsStringSync().contains('"useLocalCanvasKit":true')) {
    throw const FormatException(
      "Moteur d'affichage pris chez Google : --no-web-resources-cdn manque.",
    );
  }
  final hash = '${sha256.convert(code.readAsBytesSync())}'.substring(0, 12);
  final dir = Directory('${kept.path}/$version-$hash')
    ..createSync(recursive: true);
  map.copySync('${dir.path}/main.dart.js.map');
  final maps = build
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.map'));
  for (final file in maps) {
    file.deleteSync();
  }
  return dir;
}
