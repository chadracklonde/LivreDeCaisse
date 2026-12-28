import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/privacy_text.dart';

void main() {
  final html = File('web/confidentialite.html').readAsStringSync();

  String words(String text) => text.replaceAll(RegExp(r'\s+'), ' ').trim();

  test('la page du site dit exactement ce que dit l\'application', () {
    final main = RegExp(
      '<main>(.*)</main>',
      dotAll: true,
    ).firstMatch(html)!.group(1)!;
    expect(
      words(main.replaceAll(RegExp('<[^>]+>'), '')),
      words(
        [
          'Confidentialité',
          for (final s in privacySections) ...[s.title, s.body],
        ].join(' '),
      ),
    );
    for (final s in privacySections) {
      expect(main, contains('<h2>${s.title}</h2>'));
    }
  });

  test('ni script, ni ressource d\'un autre site, et indexable', () {
    expect(html, isNot(contains(RegExp('<script', caseSensitive: false))));
    expect(html, isNot(contains('//')));
    expect(html, isNot(contains(RegExp(r'url\(|@import'))));
    expect(html, isNot(contains('noindex')));
    expect(html, contains('<html lang="fr">'));
  });

  test('l\'adresse à contacter se touche', () {
    expect(html, contains('href="mailto:$privacyContact"'));
  });

  test('supprimer son compte : par l\'application, le Directeur par écrit', () {
    final body = privacySections.last.body;
    expect(privacySections.last.title, 'Supprimer son compte');
    expect(body, contains('« Réglages », puis « Supprimer mon compte »'));
    expect(body, contains('Votre nom reste sur les écritures'));
    expect(body, contains('Le Directeur ne peut pas'));
    expect(body, contains(privacyContact));
  });

  test('rien n\'est promis qui n\'existe pas encore', () {
    final text = privacySections.map((s) => '${s.title} ${s.body}').join(' ');
    expect(text, isNot(contains(RegExp('assistant', caseSensitive: false))));
  });
}
