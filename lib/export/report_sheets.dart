import '../domain/document.dart';
import '../domain/document_report.dart';
import '../domain/member.dart' show dateToMs;
import '../domain/money.dart';
import '../domain/report.dart';
import '../domain/report_wording.dart';
import 'xlsx.dart';

// Une colonne de montants n'a jamais qu'une devise : en additionner une dans le
// tableur ne mélange pas USD et CDF. Une pièce annulée a ses propres colonnes,
// pour que cette addition donne le total écrit au-dessus.

/// Feuilles du rapport de caisse : « Synthèse », puis une par livre. Mêmes
/// chiffres et mêmes phrases que le PDF. Tous les livres ont la même période.
/// [readAt] : heure de lecture, écrite telle quelle (heure de l'appareil).
/// Lève [ArgumentError] sans aucun livre.
List<Sheet> bookReportSheets(
  List<BookReport> books, {
  required DateTime readAt,
}) {
  if (books.isEmpty) {
    throw ArgumentError.value(books, 'books', 'Aucun livre');
  }
  return [
    Sheet('Synthèse', _summary(books, readAt)),
    for (final b in books) Sheet(b.book.name, _bookRows(b, readAt)),
  ];
}

/// Feuilles « Factures » et « Reçus », pour toute la radio. Voir
/// [bookReportSheets] pour [readAt].
List<Sheet> documentReportSheets(
  DocumentReport report, {
  required DateTime readAt,
}) => [
  Sheet('Factures', _invoiceRows(report, readAt)),
  Sheet('Reçus', _receiptRows(report, readAt)),
];

/// Toutes les feuilles à la suite, pour un CSV, qui n'en a qu'une : une ligne
/// vide les sépare. Un seul genre de rapport par fichier.
List<List<Cell>> chainSheets(List<Sheet> sheets) => [
  for (final (i, sheet) in sheets.indexed) ...[
    if (i > 0) const <Cell>[],
    ...sheet.rows,
  ],
];

List<Cell> _line(String text, {bool bold = false}) => [
  TextCell(text, bold: bold),
];

List<Cell> _titles(List<String> titles) => [
  for (final t in titles) TextCell(t, bold: true),
];

List<List<Cell>> _heading(
  String title,
  String scope,
  ReportPeriod period,
  DateTime readAt, {
  required String? partialNotice,
}) => [
  if (partialNotice != null) _line(partialNotice, bold: true),
  _line(title, bold: true),
  _line(scope, bold: true),
  _line('Période : ${period.label}'),
  _line(readAtNotice(readAt)),
  const [],
];

/// Totaux : une ligne par sorte de montant, une colonne par devise.
List<List<Cell>> _totals<T>(
  List<TotalLine<T>> lines,
  Map<Currency, T> totals,
  List<Currency> shown,
) => [
  _titles(['', for (final c in shown) c.code]),
  for (final (:label, :cents, :bold) in lines)
    [
      TextCell(label, bold: bold),
      for (final c in shown) MoneyCell(cents(totals[c] as T), bold: bold),
    ],
];

List<List<Cell>> _summary(List<BookReport> books, DateTime readAt) {
  final several = books.length > 1;
  final partial = books.any((b) => b.partial);
  // Les mêmes colonnes pour tous les livres.
  final shown = [
    for (final c in Currency.values)
      if (books.any((b) => !b.totals[c]!.isEmpty)) c,
  ];
  List<List<Cell>> totals(
    Map<Currency, CurrencyTotals> t, {
    required bool partial,
  }) => t.values.every((v) => v.isEmpty)
      ? [if (!partial) _line(zeroBalanceNotice)]
      : _totals(cashTotalLines, t, shown);
  return [
    ..._heading(
      cashReportTitle,
      several ? '${books.length} livres' : books.single.book.name,
      books.first.period,
      readAt,
      partialNotice: partial ? cashPartialNotice : null,
    ),
    for (final b in books) ...[
      if (several) _line('Livre : ${b.book.name}', bold: true),
      if (b.partial && (several || b.rows.isEmpty))
        _line(bookPartialNotice, bold: true),
      ...totals(b.totals, partial: b.partial),
      if (b.deletedCount > 0) _line(deletedNotice(b.deletedCount)),
      const [],
    ],
    if (several) ...[
      _line(booksTotalTitle(books.length), bold: true),
      if (partial) _line(totalPartialNotice, bold: true),
      ...totals(consolidate(books), partial: partial),
    ],
  ];
}

/// Une ligne par opération ; un change remplit les colonnes des deux devises.
List<List<Cell>> _bookRows(BookReport report, DateTime readAt) {
  final rows = [for (final r in report.rows) (r, movesOf(r))];
  final shown = [
    for (final c in Currency.values)
      if (rows.any((r) => r.$2.any((m) => m.currency == c))) c,
  ];
  return [
    ..._heading(
      cashReportTitle,
      report.book.name,
      report.period,
      readAt,
      partialNotice: report.partial ? cashPartialNotice : null,
    ),
    if (report.deletedCount > 0) _line(deletedNotice(report.deletedCount)),
    if (rows.isEmpty)
      report.partial
          ? _line(bookPartialNotice, bold: true)
          : _line(noOperationNotice)
    else
      _titles([
        'Date',
        'Libellé',
        'Catégorie',
        for (final c in shown) ...[
          'Entrée ${c.code}',
          'Sortie ${c.code}',
          'Solde ${c.code}',
        ],
      ]),
    for (final (row, moves) in rows)
      [
        DateCell(dateToMs(row.op.date)!),
        TextCell(row.op.title),
        TextCell(operationTag(row.op)),
        for (final c in shown)
          ...switch (moves.where((m) => m.currency == c).firstOrNull) {
            null => const [EmptyCell(), EmptyCell(), EmptyCell()],
            final m => [
              m.isEntry ? MoneyCell(m.cents) : const EmptyCell(),
              m.isEntry ? const EmptyCell() : MoneyCell(m.cents),
              MoneyCell(m.balanceCents),
            ],
          },
      ],
  ];
}

List<List<Cell>> _invoiceRows(DocumentReport report, DateTime readAt) {
  final invoices = report.invoices, totals = report.invoiceTotals;
  final counted = [
    for (final c in Currency.values)
      if (totals[c] != (invoiced: 0, paid: 0, due: 0)) c,
  ];
  // Une facture annulée est listée, même seule dans sa devise.
  final shown = [
    for (final c in Currency.values)
      if (invoices.any((r) => r.invoice.currency == c)) c,
  ];
  final cancelled = {
    for (final r in invoices)
      if (r.invoice.status == DocStatus.cancelled) r.invoice.currency,
  };
  return [
    ..._heading(
      documentReportTitle,
      'Tous les livres',
      report.period,
      readAt,
      partialNotice: report.partial ? reportPartialNotice : null,
    ),
    _line('Factures', bold: true),
    if (invoices.isEmpty)
      _line(noInvoiceNotice(partial: report.partial), bold: report.partial)
    else ...[
      if (counted.isNotEmpty) ..._totals(invoiceTotalLines, totals, counted),
      for (final (:text, :warning) in invoiceNotices(report))
        _line(text, bold: warning),
      const [],
      _titles([
        'Date',
        'N°',
        'Client',
        for (final c in shown) ...[
          'Total ${c.code}',
          'Payé ${c.code}',
          'Reste ${c.code}',
          if (cancelled.contains(c)) ...[
            'Total annulé ${c.code}',
            'Payé annulé ${c.code}',
          ],
        ],
        'État',
      ]),
      for (final r in invoices)
        [
          DateCell(r.invoice.dateMs),
          TextCell(r.invoice.number),
          TextCell(r.invoice.clientName),
          for (final c in shown)
            ..._invoiceAmounts(r, c, cancelledColumns: cancelled.contains(c)),
          TextCell(invoiceState(r).label, bold: invoiceState(r).alert),
        ],
    ],
  ];
}

/// Cases de [row] dans les colonnes de [currency] : total, payé, reste, puis
/// total et payé annulés si [cancelledColumns].
List<Cell> _invoiceAmounts(
  InvoiceRow row,
  Currency currency, {
  required bool cancelledColumns,
}) {
  const empty = EmptyCell();
  final InvoiceRow(:invoice, :settlement) = row;
  final here = invoice.currency == currency;
  final cancelled = invoice.status == DocStatus.cancelled;
  final amounts = here
      ? [MoneyCell(invoice.totalCents), MoneyCell(settlement.creditedCents)]
      : const [empty, empty];
  return [
    ...cancelled ? const [empty, empty] : amounts,
    if (!here)
      empty
    else
      // Une facture annulée ne se règle plus.
      cancelled ? const TextCell('–') : MoneyCell(settlement.remainingCents),
    if (cancelledColumns) ...cancelled ? amounts : const [empty, empty],
  ];
}

List<List<Cell>> _receiptRows(DocumentReport report, DateTime readAt) {
  final receipts = report.receipts, totals = report.receiptTotals;
  final counted = [
    for (final c in Currency.values)
      if (totals[c] != 0) c,
  ];
  final shown = [
    for (final c in Currency.values)
      if (receipts.any((r) => r.currency == c)) c,
  ];
  final cancelled = {
    for (final r in receipts)
      if (!r.isActive) r.currency,
  };
  return [
    ..._heading(
      documentReportTitle,
      'Tous les livres',
      report.period,
      readAt,
      partialNotice: report.partial ? reportPartialNotice : null,
    ),
    _line('Reçus', bold: true),
    if (receipts.isEmpty)
      _line(noReceiptNotice(partial: report.partial), bold: report.partial)
    else ...[
      if (counted.isNotEmpty)
        ..._totals<int>(
          [(label: 'Total reçu', cents: (t) => t, bold: true)],
          totals,
          counted,
        ),
      if (receipts.any((r) => !r.isActive)) _line(cancelledReceiptsNotice),
      const [],
      _titles([
        'Date',
        'N°',
        'Payeur',
        'Motif',
        for (final c in shown) ...[
          'Montant ${c.code}',
          if (cancelled.contains(c)) 'Montant annulé ${c.code}',
        ],
        'État',
      ]),
      for (final r in receipts)
        [
          DateCell(r.dateMs),
          TextCell(r.number),
          TextCell(r.payer),
          TextCell(r.purpose),
          for (final c in shown)
            for (final active in [true, if (cancelled.contains(c)) false])
              c == r.currency && active == r.isActive
                  ? MoneyCell(r.amountCents)
                  : const EmptyCell(),
          TextCell(r.isActive ? 'Actif' : 'Annulé', bold: !r.isActive),
        ],
    ],
  ];
}
