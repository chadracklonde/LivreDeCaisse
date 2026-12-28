import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:livre_de_caisse/data/app_lock.dart' show PrefsSource;
import 'package:livre_de_caisse/data/update_check.dart';
import 'package:livre_de_caisse/domain/release_info.dart';

import 'flaky_prefs.dart';

/// Un `versions.json` inventé, avec un fichier pour chacune des [platforms].
String releaseBody({
  String version = '0.9.0',
  int build = 9,
  List<String> platforms = const ['android', 'macos', 'windows'],
}) => jsonEncode({
  'format': 1,
  'version': version,
  'build': build,
  'date': '2027-01-05',
  'notes': <String>[],
  'files': {
    for (final p in platforms)
      p: {
        'url': 'https://exemple.test/$p',
        'sha256': 'a1' * 32,
        'bytes': 72000000,
      },
  },
});

/// Le site, l'appareil et l'heure d'un essai de mise à jour.
class FakeSite {
  FakeSite({this.body = ''});

  String body;
  int status = 200;

  /// Vrai : aucun réseau.
  bool offline = false;

  /// Réponse retardée jusqu'à la fin de cette attente.
  Future<void>? gate;
  DateTime now = DateTime(2027, 1, 5, 8);
  final prefs = FlakyPrefs();
  final requests = <http.BaseRequest>[];

  UpdateCheck check({
    AppPlatform platform = AppPlatform.android,
    int build = 8,
    PrefsSource? prefs,
  }) => UpdateCheck(
    platform: platform,
    build: build,
    prefs: prefs ?? () async => this.prefs,
    now: () => now,
    client: () => MockClient((request) async {
      requests.add(request);
      await gate;
      if (offline) throw http.ClientException('hors ligne');
      return http.Response.bytes(utf8.encode(body), status);
    }),
  );
}
