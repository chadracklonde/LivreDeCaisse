import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// En-têtes d'hébergement : un script qui change à chaque version ne doit pas
/// rester en cache, sinon une mise en ligne n'atteint pas les appareils.
void main() {
  final config = jsonDecode(
    File('firebase.json').readAsStringSync(),
  ) as Map<String, Object?>;
  final rules =
      ((config['hosting']! as Map<String, Object?>)['headers']! as List)
          .cast<Map<String, Object?>>();

  Map<String, String> headersFor(String source) => {
    for (final rule in rules.where((r) => r['source'] == source))
      for (final h in (rule['headers']! as List).cast<Map<String, Object?>>())
        h['key']! as String: h['value']! as String,
  };

  for (final file in const [
    '/index.html',
    '/flutter_service_worker.js',
    '/flutter_bootstrap.js',
    '/main.dart.js',
  ]) {
    test('$file n\'est pas gardé en cache', () {
      expect(headersFor(file)['Cache-Control'], 'no-cache');
    });
  }

  test('les en-têtes de sécurité restent sur toutes les pages', () {
    expect(headersFor('**'), {
      'X-Content-Type-Options': 'nosniff',
      'X-Frame-Options': 'DENY',
      'Referrer-Policy': 'no-referrer',
    });
  });
}
