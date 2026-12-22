import 'document.dart';
import 'document_math.dart';
import 'money.dart';
import 'month_labels.dart';

/// Minuscules sans accents, pour comparer et rechercher.
String foldText(String s) => s
    .toLowerCase()
    .replaceAll(RegExp('[éèêë]'), 'e')
    .replaceAll(RegExp('[àâä]'), 'a')
    .replaceAll(RegExp('[îï]'), 'i')
    .replaceAll(RegExp('[ôö]'), 'o')
    .replaceAll(RegExp('[ùûü]'), 'u')
    .replaceAll('ç', 'c');

DateTime _utc(int ms) => DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);

String _monthKey(int dateMs) {
  final d = _utc(dateMs);
  return '${d.year}-${d.month.toString().padLeft(2, '0')}';
}

/// Filtre la liste : recherche (client, numéro, titre, objet, désignations,
/// rubriques), type, statut, mois (`monthKey` = `'2026-12'`).
List<Document> filterDocuments(
  List<Document> all, {
  String query = '',
  DocType? type,
  DocStatus? status,
  String? monthKey,
  bool includeCancelled = true,
}) {
  final q = foldText(query.trim());
  return all.where((d) {
    if (type != null && d.type != type) return false;
    if (status != null && d.status != status) return false;
    if (!includeCancelled && d.status == DocStatus.cancelled) return false;
    if (monthKey != null && _monthKey(d.dateMs) != monthKey) return false;
    if (q.isNotEmpty) {
      final hay = foldText(
        [
          d.clientName,
          d.number,
          d.title,
          d.subject,
          ...d.sections.map((s) => s.name),
          ...allLines(d).map((l) => l.designation),
        ].join(' '),
      );
      if (!hay.contains(q)) return false;
    }
    return true;
  }).toList();
}

/// Mois présents (`'2026-12'`), du plus récent au plus ancien.
List<String> monthKeysOf(List<Document> all) =>
    {for (final d in all) _monthKey(d.dateMs)}.toList()
      ..sort((a, b) => b.compareTo(a));

class DocStats {
  const DocStats({
    this.collectedCents = 0,
    this.toCollectCents = 0,
    this.monthTurnoverCents = 0,
  });

  final int collectedCents, toCollectCents, monthTurnoverCents;
}

/// Tableau de bord par devise : factures non annulées seulement. Payée →
/// encaissé = total ; en attente → à encaisser = reste (total − acompte) ;
/// chiffre d'affaires du mois = total des factures datées du mois de [todayMs].
Map<Currency, DocStats> computeStats(List<Document> all, int todayMs) {
  final month = _monthKey(todayMs);
  final collected = <Currency, int>{};
  final toCollect = <Currency, int>{};
  final turnover = <Currency, int>{};
  for (final d in all) {
    if (d.type != DocType.invoice || d.status == DocStatus.cancelled) continue;
    final c = d.currency;
    if (d.status == DocStatus.paid) {
      collected[c] = (collected[c] ?? 0) + d.totalCents;
    } else {
      toCollect[c] = (toCollect[c] ?? 0) + remainingCents(d);
    }
    if (_monthKey(d.dateMs) == month) {
      turnover[c] = (turnover[c] ?? 0) + d.totalCents;
    }
  }
  return {
    for (final c in {...collected.keys, ...toCollect.keys, ...turnover.keys})
      c: DocStats(
        collectedCents: collected[c] ?? 0,
        toCollectCents: toCollect[c] ?? 0,
        monthTurnoverCents: turnover[c] ?? 0,
      ),
  };
}

/// `Facture_<Client>_<mois>_<année>.pdf` (`Proforma_…`, `Devis_…`) ; le client
/// est réduit à ses lettres et chiffres séparés par `_`.
String pdfFileName(Document d) {
  final prefix = switch (d.type) {
    DocType.invoice => 'Facture',
    DocType.proforma => 'Proforma',
    DocType.quote => 'Devis',
  };
  final words = RegExp(
    r'[\p{L}\p{N}]+',
    unicode: true,
  ).allMatches(d.clientName).map((m) => m.group(0)!).toList();
  final client = words.isEmpty ? 'Sans_client' : words.join('_');
  final date = _utc(d.dateMs);
  return '${prefix}_${client}_${monthNames[date.month - 1]}_${date.year}.pdf';
}

DocStatus _initialStatus(DocType t) =>
    t == DocType.invoice ? DocStatus.pending : DocStatus.sent;

/// Nouveau brouillon : sans identifiant, auteur ni horodatage (le dépôt les
/// pose à l'écriture), `rev` à 0, avec le total recalculé.
Document _fresh(
  Document source, {
  required DocType type,
  required String number,
  required int dateMs,
  required List<DocLine> lines,
  required List<QuoteSection> sections,
  required int? validUntilMs,
  required int discountCents,
  String? sourceDocId,
  String? footnote,
}) {
  final draft = Document(
    id: '',
    type: type,
    number: number,
    dateMs: dateMs,
    currency: source.currency,
    clientId: source.clientId,
    clientName: source.clientName,
    lines: lines,
    sections: sections,
    title: source.title,
    subject: source.subject,
    intro: source.intro,
    validUntilMs: validUntilMs,
    discountCents: discountCents,
    depositCents: 0,
    showWords: source.showWords,
    footnote: footnote ?? source.footnote,
    sourceDocId: sourceDocId,
    status: _initialStatus(type),
    totalCents: 0,
    createdByUid: source.createdByUid,
    createdByName: source.createdByName,
    createdAsInterim: source.createdAsInterim,
    createdAt: null,
    updatedAt: null,
    lastAuditId: null,
    rev: 0,
  );
  return draft.copyWith(totalCents: computedTotalCents(draft));
}

/// Transformation (D5) : les articles repris dans l'ordre, sans noms de
/// rubrique ni sous-totaux, nouvelle date ([todayMs]), nouveau [number],
/// `sourceDocId` = source, acompte à 0, statut initial du type cible. La remise
/// est gardée, sauf depuis ou vers un devis, qui n'en a pas. Vers un devis, les
/// articles forment une rubrique unique.
Document draftFrom(
  Document source,
  DocType target, {
  required String number,
  required int todayMs,
}) {
  final items = allLines(source);
  return _fresh(
    source,
    type: target,
    number: number,
    dateMs: todayMs,
    lines: target == DocType.quote ? const [] : items,
    sections: target == DocType.quote
        ? [QuoteSection(name: '', items: items)]
        : const [],
    validUntilMs: null,
    discountCents: source.type == DocType.quote || target == DocType.quote
        ? 0
        : source.discountCents,
    sourceDocId: source.id,
  );
}

/// Copie à une autre date : statut initial, sans acompte ni source. Une date
/// de validité est décalée du même nombre de jours.
Document duplicateOf(
  Document source, {
  required String number,
  required int dateMs,
}) {
  final until = source.validUntilMs;
  return _fresh(
    source,
    type: source.type,
    number: number,
    dateMs: dateMs,
    lines: source.lines,
    sections: source.sections,
    validUntilMs: until == null ? null : until + (dateMs - source.dateMs),
    discountCents: source.discountCents,
  );
}

DocLine _advance(DocLine l) => DocLine(
  qtyHundredths: l.qtyHundredths,
  unit: l.unit,
  designation: nextMonthLabel(l.designation),
  unitPriceCents: l.unitPriceCents,
);

/// Copie pour le mois suivant : date +1 mois, désignations et mention avancées,
/// statut remis à l'initial, sans source, avec un nouveau [number].
Document duplicateForNextMonth(Document source, {required String number}) {
  final until = source.validUntilMs;
  return _fresh(
    source,
    type: source.type,
    number: number,
    dateMs: addMonthsUtc(source.dateMs, 1),
    lines: [for (final l in source.lines) _advance(l)],
    sections: [
      for (final s in source.sections)
        QuoteSection(
          name: s.name,
          items: [for (final l in s.items) _advance(l)],
        ),
    ],
    validUntilMs: until == null ? null : addMonthsUtc(until, 1),
    discountCents: source.discountCents,
    footnote: nextMonthLabel(source.footnote),
  );
}
