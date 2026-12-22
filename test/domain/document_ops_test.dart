import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/document_math.dart';
import 'package:livre_de_caisse/domain/document_ops.dart';
import 'package:livre_de_caisse/domain/money.dart';

import 'doc_fixtures.dart';

void main() {
  test('foldText', () {
    expect(foldText('ONG Étoile Çà'), 'ong etoile ca');
  });

  group('filterDocuments', () {
    final a = doc(id: 'a', clientName: 'WCS / ONG Étoile');
    final b = doc(
      id: 'b',
      type: DocType.quote,
      clientName: 'Autre',
      dateMs: day(2026, 11, 3),
      sections: [
        QuoteSection(name: 'Matériel', items: [line(100, 500, 'Câble')]),
      ],
    );
    final c = doc(
      id: 'c',
      status: DocStatus.cancelled,
      dateMs: day(2026, 11, 20),
      number: '9/X',
    );
    final all = [a, b, c];

    List<String> ids(List<Document> l) => [for (final d in l) d.id];

    test('recherche sans accent ni casse', () {
      expect(ids(filterDocuments(all, query: 'ngo')), isEmpty);
      expect(ids(filterDocuments(all, query: ' ONG etoile ')), ['a']);
      expect(ids(filterDocuments(all, query: 'cable')), ['b']);
      expect(ids(filterDocuments(all, query: '9/x')), ['c']);
    });

    test('filtres de type, statut et mois', () {
      expect(ids(filterDocuments(all, type: DocType.quote)), ['b']);
      expect(ids(filterDocuments(all, status: DocStatus.cancelled)), ['c']);
      expect(ids(filterDocuments(all, monthKey: '2026-11')), ['b', 'c']);
      expect(ids(filterDocuments(all, monthKey: '2026-12')), ['a']);
    });

    test('includeCancelled false retire les annulés', () {
      expect(ids(filterDocuments(all, includeCancelled: false)), ['a', 'b']);
    });

    test('monthKeysOf : récents d\'abord, sans doublon', () {
      expect(monthKeysOf(all), ['2026-12', '2026-11']);
    });
  });

  group('computeStats', () {
    test('factures non annulées seulement', () {
      final docs = [
        doc(id: 'p', lines: [line(100, 18000)], status: DocStatus.paid),
        doc(id: 'w', lines: [line(100, 10000)], depositCents: 3000),
        doc(id: 'x', lines: [line(100, 50000)], status: DocStatus.cancelled),
        doc(id: 'pf', type: DocType.proforma, lines: [line(100, 90000)]),
      ];
      final s = computeStats(docs, day(2026, 12, 20))[Currency.usd]!;
      expect(s.collectedCents, 18000);
      expect(s.toCollectCents, 7000);
      expect(s.monthTurnoverCents, 28000);
    });

    test('chiffre d\'affaires du mois de today seulement, par devise', () {
      final docs = [
        doc(id: 'a', dateMs: day(2026, 11, 30), lines: [line(100, 1000)]),
        doc(
          id: 'b',
          currency: Currency.cdf,
          dateMs: day(2026, 12, 1),
          lines: [line(100, 5000)],
        ),
      ];
      final stats = computeStats(docs, day(2026, 12, 31));
      expect(stats[Currency.usd]!.monthTurnoverCents, 0);
      expect(stats[Currency.usd]!.toCollectCents, 1000);
      expect(stats[Currency.cdf]!.monthTurnoverCents, 5000);
    });
  });

  group('pdfFileName', () {
    test('facture', () {
      expect(
        pdfFileName(doc(clientName: 'WCS/PNKB')),
        'Facture_WCS_PNKB_décembre_2026.pdf',
      );
    });

    test('pro forma, devis, client vide', () {
      expect(
        pdfFileName(doc(type: DocType.proforma, clientName: '  Éts. Kasaï  ')),
        'Proforma_Éts_Kasaï_décembre_2026.pdf',
      );
      expect(
        pdfFileName(
          doc(type: DocType.quote, clientName: '', dateMs: day(2027, 1, 5)),
        ),
        'Devis_Sans_client_janvier_2027.pdf',
      );
    });
  });

  group('draftFrom', () {
    final quote = doc(
      id: 'q1',
      type: DocType.quote,
      number: 'D-1',
      clientName: 'Fondation',
      sections: [
        QuoteSection(
          name: 'A',
          items: [line(100, 1000, 'a1'), line(200, 500, 'a2')],
        ),
        QuoteSection(name: 'B', items: [line(300, 100, 'b1')]),
      ],
      status: DocStatus.accepted,
    );

    test('aplatit les rubriques en facture', () {
      final d = draftFrom(
        quote,
        DocType.invoice,
        number: '12/X/2026',
        todayMs: day(2026, 12, 22),
      );
      expect([for (final l in d.lines) l.designation], ['a1', 'a2', 'b1']);
      expect(d.sections, isEmpty);
      expect(d.type, DocType.invoice);
      expect(d.sourceDocId, 'q1');
      expect(d.status, DocStatus.pending);
      expect(d.dateMs, day(2026, 12, 22));
      expect(d.number, '12/X/2026');
      expect(d.discountCents, 0);
      expect(d.depositCents, 0);
      expect(d.clientName, 'Fondation');
      expect(d.totalCents, 2300);
      expect(validate(d), isNull);
    });

    test('pro forma : statut envoyé', () {
      final d = draftFrom(
        quote,
        DocType.proforma,
        number: 'P1',
        todayMs: day(2026, 12, 22),
      );
      expect(d.status, DocStatus.sent);
      expect(d.validUntilMs, isNull);
    });

    test('pro forma en facture : remise gardée, acompte remis à 0', () {
      final src = doc(
        type: DocType.proforma,
        lines: [line(100, 100000)],
        discountCents: 10000,
        depositCents: 5000,
      );
      final d = draftFrom(
        src,
        DocType.invoice,
        number: '1',
        todayMs: day(2026, 12, 22),
      );
      expect(d.discountCents, 10000);
      expect(d.totalCents, 90000);
      expect(d.totalCents, src.totalCents);
      expect(d.depositCents, 0);
      expect(validate(d), isNull);
    });

    test('un devis n\'a pas de remise, ni comme origine ni comme cible', () {
      DocType.values.where((t) => t != DocType.quote).forEach((target) {
        final d = draftFrom(
          quote.copyWith(discountCents: 100),
          target,
          number: '1',
          todayMs: day(2026, 12, 22),
        );
        expect((d.discountCents, d.totalCents), (0, 2300));
      });
      final q = draftFrom(
        doc(type: DocType.proforma, discountCents: 1000),
        DocType.quote,
        number: '1',
        todayMs: day(2026, 12, 22),
      );
      expect((q.discountCents, q.totalCents), (0, 10000));
      expect(validate(q), isNull);
    });
  });

  test('les copies gardent la remise', () {
    final src = doc(discountCents: 1000, depositCents: 500);
    for (final d in [
      duplicateOf(src, number: '2', dateMs: day(2027, 1, 1)),
      duplicateForNextMonth(src, number: '2'),
    ]) {
      expect((d.discountCents, d.depositCents, d.totalCents), (1000, 0, 9000));
    }
  });

  group('duplicateOf', () {
    test('nouvelle date et numéro, statut initial, sans source ni acompte', () {
      final src = doc(
        id: 's',
        status: DocStatus.paid,
        sourceDocId: 'z',
        depositCents: 2000,
      );
      final d = duplicateOf(src, number: 'N2', dateMs: day(2027, 2, 1));
      expect(d.number, 'N2');
      expect(d.dateMs, day(2027, 2, 1));
      expect(d.status, DocStatus.pending);
      expect(d.sourceDocId, isNull);
      expect(d.depositCents, 0);
      expect(d.totalCents, src.totalCents);
      expect(d.createdAt, isNull);
      expect(d.rev, 0);
    });
  });

  group('duplicateForNextMonth', () {
    test('avance la date, les désignations et la mention', () {
      final src = doc(
        id: 's',
        dateMs: day(2026, 12, 31),
        lines: [line(100, 10000, 'Diffusion décembre 2026')],
        footnote: 'Paiement avant fin décembre 2026',
        status: DocStatus.paid,
        sourceDocId: 'z',
      );
      final d = duplicateForNextMonth(src, number: '13/X/2027');
      expect(d.dateMs, day(2027, 1, 31));
      expect(d.lines.single.designation, 'Diffusion janvier 2027');
      expect(d.footnote, 'Paiement avant fin janvier 2027');
      expect(d.status, DocStatus.pending);
      expect(d.sourceDocId, isNull);
      expect(d.number, '13/X/2027');
    });

    test('devis : avance aussi les articles des rubriques', () {
      final src = doc(
        type: DocType.quote,
        sections: [
          QuoteSection(name: 'A', items: [line(100, 100, 'Mai 2026')]),
        ],
        status: DocStatus.accepted,
      );
      final d = duplicateForNextMonth(src, number: 'D2');
      expect(d.sections.single.items.single.designation, 'Juin 2026');
      expect(d.status, DocStatus.sent);
    });
  });
}
