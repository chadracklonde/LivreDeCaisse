import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/verification.dart';
import 'package:livre_de_caisse/firebase_options.dart';

/// En-têtes d'hébergement : un script qui change à chaque version ne doit pas
/// rester en cache, sinon une mise en ligne n'atteint pas les appareils.
void main() {
  final config = jsonDecode(
    File('firebase.json').readAsStringSync(),
  ) as Map<String, Object?>;
  final hosting = config['hosting']! as Map<String, Object?>;
  final rules = (hosting['headers']! as List).cast<Map<String, Object?>>();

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

  group('page publique de vérification', () {
    test('son adresse passe avant celle de l\'application', () {
      expect(hosting['rewrites'], [
        {'source': '/v/**', 'destination': '/verification.html'},
        {'source': '/confidentialite', 'destination': '/confidentialite.html'},
        {'source': '**', 'destination': '/index.html'},
      ]);
    });

    test('ni gardée en cache, ni indexée, ni ouverte à d\'autres scripts', () {
      for (final source in ['/v/**', '/verification.*']) {
        expect(headersFor(source), {
          'Cache-Control': 'no-cache',
          'X-Robots-Tag': 'noindex',
          'Content-Security-Policy':
              "default-src 'none'; script-src 'self'; "
              "style-src 'unsafe-inline'; img-src 'self'; "
              'connect-src https://firestore.googleapis.com; '
              "base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
        });
      }
    });

    test('le code QR mène à ce site', () {
      expect(verificationBaseUrl, 'https://${hosting['site']}.web.app/v/');
    });

    test('elle est livrée avec l\'application et lit la même base', () {
      expect(File('web/verification.html').existsSync(), isTrue);
      final project = DefaultFirebaseOptions.web.projectId;
      expect(
        File('web/verification.js').readAsStringSync(),
        contains('/projects/$project/databases/(default)/documents/'),
      );
    });
  });

  test('page de confidentialité : indexable, et sans aucun échange', () {
    for (final source in ['/confidentialite', '/confidentialite.*']) {
      expect(headersFor(source), {
        'Cache-Control': 'no-cache',
        'Content-Security-Policy':
            "default-src 'none'; script-src 'self'; "
            "style-src 'unsafe-inline'; img-src 'self'; "
            "base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
      });
    }
  });
}
