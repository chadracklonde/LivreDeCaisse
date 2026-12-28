import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/document_report.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/organization.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/receipt.dart';
import 'package:livre_de_caisse/domain/report.dart';
import 'package:livre_de_caisse/pdf/letterhead.dart';
import 'package:livre_de_caisse/pdf/report_pdf.dart';

import '../domain/doc_fixtures.dart';
import '../domain/payment_fixtures.dart';
import '../domain/receipt_fixtures.dart';
import 'invoice_pdf_test.dart'
    show
        PdfWord,
        expectPdf,
        markedBranding,
        noSealDrawn,
        org,
        pageCount,
        pageTexts,
        pageWords,
        sealsDrawn,
        skipText;

const usd = Currency.usd, cdf = Currency.cdf;
final december = ReportPeriod.month(2026, 12);
const incomplete =
    "Rapport incomplet : certaines données n'étaient pas confirmées par le "
    'serveur.';
const cashIncomplete =
    "Rapport incomplet : certaines données n'étaient pas confirmées par le "
    'serveur et les soldes peuvent être faux.';
const columns = 'Date Libellé et catégorie Entrée Sortie Solde';

Book book({
  String name = 'Caisse centrale',
  int usdCents = 0,
  int cdfCents = 0,
}) => Book(
  id: name,
  name: name,
  type: BookType.caisseEspeces,
  color: 0xFF000000,
  archived: false,
  openingUsdCents: 0,
  openingCdfCents: 0,
  balanceUsdCents: usdCents,
  balanceCdfCents: cdfCents,
  createdAt: DateTime.utc(2026),
);

Operation op(
  String title,
  OpKind kind,
  int amount, {
  int dayOfMonth = 5,
  Currency currency = usd,
  String categoryId = 'fournitures',
  OpStatus status = OpStatus.active,
  String? transferId,
  int? toAmount,
}) => Operation(
  id: title,
  bookId: 'b1',
  kind: kind,
  title: title,
  currency: currency,
  amountCents: amount,
  rateX100: 280000,
  date: DateTime.utc(2026, 12, dayOfMonth),
  categoryId: categoryId,
  note: '',
  status: status,
  createdByUid: 'u1',
  createdByName: 'Awa',
  createdAt: DateTime.utc(2026, 12, dayOfMonth, 8),
  createdAsInterim: false,
  updatedAt: null,
  lastAuditId: null,
  hasAttachment: false,
  rev: 1,
  transferId: transferId,
  toCurrency: toAmount == null
      ? null
      : currency == usd
      ? cdf
      : usd,
  toAmountCents: toAmount,
);

/// Un mouvement de chaque sorte, inventé.
final month = [
  op('Spots publicitaires', OpKind.entree, 45000, categoryId: 'prestations'),
  op('Papier et encre', OpKind.sortie, 3050, dayOfMonth: 6),
  op('Reçu du dépôt', OpKind.entree, 10000, dayOfMonth: 7, transferId: 't1'),
  op('Vers la réserve', OpKind.sortie, 2500, dayOfMonth: 8, transferId: 't2'),
  op('Change au marché', OpKind.change, 2000, dayOfMonth: 9, toAmount: 5600000),
];

Future<Uint8List> cash(
  List<BookReport> books, {
  Branding branding = const Branding(),
  String printedBy = 'Nom',
}) => buildReportPdf(
  books: books,
  org: org,
  branding: branding,
  printedAt: DateTime(2026, 12, 24, 10, 30),
  printedBy: printedBy,
);

Future<Uint8List> papers(
  List<Document> docs, {
  List<Payment> payments = const [],
  List<Receipt> receipts = const [],
  bool partial = false,
  Branding branding = const Branding(),
}) => buildDocumentReportPdf(
  report: buildDocumentReport(
    december,
    docs,
    payments,
    receipts,
    partial: partial,
  ),
  org: org,
  branding: branding,
  printedAt: DateTime(2026, 12, 24, 10, 30),
  printedBy: 'Nom',
);

/// Tous les mots restent entre les bords de la page et au-dessus du bas.
void expectInside(Uint8List pdf) {
  for (final words in pageWords(pdf)) {
    for (final PdfWord w in words) {
      expect(w.x0, greaterThan(pageLeft - 2), reason: w.text);
      expect(w.x1, lessThan(pageRight + 2), reason: w.text);
      expect(w.y1, lessThan(pageHeight - 10), reason: w.text);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('rapport de caisse', skip: skipText, () {
    test('en-tête, période, totaux et lignes', () async {
      final b = await cash([
        buildBookReport(
          book(usdCents: 57450, cdfCents: 5600000),
          month,
          december,
        ),
      ]);
      expectPdf(b);
      final t = pageTexts(b).single;
      for (final s in [
        '« RTC-MALI »',
        'RAPPORT DE CAISSE',
        'Caisse centrale',
        'Période : décembre 2026',
        'Sorti le 24/12/2026 à 10:30 par Nom',
        "Solde d'ouverture 100 USD 0 CDF",
        'Entrées 450 USD 0 CDF',
        'Sorties -30,50 USD 0 CDF',
        'Transferts reçus 100 USD 0 CDF',
        'Transferts envoyés -25 USD 0 CDF',
        'Changes -20 USD 56 000 CDF',
        'Solde de clôture 574,50 USD 56 000 CDF',
        columns,
        '05/12/2026 Spots publicitaires Prestations 450 USD 550 USD',
        '06/12/2026 Papier et encre Fournitures 30,50 USD 519,50 USD',
        '07/12/2026 Reçu du dépôt Transfert 100 USD 619,50 USD',
        // Un change touche deux devises : deux lignes, chacune son solde.
        '09/12/2026 Change au marché Change 20 USD 574,50 USD',
        '09/12/2026 Change au marché Change 56 000 CDF 56 000 CDF',
        'Siège :',
        'Page 1 / 1',
      ]) {
        expect(t, contains(s));
      }
      expect(t, isNot(contains('incomplet')));
      expect(t, isNot(contains('TOTAL DES')));
      expect(t, isNot(contains('supprimée')));
      expectInside(b);
    });

    test('une devise à zéro n\'a pas de colonne', () async {
      final b = await cash([
        buildBookReport(book(usdCents: 1000), const [], december),
      ]);
      expect(pageTexts(b).single, isNot(contains('CDF')));
    });

    test('soldes négatifs', () async {
      final t = pageTexts(
        await cash([
          buildBookReport(book(usdCents: -7000), [
            op('Avance', OpKind.sortie, 2000),
          ], december),
        ]),
      ).single;
      expect(t, contains("Solde d'ouverture -50 USD"));
      expect(t, contains('Solde de clôture -70 USD'));
      expect(t, contains('20 USD -70 USD'));
    });

    test('1 500 opérations : chacune une fois, pages numérotées', () async {
      String name(int i) => 'Op-${'$i'.padLeft(4, '0')}';
      final b = await cash([
        buildBookReport(book(usdCents: 150000), [
          for (var i = 1; i <= 1500; i++) op(name(i), OpKind.entree, 100),
        ], december),
      ]);
      final pages = pageTexts(b);
      expect(pages.length, inInclusiveRange(25, 45));
      expect(RegExp(r'Op-\d{4}').allMatches(pages.join(' ')).map((m) => m[0]), [
        for (var i = 1; i <= 1500; i++) name(i),
      ]);
      for (final (i, p) in pages.indexed) {
        expect(p, contains('Page ${i + 1} / ${pages.length}'));
        expect(p, contains(columns));
        expect(p.contains('« RTC-MALI »'), i == 0);
      }
      expectInside(b);
      // Une ligne coupée ou recouverte se verrait à l'écart entre deux lignes.
      for (final words in pageWords(b)) {
        final tops = [
          for (final w in words)
            if (w.text.startsWith('Op-')) w.y0,
        ];
        for (var i = 1; i < tops.length; i++) {
          expect(tops[i] - tops[i - 1], closeTo(16, 0.1));
        }
      }
    });

    test('incomplet : dit en première page, jamais « aucune »', () async {
      final full = pageTexts(
        await cash([
          buildBookReport(
            book(usdCents: 45000),
            [month.first],
            december,
            partial: true,
          ),
        ]),
      );
      expect(full.first, contains(cashIncomplete));

      for (final cents in [0, 1000]) {
        final empty = pageTexts(
          await cash([
            buildBookReport(
              book(usdCents: cents),
              const [],
              december,
              partial: true,
            ),
          ]),
        ).single;
        expect(empty, contains(cashIncomplete));
        expect(empty, contains('des opérations peuvent manquer'));
        expect(empty.toLowerCase(), isNot(contains('aucun')));
      }
    });

    test('incomplet : rappelé au bas de chaque page', () async {
      for (final partial in [false, true]) {
        final files = [
          await cash([
            buildBookReport(
              book(usdCents: 15000),
              [for (var i = 0; i < 150; i++) op('N$i', OpKind.entree, 100)],
              december,
              partial: partial,
            ),
          ]),
          await papers([
            for (var i = 0; i < 100; i++) doc(id: 'd$i'),
          ], partial: partial),
        ];
        for (final b in files) {
          final pages = pageTexts(b);
          expect(pages.length, greaterThan(2));
          for (final (i, p) in pages.indexed) {
            final number = 'Page ${i + 1} / ${pages.length}';
            expect(p, contains(number));
            expect(p.contains('$number (incomplet)'), partial);
          }
          expectInside(b);
        }
      }
    });

    test('aucune opération, lecture confirmée : on le dit', () async {
      final t = pageTexts(
        await cash([buildBookReport(book(), const [], december)]),
      ).single;
      expect(t, contains('Aucune opération sur cette période.'));
      expect(t, contains('Solde nul'));
    });

    test('opérations supprimées ou déplacées : leur nombre', () async {
      Future<String> withDeleted(int n) async => pageTexts(
        await cash([
          buildBookReport(book(usdCents: 45000), [
            month.first,
            for (var i = 0; i < n; i++)
              op('X$i', OpKind.sortie, 100, status: OpStatus.deleted),
          ], december),
        ]),
      ).single;
      expect(
        await withDeleted(1),
        contains('1 opération supprimée ou déplacée'),
      );
      final two = await withDeleted(2);
      expect(two, contains('2 opérations supprimées ou déplacées'));
      expect(two, isNot(contains('X0')));
    });

    test('deux livres : une section chacun, puis le total', () async {
      final b = await cash([
        buildBookReport(book(name: 'Caisse A', usdCents: 7500), [
          op('Vers B', OpKind.sortie, 2500, transferId: 't'),
        ], december),
        buildBookReport(
          book(name: 'Caisse B', usdCents: 2500),
          [op('De A', OpKind.entree, 2500, transferId: 't')],
          december,
          partial: true,
        ),
      ]);
      final t = pageTexts(b).join(' ');
      final at = [
        for (final s in [
          cashIncomplete,
          'Livre : Caisse A',
          'Vers B',
          'Livre : Caisse B',
          'Livre incomplet',
          'De A',
          'TOTAL DES 2 LIVRES',
          'Total incomplet',
          "Solde d'ouverture 100 USD",
          'Transferts reçus 25 USD',
          'Transferts envoyés -25 USD',
          'Solde de clôture 100 USD',
        ])
          t.lastIndexOf(s),
      ];
      expect(at, everyElement(greaterThanOrEqualTo(0)));
      expect(at, [...at]..sort());
      expect('Livre incomplet'.allMatches(t), hasLength(1));
      expect(columns.allMatches(t), hasLength(2));
    });

    test('la suite d\'un livre répète son nom', () async {
      final b = await cash([
        for (final n in ['A', 'B'])
          buildBookReport(book(name: 'Caisse $n', usdCents: 8000), [
            for (var i = 0; i < 80; i++) op('$n$i', OpKind.entree, 100),
          ], december),
      ]);
      final pages = pageTexts(b);
      expect(pages[1], contains('Caisse A (suite)'));
      expect(pages.last, contains('TOTAL DES 2 LIVRES'));
      expectInside(b);
    });

    test('titre de 120 signes : coupé, montant intact', () async {
      final b = await cash([
        buildBookReport(
          book(usdCents: maxAmountCents - 50, cdfCents: -maxAmountCents),
          [
            op('Achat ${'W' * 114}', OpKind.entree, maxAmountCents - 50),
            op('Ligne\nsuivante', OpKind.sortie, 100, dayOfMonth: 6),
          ],
          december,
        ),
      ]);
      final t = pageTexts(b).single;
      expect(t, contains(RegExp('Achat W+…')));
      expect(t, isNot(contains('W' * 114)));
      expect(t, contains('999 999 999,50 USD'));
      expect(t, contains('Ligne suivante Fournitures'));
      expectInside(b);
      // Aucun mot n'en recouvre un autre sur la même ligne.
      final words = pageWords(b).single;
      for (final a in words) {
        for (final c in words) {
          if (identical(a, c) || (a.y0 - c.y0).abs() > 3) continue;
          expect(
            a.x1 <= c.x0 + 0.5 || c.x1 <= a.x0 + 0.5,
            isTrue,
            reason: '${a.text} / ${c.text}',
          );
        }
      }
    });

    test('catégorie inconnue : le rapport sort quand même', () async {
      final t = pageTexts(
        await cash([
          buildBookReport(book(usdCents: 100), [
            op('Divers', OpKind.entree, 100, categoryId: 'inconnue'),
          ], december),
        ]),
      ).single;
      expect(t, contains('Divers Autre 1 USD'));
    });

    test('jamais de cachet ni de signature', () async {
      final b = await cash([
        buildBookReport(book(), month, december),
      ], branding: markedBranding);
      expect(sealsDrawn(b), noSealDrawn);
      expect(pageTexts(b).join(), isNot(contains('Symphorien Bakari')));
    });

    test('sans livre : refusé', () {
      expect(() => cash(const []), throwsArgumentError);
    });
  });

  group('rapport des factures et des reçus', skip: skipText, () {
    test('listes, totaux et annulés', () async {
      final b = await papers(
        [
          doc(id: 'a', number: '10/2026', clientName: 'ONG Exemple'),
          doc(id: 'b', number: '11/2026', status: DocStatus.cancelled),
        ],
        payments: [pay(docId: 'a', amountCents: 4000)],
        receipts: [
          receipt(id: 'r1', number: '0001/2026', amountCents: 4000),
          receipt(id: 'r2', number: '0002/2026', cancelled: true),
        ],
        branding: markedBranding,
      );
      final t = pageTexts(b).join(' ');
      for (final s in [
        'RAPPORT DES FACTURES ET DES REÇUS',
        'Période : décembre 2026',
        'Sorti le 24/12/2026 à 10:30 par Nom',
        'Facturé 100 USD',
        'Payé 40 USD',
        'Reste à payer 60 USD',
        '15/12/2026 10/2026 ONG Exemple 100 USD 40 USD 60 USD '
            'Partiellement payée',
        '15/12/2026 11/2026 Client 100 USD 0 USD – Annulée',
        'Total reçu 40 USD',
        '15/12/2026 0001/2026 Fondation X Diffusion de spots 40 USD Actif',
        '0002/2026 Fondation X Diffusion de spots 50 USD Annulé',
      ]) {
        expect(t, contains(s));
      }
      expect(t, isNot(contains('CDF')));
      expect(t, isNot(contains('incomplet')));
      expect(t, isNot(contains('à vérifier')));
      expect(sealsDrawn(b), noSealDrawn);
      expectInside(b);
    });

    test('paiement imputé dans une autre devise : le reste le dit', () async {
      Future<String> text(List<Payment> payments, {DocStatus? status}) async =>
          pageTexts(
            await papers([
              doc(id: 'a', status: status),
              doc(id: 'b', status: status),
            ], payments: payments),
          ).single;
      final other = pay(docId: 'a', creditCurrency: cdf);
      final one = await text([other]);
      expect(one, contains('Reste à payer 200 USD'));
      expect(
        one,
        contains(
          '1 facture à vérifier est comptée pour tout son reste : un paiement '
          "n'y est pas imputé.",
        ),
      );
      expect(one, contains('À vérifier'));
      expect(
        await text([other, pay(id: 'p2', docId: 'b', creditCurrency: cdf)]),
        contains('2 factures à vérifier sont comptées pour tout leur reste'),
      );
      expect(
        (await text([other], status: DocStatus.cancelled)).toLowerCase(),
        isNot(contains('à vérifier')),
      );
    });

    test('trop-perçu : dit, car le reste ne se déduit plus', () async {
      final t = pageTexts(
        await papers([doc()], payments: [pay(amountCents: 15000)]),
      ).single;
      expect(t, contains('Payé 150 USD'));
      expect(t, contains('Reste à payer 0 USD'));
      expect(t, contains('trop-perçu'));
    });

    test('vide : « aucune » seulement si c\'est confirmé', () async {
      final sure = pageTexts(await papers(const [])).single;
      expect(sure, contains('Aucune facture sur cette période.'));
      expect(sure, contains('Aucun reçu sur cette période.'));
      final unsure = pageTexts(await papers(const [], partial: true)).single;
      expect(unsure, contains(incomplete));
      expect(unsure, isNot(contains('soldes')));
      expect(unsure, contains('des factures peuvent manquer'));
      expect(unsure, contains('des reçus peuvent manquer'));
      expect(unsure.toLowerCase(), isNot(contains('aucun')));
    });

    test('200 factures et 200 reçus : chacun une fois', () async {
      final b = await papers(
        [
          for (var i = 100; i < 300; i++)
            doc(id: '$i', number: 'F$i', clientName: 'Client ${'long ' * 12}'),
        ],
        receipts: [
          for (var i = 100; i < 300; i++) receipt(id: '$i', number: 'R$i'),
        ],
      );
      final pages = pageTexts(b);
      expect(pages, hasLength(pageCount(b)));
      final all = pages.join(' ');
      for (final k in ['F', 'R']) {
        expect(RegExp('$k\\d{3}').allMatches(all).map((m) => m[0]), [
          for (var i = 100; i < 300; i++) '$k$i',
        ]);
      }
      expect(pages[1], contains('Factures (suite)'));
      expect(pages.last, contains('Reçus (suite)'));
      expectInside(b);
    });
  });

  // Pour les regarder : pdftoppm -png -r 80 build/sample_rapport.pdf /tmp/r
  test('échantillons dans build/', () async {
    Directory('build').createSync();
    File('build/sample_rapport.pdf').writeAsBytesSync(
      await cash([
        buildBookReport(
          book(usdCents: 57450, cdfCents: 5600000),
          [
            ...month,
            op(
              'Achat de carburant pour le groupe électrogène de la station et '
              'du véhicule de reportage, deuxième quinzaine',
              OpKind.sortie,
              4000,
              dayOfMonth: 12,
              categoryId: 'restaurationMission',
            ),
            op('Doublon', OpKind.sortie, 100, status: OpStatus.deleted),
          ],
          december,
          partial: true,
        ),
        buildBookReport(book(name: 'Réserve', usdCents: 2500), [
          op('De la caisse', OpKind.entree, 2500, transferId: 't2'),
        ], december),
      ]),
    );
    File('build/sample_rapport_factures.pdf').writeAsBytesSync(
      await papers(
        [
          doc(id: 'a', number: '10/DR/2026', clientName: 'ONG Exemple'),
          doc(id: 'b', number: '11/DR/2026', status: DocStatus.cancelled),
          doc(id: 'c', number: '12/DR/2026', clientName: 'Église Exemple'),
          doc(
            id: 'd',
            number: '13/DR/2026',
            currency: cdf,
            lines: [line(100, 28000000)],
          ),
        ],
        payments: [
          pay(docId: 'a', amountCents: 4000),
          pay(id: 'p2', docId: 'c', creditCurrency: cdf),
        ],
        receipts: [
          receipt(id: 'r1', amountCents: 4000),
          receipt(id: 'r2', number: '0152/DR/RTC-MALI/2026', cancelled: true),
        ],
      ),
    );
  });
}
