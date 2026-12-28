import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:yaml/yaml.dart';

import 'package:livre_de_caisse/domain/release_info.dart';

/// Construit le site dans `build/web/`, sans rien publier :
///
///     dart tool/site.dart
///
/// Un rapport de plantage venu du site n'est lisible qu'avec le plan du code
/// (`main.dart.js.map`) de la construction exacte : il est rangé à part, dans
/// [keptMaps], à garder ailleurs que sur cet ordinateur.
///
/// Avec `--verifier`, ne construit rien : contrôle ce qui est prêt à publier.
/// `firebase.json` le demande avant chaque mise en ligne, qui s'arrête si ce
/// contrôle échoue.
Future<void> main(List<String> args) async {
  final pubspec = loadYaml(File('pubspec.yaml').readAsStringSync()) as YamlMap;
  final build = Directory('build/web');
  if (args.isNotEmpty) {
    if (args.length > 1 || args.single != '--verifier') {
      stderr.writeln('Option inconnue. Seule --verifier existe.');
      exitCode = 1;
      return;
    }
    try {
      final warning = checkSite(build: build, version: '${pubspec['version']}');
      if (warning != null) {
        final line = '!' * 72;
        stderr.writeln('\n$line\nATTENTION : $warning\n$line\n');
      }
      stdout.writeln('build/web peut être publié (${pubspec['version']}).');
    } on FormatException catch (e) {
      stderr.writeln('Site non publié. ${e.message}');
      exitCode = 1;
    }
    return;
  }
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
  _checkEngine(build);
  final hash = '${sha256.convert(code.readAsBytesSync())}'.substring(0, 12);
  final dir = Directory('${kept.path}/$version-$hash')
    ..createSync(recursive: true);
  map.copySync('${dir.path}/main.dart.js.map');
  for (final file in _maps(build)) {
    file.deleteSync();
  }
  return dir;
}

/// Contrôle [build], prêt à publier sous le numéro [version] de `pubspec.yaml`.
/// Rend ce dont il faut avertir sans arrêter, ou `null`. Lève une
/// [FormatException] si le site ne doit pas partir.
String? checkSite({required Directory build, required String version}) {
  _checkEngine(build);
  if (_maps(build).firstOrNull case final map?) {
    throw FormatException('Plan du code resté dans le site : ${map.path}.');
  }
  final file = File('${build.path}/versions.json');
  final release = ReleaseInfo.parse(
    file.existsSync() ? file.readAsStringSync() : '',
  );
  if (release == null) {
    throw FormatException('${file.path} est absent ou illisible.');
  }
  final found = '${release.version}+${release.build}';
  if (found != version) {
    throw FormatException(
      '${file.path} porte le numéro $found, pubspec.yaml le numéro $version. '
      'Reconstruire le site : $_build.',
    );
  }
  return release.files.isEmpty
      ? "aucun installateur dans versions.json. La page « Télécharger » dira "
            '« Demandez le fichier au Directeur ». Voulu pour un premier envoi '
            "d'essai ; sinon, copier remise/versions.json dans build/web/."
      : null;
}

void _checkEngine(Directory build) {
  final bootstrap = File('${build.path}/flutter_bootstrap.js');
  if (!bootstrap.existsSync()) {
    throw FormatException('${build.path} est incomplet : lancer $_build.');
  }
  if (!bootstrap.readAsStringSync().contains('"useLocalCanvasKit":true')) {
    throw const FormatException(
      "Moteur d'affichage pris chez Google : construire le site par $_build.",
    );
  }
}

const _build = '« dart tool/site.dart »';

Iterable<File> _maps(Directory build) => build
    .listSync(recursive: true)
    .whereType<File>()
    .where((f) => f.path.endsWith('.map'));
