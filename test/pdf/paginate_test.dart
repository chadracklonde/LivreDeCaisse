import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/pdf/paginate.dart';

const caps = PageCaps(
  firstLast: 100,
  firstNonLast: 200,
  otherLast: 150,
  otherNonLast: 250,
);

/// Chaque indice, une fois, dans l'ordre ; aucune page vide.
void expectComplete(List<List<int>> pages, int n) {
  expect(pages.expand((p) => p), [for (var i = 0; i < n; i++) i]);
  expect(pages.every((p) => p.isNotEmpty), isTrue);
}

double sum(List<int> page, List<double> h) => page.fold(0, (t, i) => t + h[i]);

void main() {
  test('3 lignes courtes tiennent sur une page', () {
    expect(paginateRows([20, 20, 20], caps), [
      [0, 1, 2],
    ]);
  });

  test('somme exactement égale à la capacité : une page', () {
    expect(paginateRows([50, 50], caps), [
      [0, 1],
    ]);
  });

  test('40 lignes : aucun indice perdu ni répété, capacités respectées', () {
    final h = List.filled(40, 20.0);
    final pages = paginateRows(h, caps);
    expect(pages.length, greaterThan(1));
    expectComplete(pages, 40);
    expect(sum(pages.first, h), lessThanOrEqualTo(200));
    for (final p in pages.sublist(1, pages.length - 1)) {
      expect(sum(p, h), lessThanOrEqualTo(250));
    }
    expect(sum(pages.last, h), lessThanOrEqualTo(150));
  });

  test('une seule ligne plus haute que la page : seule, sans boucle', () {
    expect(paginateRows([900], caps), [
      [0],
    ]);
  });

  test('une ligne trop haute au milieu occupe sa propre page', () {
    expect(paginateRows([20, 900, 20], caps), [
      [0],
      [1],
      [2],
    ]);
  });

  test('une dernière ligne trop haute porte quand même le total', () {
    expect(paginateRows([20, 900], caps), [
      [0],
      [1],
    ]);
  });

  test('le total ne tient plus sous la dernière ligne : elle passe avec', () {
    // 160 tient sur une page sans total (200), pas avec (100).
    expect(paginateRows([40, 40, 40, 40], caps), [
      [0, 1, 2],
      [3],
    ]);
  });

  test('même règle sur les pages suivantes', () {
    // Page 1 : 200 ; il reste 200, qui tient sans total (250), pas avec (150).
    expect(paginateRows(List.filled(8, 50.0), caps), [
      [0, 1, 2, 3],
      [4, 5, 6],
      [7],
    ]);
  });

  test('aucune taille ne laisse le total seul ni une page vide', () {
    for (var n = 1; n <= 120; n++) {
      for (final size in [7.0, 33.0, 90.0, 140.0, 240.0, 400.0]) {
        expectComplete(paginateRows(List.filled(n, size), caps), n);
      }
    }
  });

  test('aucune ligne : une page', () {
    expect(paginateRows([], caps), [<int>[]]);
  });

  group('le total peut passer seul à la page suivante', () {
    test('la seule ligne ne tient pas avec lui', () {
      expect(paginateRows([150], caps, splitTotal: true), [
        [0],
        <int>[],
      ]);
      expect(paginateRows([20, 180], caps, splitTotal: true), [
        [0],
        [1],
        <int>[],
      ]);
    });

    test('il tient : rien ne change', () {
      for (var n = 0; n <= 60; n++) {
        for (final size in [7.0, 33.0, 90.0]) {
          final h = List.filled(n, size);
          expect(
            paginateRows(h, caps, splitTotal: true),
            paginateRows(h, caps),
          );
        }
      }
    });
  });
}
