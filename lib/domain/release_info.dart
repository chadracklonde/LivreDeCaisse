import 'dart:convert';

/// Où tourne l'application, du point de vue des mises à jour.
enum AppPlatform { web, android, macos, windows }

/// Un fichier d'installation : son adresse, son empreinte et sa taille.
class ReleaseFile {
  const ReleaseFile({
    required this.url,
    required this.sha256,
    required this.bytes,
  });

  static final _sha256 = RegExp(r'^[0-9a-fA-F]{64}$');

  static ReleaseFile? _parse(Object? data) {
    if (data
        case {
          'url': final String address,
          'sha256': final String sha256,
          'bytes': final int bytes,
        }
        when bytes >= 0 && _sha256.hasMatch(sha256)) {
      final url = Uri.tryParse(address);
      if (url != null &&
          url.isScheme('https') &&
          url.host.isNotEmpty &&
          url.userInfo.isEmpty) {
        return ReleaseFile(url: url, sha256: sha256, bytes: bytes);
      }
    }
    return null;
  }

  final Uri url;
  final String sha256;
  final int bytes;
}

/// La version publiée, lue dans `versions.json`.
class ReleaseInfo {
  const ReleaseInfo._({
    required this.version,
    required this.build,
    required this.date,
    required this.notes,
    required this.files,
  });

  static final _version = RegExp(r'^\d+\.\d+\.\d+$');

  /// `null` au moindre doute : quand le fichier manque, l'hébergement répond la
  /// page d'accueil, avec le code 200.
  static ReleaseInfo? parse(String body) {
    final Object? data;
    try {
      data = jsonDecode(body);
    } on FormatException {
      return null;
    }
    if (data
        case {
          'format': 1,
          'version': final String version,
          'build': final int build,
          'date': final String date,
          'notes': final List<Object?> notes,
          'files': final Map<String, Object?> files,
        }
        when build > 0 && _version.hasMatch(version) && _isDay(date)) {
      final texts = notes.whereType<String>().toList();
      if (texts.length != notes.length) return null;
      final known = <AppPlatform, ReleaseFile>{};
      for (final p in AppPlatform.values) {
        final entry = files[p.name];
        if (p == AppPlatform.web || entry == null) continue;
        final file = ReleaseFile._parse(entry);
        if (file == null) return null;
        known[p] = file;
      }
      return ReleaseInfo._(
        version: version,
        build: build,
        date: date,
        notes: texts,
        files: known,
      );
    }
    return null;
  }

  /// `aaaa-mm-jj`, et un jour qui existe.
  static bool _isDay(String text) {
    final day = DateTime.tryParse('${text}T00:00:00Z');
    return day != null && day.toIso8601String().startsWith('${text}T');
  }

  final String version;

  /// Seul comparé : il augmente à chaque version.
  final int build;

  /// Jour de publication, `aaaa-mm-jj`.
  final String date;
  final List<String> notes;

  /// Plateformes qui ont un fichier à installer ; jamais le web.
  final Map<AppPlatform, ReleaseFile> files;

  /// Vrai si la construction [current], sur [p], a plus récent à prendre : sur
  /// le web il suffit de recharger, ailleurs il faut un fichier.
  bool isNewFor(AppPlatform p, int current) =>
      build > current && (p == AppPlatform.web || files.containsKey(p));
}
