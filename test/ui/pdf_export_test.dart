import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/receipt.dart';
import 'package:livre_de_caisse/pdf/qr_box.dart';
import 'package:livre_de_caisse/ui/pdf_export.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/doc_fixtures.dart';
import '../domain/receipt_fixtures.dart';

const _message =
    "Ce reçu n'a pas pu être confirmé par le serveur. Le PDF sortira "
    '« PROVISOIRE », sans code QR, cachet ni signature.';

void main() {
  Finder key(String k) => find.byKey(Key(k));

  /// Appuie sur « Exporter » ; [states] : lectures successives du reçu.
  Future<({List<bool> retries, List<ReceiptExport?> results})> open(
    WidgetTester tester,
    List<ReceiptExport> states, {
    double width = 800,
    double textScale = 1,
  }) async {
    tester.view
      ..physicalSize = Size(width, 800)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final retries = <bool>[];
    final results = <ReceiptExport?>[];
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => results.add(
              await receiptForExport(context, ({bool retry = false}) async {
                retries.add(retry);
                return states[retries.length - 1];
              }),
            ),
            child: const Text('Exporter'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Exporter'));
    await tester.pumpAndSettle();
    return (retries: retries, results: results);
  }

  final Receipt active = receipt(), cancelled = receipt(cancelled: true);

  testWidgets('reçu confirmé ou retiré : aucun dialogue', (tester) async {
    for (final qr in [QrState.shown, QrState.withdrawn]) {
      final run = await open(tester, [(receipt: active, qr: qr)]);
      expect(find.byType(AlertDialog), findsNothing);
      expect(run.results, [(receipt: active, qr: qr)]);
      expect(run.retries, [false]);
    }
  });

  testWidgets('non confirmé : le dialogue le dit ; renoncer n’exporte rien', (
    tester,
  ) async {
    final run = await open(tester, [
      (receipt: active, qr: QrState.unconfirmed),
    ]);
    expect(find.text(_message), findsOneWidget);
    expect(find.text('Reçu non confirmé'), findsOneWidget);
    expect(find.text('Annuler'), findsOneWidget);
    expect(find.text('Réessayer'), findsOneWidget);
    expect(find.text('Exporter en provisoire'), findsOneWidget);
    expect(run.results, isEmpty);
    await tester.tap(key('receipt-provisional-cancel'));
    await tester.pumpAndSettle();
    expect(run.results, [null]);
  });

  testWidgets('fermer le dialogue à côté : rien non plus', (tester) async {
    final run = await open(tester, [
      (receipt: active, qr: QrState.unconfirmed),
    ]);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(run.results, [null]);
  });

  testWidgets('« Exporter en provisoire »', (tester) async {
    final run = await open(tester, [
      (receipt: active, qr: QrState.unconfirmed),
    ]);
    await tester.tap(key('receipt-provisional-export'));
    await tester.pumpAndSettle();
    expect(run.results, [(receipt: active, qr: QrState.unconfirmed)]);
  });

  testWidgets(
    '« Réessayer » relit, et redemande tant que rien n’est confirmé',
    (tester) async {
      final run = await open(tester, [
        (receipt: active, qr: QrState.unconfirmed),
        (receipt: active, qr: QrState.unconfirmed),
        (receipt: active, qr: QrState.shown),
      ]);
      await tester.tap(key('receipt-provisional-retry'));
      await tester.pumpAndSettle();
      expect(find.text(_message), findsOneWidget);
      await tester.tap(key('receipt-provisional-retry'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(run.retries, [false, true, true]);
      expect(run.results, [(receipt: active, qr: QrState.shown)]);
    },
  );

  testWidgets('annulation non confirmée : le PDF sortira « ANNULÉ »', (
    tester,
  ) async {
    final run = await open(tester, [
      (receipt: cancelled, qr: QrState.unconfirmed),
    ]);
    expect(find.textContaining('PROVISOIRE'), findsNothing);
    expect(find.textContaining('provisoire'), findsNothing);
    expect(
      find.text(
        "L'annulation de ce reçu n'a pas pu être confirmée par le serveur. Le "
        'PDF sortira « ANNULÉ », sans code QR, cachet ni signature.',
      ),
      findsOneWidget,
    );
    // Le reçu, lui, a pu être confirmé : le titre parle de l'annulation.
    expect(find.text('Reçu non confirmé'), findsNothing);
    expect(find.text('Annulation non confirmée'), findsOneWidget);
    await tester.tap(key('receipt-provisional-export'));
    await tester.pumpAndSettle();
    expect(run.results, [(receipt: cancelled, qr: QrState.unconfirmed)]);
  });

  testWidgets('400 px, texte à 1,6 : rien ne déborde, cibles de 48 px', (
    tester,
  ) async {
    await open(
      tester,
      [(receipt: active, qr: QrState.unconfirmed)],
      width: 400,
      textScale: 1.6,
    );
    expect(tester.takeException(), isNull);
    for (final k in ['cancel', 'retry', 'export']) {
      final size = tester.getSize(key('receipt-provisional-$k'));
      expect(size.height, greaterThanOrEqualTo(48));
    }
  });

  testWidgets('document : tant que non confirmé, « Réessayer » redemande', (
    tester,
  ) async {
    final results = <DocumentExport?>[];
    final retries = <bool>[];
    final states = [QrState.unconfirmed, QrState.unconfirmed, QrState.shown];
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => results.add(
              await documentForExport(context, ({bool retry = false}) async {
                retries.add(retry);
                return (document: doc(), qr: states[retries.length - 1]);
              }),
            ),
            child: const Text('Exporter'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Exporter'));
    await tester.pumpAndSettle();
    expect(find.text('Document non confirmé'), findsOneWidget);
    for (var i = 0; i < 2; i++) {
      expect(results, isEmpty);
      await tester.tap(key('document-unconfirmed-retry'));
      await tester.pumpAndSettle();
    }
    expect(retries, [false, true, true]);
    expect(results.single!.qr, QrState.shown);
  });
}
