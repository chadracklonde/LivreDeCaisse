import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:livre_de_caisse/domain/doc_settings.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/organization.dart';
import 'package:livre_de_caisse/pdf/fonts.dart';
import 'package:livre_de_caisse/pdf/invoice_pdf.dart';
import 'package:livre_de_caisse/pdf/letterhead.dart';

import '../domain/doc_fixtures.dart';

final org = Organization(
  legalName: 'Radio Télé Communautaire Maniema Libertés « RTC-MALI » asbl',
  country: 'République Démocratique du Congo',
  province: 'Maniema',
  city: 'Kindu',
  frequency: '105.1 MHz',
  address: 'MALI ONGDH\nN° 7, Av. Okenge\nCommune de Kasuku\nKINDU/MANIEMA',
  phones: const ['+243 814479335', '852881888', '975979689'],
  emails: const ['rtcmali@yahoo.fr', 'radio@maniemalibertes.org'],
  website: 'www.maniemalibertes.org',
  signatories: const [
    Signatory(name: 'Symphorien Bakari', title: 'Assistant Financier'),
    Signatory(name: 'Chadrack Tambwe Londe', title: 'Directeur de la Radio'),
  ],
);

/// Image de test : un ovale (cachet) ou un trait (signature), fond transparent.
Uint8List ink({required bool oval}) {
  final m = img.Image(width: 300, height: 170, numChannels: 4);
  final c = img.ColorRgba8(40, 60, 200, 255);
  if (oval) {
    for (var r = 0; r < 4; r++) {
      img.drawCircle(m, x: 150, y: 85, radius: 80 - r, color: c);
    }
  } else {
    img.drawLine(m, x1: 5, y1: 150, x2: 290, y2: 20, color: c, thickness: 4);
    img.drawLine(m, x1: 5, y1: 60, x2: 290, y2: 100, color: c, thickness: 4);
  }
  return img.encodePng(m);
}

final branding = Branding(
  stamp: ink(oval: true),
  signatures: [ink(oval: false), ink(oval: false)],
);

Future<Uint8List> build(
  Document d, {
  Organization? o,
  Branding b = const Branding(),
  DocSettings settings = DocSettings.defaults,
  bool draft = false,
  bool embedSeals = true,
}) => buildInvoicePdf(
  doc: d,
  org: o ?? org,
  branding: b,
  settings: settings,
  draft: draft,
  embedSeals: embedSeals,
);

void expectPdf(Uint8List b) => expect(String.fromCharCodes(b.take(4)), '%PDF');

int pageCount(Uint8List b) =>
    RegExp(r'/Type\s*/Page(?![a-zA-Z])')
        .allMatches(String.fromCharCodes(b))
        .length;

final bool hasPdftotext = () {
  try {
    return Process.runSync('pdftotext', ['-v']).exitCode == 0;
  } on ProcessException {
    return false;
  }
}();
final Object skipText = hasPdftotext ? false : 'pdftotext absent';

/// Texte de chaque page, espaces normalisés.
List<String> pageTexts(Uint8List b, {String mode = '-layout'}) {
  final dir = Directory.systemTemp.createTempSync('ldc_pdf');
  try {
    final f = File('${dir.path}/a.pdf')..writeAsBytesSync(b);
    final r = Process.runSync('pdftotext', [
      mode,
      '-enc',
      'UTF-8',
      f.path,
      '${f.path}.txt',
    ]);
    expect(r.exitCode, 0);
    final pages = File('${f.path}.txt').readAsStringSync().split('\f')
      ..removeLast();
    return [for (final p in pages) p.replaceAll(RegExp(r'\s+'), ' ')];
  } finally {
    dir.deleteSync(recursive: true);
  }
}

Document modelInvoice() => doc(
  number: '145/DR-RTCMALI/2026',
  dateMs: day(2026, 12, 28),
  clientName: 'WCS/PNKB',
  lines: [
    line(
      6000,
      300,
      "Diffusion du segment radio d'éducation environnementale pour le mois "
      'de décembre 2026',
    ),
  ],
);

Document bigDoc(DocType type, {int n = 100}) => doc(
  type: type,
  number: '0012/PF/2026',
  clientName: 'Œuvre « Santé pour tous »',
  lines: [
    for (var i = 1; i <= n; i++)
      line(
        250,
        125050,
        i % 7 == 0
            ? 'Ligne $i : diffusion d’un message de sensibilisation, matin, '
                  'midi et soir, y compris les jours fériés'
            : 'Ligne $i : spot',
      ),
  ],
  discountCents: 5000,
  depositCents: 10000,
  footnote: 'Payable à la caisse de la radio.',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('loadPdfFonts ne charge les polices qu’une fois', () async {
    expect(identical(await loadPdfFonts(), await loadPdfFonts()), isTrue);
  });

  test('les polices ont tous les signes du français', () async {
    final f = await loadPdfFonts();
    for (final face in [f.regular, f.bold, f.italic, f.boldItalic]) {
      for (final r in 'éèêëàâçôöîïùûüœæÉÈÀÇŒ«»—–…’°|'.runes) {
        expect(face.supports(r), isTrue, reason: String.fromCharCode(r));
      }
    }
  });

  group('wrapText', () {
    test('coupe aux mots et ne perd rien', () async {
      final f = (await loadPdfFonts()).regular;
      const text = 'un deux trois quatre cinq six sept huit neuf dix';
      final out = wrapText(text, f, 10, 60);
      expect(out.length, greaterThan(2));
      expect(out.join(' '), text);
      expect(out.every((l) => f.width(l, 10) <= 60), isTrue);
    });

    test(
      'coupe un mot plus large que la colonne, sans casser un émoji',
      () async {
        final f = (await loadPdfFonts()).regular;
        final text = '${'W' * 40}😀${'W' * 40}';
        final out = wrapText(text, f, 10, 60);
        expect(out.join(), text);
        expect(
          out.every((l) => l.runes.every((r) => r < 0xD800 || r > 0xDFFF)),
          isTrue,
        );
      },
    );
  });

  test('montants et quantités', () {
    String m(int c, [Currency cur = Currency.usd]) =>
        pdfMoney(c, cur).replaceAll('\u00A0', ' ');
    expect(m(18000), '180 USD');
    expect(m(125050), '1 250,50 USD');
    expect(m(-5000), '-50 USD');
    expect(m(280000000, Currency.cdf), '2 800 000 CDF');
    expect(m(100000000000), '1 000 000 000 USD');
    expect(pdfQuantity(6000, ''), '60');
    expect(pdfQuantity(250, 'm'), '2,5 m');
    expect(pdfQuantity(205, ''), '2,05');
  });

  group('buildInvoicePdf', () {
    test('facture d’une ligne : une page', () async {
      final b = await build(modelInvoice());
      expectPdf(b);
      expect(pageCount(b), 1);
    });

    test('100 lignes : plusieurs pages', () async {
      final b = await build(bigDoc(DocType.invoice));
      expectPdf(b);
      expect(pageCount(b), greaterThan(1));
    });

    test('désignations de 300 caractères', () async {
      for (final s in ['W' * 300, 'mot ' * 75, '${'a\n' * 149}bc']) {
        expect(s.length, 300);
        final b = await build(doc(lines: [line(100, 100, s)]));
        expectPdf(b);
        expect(pageCount(b), 1);
      }
    });

    test('pro forma', () async {
      expectPdf(await build(bigDoc(DocType.proforma, n: 2)));
    });

    test('un devis est refusé', () {
      expect(() => build(doc(type: DocType.quote)), throwsArgumentError);
    });

    test('logo du profil, logo illisible et profil presque vide', () async {
      expectPdf(await build(doc(), b: Branding(logo: ink(oval: true))));
      final bad = Uint8List.fromList([1, 2, 3]);
      expectPdf(
        await build(
          doc(),
          b: Branding(logo: bad, stamp: bad, signatures: [bad]),
        ),
      );
      expectPdf(await build(doc(), o: Organization.initial()));
    });

    test('un signe absent des polices ne bloque pas le PDF', () async {
      expectPdf(await build(doc(clientName: 'Client 😀 مرحبا')));
    });

    test('embedSeals: false retire cachet et signatures', () async {
      final d = modelInvoice();
      final withSeals = await build(d, b: branding);
      final without = await build(d, b: branding, embedSeals: false);
      final none = await build(d);
      expect(without.length, lessThan(withSeals.length));
      expect(without.length, closeTo(none.length, 50));
    });

    test('brouillon : ni cachet ni signatures', () async {
      final d = modelInvoice();
      final draft = await build(d, b: branding, draft: true);
      final draftNoSeals = await build(d, draft: true);
      expectPdf(draft);
      expect(draft.length, closeTo(draftNoSeals.length, 50));
    });

    test('le trait de clôture suit le réglage', () async {
      final d = modelInvoice();
      const off = DocSettings(
        showWordsDefault: true,
        strikeEmptyRows: false,
        signOffLabel: 'POUR LA RADIO MALI',
      );
      expect(
        (await build(d, settings: off)).length,
        lessThan((await build(d)).length),
      );
    });
  });

  group('nombre de pages (sans pdftotext)', () {
    test('de 8 à 40 lignes : le nombre de pages ne diminue jamais', () async {
      var previous = 0;
      for (var n = 8; n <= 40; n++) {
        final b = await build(bigDoc(DocType.proforma, n: n));
        final pages = pageCount(b);
        expect(pages, greaterThanOrEqualTo(previous), reason: 'n=$n');
        // Le total et les signatures tiennent sur la dernière page : au plus
        // une page de plus que n lignes ne remplissent.
        expect(pages, lessThanOrEqualTo(1 + n ~/ 8), reason: 'n=$n');
        previous = pages;
      }
      expect(previous, greaterThan(1));
    });

    test('8 lignes : une page ; 100 lignes : au moins quatre', () async {
      expect(pageCount(await build(bigDoc(DocType.proforma, n: 8))), 1);
      expect(
        pageCount(await build(bigDoc(DocType.proforma))),
        greaterThanOrEqualTo(4),
      );
    });
  });

  group('signatures : chacune contre son signataire', () {
    final hasPdftoppm = () {
      try {
        return Process.runSync('pdftoppm', ['-v']).exitCode == 0;
      } on ProcessException {
        return false;
      }
    }();

    /// Pixels bleus de l'encre de test dans la moitié basse de la page, à
    /// gauche (premier signataire) et à droite (second).
    ({int left, int right}) blueSides(Uint8List pdf) {
      final dir = Directory.systemTemp.createTempSync('ldc_png');
      try {
        File('${dir.path}/a.pdf').writeAsBytesSync(pdf);
        final r = Process.runSync('pdftoppm', [
          '-r',
          '50',
          '-png',
          '-singlefile',
          '${dir.path}/a.pdf',
          '${dir.path}/a',
        ]);
        expect(r.exitCode, 0);
        final page = img.decodePng(
          File('${dir.path}/a.png').readAsBytesSync(),
        )!;
        final k = 50 / 72;
        var left = 0, right = 0;
        for (var y = (450 * k).round(); y < page.height; y++) {
          for (var x = 0; x < page.width; x++) {
            final p = page.getPixel(x, y);
            if (p.b > 150 && p.r < 100 && p.g < 120) {
              if (x < 270 * k) left++;
              if (x > 300 * k) right++;
            }
          }
        }
        return (left: left, right: right);
      } finally {
        dir.deleteSync(recursive: true);
      }
    }

    test(
      'seule la seconde signature : à droite, contre le second signataire',
      () async {
        final sig = ink(oval: false);
        final only2 = blueSides(
          await build(modelInvoice(), b: Branding(signatures: [null, sig])),
        );
        expect(only2.left, 0);
        expect(only2.right, greaterThan(20));
        final only1 = blueSides(
          await build(modelInvoice(), b: Branding(signatures: [sig])),
        );
        expect(only1.left, greaterThan(20));
        expect(only1.right, 0);
        final both = blueSides(
          await build(modelInvoice(), b: Branding(signatures: [sig, sig])),
        );
        expect(both.left, greaterThan(20));
        expect(both.right, greaterThan(20));
      },
      skip: hasPdftoppm ? false : 'pdftoppm absent',
    );

    test('une signature absente ou illisible ne bloque pas le PDF', () async {
      final bad = Uint8List.fromList([1, 2, 3]);
      expectPdf(
        await build(modelInvoice(), b: Branding(signatures: [null, bad])),
      );
    });
  });

  group('marques en travers de la page', () {
    test('annulé : « ANNULÉE », jamais brouillon ; devis : « ANNULÉ »', () {
      for (final draft in [false, true]) {
        expect(
          watermarkLabels(doc(status: DocStatus.cancelled), draft: draft),
          ['ANNULÉE'],
        );
        expect(
          watermarkLabels(
            doc(type: DocType.proforma, status: DocStatus.cancelled),
            draft: draft,
          ),
          ['ANNULÉE'],
        );
        expect(
          watermarkLabels(
            doc(type: DocType.quote, status: DocStatus.cancelled),
            draft: draft,
          ),
          ['ANNULÉ'],
        );
        expect(
          isDraftPdf(doc(status: DocStatus.cancelled), draft: draft),
          isFalse,
        );
      }
    });

    test('brouillon demandé : « BROUILLON » ; sinon aucune marque', () {
      expect(watermarkLabels(doc(), draft: true), ['BROUILLON']);
      expect(watermarkLabels(doc(), draft: false), isEmpty);
      expect(
        watermarkLabels(doc(status: DocStatus.paid), draft: false),
        isEmpty,
      );
      expect(isDraftPdf(doc(), draft: true), isTrue);
      expect(isDraftPdf(doc(), draft: false), isFalse);
    });

    test(
      'annulé : cachet et signatures restent, au contraire du brouillon',
      () async {
        final d = modelInvoice().copyWith(status: DocStatus.cancelled);
        final cancelled = await build(d, b: branding, draft: true);
        final plain = await build(modelInvoice(), b: branding);
        final draft = await build(modelInvoice(), b: branding, draft: true);
        expect(cancelled.length, greaterThan(draft.length));
        expect(cancelled.length, closeTo(plain.length, 3000));
      },
    );
  });

  group('texte du PDF', skip: skipText, () {
    test('facture du modèle', () async {
      final t = pageTexts(await build(modelInvoice(), b: branding)).single;
      for (final s in [
        'RÉPUBLIQUE DÉMOCRATIQUE DU CONGO',
        'PROVINCE DU MANIEMA',
        'KINDU/MANIEMA',
        'RADIO TÉLÉ COMMUNAUTAIRE MANIEMA LIBERTÉS',
        '« RTC-MALI »',
        'Fréquence : 105.1 MHz',
        'Kindu, le 28/12/2026',
        'Facture N° 145/DR-RTCMALI/2026',
        'Organisation, Monsieur, Madame : WCS/PNKB',
        '3 USD',
        'Total 180 USD',
        'Arrêtée la présente facture à la somme de cent quatre-vingts '
            'dollars américains.',
        'POUR LA RADIO MALI',
        'Symphorien Bakari',
        'Directeur de la Radio',
        'Siège : MALI ONGDH',
        'Contact :',
        'rtcmali@yahoo.fr',
        'www.maniemalibertes.org',
      ]) {
        expect(t, contains(s));
      }
      expect(t, contains('Page 1/1'));
      expect(t, isNot(contains('BROUILLON')));
    });

    test('noms des signataires gardés sans les cachets', () async {
      final t = pageTexts(
        await build(modelInvoice(), b: branding, embedSeals: false),
      ).single;
      expect(t, contains('Chadrack Tambwe Londe'));
      expect(t, contains('Assistant Financier'));
    });

    test('brouillon marqué sur chaque page', () async {
      final pages = pageTexts(
        await build(bigDoc(DocType.invoice), draft: true),
        mode: '-raw',
      );
      // Filigrane tourné : pdftotext en sépare les lettres.
      for (final p in pages) {
        expect(p.replaceAll(' ', ''), contains('BROUILLON'));
      }
    });

    test('annulé : « ANNULÉE » sur chaque page, pas sinon', () async {
      final cancelled = bigDoc(DocType.invoice)
          .copyWith(status: DocStatus.cancelled);
      final pages = pageTexts(await build(cancelled), mode: '-raw');
      expect(pages.length, greaterThan(1));
      for (final p in pages) {
        expect(p.replaceAll(' ', ''), contains('ANNULÉE'));
        expect(p, isNot(contains('BROUILLON')));
      }
      final sent = pageTexts(
        await build(bigDoc(DocType.invoice)),
        mode: '-raw',
      );
      for (final p in sent) {
        expect(p.replaceAll(' ', ''), isNot(contains('ANNULÉE')));
      }
      // Annulé et demandé en brouillon : « ANNULÉE » seul.
      final both = pageTexts(
        await build(
          modelInvoice().copyWith(status: DocStatus.cancelled),
          draft: true,
        ),
        mode: '-raw',
      ).single.replaceAll(' ', '');
      expect(both, contains('ANNULÉE'));
      expect(both, isNot(contains('BROUILLON')));
    });

    test('100 lignes : titres répétés, total jamais seul', () async {
      for (final n in [for (var i = 8; i <= 40; i++) i, 100]) {
        final pages = pageTexts(await build(bigDoc(DocType.proforma, n: n)));
        for (final (i, p) in pages.indexed) {
          final last = i == pages.length - 1;
          expect(p, contains('Qté Désignation P.U P.T'), reason: 'n=$n');
          expect(p, contains(RegExp(r'Ligne \d+')), reason: 'n=$n p=$i');
          expect(p.contains('Reste à payer'), last);
          expect(p.contains('POUR LA RADIO MALI'), last);
          expect(p.contains('Siège :'), last);
          expect(p.contains('Facture pro forma N° 0012/PF/2026'), i == 0);
          expect(p, contains('Page ${i + 1}/${pages.length}'));
        }
        final all = pages.join(' ');
        for (var i = 1; i <= n; i++) {
          expect(RegExp('Ligne $i :').allMatches(all).length, 1);
        }
      }
    });

    test('remise et acompte', () async {
      final t = pageTexts(await build(bigDoc(DocType.invoice, n: 1))).single;
      // 2,5 × 1 250,50 = 3 126,25.
      expect(t, contains('2,5'));
      expect(t, contains('Sous-total 3 126,25 USD'));
      expect(t, contains('Remise -50 USD'));
      expect(t, contains('Total 3 076,25 USD'));
      expect(t, contains('Acompte versé -100 USD'));
      expect(t, contains('Reste à payer 2 976,25 USD'));
      expect(t, contains('Payable à la caisse de la radio.'));
    });
  });

  // Pour la comparaison à l'œil avec assets/source/modele_facture.pdf :
  //   pdftoppm -png -r 80 build/sample_facture.pdf /tmp/facture
  test('échantillons dans build/', () async {
    Directory('build').createSync();
    Future<void> save(String name, Future<Uint8List> b) async =>
        File('build/$name.pdf').writeAsBytesSync(await b);
    await save('sample_facture', build(modelInvoice(), b: branding));
    await save(
      'sample_proforma',
      build(bigDoc(DocType.proforma, n: 45), b: branding),
    );
    await save(
      'sample_brouillon',
      build(bigDoc(DocType.invoice, n: 6), b: branding, draft: true),
    );
  });
}
