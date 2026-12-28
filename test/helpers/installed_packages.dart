import 'dart:convert';
import 'dart:io';

/// Dossier `lib/` du paquet [name] réellement installé.
Directory packageLib(String name) {
  final file = File('.dart_tool/package_config.json').absolute;
  final config = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
  final package = (config['packages']! as List)
      .cast<Map<String, Object?>>()
      .singleWhere((p) => p['name'] == name);
  final root = package['rootUri']! as String;
  return Directory.fromUri(
    file.uri.resolve(root.endsWith('/') ? root : '$root/').resolve('lib/'),
  );
}

String packageSource(String name, String path) =>
    File.fromUri(packageLib(name).uri.resolve(path)).readAsStringSync();

/// Première valeur trouvée par [pattern]. Si un paquet a changé de forme, le
/// test échoue ici : il faut relire ce que le site en reprend.
String found(RegExp pattern, String source) =>
    pattern.firstMatch(source)?.group(1) ??
    (throw StateError('Introuvable : ${pattern.pattern}'));

/// Le petit script que `printing` écrit dans la page pour imprimer.
String printScript() {
  final source = packageSource('printing', 'printing_web.dart');
  final frame = found(RegExp(r"_frameId = '(\w+)'"), source);
  return found(
    RegExp(r"script\.innerHTML =\s+'''([^\n]*?)'''"),
    source,
  ).replaceAll(r'${_frameId}', frame).replaceAll(r'$_frameId', frame);
}
