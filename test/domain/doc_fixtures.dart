import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/document_math.dart';
import 'package:livre_de_caisse/domain/money.dart';

/// Jour civil à minuit UTC, en millisecondes.
int day(int y, int m, int d) => DateTime.utc(y, m, d).millisecondsSinceEpoch;

DocLine line(int qtyHundredths, int priceCents, [String label = 'Article']) =>
    DocLine(
      qtyHundredths: qtyHundredths,
      designation: label,
      unitPriceCents: priceCents,
    );

/// Document de test ; le total est recalculé sauf s'il est imposé.
Document doc({
  String id = 'd1',
  DocType type = DocType.invoice,
  String number = '1/X/2026',
  int? dateMs,
  Currency currency = Currency.usd,
  String clientName = 'Client',
  List<DocLine>? lines,
  List<QuoteSection> sections = const [],
  int discountCents = 0,
  DocStatus? status,
  String footnote = '',
  String title = '',
  String subject = '',
  String intro = '',
  String deposit = '',
  String delay = '',
  String warranty = '',
  int? validUntilMs,
  int? dueMs,
  String? sourceDocId,
  DateTime? createdAt,
}) {
  final base = Document(
    id: id,
    type: type,
    number: number,
    dateMs: dateMs ?? day(2026, 12, 15),
    currency: currency,
    clientId: null,
    clientName: clientName,
    lines: lines ?? (type == DocType.quote ? const [] : [line(100, 10000)]),
    sections: sections,
    title: title,
    subject: subject,
    intro: intro,
    validUntilMs: validUntilMs,
    dueMs: dueMs,
    discountCents: discountCents,
    showWords: true,
    footnote: footnote,
    deposit: deposit,
    delay: delay,
    warranty: warranty,
    sourceDocId: sourceDocId,
    status:
        status ??
        (type == DocType.invoice ? DocStatus.pending : DocStatus.sent),
    totalCents: 0,
    createdByUid: 'u1',
    createdByName: 'Chargé',
    createdAsInterim: false,
    createdAt: createdAt ?? DateTime.utc(2026, 12, 15),
    updatedAt: null,
    lastAuditId: null,
    rev: 1,
  );
  return base.copyWith(totalCents: computedTotalCents(base));
}
