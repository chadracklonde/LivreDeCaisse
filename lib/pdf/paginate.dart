/// Hauteurs disponibles (en points) pour les lignes du tableau, selon la page.
/// « Last » : la page porte aussi le total, les signatures et le pied de page.
class PageCaps {
  const PageCaps({
    required this.firstLast,
    required this.firstNonLast,
    required this.otherLast,
    required this.otherNonLast,
  });

  final double firstLast, firstNonLast, otherLast, otherNonLast;
}

/// Répartit les lignes (hauteurs en points) sur les pages et donne, pour
/// chaque page, les indices de ses lignes.
///
/// Aucune page n'est vide, et la dernière porte toujours au moins la dernière
/// ligne : le total et les signatures ne sont jamais seuls. Une ligne plus
/// haute que la page y est placée seule. Sans aucune ligne, une page vide.
///
/// [splitTotal] : quand la dernière ligne, seule sur sa page, ne laisse pas la
/// place du total et des signatures, ils passent ensemble à une page sans
/// ligne, au lieu de déborder.
List<List<int>> paginateRows(
  List<double> heights,
  PageCaps caps, {
  bool splitTotal = false,
}) {
  final n = heights.length;
  final pages = <List<int>>[];
  var i = 0;
  while (true) {
    final first = pages.isEmpty;
    var rest = 0.0;
    for (var k = i; k < n; k++) {
      rest += heights[k];
    }
    // Une dernière ligne trop haute, seule, porte quand même le total.
    if (n - i <= (splitTotal ? 0 : 1) ||
        rest <= (first ? caps.firstLast : caps.otherLast)) {
      pages.add([for (var k = i; k < n; k++) k]);
      return pages;
    }
    final cap = first ? caps.firstNonLast : caps.otherNonLast;
    final page = <int>[i];
    var used = heights[i];
    // S'arrête avant la dernière ligne : elle passe avec le total.
    for (var k = i + 1; k < n - 1 && used + heights[k] <= cap; k++) {
      page.add(k);
      used += heights[k];
    }
    pages.add(page);
    i += page.length;
  }
}
