import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../domain/categories.dart';
import '../domain/document.dart';
import '../domain/document_report.dart';
import '../domain/member.dart' show dateToMs;
import '../domain/money.dart';
import '../domain/operation.dart';
import '../domain/organization.dart';
import '../domain/report.dart';
import 'doc_table.dart' show pdfDate, pdfMoney;
import 'fonts.dart';
import 'letterhead.dart';
import 'seal_choice.dart';

/// Phrase de première page d'un rapport dont les lectures ne sont pas sûres.
const reportPartialNotice =
    "Rapport incomplet : certaines données n'étaient pas confirmées par le "
    'serveur.';

const _rowHeight = 16.0;
const _pad = 4.0;
const _textSize = 8.5;

/// Taille au moins d'un libellé ; en dessous, il est coupé par « … ».
const _minTextSize = 7.0;
const _tagSize = 7.0;

/// Haut et bas du contenu à partir de la deuxième page.
const _nextTop = 40.0;
const _nextBottom = pageHeight - 45;

const _warning = PdfColors.red800;
const _rule = PdfColors.grey400;

/// Une case. [tag] : mention grise à droite de la case (la catégorie).
typedef _Cell = ({String text, String? tag, bool bold});

_Cell _cell(String text, {String? tag, bool bold = false}) =>
    (text: text, tag: tag, bold: bold);

/// Colonne d'un tableau. Un montant ([amount]) est à droite et n'est jamais
/// coupé, un numéro ([whole]) non plus : ils sont réduits.
class _Column {
  const _Column(
    this.title,
    this.width, {
    this.amount = false,
    this.whole = false,
  });

  final String title;
  final double width;
  final bool amount, whole;
}

/// [text] sur une ligne de [maxWidth] points : réduit jusqu'à [_minTextSize],
/// puis coupé par « … ».
({String text, double size}) _clip(String text, PdfFace face, double maxWidth) {
  final size = fitSize(text, face, _textSize, maxWidth);
  if (size >= _minTextSize) return (text: text, size: size);
  final runes = text.runes.toList();
  String cut(int n) => '${String.fromCharCodes(runes, 0, n).trimRight()}…';
  var low = 0, high = runes.length;
  while (low < high) {
    final n = (low + high + 1) ~/ 2;
    if (face.width(cut(n), _minTextSize) <= maxWidth) {
      low = n;
    } else {
      high = n - 1;
    }
  }
  return (text: cut(low), size: _minTextSize);
}

/// Pages d'un rapport, remplies de haut en bas. La première porte l'en-tête et
/// le pied de page de la radio ; les suivantes n'ont que le contenu.
class _Pages {
  _Pages(this._org, this._fonts, PdfImages images) {
    final header = buildHeader(_org, _fonts, images.logo);
    final footer = buildFooter(_org, _fonts);
    _pages.add([...header.widgets, ...footer.widgets]);
    _y = header.bottom + 14;
    _bottom = footer.top - 8;
  }

  final Organization _org;
  final PdfFonts _fonts;
  final _pages = <List<pw.Widget>>[];
  late double _y, _bottom;

  void _newPage() {
    _pages.add([]);
    _y = _nextTop;
    _bottom = _nextBottom;
  }

  void gap(double height) => _y += height;

  /// Passe à la page suivante s'il reste moins de [height] points.
  void keep(double height) {
    if (_y + height > _bottom) _newPage();
  }

  /// Ligne centrée du titre.
  void centered(String text, PdfFace face, double size) {
    _pages.last.add(
      textCenter(
        _oneLine(text),
        pageWidth / 2,
        _y,
        face,
        size,
        maxWidth: pageRight - pageLeft,
      ),
    );
    _y += size * 1.4;
  }

  void heading(String text) {
    keep(20);
    final line = _oneLine(text);
    final size = fitSize(line, _fonts.bold, 12, pageRight - pageLeft);
    _pages.last.add(textAt(line, pageLeft, _y, _fonts.bold, size));
    _y += 20;
  }

  /// Phrase sur toute la largeur, à la ligne si elle est longue.
  void note(String text, {bool warning = false}) {
    const size = 9.0, line = 11.5;
    final face = warning ? _fonts.bold : _fonts.italic;
    final lines = wrapText(text, face, size, pageRight - pageLeft);
    keep(lines.length * line + 4);
    for (final l in lines) {
      _pages.last.add(
        textAt(
          l,
          pageLeft,
          _y,
          face,
          size,
          color: warning ? _warning : PdfColors.black,
        ),
      );
      _y += line;
    }
    _y += 4;
  }

  /// Tableau à lignes de hauteur fixe. Ses titres sont répétés sur chaque page,
  /// sous [name] « (suite) » à partir de la deuxième.
  void table(List<_Column> columns, List<List<_Cell>> rows, {String? name}) {
    // Les titres ne restent jamais seuls en bas de page.
    keep(2 * _rowHeight);
    var top = _y;
    _titles(columns);
    for (final row in rows) {
      if (_y + _rowHeight > _bottom) {
        _frame(columns, top);
        _newPage();
        if (name != null) heading('$name (suite)');
        top = _y;
        _titles(columns);
      }
      _pages.last.add(
        boxAt(pageLeft, _y, pageRight - pageLeft, 0.4, color: _rule),
      );
      _row(columns, row);
    }
    _frame(columns, top);
    _y += 10;
  }

  void _titles(List<_Column> columns) {
    _pages.last.add(
      boxAt(
        pageLeft,
        _y,
        pageRight - pageLeft,
        _rowHeight,
        color: PdfColors.grey200,
      ),
    );
    _row(columns, [for (final c in columns) _cell(c.title, bold: true)]);
  }

  /// Cadre et filets verticaux, de [top] à la dernière ligne posée.
  void _frame(List<_Column> columns, double top) {
    final page = _pages.last;
    for (final y in [top, _y]) {
      page.add(boxAt(pageLeft, y, pageRight - pageLeft + 0.6, 0.6));
    }
    var x = pageLeft;
    page.add(boxAt(x, top, 0.6, _y - top));
    for (final c in columns) {
      x += c.width;
      page.add(boxAt(x, top, 0.6, _y - top));
    }
  }

  void _row(List<_Column> columns, List<_Cell> cells) {
    var x = pageLeft;
    for (final (i, column) in columns.indexed) {
      _paint(cells[i], column, x);
      x += column.width;
    }
    _y += _rowHeight;
  }

  void _paint(_Cell cell, _Column column, double left) {
    final face = cell.bold ? _fonts.bold : _fonts.regular;
    final right = left + column.width - _pad;
    var width = column.width - 2 * _pad;
    double top(double size) => _y + (_rowHeight - size * 1.15) / 2;
    if (cell.tag case final tag?) {
      final tagWidth = _fonts.italic.width(tag, _tagSize);
      _pages.last.add(
        textAt(
          tag,
          right - tagWidth,
          top(_tagSize) + 0.6,
          _fonts.italic,
          _tagSize,
          color: PdfColors.grey700,
        ),
      );
      width -= tagWidth + 2 * _pad;
    }
    final line = _oneLine(cell.text);
    if (line.isEmpty) return;
    final (:text, :size) = column.amount || column.whole
        ? (text: line, size: fitSize(line, face, _textSize, width))
        : _clip(line, face, width);
    _pages.last.add(
      column.amount
          ? textRight(text, right, top(size), face, size)
          : textAt(text, left + _pad, top(size), face, size),
    );
  }

  /// Numérote les pages et fabrique le fichier. [title] rappelle le rapport en
  /// bas des pages sans en-tête.
  Future<Uint8List> save(String title) {
    final pdf = pw.Document(
      title: title,
      author: _org.legalName,
      creator: 'Livre de Caisse',
    );
    for (final (i, widgets) in _pages.indexed) {
      const top = pageHeight - 30;
      if (i > 0) widgets.add(textAt(title, pageLeft, top, _fonts.italic, 9));
      widgets.add(
        textRight(
          'Page ${i + 1} / ${_pages.length}',
          pageRight,
          top,
          _fonts.italic,
          9,
        ),
      );
      pdf.addPage(
        pw.Page(
          pageFormat: const PdfPageFormat(pageWidth, pageHeight),
          margin: pw.EdgeInsets.zero,
          build: (_) => pw.Stack(children: widgets),
        ),
      );
    }
    return pdf.save();
  }
}

/// Un retour à la ligne dans un libellé sortirait de sa case.
String _oneLine(String text) =>
    text.trim().replaceAll(RegExp(r'[\r\n\t]+'), ' ');

/// Première page jusqu'au premier tableau.
Future<_Pages> _open({
  required String title,
  required String scope,
  required ReportPeriod period,
  required bool partial,
  required Organization org,
  required Branding branding,
  required DateTime printedAt,
  required String printedBy,
}) async {
  final fonts = await loadPdfFonts();
  final images = await loadPdfImages(branding, seals: SealChoice.none);
  String two(int n) => n.toString().padLeft(2, '0');
  final hour = '${two(printedAt.hour)}:${two(printedAt.minute)}';
  final pages = _Pages(org, fonts, images)
    ..centered(title, fonts.bold, 16)
    ..centered(scope, fonts.bold, 12)
    ..centered('Période : ${period.label}', fonts.regular, 11)
    ..centered(
      'Sorti le ${formatDay(printedAt)} à $hour par $printedBy',
      fonts.italic,
      9,
    )
    ..gap(10);
  if (partial) {
    pages
      ..note(reportPartialNotice, warning: true)
      ..gap(6);
  }
  return pages;
}

/// PDF A4 du rapport de caisse d'un ou de plusieurs livres sur une même période.
/// Avec plusieurs livres, le total de tous suit le dernier.
///
/// [printedAt] : heure de sortie, écrite telle quelle (heure de l'appareil).
/// Jamais de cachet ni de signature. Lève [ArgumentError] sans aucun livre.
Future<Uint8List> buildReportPdf({
  required List<BookReport> books,
  required Organization org,
  required Branding branding,
  required DateTime printedAt,
  required String printedBy,
}) async {
  if (books.isEmpty) {
    throw ArgumentError.value(books, 'books', 'Aucun livre');
  }
  final several = books.length > 1;
  final period = books.first.period;
  final partial = books.any((b) => b.partial);
  final pages = await _open(
    title: 'RAPPORT DE CAISSE',
    scope: several ? '${books.length} livres' : books.single.book.name,
    period: period,
    partial: partial,
    org: org,
    branding: branding,
    printedAt: printedAt,
    printedBy: printedBy,
  );
  for (final report in books) {
    final name = report.book.name;
    if (several) {
      pages
        ..keep(225)
        ..heading('Livre : $name');
    }
    if (report.partial && (several || report.rows.isEmpty)) {
      pages.note(
        'Livre incomplet : des opérations peuvent manquer.',
        warning: true,
      );
    }
    _cashTotals(pages, report.totals, partial: report.partial);
    if (report.deletedCount case final n when n > 0) {
      // Déplacer une opération la supprime ici et la recrée dans l'autre livre.
      pages.note(
        n == 1
            ? '1 opération supprimée ou déplacée dans un autre livre n\'est '
                  'pas comptée ici.'
            : '$n opérations supprimées ou déplacées dans un autre livre ne '
                  'sont pas comptées ici.',
      );
    }
    if (report.rows.isNotEmpty) {
      pages.table(_cashColumns, [
        for (final r in report.rows) ..._cashRows(r),
      ], name: name);
    } else if (!report.partial) {
      pages.note('Aucune opération sur cette période.');
    }
    pages.gap(8);
  }
  if (several) {
    pages
      ..keep(180)
      ..heading('TOUS LES LIVRES');
    if (partial) {
      pages.note(
        'Total incomplet : des opérations peuvent manquer.',
        warning: true,
      );
    }
    _cashTotals(pages, consolidate(books), partial: partial);
  }
  return pages.save('Rapport de caisse, ${period.label}');
}

/// Colonnes de montants, après un intitulé.
List<_Column> _totalColumns(List<Currency> currencies) => [
  _Column('', pageRight - pageLeft - 120.0 * currencies.length),
  for (final c in currencies) _Column(c.code, 120, amount: true),
];

/// Totaux d'un livre ou de tous : une ligne par sorte de mouvement, signée pour
/// que la colonne s'additionne ; une devise toute à zéro n'a pas de colonne.
void _cashTotals(
  _Pages pages,
  Map<Currency, CurrencyTotals> totals, {
  required bool partial,
}) {
  final shown = [
    for (final c in Currency.values)
      if (!totals[c]!.isEmpty) c,
  ];
  if (shown.isEmpty) {
    if (!partial) pages.note('Solde nul, sans mouvement.');
    return;
  }
  List<_Cell> row(
    String label,
    int Function(CurrencyTotals) cents, {
    bool bold = false,
  }) => [
    _cell(label, bold: bold),
    for (final c in shown) _cell(pdfMoney(cents(totals[c]!), c), bold: bold),
  ];
  pages
    ..keep(8 * _rowHeight)
    ..table(_totalColumns(shown), [
      row("Solde d'ouverture", (t) => t.openingCents, bold: true),
      row('Entrées', (t) => t.incomeCents),
      row('Sorties', (t) => -t.expenseCents),
      row('Transferts reçus', (t) => t.transferInCents),
      row('Transferts envoyés', (t) => -t.transferOutCents),
      row('Changes', (t) => t.changeInCents - t.changeOutCents),
      row('Solde de clôture', (t) => t.closingCents, bold: true),
    ]);
}

const _cashColumns = [
  _Column('Date', 52, whole: true),
  _Column('Libellé et catégorie', 207),
  _Column('Entrée', 74, amount: true),
  _Column('Sortie', 74, amount: true),
  _Column('Solde', 74, amount: true),
];

/// Une ligne par devise touchée : un change en a deux.
Iterable<List<_Cell>> _cashRows(ReportRow row) sync* {
  final op = row.op;
  final tag = op.transferId != null
      ? 'Transfert'
      : op.kind == OpKind.change
      ? 'Change'
      : _categoryLabel(op.categoryId);
  for (final c in [op.currency, ?op.toCurrency]) {
    final effect = op.effectCents(c);
    final amount = pdfMoney(effect.abs(), c);
    final entry = effect > 0 || effect == 0 && op.kind == OpKind.entree;
    yield [
      _cell(pdfDate(dateToMs(op.date)!)),
      _cell(op.title, tag: tag),
      _cell(entry ? amount : ''),
      _cell(entry ? '' : amount),
      _cell(
        pdfMoney(
          c == Currency.usd ? row.balanceUsdCents : row.balanceCdfCents,
          c,
        ),
      ),
    ];
  }
}

/// Une catégorie inconnue (d'une version future) ne bloque pas le rapport.
String _categoryLabel(String id) => categories
    .firstWhere((c) => c.id == id, orElse: () => categoryById('autre'))
    .labelFr;

/// PDF A4 des factures et des reçus datés d'une période, pour toute la radio.
/// Voir [buildReportPdf] pour [printedAt] ; jamais de cachet ni de signature.
Future<Uint8List> buildDocumentReportPdf({
  required DocumentReport report,
  required Organization org,
  required Branding branding,
  required DateTime printedAt,
  required String printedBy,
}) async {
  final partial = report.partial;
  final pages = await _open(
    title: 'RAPPORT DES FACTURES ET DES REÇUS',
    scope: 'Tous les livres',
    period: report.period,
    partial: partial,
    org: org,
    branding: branding,
    printedAt: printedAt,
    printedBy: printedBy,
  );

  pages.heading('Factures');
  if (report.invoices.isEmpty) {
    pages.note(
      partial
          ? 'Rapport incomplet : des factures peuvent manquer.'
          : 'Aucune facture sur cette période.',
      warning: partial,
    );
  } else {
    _invoiceTotals(pages, report);
    pages.table(_invoiceColumns, [
      for (final r in report.invoices) _invoiceRow(r),
    ], name: 'Factures');
  }

  pages
    ..gap(8)
    ..keep(112)
    ..heading('Reçus');
  if (report.receipts.isEmpty) {
    pages.note(
      partial
          ? 'Rapport incomplet : des reçus peuvent manquer.'
          : 'Aucun reçu sur cette période.',
      warning: partial,
    );
  } else {
    final totals = report.receiptTotals;
    final shown = [
      for (final c in Currency.values)
        if (totals[c] != 0) c,
    ];
    if (shown.isNotEmpty) {
      pages.table(_totalColumns(shown), [
        [
          _cell('Total reçu', bold: true),
          for (final c in shown) _cell(pdfMoney(totals[c]!, c), bold: true),
        ],
      ]);
    }
    if (report.receipts.any((r) => !r.isActive)) {
      pages.note('Les reçus annulés ne sont pas dans le total.');
    }
    pages.table(_receiptColumns, [
      for (final r in report.receipts)
        [
          _cell(pdfDate(r.dateMs)),
          _cell(r.number),
          _cell(r.payer),
          _cell(r.purpose),
          _cell(pdfMoney(r.amountCents, r.currency)),
          _cell(r.isActive ? 'Actif' : 'Annulé', bold: !r.isActive),
        ],
    ], name: 'Reçus');
  }
  return pages.save(
    'Rapport des factures et des reçus, ${report.period.label}',
  );
}

/// Totaux par devise, puis ce qu'il faut savoir pour bien les lire.
void _invoiceTotals(_Pages pages, DocumentReport report) {
  final totals = report.invoiceTotals;
  final shown = [
    for (final c in Currency.values)
      if (totals[c] != (invoiced: 0, paid: 0, due: 0)) c,
  ];
  if (shown.isNotEmpty) {
    pages.table(_totalColumns(shown), [
      [
        _cell('Facturé'),
        for (final c in shown) _cell(pdfMoney(totals[c]!.invoiced, c)),
      ],
      [
        _cell('Payé'),
        for (final c in shown) _cell(pdfMoney(totals[c]!.paid, c)),
      ],
      [
        _cell('Reste à payer', bold: true),
        for (final c in shown) _cell(pdfMoney(totals[c]!.due, c), bold: true),
      ],
    ]);
  }
  final counted = [
    for (final r in report.invoices)
      if (r.invoice.status != DocStatus.cancelled) r.settlement,
  ];
  final toCheck = counted
      .where((s) => s.mismatched && s.remainingCents > 0)
      .length;
  if (toCheck > 0) {
    // Même phrase que sur l'accueil et « À encaisser ».
    pages.note(
      toCheck == 1
          ? '1 facture à vérifier est comptée pour tout son reste : un '
                "paiement n'y est pas imputé."
          : '$toCheck factures à vérifier sont comptées pour tout leur reste : '
                "un paiement n'y est pas imputé.",
      warning: true,
    );
  }
  if (counted.any((s) => s.overpaidCents > 0)) {
    pages.note(
      '« Payé » comprend un trop-perçu, qui ne réduit pas le reste des autres '
      'factures.',
    );
  }
  if (counted.length < report.invoices.length) {
    pages.note('Les factures annulées ne sont pas dans les totaux.');
  }
  pages.note(
    'Paiements connus à la sortie du rapport, même encaissés après la période.',
  );
}

const _invoiceColumns = [
  _Column('Date', 52, whole: true),
  _Column('N°', 82, whole: true),
  _Column('Client', 95),
  _Column('Total', 62, amount: true),
  _Column('Payé', 60, amount: true),
  _Column('Reste', 60, amount: true),
  _Column('État', 70),
];

List<_Cell> _invoiceRow(InvoiceRow row) {
  final InvoiceRow(:invoice, :settlement) = row;
  final cancelled = invoice.status == DocStatus.cancelled;
  String money(int cents) => pdfMoney(cents, invoice.currency);
  return [
    _cell(pdfDate(invoice.dateMs)),
    _cell(invoice.number),
    _cell(invoice.clientName),
    _cell(money(invoice.totalCents)),
    _cell(money(settlement.creditedCents)),
    // Une facture annulée ne se règle plus.
    _cell(cancelled ? '–' : money(settlement.remainingCents)),
    _cell(
      cancelled
          ? invoice.status.labelFor(invoice.type)
          : settlement.mismatched
          ? 'À vérifier'
          : settlement.status.labelFr,
      bold: cancelled || settlement.mismatched,
    ),
  ];
}

const _receiptColumns = [
  _Column('Date', 52, whole: true),
  _Column('N°', 92, whole: true),
  _Column('Payeur', 103),
  _Column('Motif', 124),
  _Column('Montant', 65, amount: true),
  _Column('État', 45),
];
