import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/domain/amount_words.dart';
import 'package:livre_de_caisse/domain/document_math.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/organization.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/receipt.dart';
import 'package:livre_de_caisse/domain/verification.dart';
import 'package:livre_de_caisse/pdf/fonts.dart';
import 'package:livre_de_caisse/pdf/letterhead.dart';
import 'package:livre_de_caisse/pdf/qr_box.dart';
import 'package:livre_de_caisse/pdf/receipt_pdf.dart';
import 'package:livre_de_caisse/pdf/seal_choice.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../domain/doc_fixtures.dart';
import '../domain/receipt_fixtures.dart';
import 'invoice_pdf_test.dart'
    show
        allSeals,
        branding,
        expectFooterModel,
        expectPdf,
        ink,
        markedBranding,
        noSealDrawn,
        org,
        pageCount,
        pageTexts,
        placedTexts,
        sealsDrawn,
        skipText,
        solidBoxes;

const _provisional =
    'Reçu non confirmé par le serveur : à remplacer par le reçu définitif.';
const _id = 'Qm3xT7vLp0aZ9sKd2WfR-1';

Receipt model({
  bool cancelled = false,
  bool entry = false,
  String number = '0150/DR/RTC-MALI/2026',
  String payer = 'WCS / PKB',
  String purpose =
      "Diffusion du segment radio d'éducation environnementale pour le mois "
      "d'octobre 2026",
  int amountCents = 18000,
  Currency currency = Currency.usd,
  String? amountWords,
}) => receipt(
  id: _id,
  number: number,
  dateMs: day(2026, 12, 5),
  sourceDateMs: day(2026, 12, 4),
  payer: payer,
  purpose: purpose,
  amountCents: amountCents,
  currency: currency,
  amountWords: amountWords ?? amountWordsLine(amountCents, currency),
  cancelled: cancelled,
  entry: entry,
);

Receipt interim(Receipt r, {bool collected = false, bool created = false}) =>
    Receipt.fromMap(r.id, {
      ...r.toMap(),
      'collectedByName': 'Amina Sefu',
      'createdByName': 'Jean Œuvre',
      'collectedAsInterim': collected,
      'createdAsInterim': created,
    });

/// Les textes les plus longs que l'application permet, en signes ordinaires ou
/// tous très larges.
Receipt longest({bool wide = false, bool cancelled = false}) {
  String fill(String word, int n) =>
      wide ? 'W' * n : (word * n).substring(0, n - 1) + (n == 60 ? '6' : '.');
  return interim(
    model(
      number: fill('0150/DR/RTC-MALI/', maxNumberLength),
      payer: fill('Fondation Œuvre pour l’éducation ', maxPayerLength),
      purpose: fill('diffusion de spots à Kindu ', maxPurposeLength),
      amountWords: fill('neuf cent quatre-vingt-dix ', maxAmountWordsLength),
      amountCents: maxAmountCents,
      currency: Currency.cdf,
      cancelled: cancelled,
    ),
    collected: true,
    created: true,
  );
}

Future<Uint8List> build(
  Receipt r, {
  QrState qr = QrState.shown,
  Organization? o,
  Branding b = const Branding(),
  SealChoice seals = allSeals,
}) => buildReceiptPdf(
  receipt: r,
  org: o ?? org,
  branding: b,
  qr: qr,
  seals: seals,
);

Future<List<pw.Widget>> widgetsOf(
  Receipt r, {
  QrState qr = QrState.shown,
  Organization? o,
}) async => receiptLayout(
  receipt: r,
  org: o ?? org,
  fonts: await loadPdfFonts(),
  images: await loadPdfImages(const Branding(), seals: SealChoice.none),
  qr: qr,
).widgets;

/// Codes QR posés sur la page.
List<pw.BarcodeWidget> codesIn(List<pw.Widget> widgets) => [
  for (final w in widgets)
    if (w case pw.Positioned(child: final pw.BarcodeWidget code)) code,
];

int imagesIn(Uint8List b) =>
    RegExp(r'/Subtype\s*/Image').allMatches(String.fromCharCodes(b)).length;

Verification fiche({bool withdrawn = false}) => Verification.fromMap({
  ...receiptVerification('w', model().toMap(), signer: 'X'),
  'replacedBy': null,
  'withdrawn': withdrawn,
  'withdrawAuditId': withdrawn ? 'a1' : null,
});

final bool hasPdftoppm = () {
  try {
    return Process.runSync('pdftoppm', ['-v']).exitCode == 0;
  } on ProcessException {
    return false;
  }
}();
final Object skipImage = hasPdftoppm ? false : 'pdftoppm absent';

/// La page en image, à [dpi] points par pouce.
img.Image raster(Uint8List pdf, int dpi) {
  final dir = Directory.systemTemp.createTempSync('ldc_png');
  try {
    File('${dir.path}/a.pdf').writeAsBytesSync(pdf);
    final r = Process.runSync('pdftoppm', [
      '-r',
      '$dpi',
      '-png',
      '-singlefile',
      '${dir.path}/a.pdf',
      '${dir.path}/a',
    ]);
    expect(r.exitCode, 0);
    return img.decodePng(File('${dir.path}/a.png').readAsBytesSync())!;
  } finally {
    dir.deleteSync(recursive: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('marques en travers du reçu', () {
    final active = model(), cancelled = model(cancelled: true);
    expect(receiptWatermarks(cancelled, QrState.shown), ['ANNULÉ']);
    expect(receiptWatermarks(cancelled, QrState.withdrawn), ['ANNULÉ']);
    expect(receiptWatermarks(active, QrState.unconfirmed), ['PROVISOIRE']);
    expect(receiptWatermarks(cancelled, QrState.unconfirmed), ['ANNULÉ']);
    expect(receiptWatermarks(active, QrState.withdrawn), isEmpty);
    expect(receiptWatermarks(active, QrState.shown), isEmpty);
  });

  test('nom du fichier', () {
    expect(receiptFileName(model()), 'Recu-0150-DR-RTC-MALI-2026.pdf');
    expect(
      receiptFileName(model(number: ' n° 7 / Été\\..:*? ')),
      'Recu-n-7-Été.pdf',
    );
    expect(receiptFileName(model(number: '///')), 'Recu.pdf');
  });

  group('qrStateOf : dans le doute, pas de code', () {
    QrState state(Loaded<Verification?>? v, {bool confirmed = true}) =>
        qrStateOf(sourceConfirmed: confirmed, verification: v);

    test('source et fiche confirmées : montré', () {
      expect(state(Loaded(fiche())), QrState.shown);
    });

    test('source non confirmée, quelle que soit la fiche', () {
      for (final f in [fiche(), fiche(withdrawn: true)]) {
        expect(state(Loaded(f), confirmed: false), QrState.unconfirmed);
      }
    });

    test('fiche inconnue, absente, illisible ou pas venue du serveur', () {
      for (final v in [
        null,
        const Loaded<Verification?>(null),
        const Loaded<Verification?>(null, incomplete: true),
        const Loaded<Verification?>(null, fromCache: true),
        Loaded<Verification?>(fiche(), fromCache: true),
      ]) {
        expect(state(v), QrState.unconfirmed);
      }
    });

    test('fiche retirée', () {
      expect(state(Loaded(fiche(withdrawn: true))), QrState.withdrawn);
    });
  });

  group('code QR', () {
    test(
      'il contient exactement l’adresse de la fiche, rien d’autre',
      () async {
        final code = codesIn(await widgetsOf(model())).single;
        expect(utf8.decode(code.data), verificationUrl(_id));
        expect(
          utf8.decode(code.data),
          'https://livredecaissertcmali.web.app/v/$_id',
        );
        expect(code.color, PdfColors.black);
        expect(code.backgroundColor, PdfColors.white);
        expect(code.drawText, isFalse);
      },
    );

    test('au moins 2,5 cm, plus quatre modules de blanc autour', () async {
      const mm = PdfPageFormat.mm;
      final code = codesIn(await widgetsOf(model())).single;
      final side = code.width! - code.padding!.horizontal;
      expect(side, greaterThanOrEqualTo(25 * mm));
      expect(code.height, code.width);
      // Les identifiants vont de 22 signes (« …-1 ») à une centaine.
      for (final id in ['x' * 20, _id, 'x' * 100]) {
        final fonts = await loadPdfFonts();
        final c = codesIn(buildQrBox(fonts, id, left: 0, top: 0)).single;
        final inner = c.width! - c.padding!.horizontal;
        expect(qrSize, 72);
        expect(inner, closeTo(qrSize, 0.001));
        final narrowest = c.barcode
            .make(utf8.decode(c.data), width: inner, height: inner)
            .map((e) => e.height)
            .reduce((a, b) => a < b ? a : b);
        for (final blank in [c.padding!.left, c.padding!.top]) {
          expect(blank, greaterThanOrEqualTo(4 * narrowest - 0.001));
        }
      }
    });

    test('ni code ni légende s’il n’est pas à montrer', () async {
      for (final qr in [QrState.unconfirmed, QrState.withdrawn]) {
        expect(codesIn(await widgetsOf(model(), qr: qr)), isEmpty);
        expect(
          codesIn(await widgetsOf(model(cancelled: true), qr: qr)),
          isEmpty,
        );
      }
      // Un reçu annulé garde le sien : la page publique dit « annulé ».
      expect(codesIn(await widgetsOf(model(cancelled: true))), hasLength(1));
    });

    test('dessiné en traits, jamais en image', () async {
      expect(
        imagesIn(await build(model())),
        imagesIn(await build(model(), qr: QrState.withdrawn)),
      );
    });

    test(
      'imprimé : chaque module est à sa place, noir ou blanc, même sous '
      '« ANNULÉ »',
      skip: skipImage,
      () async {
        const dpi = 300, k = dpi / 72;
        for (final r in [model(), model(cancelled: true)]) {
          final positioned = (await widgetsOf(r))
              .whereType<pw.Positioned>()
              .singleWhere((w) => w.child is pw.BarcodeWidget);
          final code = positioned.child! as pw.BarcodeWidget;
          final blank = code.padding!.left;
          final side = code.width! - 2 * blank;
          final x0 = positioned.left! + blank, y0 = positioned.top! + blank;
          final bars = code.barcode
              .make(verificationUrl(_id), width: side, height: side)
              .toList();
          final page = raster(await build(r, b: branding), dpi);
          num light(double x, double y) =>
              page.getPixel((x * k).floor(), (y * k).floor()).luminance;
          for (final b in bars.cast<dynamic>()) {
            final value = light(
              x0 + (b.left as double) + (b.width as double) / 2,
              y0 + (b.top as double) + (b.height as double) / 2,
            );
            expect(value, (b.black as bool) ? lessThan(60) : greaterThan(240));
          }
          // La marge blanche n'est entamée par rien.
          for (var t = 0.0; t < code.width!; t += 0.5) {
            for (final (x, y) in [
              (t, blank / 2),
              (t, code.width! - blank / 2),
              (blank / 2, t),
              (code.width! - blank / 2, t),
            ]) {
              expect(
                light(positioned.left! + x, positioned.top! + y),
                greaterThan(240),
              );
            }
          }
        }
      },
    );
  });

  group('cachet et signature', () {
    test('selon le choix ; jamais annulé ni sans confirmation', () async {
      final none = imagesIn(await build(model()));
      expect(imagesIn(await build(model(), b: branding)), greaterThan(none));
      expect(
        imagesIn(await build(model(), b: branding, qr: QrState.withdrawn)),
        greaterThan(none),
      );
      for (final b in [
        await build(model(), b: branding, seals: SealChoice.none),
        await build(model(), b: branding, qr: QrState.unconfirmed),
        await build(model(cancelled: true), b: branding),
        await build(
          model(cancelled: true),
          b: branding,
          qr: QrState.unconfirmed,
        ),
      ]) {
        expectPdf(b);
        expect(imagesIn(b), none);
      }
    });

    test('chaque case dessine son image', () async {
      for (final (seals, drawn) in [
        (
          const SealChoice(stamp: true, signatures: false),
          (stamp: true, signature0: false, signature1: false),
        ),
        (
          const SealChoice(stamp: false, signatures: true),
          (stamp: false, signature0: false, signature1: true),
        ),
        (allSeals, (stamp: true, signature0: false, signature1: true)),
        (SealChoice.none, noSealDrawn),
      ]) {
        final b = await build(model(), b: markedBranding, seals: seals);
        expect(sealsDrawn(b), drawn);
      }
    });

    test('sans choix : ni cachet ni signature', () async {
      final b = await buildReceiptPdf(
        receipt: model(),
        org: org,
        branding: markedBranding,
        qr: QrState.shown,
      );
      expect(sealsDrawn(b), noSealDrawn);
    });

    test('la signature est celle du dernier signataire', () async {
      final sig = ink(oval: false);
      final none = imagesIn(await build(model()));
      Future<int> added(List<Uint8List?> signatures, {Organization? o}) async =>
          imagesIn(
            await build(
              model(),
              o: o,
              b: Branding(signatures: signatures),
            ),
          ) -
          none;
      expect(await added([sig]), 0);
      final last = await added([null, sig]);
      expect(last, greaterThan(0));
      expect(await added([sig, sig]), last);
      final alone = Organization.fromMap({
        ...org.toMap(),
        'signatories': [org.signatories.last.toMap()],
      });
      expect(await added([sig], o: alone), last);
      // Sans signataire au profil, elle ne serait celle de personne.
      expect(await added([sig, sig], o: Organization.initial()), 0);
    });

    test('images illisibles : le PDF sort quand même', () async {
      final bad = Uint8List.fromList([1, 2, 3]);
      expectPdf(
        await build(
          model(),
          b: Branding(logo: bad, stamp: bad, signatures: [bad, bad]),
        ),
      );
    });
  });

  test('pied de page des factures, au modèle de la radio', () async {
    for (final r in [model(), longest(), longest(wide: true)]) {
      final b = await build(r);
      expect(pageCount(b), 1);
      await expectFooterModel(b);
    }
  }, skip: skipText);

  test('cadre de signature entier au-dessus du pied, au plus long', () async {
    final fonts = await loadPdfFonts();
    final top = buildFooter(org, fonts).top;
    for (final r in [longest(), longest(wide: true)]) {
      final frame = (await widgetsOf(r)).whereType<pw.Positioned>().singleWhere(
        (w) => switch (w.child) {
          pw.Container(:final constraints?) => constraints.maxHeight == 132,
          _ => false,
        },
      );
      expect(frame.top! + 132, lessThan(top));
    }
  });

  group('siège long', () {
    Organization seat(int lines, {String word = 'Avenue', String note = ''}) =>
        Organization.fromMap({
          ...org.toMap(),
          'address': [for (var i = 1; i <= lines; i++) '$word $i'].join('\n'),
          'footerNote': note,
        });

    /// Haut du cadre de la signature et du double filet du pied de page.
    Future<(double, double)> places(Receipt r, Organization o) async {
      final widgets = await widgetsOf(r, o: o);
      final frame = widgets.whereType<pw.Positioned>().singleWhere(
        (w) => switch (w.child) {
          pw.Container(:final constraints?) => constraints.maxHeight == 132,
          _ => false,
        },
      );
      final rule = solidBoxes(widgets).where((b) => b.h == 2.6).last;
      return (frame.top!, rule.y - 2.6);
    }

    test('4 lignes : positions inchangées', () async {
      final o = seat(4);
      final (frame, footer) = await places(model(), o);
      expect(frame, 484);
      expect(footer, closeTo(pageHeight - 40 - 4 * 12 - 7, 0.001));
      final seats = placedTexts(await widgetsOf(model(), o: o))
          .where((t) => t.text.startsWith('Avenue'))
          .toList();
      for (final (i, t) in seats.indexed) {
        expect(t.y, closeTo(footer + 7 + i * 12, 0.001));
      }
      expect(seats, hasLength(4));
    });

    test('20 lignes : toutes écrites, sous la signature, qui ne bouge '
        'pas', () async {
      final o = seat(20);
      final (frame, footer) = await places(model(), o);
      expect(frame, 484);
      expect(footer, greaterThan(frame + 132));
      final texts = placedTexts(await widgetsOf(model(), o: o));
      expect(texts.where((t) => t.text.startsWith('Avenue')), hasLength(20));
      expect(texts.where((t) => t.text.contains('…')), isEmpty);
      expect(pageCount(await build(model(), o: o)), 1);
    });

    test('plus long encore : coupé avec « … », sans toucher la signature '
        'ni sortir de la page', () async {
      final fonts = await loadPdfFonts();
      for (final o in [
        seat(60),
        seat(60, word: 'W' * 40),
        seat(60, note: 'Mention de pied de page. ' * 60),
        seat(2, note: 'Mention de pied de page. ' * 400),
      ]) {
        for (final r in [model(), longest(), longest(wide: true)]) {
          final (frame, footer) = await places(r, o);
          expect(footer, greaterThan(frame + 132));
          final low = placedTexts(await widgetsOf(r, o: o))
              .where((t) => t.y > footer)
              .toList();
          expect(low.where((t) => t.text.endsWith('…')), isNotEmpty);
          for (final t in low) {
            expect(t.y, lessThan(pageHeight - 40));
          }
          expect(pageCount(await build(r, o: o)), 1);
          // La colonne du siège ne déborde pas sur les contacts.
          for (final t in low.where((t) => t.text.startsWith('W'))) {
            expect(
              t.x + fonts.regular.width(t.text, 6),
              lessThanOrEqualTo(pageLeft + 180.001),
            );
          }
        }
      }
    });
  });

  test('une seule page, même avec les textes les plus longs', () async {
    for (final wide in [false, true]) {
      for (final qr in QrState.values) {
        expect(pageCount(await build(longest(wide: wide), qr: qr)), 1);
      }
    }
  });

  test(
    'rien ne sort de la page ni ne touche le pied, même au plus long',
    () async {
      final fonts = await loadPdfFonts();
      final tall = Organization.fromMap({
        ...org.toMap(),
        'slogan': 'La voix de tous',
        'rccm': 'CD/KIN/RCCM/00-0-0000',
        'footerNote': 'Mention de pied de page. ' * 8,
      });
      for (final o in [org, tall, Organization.initial()]) {
        final footerTop = buildFooter(o, fonts).top;
        for (final r in [model(), longest(), longest(wide: true)]) {
          final box = receiptLayout(
            receipt: r,
            org: o,
            fonts: fonts,
            images: await loadPdfImages(
              const Branding(),
              seals: SealChoice.none,
            ),
            qr: QrState.shown,
          );
          expect(box.bottom, lessThan(footerTop));
        }
      }
    },
  );

  test(
    'rien ne sort des marges à gauche ni à droite',
    skip: skipImage,
    () async {
      for (final r in [model(), longest(), longest(wide: true)]) {
        final page = raster(await build(r, b: branding), 72);
        // Sous l'en-tête, dont le logo déborde à gauche comme sur le modèle.
        for (var y = 126; y < page.height; y++) {
          for (var x = 0; x < page.width; x++) {
            if (x >= pageLeft - 2 && x <= pageRight + 2) continue;
            expect(page.getPixel(x, y).luminance, 255, reason: '$x, $y');
          }
        }
      }
    },
  );

  group('texte du PDF', skip: skipText, () {
    Future<String> textOf(Receipt r, {QrState qr = QrState.shown}) async =>
        pageTexts(await build(r, qr: qr)).single;

    /// Filigrane tourné : pdftotext en sépare les lettres.
    Future<String> marks(Receipt r, QrState qr) async => pageTexts(
      await build(r, qr: qr),
      mode: '-raw',
    ).single.replaceAll(' ', '');

    test('reçu du modèle', () async {
      final t = await textOf(model());
      for (final s in [
        'RÉPUBLIQUE DÉMOCRATIQUE DU CONGO',
        '180,00 \$',
        'REÇU N° 0150/DR/RTC-MALI/2026',
        'Reçu de :',
        'WCS / PKB',
        'La somme de :',
        '(En toutes lettres)',
        'Cent quatre-vingts dollars américains.',
        'Pour :',
        "Diffusion du segment radio d'éducation environnementale pour le mois",
        'Facture n° 145/DR-RTCMALI/2026 — paiement du 04/12/2026',
        'Kindu, le 05/12/2026',
        'Signature',
        'Vérifier ce reçu',
        'Siège : MALI ONGDH',
        'rtcmali@yahoo.fr',
      ]) {
        expect(t, contains(s));
      }
      for (final s in [_provisional, 'intérim', 'Encaissé', 'établi']) {
        expect(t, isNot(contains(s)));
      }
    });

    test('francs congolais et entrée de caisse', () async {
      final t = await textOf(
        model(entry: true, amountCents: 285050050, currency: Currency.cdf),
      );
      expect(t, contains('2 850 500,50 FC'));
      expect(
        t,
        contains(
          'Deux millions huit cent cinquante mille cinq cents francs '
          'congolais et cinquante',
        ),
      );
      expect(t, contains('Entrée de caisse du 04/12/2026'));
      expect(t, isNot(contains('Facture')));
    });

    test('intérim : dit seulement s’il est vrai, chacun pour soi', () async {
      final collected = await textOf(interim(model(), collected: true));
      expect(collected, contains('Encaissé par Amina Sefu (intérim)'));
      expect(collected, isNot(contains('établi par')));
      final created = await textOf(interim(model(), created: true));
      expect(created, contains('Reçu établi par Jean Œuvre (intérim)'));
      expect(created, isNot(contains('Encaissé par')));
    });

    test('provisoire : la marque et la phrase, sans légende', () async {
      final t = await textOf(model(), qr: QrState.unconfirmed);
      expect(t, contains(_provisional));
      expect(t, isNot(contains('Vérifier')));
      expect(await marks(model(), QrState.unconfirmed), contains('PROVISOIRE'));
    });

    test(
      'annulé : la marque ; il ne sera pas remplacé par un définitif',
      () async {
        final r = model(cancelled: true);
        expect(await textOf(r), contains('Vérifier ce reçu'));
        for (final qr in QrState.values) {
          expect(await marks(r, qr), contains('ANNULÉ'));
          expect(await marks(r, qr), isNot(contains('PROVISOIRE')));
          expect(await textOf(r, qr: qr), isNot(contains(_provisional)));
        }
      },
    );

    test(
      'retiré de la vérification : ni code, ni légende, ni marque',
      () async {
        final t = await textOf(model(), qr: QrState.withdrawn);
        expect(t, isNot(contains('Vérifier')));
        expect(t, isNot(contains(_provisional)));
      },
    );

    test('les textes les plus longs sont écrits en entier', () async {
      for (final wide in [false, true]) {
        final r = longest(wide: wide);
        final t = pageTexts(
          await build(r),
          mode: '-raw',
        ).single.replaceAll(' ', '').replaceAll('(Entouteslettres)', '');
        for (final s in [r.number, r.payer, r.amountWords, r.purpose]) {
          expect(t, contains(s.replaceAll(' ', '')));
        }
        expect(t, contains('1000000000FC'));
      }
    });
  });

  // Pour la comparaison à l'œil avec assets/source/modele_recu.pdf :
  //   pdftoppm -png -r 100 build/sample_recu.pdf /tmp/recu
  test('échantillons dans build/', () async {
    Directory('build').createSync();
    Future<void> save(String name, Future<Uint8List> b) async =>
        File('build/$name.pdf').writeAsBytesSync(await b);
    await save('sample_recu', build(model(), b: branding));
    await save(
      'sample_recu_web',
      build(model(), b: branding, seals: SealChoice.none),
    );
    await save(
      'sample_recu_provisoire',
      build(model(), b: branding, qr: QrState.unconfirmed),
    );
    await save(
      'sample_recu_annule',
      build(model(cancelled: true), b: branding),
    );
    await save(
      'sample_recu_francs',
      build(
        interim(
          model(entry: true, amountCents: 285050050, currency: Currency.cdf),
          collected: true,
          created: true,
        ),
        b: branding,
      ),
    );
    await save('sample_recu_long', build(longest(), b: branding));
    await save('sample_recu_large', build(longest(wide: true), b: branding));
  });
}
