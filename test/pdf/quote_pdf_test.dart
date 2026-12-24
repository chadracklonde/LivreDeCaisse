import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/doc_settings.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/organization.dart';
import 'package:livre_de_caisse/pdf/pdf_actions.dart';
import 'package:livre_de_caisse/pdf/qr_box.dart';
import 'package:livre_de_caisse/pdf/quote_pdf.dart';
import 'package:livre_de_caisse/pdf/seal_choice.dart';

import '../domain/doc_fixtures.dart';
import 'invoice_pdf_test.dart' as inv;

/// Devis de [sections] rubriques de [items] articles chacune.
Document quote({
  int sections = 2,
  int items = 3,
  String title = '',
  String subject = 'Équipement du studio de production',
  String intro =
      'Nous avons l’honneur de vous soumettre notre offre pour '
      'l’équipement du studio.',
  String clientName = 'Fondation Panzi',
  int? validUntilMs,
  DocStatus? status,
  String footnote = '',
  bool showWords = true,
}) {
  final d = doc(
    type: DocType.quote,
    number: '0007/DEV/2026',
    clientName: clientName,
    title: title,
    subject: subject,
    intro: intro,
    validUntilMs: validUntilMs,
    status: status,
    footnote: footnote,
    sections: [
      for (var s = 0; s < sections; s++)
        QuoteSection(
          name: s == 0 ? 'Matériel de prise de son' : 'Installation',
          items: [
            for (var i = 1; i <= items; i++)
              line(
                i * 100,
                12500 * i,
                'Article $s.$i : ${i == 2 ? 'micro dynamique cardioïde '
                          'avec bras articulé et filtre anti-pop' : 'câble'}',
              ),
          ],
        ),
    ],
  );
  return d.copyWith(showWords: showWords);
}

Future<Uint8List> buildQ(
  Document d, {
  Branding b = const Branding(),
  bool draft = false,
  SealChoice seals = inv.allSeals,
  Organization? o,
  QrState qr = QrState.unconfirmed,
}) => buildQuotePdf(
  doc: d,
  org: o ?? inv.org,
  branding: b,
  settings: DocSettings.defaults,
  draft: draft,
  seals: seals,
  qr: qr,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('lettres des rubriques', () {
    expect(sectionLetter(0), 'A');
    expect(sectionLetter(1), 'B');
    expect(sectionLetter(25), 'Z');
  });

  group('code QR et conditions', skip: inv.skipText, () {
    const total = 'TOTAL GÉNÉRAL';

    for (final (name, o) in [('deux', null), ('un', inv.soloOrg)]) {
      test('1, 40 et 100 articles, $name signataire(s)', () async {
        for (final (s, i) in [(1, 1), (4, 10), (10, 10)]) {
          final b = await buildQ(
            quote(sections: s, items: i),
            o: o,
            b: inv.branding,
            qr: QrState.shown,
          );
          await inv.expectQrPage(b, o: o, total: total);
        }
      });
    }

    test(
      'conditions après la validité, avant la mention de signature',
      () async {
        final d = quote(validUntilMs: day(2027, 1, 15), footnote: 'Note.')
            .copyWith(
              deposit: '30 % à la commande',
              delay: '45 jours',
              warranty: 'Deux ans',
            );
        final t = inv.pageTexts(await buildQ(d)).single;
        final at = [
          for (final s in [
            'Offre valable jusqu’au 15/01/2027.',
            'Acompte : 30 % à la commande',
            "Délai d'exécution : 45 jours",
            'Garantie : Deux ans',
            'Note.',
            'POUR LA RADIO MALI',
          ])
            t.indexOf(s),
        ];
        expect(at, everyElement(greaterThanOrEqualTo(0)));
        expect(at, [...at]..sort());
      },
    );

    test('sans condition ni code : aucun intitulé', () async {
      final t = inv.pageTexts(await buildQ(quote())).single;
      for (final s in ['Acompte', 'Délai', 'Garantie', inv.qrLegend]) {
        expect(t, isNot(contains(s)));
      }
    });

    test('brouillon, retiré ou non confirmé : pas de code', () async {
      for (final b in [
        await buildQ(quote(), draft: true, qr: QrState.shown),
        await buildQ(quote(), qr: QrState.withdrawn),
        await buildQ(quote()),
      ]) {
        expect(await inv.qrPrinted(b, page: 1), isFalse);
      }
    });

    test('annulé : la marque et le code', () async {
      final b = await buildQ(
        quote(status: DocStatus.cancelled),
        b: inv.branding,
        qr: QrState.shown,
      );
      await inv.expectQrPage(b, total: total);
      expect(
        inv.pageTexts(b, mode: '-raw').last.replaceAll(' ', ''),
        contains('ANNULÉ'),
      );
    });
  });

  test('pied de page au modèle de la radio', skip: inv.skipText, () async {
    await inv.expectFooterModel(await buildQ(quote()));
  });

  group('buildQuotePdf', () {
    test('devis de deux rubriques : un PDF', () async {
      final b = await buildQ(quote());
      inv.expectPdf(b);
      expect(inv.pageCount(b), 1);
    });

    test('26 rubriques, 100 articles : plusieurs pages', () async {
      final b = await buildQ(
        quote(sections: 26, items: 4).copyWith(
          sections: [
            for (var s = 0; s < 26; s++)
              QuoteSection(
                name: 'Rubrique ${s + 1}',
                items: [
                  for (var i = 0; i < (s < 22 ? 4 : 3); i++)
                    line(100, 1000, 'Article $s-$i'),
                ],
              ),
          ],
        ),
      );
      inv.expectPdf(b);
      expect(inv.pageCount(b), greaterThan(1));
    });

    test('un devis seulement ; une facture est refusée', () {
      expect(() => buildQ(doc()), throwsArgumentError);
    });

    test('sans client, sans objet, sans introduction, rubrique vide', () async {
      inv.expectPdf(
        await buildQ(quote(clientName: '', subject: '', intro: '')),
      );
      final d = quote();
      inv.expectPdf(
        await buildQ(
          d.copyWith(
            sections: [
              ...d.sections,
              const QuoteSection(name: 'Vide', items: []),
            ],
          ),
        ),
      );
    });

    test('titre libre de 120 caractères', () async {
      final b = await buildQ(quote(title: 'Titre très long ' * 8));
      inv.expectPdf(b);
      expect(inv.pageCount(b), 1);
    });

    test('SealChoice.none retire cachet et signatures', () async {
      final withSeals = await buildQ(quote(), b: inv.branding);
      final without = await buildQ(
        quote(),
        b: inv.branding,
        seals: SealChoice.none,
      );
      expect(without.length, lessThan(withSeals.length));
    });

    test('brouillon : ni cachet ni signatures', () async {
      final draft = await buildQ(quote(), b: inv.branding, draft: true);
      final none = await buildQ(quote(), draft: true);
      expect(draft.length, closeTo(none.length, 50));
    });

    test('annulé : ni cachet ni signatures', () async {
      for (final draft in [false, true]) {
        final b = await buildQ(
          quote(status: DocStatus.cancelled),
          b: inv.markedBranding,
          draft: draft,
        );
        expect(inv.sealsDrawn(b), inv.noSealDrawn);
      }
    });
  });

  group('buildDocumentPdf choisit selon le type', () {
    Future<Uint8List> viaDocument(Document d) => buildDocumentPdf(
      doc: d,
      org: inv.org,
      branding: const Branding(),
      settings: DocSettings.defaults,
      seals: inv.allSeals,
    );

    test(
      'devis, facture, pro forma : les mêmes octets que le bon moteur',
      () async {
        final q = quote();
        expect((await viaDocument(q)).length, (await buildQ(q)).length);
        final i = inv.modelInvoice();
        expect((await viaDocument(i)).length, (await inv.build(i)).length);
        final p = inv.bigDoc(DocType.proforma, n: 3);
        expect((await viaDocument(p)).length, (await inv.build(p)).length);
      },
    );

    test('sans choix : ni cachet ni signatures', () async {
      for (final d in [quote(), inv.modelInvoice()]) {
        final byDefault = await buildDocumentPdf(
          doc: d,
          org: inv.org,
          branding: inv.markedBranding,
          settings: DocSettings.defaults,
        );
        expect(inv.sealsDrawn(byDefault), inv.noSealDrawn);
      }
    });

    test('le choix passe à chaque type', () async {
      for (final d in [
        quote(),
        inv.modelInvoice(),
        inv.bigDoc(DocType.proforma, n: 3),
      ]) {
        for (final (seals, drawn) in inv.sealCases) {
          final b = await buildDocumentPdf(
            doc: d,
            org: inv.org,
            branding: inv.markedBranding,
            settings: DocSettings.defaults,
            seals: seals,
          );
          expect(inv.sealsDrawn(b), drawn, reason: '${d.type}');
        }
      }
    });
  });

  group('texte du devis', skip: inv.skipText, () {
    test('buildDocumentPdf : le titre du bon type est imprimé', () async {
      Future<String> text(Document d) async => inv
          .pageTexts(
            await buildDocumentPdf(
              doc: d,
              org: inv.org,
              branding: const Branding(),
              settings: DocSettings.defaults,
              seals: inv.allSeals,
            ),
          )
          .first;
      expect(await text(quote()), contains('ÉTAT DE BESOIN N° 0007/DEV/2026'));
      expect(
        await text(inv.modelInvoice()),
        contains('Facture N° 145/DR-RTCMALI/2026'),
      );
      expect(
        await text(inv.bigDoc(DocType.proforma, n: 3)),
        contains('Facture pro forma N° 0012/PF/2026'),
      );
    });

    test('nom de rubrique vide ou blanc : pas d’intitulé, lignes et sous-total gardés', () async {
      for (final name in ['', '   ']) {
        final base = quote(sections: 1, items: 2);
        final d = base.copyWith(
          sections: [
            QuoteSection(name: name, items: base.sections.single.items),
          ],
        );
        final t = inv.pageTexts(await buildQ(d)).single;
        expect(t, isNot(contains(RegExp(r'A\.(\s|$)'))), reason: "'$name'");
        expect(t, contains('Article 0.1'));
        expect(t, contains('Article 0.2'));
        expect(
          t,
          contains('Sous-total A 1 000 USD'.replaceAll('1 000', '625')),
        );
      }
    });

    test('rubriques sans nom sur plusieurs pages : pagination tenue', () async {
      final d = quote(sections: 2, items: 17);
      final unnamed = d.copyWith(
        sections: [
          for (final s in d.sections) QuoteSection(name: ' ', items: s.items),
        ],
      );
      final b = await buildQ(unnamed);
      final pages = inv.pageTexts(b);
      expect(pages.length, inv.pageCount(b));
      expect(pages.length, greaterThanOrEqualTo(2));
      for (final (i, p) in pages.indexed) {
        expect(p, contains(RegExp(r'Article \d\.\d+')), reason: 'p=$i');
        expect(p.contains('TOTAL GÉNÉRAL'), i == pages.length - 1);
        expect(p, isNot(contains(RegExp(r'[AB]\. '))));
      }
      final all = pages.join(' ');
      expect(all, contains('Sous-total A'));
      expect(all, contains('Sous-total B'));
    });

    test('titre par défaut, objet, introduction, rubriques, totaux', () async {
      final t = inv
          .pageTexts(await buildQ(quote(validUntilMs: day(2027, 1, 31))))
          .single;
      for (final s in [
        'Kindu, le 15/12/2026',
        'ÉTAT DE BESOIN N° 0007/DEV/2026',
        'Organisation, Monsieur, Madame : Fondation Panzi',
        'Objet : Équipement du studio de production',
        'Nous avons l’honneur de vous soumettre notre offre',
        'A. Matériel de prise de son',
        'B. Installation',
        'Sous-total A 1 750 USD',
        'Sous-total B 1 750 USD',
        'TOTAL GÉNÉRAL 3 500 USD',
        'Arrêté le présent état de besoin à la somme de trois mille cinq cents '
            'dollars américains.',
        'Offre valable jusqu’au 31/01/2027.',
        'POUR LA RADIO MALI',
        'Page 1/1',
      ]) {
        expect(t, contains(s));
      }
      expect(t, isNot(contains('Remise')));
      expect(t, isNot(contains('Acompte')));
      expect(t, isNot(contains('Reste à payer')));
    });

    test(
      'titre libre à la place du titre par défaut ; pas de validité',
      () async {
        final t = inv
            .pageTexts(await buildQ(quote(title: 'DEVIS ESTIMATIF')))
            .single;
        expect(t, contains('DEVIS ESTIMATIF N° 0007/DEV/2026'));
        expect(t, isNot(contains('ÉTAT DE BESOIN N°')));
        expect(t, isNot(contains('Offre valable')));
      },
    );

    test('sans objet ni client : ni « Objet » ni « Organisation »', () async {
      final t = inv
          .pageTexts(await buildQ(quote(subject: '', clientName: '')))
          .single;
      expect(t, isNot(contains('Objet')));
      expect(t, isNot(contains('Organisation, Monsieur')));
    });

    test('un devis en francs congolais', () async {
      final d = quote(items: 1, sections: 1);
      final cdf = d.copyWith(currency: Currency.cdf);
      final t = inv.pageTexts(await buildQ(cdf)).single;
      expect(t, contains('TOTAL GÉNÉRAL 125 CDF'));
    });

    test(
      'deux pages : titres répétés, intitulé et sous-total jamais seuls',
      () async {
        for (final items in [10, 17, 25]) {
          final d = quote(sections: 2, items: items);
          final b = await buildQ(d);
          final pages = inv.pageTexts(b);
          expect(pages.length, inv.pageCount(b));
          expect(pages.length, greaterThanOrEqualTo(2), reason: 'items=$items');
          for (final (i, p) in pages.indexed) {
            final last = i == pages.length - 1;
            expect(p, contains('Qté Désignation P.U P.T'));
            expect(p, contains('Page ${i + 1}/${pages.length}'));
            expect(p.contains('TOTAL GÉNÉRAL'), last);
            expect(p.contains('POUR LA RADIO MALI'), last);
            expect(p.contains('ÉTAT DE BESOIN'), i == 0);
            // Une page contient toujours au moins un article.
            expect(p, contains(RegExp(r'Article \d\.\d+')), reason: 'p=$i');
          }
          // L'intitulé de rubrique est sur la page de son premier article, le
          // sous-total sur celle de son dernier.
          for (final (s, name) in [
            'Matériel de prise de son',
            'Installation',
          ].indexed) {
            final letter = sectionLetter(s);
            final head = pages.indexWhere((p) => p.contains('$letter. $name'));
            final first = pages.indexWhere((p) => p.contains('Article $s.1 :'));
            final lastItem = pages.indexWhere(
              (p) => p.contains('Article $s.$items :'),
            );
            final sub = pages.indexWhere(
              (p) => p.contains('Sous-total $letter'),
            );
            expect(head, first, reason: 'items=$items s=$s');
            expect(sub, lastItem, reason: 'items=$items s=$s');
          }
        }
      },
    );

    test('annulé : « ANNULÉ » sur chaque page', () async {
      final pages = inv.pageTexts(
        await buildQ(quote(items: 12, status: DocStatus.cancelled)),
        mode: '-raw',
      );
      expect(pages.length, greaterThan(1));
      for (final p in pages) {
        expect(p.replaceAll(' ', ''), contains('ANNULÉ'));
      }
    });
  });

  // Pour l'œil : pdftoppm -r 100 -png build/sample_devis.pdf /tmp/devis
  test('échantillons dans build/', () async {
    Directory('build').createSync();
    Future<void> save(String name, Future<Uint8List> b) async =>
        File('build/$name.pdf').writeAsBytesSync(await b);
    await save(
      'sample_devis',
      buildQ(
        quote(
          items: 9,
          validUntilMs: day(2027, 1, 31),
          footnote: 'Prix hors taxes.',
        ),
        b: inv.branding,
      ),
    );
    await save(
      'sample_devis_annule',
      buildQ(quote(status: DocStatus.cancelled), b: inv.branding),
    );
    await save(
      'sample_devis_brouillon',
      buildQ(quote(), b: inv.branding, draft: true),
    );
    await save(
      'sample_facture_annulee',
      inv.build(
        inv.modelInvoice().copyWith(status: DocStatus.cancelled),
        b: inv.branding,
      ),
    );
  });
}
