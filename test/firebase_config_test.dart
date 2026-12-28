import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/data/update_check.dart';
import 'package:livre_de_caisse/domain/verification.dart';
import 'package:livre_de_caisse/firebase_options.dart';

import 'helpers/installed_packages.dart';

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
    '/',
    '/index.html',
    '/demarrage.js',
    '/canvaskit/**',
    // Polices, icônes et images : mêmes noms d'une version à l'autre.
    '/assets/**',
    '/flutter_service_worker.js',
    '/flutter_bootstrap.js',
    '/main.dart.js',
  ]) {
    test('$file n\'est pas gardé en cache', () {
      expect(headersFor(file)['Cache-Control'], 'no-cache');
    });
  }

  test('les plans du code restent hors ligne', () {
    expect(hosting['ignore'], contains('**/*.map'));
  });

  test('le lecteur de PDF, rangé par version, se garde hors connexion', () {
    expect(
      headersFor('/pdfjs/**')['Cache-Control'],
      'public, max-age=31536000, immutable',
    );
    // Avec `nosniff`, un module servi sous un autre type est refusé.
    expect(
      headersFor('/pdfjs/**/*.mjs')['Content-Type'],
      'text/javascript; charset=utf-8',
    );
  });

  group('politique de contenu de l\'application', () {
    final everywhere = headersFor('**');
    final policy = {
      for (final directive
          in (everywhere['Content-Security-Policy'] ?? '').split('; '))
        directive.split(' ').first: directive.split(' ').skip(1).toList(),
    };

    test('elle passe en premier : la dernière règle écrite l\'emporte', () {
      expect(rules.first['source'], '**');
      expect(rules.where((r) => r['source'] == '**'), hasLength(1));
    });

    test('les protections valent pour toutes les pages', () {
      expect(everywhere, {
        'X-Content-Type-Options': 'nosniff',
        'X-Frame-Options': 'DENY',
        'Referrer-Policy': 'no-referrer',
        'Permissions-Policy':
            'camera=(), microphone=(), geolocation=(), payment=(), usb=()',
        'Content-Security-Policy': isNotEmpty,
      });
    });

    test('seules les adresses utiles sont ouvertes', () {
      expect(policy, {
        'default-src': ["'self'"],
        'script-src': [
          "'self'",
          // Exigé par `printing`, qui appelle `eval` (D62).
          "'unsafe-eval'",
          "'wasm-unsafe-eval'",
          "'sha256-${base64.encode(sha256.convert(utf8.encode(printScript())).bytes)}'",
          'https://www.gstatic.com/firebasejs/',
        ],
        'style-src': ["'self'", "'unsafe-inline'"],
        'img-src': [
          "'self'",
          'data:',
          'blob:',
          // Un point transparent que Firestore demande quand sa connexion
          // tombe, pour savoir si le réseau est là.
          'https://www.google.com/images/cleardot.gif',
        ],
        'font-src': ["'self'", 'data:', 'https://fonts.gstatic.com'],
        'connect-src': [
          "'self'",
          'data:',
          'blob:',
          'https://fonts.gstatic.com',
          'https://firestore.googleapis.com',
          'https://identitytoolkit.googleapis.com',
          'https://securetoken.googleapis.com',
        ],
        'worker-src': ["'self'", 'blob:'],
        'frame-src': ["'self'", 'blob:'],
        'object-src': ["'none'"],
        'base-uri': ["'self'"],
        'form-action': ["'none'"],
        'frame-ancestors': ["'none'"],
      });
    });

    test('ni domaine générique ni unpkg, sur aucune page', () {
      final text = File('firebase.json').readAsStringSync();
      expect(text, isNot(contains('unpkg')));
      expect(text, isNot(contains('://*')));
      expect(text, isNot(contains("script-src 'self' 'unsafe-inline'")));
    });
  });

  group('page publique de vérification', () {
    test('son adresse passe avant celle de l\'application', () {
      expect(hosting['rewrites'], [
        {'source': '/v/**', 'destination': '/verification.html'},
        {'source': '/confidentialite', 'destination': '/confidentialite.html'},
        {'source': '/telecharger', 'destination': '/telecharger.html'},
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

  group('page « Télécharger »', () {
    test('comme la vérification, mais ne lit que ce site', () {
      for (final source in ['/telecharger', '/telecharger.*']) {
        expect(headersFor(source), {
          'Cache-Control': 'no-cache',
          'X-Robots-Tag': 'noindex',
          'Content-Security-Policy':
              "default-src 'none'; script-src 'self'; "
              "style-src 'unsafe-inline'; img-src 'self'; "
              "connect-src 'self'; "
              "base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
        });
      }
    });

    test('la version publiée est relue à chaque fois', () {
      expect(headersFor('/versions.json'), {'Cache-Control': 'no-cache'});
    });

    test("l'application lit ce site et ouvre cette page", () {
      expect(siteUrl, 'https://${hosting['site']}.web.app');
      expect('$downloadPage', '$siteUrl/telecharger');
    });

    test('rien en ligne que sa politique refuserait', () {
      final html = File('web/telecharger.html').readAsStringSync();
      expect(html, contains('<script src="/telecharger.js"></script>'));
      expect('<script'.allMatches(html), hasLength(1));
      expect(html, isNot(contains(RegExp(r'\son\w+='))));
    });

    test('elle dit comment installer sans rien perdre', () {
      final text = File('web/telecharger.html')
          .readAsStringSync()
          .replaceAll(RegExp('<[^>]+>'), '')
          .replaceAll('&nbsp;', ' ')
          .replaceAll(RegExp(r'\s+'), ' ');
      for (final said in [
        "Installez par-dessus l'ancienne application. Ne la désinstallez pas : "
            'les saisies non envoyées seraient perdues.',
        'Autoriser cette source',
        '« Réglages Système »',
        '« Confidentialité et sécurité »',
        '« Ouvrir quand même »',
        '« Informations complémentaires »',
        '« Exécuter quand même »',
      ]) {
        expect(text, contains(said));
      }
      // Avant toute lecture, et si elle échoue : un par plateforme.
      expect('Demandez le fichier au Directeur.'.allMatches(text).length, 3);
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
