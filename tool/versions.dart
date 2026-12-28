import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:yaml/yaml.dart';

import 'package:livre_de_caisse/domain/release_info.dart';

/// Prépare le `versions.json` d'une version, sans rien publier :
///
///     dart tool/versions.dart --base-url https://exemple.org/v0.8.0
///
/// Les installateurs et leurs empreintes sont dans `remise/` ; le résultat y est
/// écrit. L'adresse est le dossier où ces fichiers seront posés. Les nouveautés
/// (`notes`) viennent de `web/versions.json`, où elles s'écrivent à la main.
void main(List<String> args) {
  final base = args.length == 2 && args[0] == '--base-url'
      ? Uri.tryParse(args[1])
      : null;
  if (base == null) {
    stderr.writeln('Usage : dart tool/versions.dart --base-url <adresse>');
    exitCode = 64;
    return;
  }
  final dir = Directory('remise');
  try {
    final text = prepareVersions(
      pubspec: File('pubspec.yaml').readAsStringSync(),
      published: File('web/versions.json').readAsStringSync(),
      dir: dir,
      base: base,
      today: DateTime.now(),
    );
    File('${dir.path}/versions.json').writeAsStringSync(text);
    stdout.writeln('${dir.path}/versions.json est prêt.');
  } on FormatException catch (e) {
    stderr.writeln(e.message);
    exitCode = 1;
  } on FileSystemException catch (e) {
    stderr.writeln('${e.message} : ${e.path}');
    exitCode = 1;
  }
}

/// Un Mac construit pour un seul processeur le dit dans son nom.
final _name = RegExp(
  r'^Livre-de-Caisse-(\d+\.\d+\.\d+)'
  r'(\.apk|(?:-arm64|-x86_64)?\.dmg|-Setup\.exe)$',
);

/// Le contenu de `versions.json` pour les fichiers de [dir]. Lève une
/// [FormatException] au moindre désaccord : un mauvais lien ou une mauvaise
/// empreinte ne se rattrape plus une fois lu par les appareils.
String prepareVersions({
  required String pubspec,
  required String published,
  required Directory dir,
  required Uri base,
  required DateTime today,
}) {
  final number = RegExp(r'^(\d+\.\d+\.\d+)\+(\d+)$')
      .firstMatch('${(loadYaml(pubspec) as YamlMap)['version']}');
  if (number == null) {
    throw const FormatException('Numéro illisible dans pubspec.yaml.');
  }
  final version = number[1]!, build = int.parse(number[2]!);
  final current = ReleaseInfo.parse(published);
  if (current?.version != version || current?.build != build) {
    throw FormatException(
      'web/versions.json ne porte pas le numéro $version+$build.',
    );
  }
  if (!base.isScheme('https') || base.host.isEmpty) {
    throw const FormatException("L'adresse doit commencer par https://.");
  }

  final files = <AppPlatform, Map<String, Object>>{};
  for (final file in dir.listSync().whereType<File>()) {
    final name = file.uri.pathSegments.last;
    if (name.endsWith('.sha256') || name == 'versions.json') continue;
    final parts = _name.firstMatch(name);
    if (parts == null) throw FormatException('Fichier inconnu : $name.');
    if (parts[1] != version) {
      throw FormatException('$name ne porte pas la version $version.');
    }
    final platform = switch (parts[2]!) {
      '.apk' => AppPlatform.android,
      '-Setup.exe' => AppPlatform.windows,
      _ => AppPlatform.macos,
    };
    if (files.containsKey(platform)) {
      throw FormatException('Deux fichiers pour ${platform.name}.');
    }
    final bytes = file.readAsBytesSync();
    final hash = '${sha256.convert(bytes)}';
    final told = File('${file.path}.sha256');
    if (!told.existsSync() ||
        told.readAsStringSync().trim() != '$hash  $name') {
      throw FormatException('Empreinte absente ou différente pour $name.');
    }
    files[platform] = {
      'url': '${'$base'.replaceFirst(RegExp(r'/+$'), '')}/$name',
      'sha256': hash,
      'bytes': bytes.length,
    };
  }
  if (files.isEmpty) {
    throw FormatException('Aucun installateur dans ${dir.path}.');
  }

  final text = const JsonEncoder.withIndent('  ').convert({
    'format': 1,
    'version': version,
    'build': build,
    'date': today.toIso8601String().substring(0, 10),
    'notes': current!.notes,
    'files': {
      for (final p in AppPlatform.values)
        if (p != AppPlatform.web) p.name: files[p],
    },
  });
  // Ce que l'application refuserait ne doit pas sortir d'ici.
  if (ReleaseInfo.parse(text)?.files.length != files.length) {
    throw const FormatException("L'application refuserait ce fichier.");
  }
  return '$text\n';
}
