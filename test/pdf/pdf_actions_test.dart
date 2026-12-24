import 'dart:typed_data';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/domain/doc_settings.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/organization.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/domain/document_ops.dart';
import 'package:livre_de_caisse/pdf/pdf_actions.dart';
import 'package:livre_de_caisse/pdf/qr_box.dart';
import 'package:livre_de_caisse/pdf/receipt_pdf.dart';

import '../domain/doc_fixtures.dart';
import '../domain/receipt_fixtures.dart';
import 'invoice_pdf_test.dart' as inv;

class _Fake implements PdfPlatform {
  final calls = <(String action, String fileName, int length)>[];
  Object? failure;
  bool saved = true;

  Future<T> _run<T>(String action, Uint8List b, String f, T result) async {
    calls.add((action, f, b.length));
    if (failure != null) throw failure!;
    return result;
  }

  @override
  Future<void> share(Uint8List bytes, String fileName) =>
      _run('share', bytes, fileName, null);

  @override
  Future<void> print(Uint8List bytes, String fileName) =>
      _run('print', bytes, fileName, null);

  @override
  Future<bool> save(Uint8List bytes, String fileName) =>
      _run('save', bytes, fileName, saved);
}

void main() {
  webRule();
  final bytes = Uint8List.fromList([37, 80, 68, 70]);
  final name = pdfFileName(doc(clientName: 'WCS/PNKB'));

  test('le cachet n’est jamais embarqué sur le web', () {
    expect(shouldEmbedSeals(isWeb: true), isFalse);
    expect(shouldEmbedSeals(isWeb: false), isTrue);
    // Les tests tournent hors web.
    expect(embedSealsByDefault, isTrue);
  });

  test(
    'partager, imprimer, enregistrer : le nom pdfFileName(doc) est transmis',
    () async {
      final fake = _Fake();
      await shareDocumentPdf(bytes, name, platform: fake);
      await printDocumentPdf(bytes, name, platform: fake);
      expect(await saveDocumentPdf(bytes, name, platform: fake), isTrue);
      expect(name, startsWith('Facture_WCS_PNKB_'));
      expect(fake.calls, [
        ('share', name, 4),
        ('print', name, 4),
        ('save', name, 4),
      ]);
    },
  );

  test('un reçu part par les mêmes chemins, sous son propre nom', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final r = receipt(number: '0150/DR/RTC-MALI/2026');
    final pdf = await buildReceiptPdf(
      receipt: r,
      org: Organization.initial(),
      branding: const Branding(),
      qr: QrState.shown,
    );
    final fake = _Fake();
    final file = receiptFileName(r);
    expect(file, 'Recu-0150-DR-RTC-MALI-2026.pdf');
    await shareDocumentPdf(pdf, file, platform: fake);
    await printDocumentPdf(pdf, file, platform: fake);
    expect(await saveDocumentPdf(pdf, file, platform: fake), isTrue);
    expect(fake.calls, [
      for (final action in ['share', 'print', 'save'])
        (action, file, pdf.length),
    ]);
  });

  group('buildDocumentPdf : le code suit chaque type', skip: inv.skipText, () {
    TestWidgetsFlutterBinding.ensureInitialized();
    for (final type in DocType.values) {
      test(type.label, () async {
        final d = doc(
          type: type,
          sections: type == DocType.quote
              ? [
                  QuoteSection(name: 'A', items: [line(100, 100)]),
                ]
              : const [],
        );
        Future<bool> printed(QrState? qr) async {
          Future<Uint8List> make() => qr == null
              ? buildDocumentPdf(
                  doc: d,
                  org: inv.org,
                  branding: const Branding(),
                  settings: DocSettings.defaults,
                )
              : buildDocumentPdf(
                  doc: d,
                  org: inv.org,
                  branding: const Branding(),
                  settings: DocSettings.defaults,
                  qr: qr,
                );
          return inv.qrPrinted(await make(), page: 1);
        }

        expect(await printed(QrState.shown), isTrue);
        expect(await printed(QrState.withdrawn), isFalse);
        // Sans rien demander : jamais de code.
        expect(await printed(null), isFalse);
      });
    }
  });

  test('enregistrer : renoncer rend false, sans erreur', () async {
    final fake = _Fake()..saved = false;
    expect(await saveDocumentPdf(bytes, name, platform: fake), isFalse);
  });

  test('une erreur remonte en message lisible', () async {
    final fake = _Fake()..failure = StateError('boom');
    for (final (action, expected) in [
      (shareDocumentPdf, 'partagé'),
      (printDocumentPdf, 'impression'),
      (saveDocumentPdf, 'enregistré'),
    ]) {
      await expectLater(
        action(bytes, name, platform: fake),
        throwsA(
          isA<PdfActionException>()
              .having((e) => e.messageFr, 'messageFr', contains(expected))
              .having(
                (e) => e.messageFr,
                'sans détail technique',
                isNot(contains('boom')),
              ),
        ),
      );
    }
    expect(const PdfActionException('x'), isA<OperationException>());
  });

  test('le point d’injection global sert par défaut', () async {
    final fake = _Fake();
    final old = pdfPlatform;
    pdfPlatform = fake;
    addTearDown(() => pdfPlatform = old);
    await shareDocumentPdf(bytes, name);
    expect(fake.calls.single.$1, 'share');
  });
}

class _Spy extends OrganizationRepository {
  _Spy() : super(FakeFirebaseFirestore());
  final asked = <bool>[];

  @override
  Stream<Branding> watchBranding(String ws, {required bool includeSeals}) {
    asked.add(includeSeals);
    return const Stream.empty();
  }

  @override
  Stream<Loaded<Branding>> watchBrandingLoaded(
    String ws, {
    required bool includeSeals,
  }) {
    asked.add(includeSeals);
    return const Stream.empty();
  }
}

void webRule() {
  test('lecture du profil pour un PDF : sur le web, includeSeals est faux', () {
    final spy = _Spy();
    watchBrandingForPdf(spy, 'w', isWeb: true);
    watchBrandingForPdf(spy, 'w', isWeb: false);
    watchBrandingForPdf(spy, 'w');
    expect(spy.asked, [false, true, !kIsWeb]);
  });

  test('lecture avec provenance : sur le web, aucun sceau n\'est demandé', () {
    final spy = _Spy();
    watchBrandingLoadedForPdf(spy, 'w', isWeb: true);
    watchBrandingLoadedForPdf(spy, 'w', isWeb: false);
    watchBrandingLoadedForPdf(spy, 'w');
    expect(spy.asked, [false, true, !kIsWeb]);
  });
}
