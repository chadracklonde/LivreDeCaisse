import 'document.dart';
import 'money.dart';

const int maxDocLines = 100;
const int maxQuoteSections = 26;
const int maxDesignationLength = 300;
const int maxUnitLength = 20;
const int maxClientNameLength = 120;
const int maxNumberLength = 60;
const int maxFootnoteLength = 500;
const int maxIntroLength = 500;
const int maxSubjectLength = 300;
const int maxTitleLength = 120;
const int maxSectionNameLength = 120;

/// Produit quantité (en centièmes) × prix unitaire, arrondi à la moitié
/// supérieure, calculé en `BigInt`. Au-delà de ±(`maxAmountCents` + 1) le
/// résultat est plafonné : il reste hors limite sans déborder.
int lineTotalCents(int qtyHundredths, int unitPriceCents) {
  final product = BigInt.from(qtyHundredths) * BigInt.from(unitPriceCents);
  final hundred = BigInt.from(100);
  final abs = (product.abs() * BigInt.two + hundred) ~/ (hundred * BigInt.two);
  final cap = BigInt.from(maxAmountCents + 1);
  final capped = (abs > cap ? cap : abs).toInt();
  return product.isNegative ? -capped : capped;
}

/// Ce qui empêche d'enregistrer un document ; `validate` donne le premier.
enum DocumentIssue {
  noLine,
  tooManyLines,
  badQuantity,
  badPrice,
  lineTooBig,
  discountTooBig,
  depositTooBig,
  totalTooBig,
  totalMismatch,
  noClient,
  textTooLong,
  badStatus,
}

/// Les articles du document : ceux des rubriques pour un devis, sinon ses
/// lignes.
List<DocLine> allLines(Document d) => d.type == DocType.quote
    ? [for (final s in d.sections) ...s.items]
    : d.lines;

/// Somme des lignes (ou des rubriques d'un devis), avant remise.
int subtotalCents(Document d) =>
    allLines(d).fold(0, (sum, l) => sum + l.totalCents);

/// Total attendu : sous-total moins la remise ; un devis ignore la remise.
int computedTotalCents(Document d) => d.type == DocType.quote
    ? subtotalCents(d)
    : subtotalCents(d) - d.discountCents;

/// Reste à payer : total moins l'acompte.
int remainingCents(Document d) => d.totalCents - d.depositCents;

/// Premier défaut du document, ou `null` s'il est enregistrable.
DocumentIssue? validate(Document d) {
  final isQuote = d.type == DocType.quote;
  if (!d.type.statuses.contains(d.status)) return DocumentIssue.badStatus;
  if (!isQuote && d.clientName.trim().isEmpty) return DocumentIssue.noClient;
  final lines = allLines(d);
  if (lines.isEmpty) return DocumentIssue.noLine;
  if (lines.length > maxDocLines ||
      (isQuote && d.sections.length > maxQuoteSections)) {
    return DocumentIssue.tooManyLines;
  }
  if (d.number.length > maxNumberLength ||
      d.clientName.length > maxClientNameLength ||
      d.title.length > maxTitleLength ||
      d.subject.length > maxSubjectLength ||
      d.intro.length > maxIntroLength ||
      d.footnote.length > maxFootnoteLength ||
      d.sections.any((s) => s.name.length > maxSectionNameLength) ||
      lines.any(
        (l) =>
            l.designation.length > maxDesignationLength ||
            l.unit.length > maxUnitLength,
      )) {
    return DocumentIssue.textTooLong;
  }
  if (lines.any((l) => l.qtyHundredths < 1)) return DocumentIssue.badQuantity;
  if (lines.any((l) => l.unitPriceCents < 1)) return DocumentIssue.badPrice;
  if (lines.any(
    (l) => l.unitPriceCents > maxAmountCents || l.totalCents > maxAmountCents,
  )) {
    return DocumentIssue.lineTooBig;
  }
  final subtotal = subtotalCents(d);
  if (d.discountCents < 0 || d.discountCents > (isQuote ? 0 : subtotal)) {
    return DocumentIssue.discountTooBig;
  }
  final total = computedTotalCents(d);
  if (d.depositCents < 0 || d.depositCents > (isQuote ? 0 : total)) {
    return DocumentIssue.depositTooBig;
  }
  if (total > maxAmountCents) return DocumentIssue.totalTooBig;
  if (d.totalCents != total) return DocumentIssue.totalMismatch;
  return null;
}

/// Devis dont la validité est dépassée : [d.validUntilMs] strictement avant
/// [todayMs] (minuit UTC du jour), hors annulé.
bool isExpired(Document d, int todayMs) {
  final until = d.validUntilMs;
  return d.type == DocType.quote &&
      d.status != DocStatus.cancelled &&
      until != null &&
      until < todayMs;
}
