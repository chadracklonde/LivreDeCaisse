import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/document_report.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/receipt.dart';
import 'package:livre_de_caisse/domain/report.dart';
import 'package:livre_de_caisse/export/csv.dart';
import 'package:livre_de_caisse/export/report_sheets.dart';
import 'package:livre_de_caisse/export/xlsx.dart';

import '../domain/doc_fixtures.dart';
import '../domain/payment_fixtures.dart';
import '../domain/receipt_fixtures.dart';
import '../pdf/report_pdf_test.dart'
    show book, cashIncomplete, incomplete, month, op;

const usd = Currency.usd, cdf = Currency.cdf;
final december = ReportPeriod.month(2026, 12);
final readAt = DateTime(2026, 12, 26, 9, 5);

List<Sheet> cashSheets(List<BookReport> books) =>
    bookReportSheets(books, readAt: readAt);
List<Sheet> paperSheets(DocumentReport report) =>
    documentReportSheets(report, readAt: readAt);

/// Une feuille lisible : montants en centimes, dates en jours, vide en `''`.
List<List<Object>> values(Sheet sheet) => [
  for (final row in sheet.rows)
    [
      for (final c in row)
        switch (c) {
          TextCell(:final text) => text,
          MoneyCell(:final cents) => cents,
          DateCell(:final dayMs) => DateTime.fromMillisecondsSinceEpoch(
            dayMs,
            isUtc: true,
          ).day,
          EmptyCell() => '',
        },
    ],
];

/// Lignes de [sheet] qui commencent par [label].
List<List<Object>> named(Sheet sheet, Object label) => [
  for (final r in values(sheet))
    if (r.isNotEmpty && r.first == label) r,
];

String all(List<Sheet> sheets) =>
    sheets.expand(values).expand((r) => r).join('\n');

DocumentReport papers(
  List<Document> docs, {
  List<Payment> payments = const [],
  List<Receipt> receipts = const [],
  bool partial = false,
}) => buildDocumentReport(december, docs, payments, receipts, partial: partial);

void main() {
  group('rapport de caisse', () {
    test('« Synthèse » puis le livre, mêmes chiffres que le PDF', () {
      final report = buildBookReport(
        book(usdCents: 57450, cdfCents: 5600000),
        month,
        december,
      );
      final sheets = cashSheets([report]);
      expect(sheets.map((s) => s.name), ['Synthèse', 'Caisse centrale']);
      final summary = sheets.first;
      expect(values(summary).first, ['RAPPORT DE CAISSE']);
      expect(named(summary, 'Période : décembre 2026'), hasLength(1));
      expect(named(summary, ''), [
        ['', 'USD', 'CDF'],
      ]);
      expect(named(summary, "Solde d'ouverture").single.skip(1), [10000, 0]);
      expect(named(summary, 'Entrées').single.skip(1), [45000, 0]);
      expect(named(summary, 'Sorties').single.skip(1), [-3050, 0]);
      expect(named(summary, 'Transferts reçus').single.skip(1), [10000, 0]);
      expect(named(summary, 'Transferts envoyés').single.skip(1), [-2500, 0]);
      expect(named(summary, 'Changes').single.skip(1), [-2000, 5600000]);
      expect(named(summary, 'Solde de clôture').single.skip(1), [
        report.totals[usd]!.closingCents,
        report.totals[cdf]!.closingCents,
      ]);
      expect(all(sheets), isNot(contains('TOTAL DES')));
      expect(all(sheets), isNot(contains('incomplet')));
      expect(all(sheets), isNot(contains('supprimée')));

      // Une ligne par opération, chaque devise dans ses colonnes.
      final rows = values(sheets.last);
      final at = rows.indexWhere((r) => r.isNotEmpty && r.first == 'Date');
      expect(rows.sublist(at), [
        [
          'Date',
          'Libellé',
          'Catégorie',
          'Entrée USD',
          'Sortie USD',
          'Solde USD',
          'Entrée CDF',
          'Sortie CDF',
          'Solde CDF',
        ],
        [5, 'Spots publicitaires', 'Prestations', 45000, '', 55000, '', '', ''],
        [6, 'Papier et encre', 'Fournitures', '', 3050, 51950, '', '', ''],
        [7, 'Reçu du dépôt', 'Transfert', 10000, '', 61950, '', '', ''],
        [8, 'Vers la réserve', 'Transfert', '', 2500, 59450, '', '', ''],
        [
          9,
          'Change au marché',
          'Change',
          '',
          2000,
          57450,
          5600000,
          '',
          5600000,
        ],
      ]);
    });

    test('une devise à zéro n\'a pas de colonne', () {
      final sheets = cashSheets([
        buildBookReport(book(usdCents: 45000), [month.first], december),
      ]);
      expect(all(sheets), isNot(contains('CDF')));
    });

    test('incomplet : dit en première ligne, jamais « aucune »', () {
      for (final cents in [0, 1000]) {
        final sheets = cashSheets([
          buildBookReport(
            book(usdCents: cents),
            const [],
            december,
            partial: true,
          ),
        ]);
        for (final s in sheets) {
          expect(values(s).first, [cashIncomplete]);
        }
        expect(all(sheets), contains('des opérations peuvent manquer'));
        expect(all(sheets).toLowerCase(), isNot(contains('aucun')));
        expect(all(sheets), isNot(contains('Solde nul')));
      }
    });

    test('aucune opération, lecture confirmée : on le dit', () {
      final t = all(cashSheets([buildBookReport(book(), const [], december)]));
      expect(t, contains('Aucune opération sur cette période.'));
      expect(t, contains('Solde nul, sans mouvement.'));
    });

    test('opérations supprimées ou déplacées : leur nombre', () {
      List<Sheet> withDeleted(int n) => cashSheets([
        buildBookReport(book(usdCents: 45000), [
          month.first,
          for (var i = 0; i < n; i++)
            op('X$i', OpKind.sortie, 100, status: OpStatus.deleted),
        ], december),
      ]);
      for (final s in withDeleted(1)) {
        expect(
          all([s]),
          contains(
            '1 opération supprimée ou déplacée dans un autre livre n\'est pas '
            'comptée ici.',
          ),
        );
      }
      final two = all(withDeleted(2));
      expect(two, contains('2 opérations supprimées ou déplacées'));
      expect(two, isNot(contains('X0')));
    });

    test('deux livres : une feuille chacun, puis le total', () {
      final sheets = cashSheets([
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
      expect(sheets.map((s) => s.name), ['Synthèse', 'Caisse A', 'Caisse B']);
      final summary = sheets.first;
      expect(values(summary).first, [cashIncomplete]);
      final firsts = [
        for (final r in values(summary))
          if (r.isNotEmpty) r.first,
      ];
      final at = [
        for (final s in [
          '2 livres',
          'Livre : Caisse A',
          'Livre : Caisse B',
          'Livre incomplet : des opérations peuvent manquer.',
          'TOTAL DES 2 LIVRES',
          'Total incomplet : des opérations peuvent manquer.',
        ])
          firsts.indexOf(s),
      ];
      expect(at, everyElement(greaterThanOrEqualTo(0)));
      expect(at, [...at]..sort());
      expect(
        [for (final r in named(summary, 'Solde de clôture')) r[1]],
        [7500, 2500, 10000],
      );
      expect(all([sheets[1]]), isNot(contains('incomplet')));
      expect(values(sheets[2]).first, [cashIncomplete]);
    });

    test('devises différentes : une colonne garde la même devise', () {
      final summary = cashSheets([
        buildBookReport(book(name: 'A', usdCents: 100), const [], december),
        buildBookReport(book(name: 'B', cdfCents: 700), const [], december),
      ]).first;
      expect(named(summary, ''), [
        for (var i = 0; i < 3; i++) ['', 'USD', 'CDF'],
      ]);
      expect(named(summary, 'Solde de clôture').map((r) => r.skip(1)), [
        [100, 0],
        [0, 700],
        [100, 700],
      ]);
    });

    test('titre intact, catégorie inconnue acceptée', () {
      final t = all(
        cashSheets([
          buildBookReport(book(usdCents: 100), [
            op('=SUM(A1)${'W' * 120}', OpKind.entree, 100, categoryId: 'x'),
          ], december),
        ]),
      );
      expect(t, contains('=SUM(A1)${'W' * 120}\nAutre'));
    });

    test('sans livre : refusé', () {
      expect(() => cashSheets(const []), throwsArgumentError);
    });
  });

  group('factures et reçus', () {
    test('listes, totaux et annulés', () {
      final sheets = paperSheets(
        papers(
          [
            doc(id: 'a', number: '10/2026', clientName: 'ONG Exemple'),
            doc(id: 'b', number: '11/2026', status: DocStatus.cancelled),
          ],
          payments: [pay(docId: 'a', amountCents: 4000)],
          receipts: [
            receipt(id: 'r1', number: '0001/2026', amountCents: 4000),
            receipt(id: 'r2', number: '0002/2026', cancelled: true),
          ],
        ),
      );
      expect(sheets.map((s) => s.name), ['Factures', 'Reçus']);
      final [invoices, receipts] = sheets;
      expect(named(invoices, 'Facturé').single, ['Facturé', 10000]);
      expect(named(invoices, 'Payé').single, ['Payé', 4000]);
      expect(named(invoices, 'Reste à payer').single, ['Reste à payer', 6000]);
      expect(named(invoices, 'Date').single, [
        'Date',
        'N°',
        'Client',
        'Total USD',
        'Payé USD',
        'Reste USD',
        'Total annulé USD',
        'Payé annulé USD',
        'État',
      ]);
      expect(named(invoices, 15), [
        [
          15,
          '10/2026',
          'ONG Exemple',
          10000,
          4000,
          6000,
          '',
          '',
          'Partiellement payée',
        ],
        [15, '11/2026', 'Client', '', '', '–', 10000, 0, 'Annulée'],
      ]);
      expect(
        all([invoices]),
        contains('Les factures annulées ne sont pas dans les totaux.'),
      );
      expect(all([invoices]), contains('même encaissés après la période'));
      expect(named(receipts, 'Total reçu').single, ['Total reçu', 4000]);
      expect(
        all([receipts]),
        contains('Les reçus annulés ne sont pas dans le total.'),
      );
      expect(named(receipts, 15), [
        [
          15,
          '0001/2026',
          'Fondation X',
          'Diffusion de spots',
          4000,
          '',
          'Actif',
        ],
        [
          15,
          '0002/2026',
          'Fondation X',
          'Diffusion de spots',
          '',
          5000,
          'Annulé',
        ],
      ]);
      expect(all(sheets), isNot(contains('CDF')));
      expect(all(sheets), isNot(contains('incomplet')));
    });

    test('additionner une colonne donne le total écrit au-dessus', () {
      final [invoices, receipts] = paperSheets(
        papers(
          [
            doc(id: 'a'),
            doc(id: 'b', status: DocStatus.cancelled),
            doc(id: 'c', currency: cdf, status: DocStatus.cancelled),
          ],
          payments: [
            pay(docId: 'a', amountCents: 4000),
            pay(id: 'p2', docId: 'b', amountCents: 700),
          ],
          receipts: [
            receipt(id: 'r1', amountCents: 4000),
            receipt(id: 'r2', cancelled: true),
          ],
        ),
      );
      int sum(Sheet s, String title) {
        final at = named(s, 'Date').single.indexOf(title);
        return [
          for (final r in named(s, 15)) ?(r[at] is int ? r[at] as int : null),
        ].fold(0, (a, b) => a + b);
      }

      expect(sum(invoices, 'Total USD'), 10000);
      expect(sum(invoices, 'Payé USD'), 4000);
      expect(sum(invoices, 'Reste USD'), 6000);
      expect(sum(invoices, 'Total CDF'), 0);
      expect(sum(invoices, 'Total annulé USD'), 10000);
      expect(sum(invoices, 'Payé annulé USD'), 700);
      expect(sum(receipts, 'Montant USD'), 4000);
      expect(sum(receipts, 'Montant annulé USD'), 5000);
    });

    test('heure de lecture près du haut, après la phrase « incomplet »', () {
      for (final partial in [false, true]) {
        for (final s in [
          ...cashSheets([
            buildBookReport(book(), const [], december, partial: partial),
          ]),
          ...paperSheets(papers(const [], partial: partial)),
        ]) {
          final top = [for (final r in values(s).take(6)) ?r.firstOrNull];
          expect(top, contains('Lu le 26/12/2026 à 09:05'));
          expect('${top.first}'.startsWith('Rapport incomplet'), partial);
        }
      }
    });

    test('paiement dans une autre devise et trop-perçu : dits', () {
      final other = all(
        paperSheets(
          papers(
            [doc(id: 'a')],
            payments: [pay(docId: 'a', creditCurrency: cdf)],
          ),
        ),
      );
      expect(
        other,
        contains(
          '1 facture à vérifier est comptée pour tout son reste : un paiement '
          "n'y est pas imputé.",
        ),
      );
      expect(other, contains('À vérifier'));
      expect(
        all(paperSheets(papers([doc()], payments: [pay(amountCents: 15000)]))),
        contains('« Payé » comprend un trop-perçu'),
      );
    });

    test('chaque devise dans ses colonnes', () {
      final [invoices, receipts] = paperSheets(
        papers(
          [doc(id: 'a'), doc(id: 'b', currency: cdf)],
          receipts: [
            receipt(id: 'r1'),
            receipt(id: 'r2', currency: cdf),
          ],
        ),
      );
      expect(named(invoices, 15).map((r) => r.sublist(3, 9)), [
        [10000, 0, 10000, '', '', ''],
        ['', '', '', 10000, 0, 10000],
      ]);
      expect(named(receipts, 15).map((r) => r.sublist(4, 6)), [
        [5000, ''],
        ['', 5000],
      ]);
    });

    test('vide : « aucune » seulement si c\'est confirmé', () {
      final sure = all(paperSheets(papers(const [])));
      expect(sure, contains('Aucune facture sur cette période.'));
      expect(sure, contains('Aucun reçu sur cette période.'));
      final unsure = paperSheets(papers(const [], partial: true));
      for (final s in unsure) {
        expect(values(s).first, [incomplete]);
      }
      expect(all(unsure), contains('des factures peuvent manquer'));
      expect(all(unsure), contains('des reçus peuvent manquer'));
      expect(all(unsure).toLowerCase(), isNot(contains('aucun')));
    });
  });

  // À ouvrir dans un vrai tableur.
  test('échantillons dans build/', () {
    Directory('build').createSync();
    final cash = cashSheets([
      buildBookReport(
        book(name: 'Caisse / Banque [1]', usdCents: 57450, cdfCents: 5600000),
        [
          ...month,
          for (final (i, t) in [
            '=1+1',
            '+1+1',
            '-1+1',
            '@SUM(A1)',
            '\t=1+1',
            '\r=1+1',
            ' Fête 🎉 & <b> "x";y',
          ].indexed)
            op(t, OpKind.sortie, 105, dayOfMonth: 12 + i),
          op('Doublon', OpKind.sortie, 100, status: OpStatus.deleted),
        ],
        december,
        partial: true,
      ),
      buildBookReport(book(name: 'caisse Banque 1', usdCents: 2500), [
        op('De la caisse', OpKind.entree, 2500, transferId: 't2'),
      ], december),
    ]);
    File('build/sample_rapport.xlsx').writeAsBytesSync(buildXlsx(cash));
    File('build/sample_rapport.csv')
        .writeAsBytesSync(buildCsv([for (final s in cash) ...s.rows]));
    File('build/sample_rapport_factures.xlsx').writeAsBytesSync(
      buildXlsx(
        paperSheets(
          papers(
            [
              doc(id: 'a', clientName: 'ONG Exemple'),
              doc(id: 'b', status: DocStatus.cancelled),
            ],
            payments: [pay(docId: 'a', amountCents: 4000)],
            receipts: [receipt()],
          ),
        ),
      ),
    );
  });
}
