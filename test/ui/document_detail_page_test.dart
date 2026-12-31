import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:image/image.dart' as img;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf/pdf.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/directory_repository.dart';
import 'package:livre_de_caisse/data/document_outbox.dart';
import 'package:livre_de_caisse/data/document_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/payment_repository.dart';
import 'package:livre_de_caisse/data/seen_rate_gaps.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/doc_settings.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/organization.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/domain/verification.dart';
import 'package:livre_de_caisse/pdf/pdf_actions.dart';
import 'package:livre_de_caisse/pdf/qr_box.dart';
import 'package:livre_de_caisse/pdf/seal_choice.dart';
import 'package:livre_de_caisse/ui/document_detail_page.dart';
import 'package:livre_de_caisse/ui/receipt_detail_page.dart';
import 'package:livre_de_caisse/ui/document_form.dart';

import '../domain/doc_fixtures.dart';
import '../domain/payment_fixtures.dart';
import '../domain/receipt_fixtures.dart';
import '../helpers/flaky_prefs.dart';
import '../helpers/scripted_firestore.dart';

const _ws = 'w1';
final _noon = DateTime(2026, 12, 22, 12);

Member _m(String uid, Role role, {DateTime? from, DateTime? until}) => Member(
  uid: uid,
  displayName: 'Nom $uid',
  email: '$uid@radio.cd',
  role: role,
  interimFrom: from,
  interimUntil: until,
);

final _dir = _m('dir', Role.directeur);
final _fin = _m('fin', Role.chargeFinances);
final _cai = _m('cai', Role.caissier);

class _FakePlatform implements PdfPlatform {
  final shared = <(Uint8List, String)>[];
  final printed = <(Uint8List, String)>[];
  final saved = <(Uint8List, String)>[];
  bool saveResult = true;
  Object? failWith;

  @override
  Future<void> share(Uint8List bytes, String fileName) async {
    if (failWith != null) throw failWith!;
    shared.add((bytes, fileName));
  }

  @override
  Future<void> print(Uint8List bytes, String fileName) async {
    printed.add((bytes, fileName));
  }

  @override
  Future<bool> save(Uint8List bytes, String fileName) async {
    saved.add((bytes, fileName));
    return saveResult;
  }
}

class _SpyOrgs extends OrganizationRepository {
  _SpyOrgs(super.db);

  final seals = <bool>[];

  /// Flux imposés par le test, un par abonnement ; sinon la vraie lecture.
  Stream<Loaded<Organization?>> Function()? orgFactory;
  Stream<Loaded<Branding>> Function()? brandingFactory;

  @override
  Stream<Loaded<Organization?>> watchLoaded(String ws) =>
      orgFactory?.call() ?? super.watchLoaded(ws);

  @override
  Stream<Loaded<Branding>> watchBrandingLoaded(
    String ws, {
    required bool includeSeals,
  }) {
    seals.add(includeSeals);
    return brandingFactory?.call() ??
        super.watchBrandingLoaded(ws, includeSeals: includeSeals);
  }
}

/// Compte les abonnements aux paiements, et peut en dicter la réponse.
class _Payments implements PaymentRepository {
  _Payments(this._real);

  final PaymentRepository _real;
  final asked = <List<String>>[];
  Stream<Loaded<List<Payment>>> Function()? answer;

  @override
  Stream<Loaded<List<Payment>>> watchForDocs(String ws, List<String> docIds) {
    asked.add(docIds);
    return answer?.call() ?? _real.watchForDocs(ws, docIds);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Dépôt dont l'écriture se joue à la main : remise (`onSent`) et fin séparées.
class _Docs extends DocumentRepository {
  _Docs(super.db, super.audit, super.directory, {super.now});

  /// Si présent, remplace le vrai `setStatus`.
  Future<void> Function(void Function()? onSent)? statusScript;
  Future<void> Function(void Function()? onSent)? cancelScript;
  int transforms = 0, creates = 0;

  /// Si présent, remplace la lecture du document affiché.
  Stream<Loaded<Document?>>? one;

  @override
  Stream<Loaded<Document?>> watchOne(String ws, String id) =>
      one ?? super.watchOne(ws, id);

  @override
  Future<void> setStatus(
    String ws,
    Member by,
    Document d,
    DocStatus s, {
    void Function()? onSent,
  }) => statusScript != null
      ? statusScript!(onSent)
      : super.setStatus(ws, by, d, s, onSent: onSent);

  @override
  Future<void> cancel(
    String ws,
    Member by,
    Document d, {
    void Function()? onSent,
  }) => cancelScript != null
      ? cancelScript!(onSent)
      : super.cancel(ws, by, d, onSent: onSent);

  @override
  Future<String> transform(
    String ws,
    Member by,
    Document source,
    DocType target, {
    String? number,
    void Function()? onSent,
    void Function(String id)? onCreated,
  }) {
    transforms++;
    return super.transform(
      ws,
      by,
      source,
      target,
      number: number,
      onSent: onSent,
      onCreated: onCreated,
    );
  }

  @override
  Future<String> create(
    String ws,
    Member by,
    Document draft, {
    void Function()? onSent,
    void Function(String id)? onCreated,
  }) {
    creates++;
    return super.create(ws, by, draft, onSent: onSent, onCreated: onCreated);
  }
}

final bool _hasPdftotext = () {
  try {
    return Process.runSync('pdftotext', ['-v']).exitCode == 0;
  } on ProcessException {
    return false;
  }
}();

/// Texte d'un PDF, espaces normalisés.
String _pdfText(Uint8List bytes) {
  final dir = Directory.systemTemp.createTempSync('ldc_fiche');
  try {
    final f = File('${dir.path}/a.pdf')..writeAsBytesSync(bytes);
    final r = Process.runSync('pdftotext', [
      '-layout',
      '-enc',
      'UTF-8',
      f.path,
      '${f.path}.txt',
    ]);
    expect(r.exitCode, 0);
    return File('${f.path}.txt')
        .readAsStringSync()
        .replaceAll(RegExp(r'\s+'), ' ');
  } finally {
    dir.deleteSync(recursive: true);
  }
}

void main() {
  late FakeFirebaseFirestore db;
  late DirectoryRepository directory;
  late _Docs docs;
  late _SpyOrgs orgs;
  late _FakePlatform platform;
  late CashServices cash;
  var created = 0;

  setUp(() {
    db = FakeFirebaseFirestore();
    directory = DirectoryRepository(db);
    docs = _Docs(db, AuditLog(db), directory, now: () => _noon);
    orgs = _SpyOrgs(db);
    platform = _FakePlatform();
    cash = CashServices.fromFirestore(db);
    created = 0;
    final old = pdfPlatform;
    pdfPlatform = platform;
    addTearDown(() => pdfPlatform = old);
  });

  Future<Document> put(Document d) async {
    created++;
    final withDate = d.copyWith(
      createdAt: DateTime.utc(2026, 12, 1).add(Duration(minutes: created)),
    );
    await db.doc('workspaces/$_ws/documents/${d.id}').set(withDate.toMap());
    // Un document a toujours sa fiche publique : la modifier l'exige.
    await db.doc('verifications/${d.id}').set({
      ...documentVerification(_ws, withDate.toMap(), signer: ''),
      'replacedBy': null,
      'withdrawn': false,
      'withdrawAuditId': null,
    });
    return withDate;
  }

  /// Fabrique le PDF que l'aperçu montrerait.
  Future<Uint8List> Function(PdfPageFormat)? preview;

  Widget fakeView(
    BuildContext context,
    Future<Uint8List> Function(PdfPageFormat) build,
  ) {
    preview = build;
    return const Center(child: Text('APERCU'));
  }

  final quoteSections = [
    QuoteSection(name: 'Matériel', items: [line(200, 5000, 'Micro')]),
  ];

  Future<void> pump(
    WidgetTester tester,
    Document d, {
    ValueListenable<Member>? member,
    Member? me,
    // Haut : tout ce qui est construit est visible.
    Size size = const Size(400, 2400),
    double scale = 1,
    int listLimit = 150,
    DocumentRepository? repo,
    PaymentRepository? payments,
    SeenRateGaps? seenRateGaps,
    BuildDocumentPdf buildPdf = buildDocumentPdf,
    bool isWeb = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: const Key('open'),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => DocumentDetailPage(
                        document: d,
                        member: member ?? ValueNotifier(me ?? _dir),
                        workspaceId: _ws,
                        documents: repo ?? docs,
                        directory: directory,
                        organizations: orgs,
                        payments: payments ?? cash.payments,
                        books: cash.books,
                        rates: cash.rates,
                        receipts: cash.receipts,
                        verifications: cash.verifications,
                        seenRateGaps: seenRateGaps,
                        listLimit: listLimit,
                        previewBuilder: fakeView,
                        buildPdf: buildPdf,
                        isWeb: isWeb,
                        now: () => _noon,
                      ),
                    ),
                  ),
                  child: const Text('Ouvrir'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open')));
    await tester.pumpAndSettle();
  }

  Finder key(String k) => find.byKey(Key(k));

  /// Devis `a` n° 1/X : seuls les devis et les pro forma se basculent.
  Document quoteDoc({DocStatus? status}) => doc(
    id: 'a',
    type: DocType.quote,
    number: '1/X',
    status: status,
    sections: quoteSections,
  );

  /// Laisse le flux de la base livrer ses changements, puis redessine.
  Future<void> settleStreams(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tapAction(WidgetTester tester, String k) async {
    await tester.ensureVisible(key(k));
    await tester.pumpAndSettle();
    await tester.tap(key(k));
    await tester.pumpAndSettle();
    await settleStreams(tester);
  }

  const writeKeys = [
    'detail-edit',
    'detail-toggle',
    'detail-transform-proforma',
    'detail-transform-invoice',
    'detail-duplicate',
    'detail-next-month',
    'detail-cancel',
  ];
  const readKeys = ['detail-share', 'detail-print', 'detail-save'];

  Future<Map<String, dynamic>> raw(String id) async =>
      (await db.doc('workspaces/$_ws/documents/$id').get()).data()!;

  Future<List<Map<String, dynamic>>> audits() async => [
    for (final d in (await db.collection('workspaces/$_ws/audit').get()).docs)
      d.data(),
  ];

  group('droits', () {
    for (final (label, me) in [
      ('Caissier', _cai),
      (
        'Intérim hors période',
        _m(
          'i',
          Role.caissierInterim,
          from: DateTime.utc(2026, 11, 1),
          until: DateTime.utc(2026, 11, 30),
        ),
      ),
      (
        'Intérim en période',
        _m(
          'i',
          Role.caissierInterim,
          from: DateTime.utc(2026, 12, 1),
          until: DateTime.utc(2027, 1, 30),
        ),
      ),
    ]) {
      testWidgets('$label : lecture et PDF seulement', (tester) async {
        final d = await put(
          doc(
            id: 'q',
            type: DocType.quote,
            number: '1/D',
            sections: quoteSections,
          ),
        );
        await pump(tester, d, me: me);
        for (final k in writeKeys) {
          expect(key(k), findsNothing, reason: k);
        }
        for (final k in readKeys) {
          expect(key(k), findsOneWidget, reason: k);
        }
        expect(find.text('Devis n° 1/D'), findsWidgets);
      });
    }

    for (final me in [_dir, _fin]) {
      testWidgets('${me.role.name} : tous les boutons d\'une facture', (
        tester,
      ) async {
        final d = await put(doc(id: 'a', number: '1/X'));
        await pump(tester, d, me: me);
        for (final k in [
          'detail-edit',
          'detail-duplicate',
          'detail-next-month',
          'detail-cancel',
          ...readKeys,
        ]) {
          expect(key(k), findsOneWidget, reason: k);
        }
        // Une facture ne se transforme pas.
        expect(key('detail-transform-proforma'), findsNothing);
        expect(key('detail-transform-invoice'), findsNothing);
        // Son règlement se calcule : aucune bascule à la main.
        expect(key('detail-toggle'), findsNothing);
        expect(find.textContaining('Marquer'), findsNothing);
      });
    }

    testWidgets('un devis se transforme en pro forma ou en facture', (
      tester,
    ) async {
      final d = await put(
        doc(
          id: 'q',
          type: DocType.quote,
          number: '1/D',
          sections: quoteSections,
        ),
      );
      await pump(tester, d);
      expect(key('detail-transform-proforma'), findsOneWidget);
      expect(key('detail-transform-invoice'), findsOneWidget);
      expect(find.text('Marquer acceptée'), findsNothing);
      expect(find.text('Marquer accepté'), findsOneWidget);
    });

    testWidgets('une pro forma se transforme en facture seulement', (
      tester,
    ) async {
      final d = await put(doc(id: 'p', type: DocType.proforma, number: '1/P'));
      await pump(tester, d);
      expect(key('detail-transform-proforma'), findsNothing);
      expect(key('detail-transform-invoice'), findsOneWidget);
      expect(find.text('Marquer acceptée'), findsOneWidget);
    });

    testWidgets('un droit retiré pendant l\'affichage masque les boutons', (
      tester,
    ) async {
      final d = await put(doc(id: 'a', number: '1/X'));
      final notifier = ValueNotifier<Member>(_fin);
      addTearDown(notifier.dispose);
      await pump(tester, d, member: notifier);
      expect(key('detail-edit'), findsOneWidget);
      notifier.value = _cai;
      await tester.pumpAndSettle();
      for (final k in writeKeys) {
        expect(key(k), findsNothing, reason: k);
      }
      expect(key('detail-share'), findsOneWidget);
    });
  });

  group('document annulé', () {
    testWidgets('gardé, figé : aucun bouton d\'écriture, PDF permis', (
      tester,
    ) async {
      final d = await put(
        doc(id: 'a', number: '9/X', status: DocStatus.cancelled),
      );
      await pump(tester, d, me: _fin);
      for (final k in writeKeys) {
        expect(key(k), findsNothing, reason: k);
      }
      for (final k in readKeys) {
        expect(key(k), findsOneWidget, reason: k);
      }
      expect(key('detail-cancelled-note'), findsOneWidget);
      expect(find.text('Annulée'), findsOneWidget);
      expect(find.text('Facture n° 9/X'), findsWidgets);
    });

    testWidgets('un document annulé par un autre appareil se fige en direct', (
      tester,
    ) async {
      final d = await put(doc(id: 'a', number: '9/X'));
      await pump(tester, d, me: _fin);
      expect(key('detail-edit'), findsOneWidget);
      await db.doc('workspaces/$_ws/documents/a').update({
        'status': 'cancelled',
        'rev': 2,
      });
      await tester.pumpAndSettle();
      expect(key('detail-edit'), findsNothing);
      expect(key('detail-cancelled-note'), findsOneWidget);
    });

    testWidgets(
      'annuler : confirmation, numéro gardé, détail en lecture seule',
      (tester) async {
        final d = await put(doc(id: 'a', number: '9/X'));
        await pump(tester, d, me: _fin);
        await tapAction(tester, 'detail-cancel');
        // Rien n'est écrit avant la confirmation.
        expect((await raw('a'))['status'], 'pending');
        expect(find.textContaining('9/X'), findsWidgets);
        await tester.tap(key('confirm-cancel-no'));
        await tester.pumpAndSettle();
        expect((await raw('a'))['status'], 'pending');
        await tapAction(tester, 'detail-cancel');
        await tester.tap(key('confirm-cancel-yes'));
        await tester.pumpAndSettle();
        final after = await raw('a');
        expect(after['status'], 'cancelled');
        expect(after['number'], '9/X');
        expect(after['rev'], 2);
        expect(
          (await audits()).map((e) => e['action']),
          contains('documentCancelled'),
        );
        expect(key('detail-edit'), findsNothing);
        expect(key('detail-cancelled-note'), findsOneWidget);
        expect(find.textContaining('annulée'), findsWidgets);
      },
    );

    testWidgets('annulation sans remise : aucune confirmation annoncée', (
      tester,
    ) async {
      final d = await put(doc(id: 'a', number: '9/X'));
      docs.cancelScript = (onSent) => Completer<void>().future;
      await pump(tester, d, me: _fin);
      await tapAction(tester, 'detail-cancel');
      await tester.tap(key('confirm-cancel-yes'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(SnackBar), findsNothing);
      expect((await raw('a'))['status'], 'pending');
    });
  });

  group('statut', () {
    testWidgets('marquer accepté change le statut et ajoute l\'audit', (
      tester,
    ) async {
      final d = await put(quoteDoc());
      await pump(tester, d, me: _fin);
      await tapAction(tester, 'detail-toggle');
      expect((await raw('a'))['status'], 'accepted');
      final entries = await audits();
      expect(entries, hasLength(1));
      expect(entries.single['action'], 'documentEdited');
      expect(entries.single['targetId'], 'a');
      expect(find.text('Marquer envoyé'), findsOneWidget);
      expect(find.text('Accepté'), findsWidgets);
      expect(
        find.textContaining('Devis n° 1/X marqué accepté'),
        findsOneWidget,
      );
    });

    testWidgets('puis de nouveau envoyé', (tester) async {
      final d = await put(quoteDoc(status: DocStatus.accepted));
      await pump(tester, d, me: _fin);
      expect(find.text('Marquer envoyé'), findsOneWidget);
      await tapAction(tester, 'detail-toggle');
      expect((await raw('a'))['status'], 'sent');
    });

    testWidgets('pas de confirmation avant la remise, puis elle vient', (
      tester,
    ) async {
      final d = await put(quoteDoc());
      void Function()? sent;
      docs.statusScript = (onSent) {
        sent = onSent;
        return Completer<void>().future;
      };
      await pump(tester, d, me: _fin);
      await tapAction(tester, 'detail-toggle');
      expect(find.byType(SnackBar), findsNothing);
      sent!();
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('marqué accepté'), findsOneWidget);
    });

    testWidgets('un refus avant la remise s\'affiche, sans confirmation', (
      tester,
    ) async {
      final d = await put(quoteDoc());
      docs.statusScript = (_) =>
          Future.error(const DocumentException('Ce document est introuvable.'));
      await pump(tester, d, me: _fin);
      await tapAction(tester, 'detail-toggle');
      expect(
        find.textContaining('ce document est introuvable.'),
        findsOneWidget,
      );
      expect(find.textContaining('marqué'), findsNothing);
    });

    testWidgets('un refus tardif du serveur s\'affiche après la confirmation', (
      tester,
    ) async {
      final d = await put(quoteDoc());
      final end = Completer<void>();
      docs.statusScript = (onSent) {
        onSent?.call();
        return end.future;
      };
      await pump(tester, d, me: _fin);
      await tapAction(tester, 'detail-toggle');
      expect(find.textContaining('marqué accepté'), findsOneWidget);
      end.completeError(
        FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'),
      );
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(find.textContaining('action refusée'), findsOneWidget);
    });
  });

  group('transformer', () {
    Future<List<Map<String, dynamic>>> invoices() async => [
      for (final d
          in (await db
                  .collection('workspaces/$_ws/documents')
                  .where('type', isEqualTo: 'invoice')
                  .get())
              .docs)
        d.data(),
    ];

    testWidgets('demande avant de créer ; renoncer n\'écrit rien', (
      tester,
    ) async {
      final d = await put(
        doc(id: 'p', type: DocType.proforma, number: '2/P', clientName: 'ONG'),
      );
      await pump(tester, d, me: _dir);
      await tapAction(tester, 'detail-transform-invoice');
      expect(key('transform-dialog'), findsOneWidget);
      expect(find.textContaining('enregistrée tout de suite'), findsOneWidget);
      await tester.tap(key('transform-cancel'));
      await tester.pumpAndSettle();
      expect(docs.transforms, 0);
      expect(await invoices(), isEmpty);
      expect((await raw('p'))['status'], 'sent');
    });

    testWidgets('déjà transformé : la facture est nommée avant d\'en créer '
        'une autre', (tester) async {
      await put(
        doc(
          id: 'f',
          number: '0007/DR-RTC-MALI/2026',
          clientName: 'ONG',
          sourceDocId: 'p',
        ),
      );
      final d = await put(
        doc(
          id: 'p',
          type: DocType.proforma,
          number: '2/P',
          clientName: 'ONG',
          status: DocStatus.accepted,
        ),
      );
      await pump(tester, d, me: _dir);
      await tapAction(tester, 'detail-transform-invoice');
      expect(
        find.textContaining('déjà donné la facture n° 0007/DR-RTC-MALI/2026'),
        findsOneWidget,
      );
      expect(find.text('Créer quand même'), findsOneWidget);
      await tester.tap(key('transform-cancel'));
      await tester.pumpAndSettle();
      expect(docs.transforms, 0);
      expect(await invoices(), hasLength(1));
    });

    Future<void> transform(WidgetTester tester, String action) async {
      await tapAction(tester, action);
      await tester.tap(key('transform-ok'));
      await tester.pumpAndSettle();
      await settleStreams(tester);
    }

    testWidgets('devis en facture : repository transform, devis accepté', (
      tester,
    ) async {
      await db.doc('workspaces/$_ws/numbering/invoice').set({
        'lastNumber': '145/DR-RTCMALI/2026',
        'setByUid': 'x',
        'setAt': 1,
      });
      final d = await put(
        doc(
          id: 'q',
          type: DocType.quote,
          number: '1/D',
          clientName: 'WCS/PNKB',
          sections: quoteSections,
        ),
      );
      await pump(tester, d, me: _fin);
      await transform(tester, 'detail-transform-invoice');
      expect(docs.transforms, 1);
      expect(docs.creates, 0, reason: 'jamais la création du formulaire');
      final invoices =
          (await db
                  .collection('workspaces/$_ws/documents')
                  .where('type', isEqualTo: 'invoice')
                  .get())
              .docs;
      expect(invoices, hasLength(1));
      final inv = invoices.single.data();
      expect(inv['number'], '0146/DR-RTC-MALI/2026');
      expect(inv['sourceDocId'], 'q');
      expect(inv['clientName'], 'WCS/PNKB');
      expect((await raw('q'))['status'], 'accepted');
      // Le formulaire de la nouvelle facture s'ouvre, déjà rempli.
      final form = tester.widget<DocumentFormPage>(
        find.byType(DocumentFormPage),
      );
      expect(form.editing?.id, invoices.single.id);
      expect(form.editing?.type, DocType.invoice);
      expect(form.editing?.number, '0146/DR-RTC-MALI/2026');
      expect(
        find.textContaining('Facture créée à partir du devis n° 1/D'),
        findsOneWidget,
      );
    });

    testWidgets('pro forma en facture', (tester) async {
      await db.doc('workspaces/$_ws/numbering/invoice').set({
        'lastNumber': '5',
        'setByUid': 'x',
        'setAt': 1,
      });
      final d = await put(
        doc(id: 'p', type: DocType.proforma, number: '2/P', clientName: 'ONG'),
      );
      await pump(tester, d, me: _dir);
      await transform(tester, 'detail-transform-invoice');
      expect((await raw('p'))['status'], 'accepted');
      final invoices = await db
          .collection('workspaces/$_ws/documents')
          .where('type', isEqualTo: 'invoice')
          .get();
      expect(invoices.docs.single.data()['number'], '0006/DR-RTC-MALI/2026');
    });

    testWidgets('sans numéro de départ : on le demande, puis on continue', (
      tester,
    ) async {
      final d = await put(
        doc(
          id: 'q',
          type: DocType.quote,
          number: '1/D',
          clientName: 'ONG',
          sections: quoteSections,
        ),
      );
      await pump(tester, d, me: _fin);
      await transform(tester, 'detail-transform-proforma');
      expect(key('number-dialog'), findsOneWidget);
      // Vide : refusé sur place.
      await tester.tap(key('number-dialog-ok'));
      await tester.pumpAndSettle();
      expect(key('number-dialog'), findsOneWidget);
      await tester.enterText(key('number-dialog-field'), ' 10/PF/2026 ');
      await tester.tap(key('number-dialog-ok'));
      await tester.pumpAndSettle();
      final created = await db
          .collection('workspaces/$_ws/documents')
          .where('type', isEqualTo: 'proforma')
          .get();
      expect(created.docs.single.data()['number'], '10/PF/2026');
      expect((await raw('q'))['status'], 'accepted');
    });

    testWidgets('un numéro déjà pris : on le dit et on redemande', (
      tester,
    ) async {
      // Le dernier facture créée porte « 9 » : la suite proposée, « 10 »,
      // est déjà celle d'une autre facture.
      await put(doc(id: 'e1', number: '0010/DR-RTC-MALI/2026'));
      await put(doc(id: 'e2', number: '9/X/2026'));
      final d = await put(
        doc(
          id: 'q',
          type: DocType.quote,
          number: '1/D',
          clientName: 'ONG',
          sections: quoteSections,
        ),
      );
      await pump(tester, d, me: _fin);
      await transform(tester, 'detail-transform-invoice');
      expect(key('number-dialog'), findsOneWidget);
      expect(
        find.text('Ce numéro est déjà utilisé pour une facture.'),
        findsOneWidget,
      );
      // Hors du modèle : refusé dans la fenêtre.
      await tester.enterText(key('number-dialog-field'), '10/X/2026');
      await tester.tap(key('number-dialog-ok'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('doit suivre le modèle 0146/DR-RTC-MALI/2026'),
        findsOneWidget,
      );
      await tester.enterText(
        key('number-dialog-field'),
        '0010/DR-RTC-MALI/2026',
      );
      await tester.tap(key('number-dialog-ok'));
      await tester.pumpAndSettle();
      // Toujours pris : le même message, la fenêtre reste.
      expect(key('number-dialog'), findsOneWidget);
      await tester.enterText(
        key('number-dialog-field'),
        '0020/DR-RTC-MALI/2026',
      );
      await tester.tap(key('number-dialog-ok'));
      await tester.pumpAndSettle();
      expect(key('number-dialog'), findsNothing);
      final invoices = await db
          .collection('workspaces/$_ws/documents')
          .where('number', isEqualTo: '0020/DR-RTC-MALI/2026')
          .get();
      expect(invoices.docs.single.data()['sourceDocId'], 'q');
      expect((await raw('q'))['status'], 'accepted');
    });

    testWidgets('renoncer au numéro ne crée rien', (tester) async {
      final d = await put(
        doc(
          id: 'q',
          type: DocType.quote,
          number: '1/D',
          clientName: 'ONG',
          sections: quoteSections,
        ),
      );
      await pump(tester, d, me: _fin);
      await transform(tester, 'detail-transform-invoice');
      await tester.tap(key('number-dialog-cancel'));
      await tester.pumpAndSettle();
      expect((await db.collection('workspaces/$_ws/documents').get()).size, 1);
      expect((await raw('q'))['status'], 'sent');
    });

    testWidgets('devis sans client : on demande le client d\'abord', (
      tester,
    ) async {
      await db.doc('workspaces/$_ws/numbering/invoice').set({
        'lastNumber': '5',
        'setByUid': 'x',
        'setAt': 1,
      });
      final d = await put(
        doc(
          id: 'q',
          type: DocType.quote,
          number: '1/D',
          clientName: '',
          sections: quoteSections,
        ),
      );
      await pump(tester, d, me: _fin);
      await transform(tester, 'detail-transform-invoice');
      expect(key('client-dialog'), findsOneWidget);
      // Renoncer ne fait rien.
      await tester.tap(key('client-dialog-cancel'));
      await tester.pumpAndSettle();
      expect(docs.transforms, 0);
      expect((await raw('q'))['status'], 'sent');
      await transform(tester, 'detail-transform-invoice');
      // Un nom vide est refusé sur place.
      await tester.tap(key('client-dialog-ok'));
      await tester.pumpAndSettle();
      expect(key('client-dialog'), findsOneWidget);
      await tester.enterText(key('client-dialog-field'), '  WCS/PNKB ');
      await tester.tap(key('client-dialog-ok'));
      await tester.pumpAndSettle();
      expect(docs.transforms, 1);
      expect((await raw('q'))['clientName'], 'WCS/PNKB');
      expect((await raw('q'))['status'], 'accepted');
      final invoices = await db
          .collection('workspaces/$_ws/documents')
          .where('type', isEqualTo: 'invoice')
          .get();
      expect(invoices.docs.single.data()['clientName'], 'WCS/PNKB');
    });

    testWidgets('pas de transformation d\'un document annulé', (tester) async {
      final d = await put(
        doc(
          id: 'q',
          type: DocType.quote,
          number: '1/D',
          status: DocStatus.cancelled,
          sections: quoteSections,
        ),
      );
      await pump(tester, d, me: _fin);
      expect(key('detail-transform-invoice'), findsNothing);
      expect(docs.transforms, 0);
    });
  });

  group('copies', () {
    testWidgets('dupliquer ouvre le formulaire avec un modèle, sans écrire', (
      tester,
    ) async {
      final d = await put(
        doc(
          id: 'a',
          number: '7/X/2026',
          clientName: 'ONG',
          discountCents: 500,
          lines: [line(100, 10000)],
        ),
      );
      await pump(tester, d, me: _fin);
      await tapAction(tester, 'detail-duplicate');
      final form = tester.widget<DocumentFormPage>(
        find.byType(DocumentFormPage),
      );
      expect(form.editing, isNull);
      expect(form.type, DocType.invoice);
      final t = form.template!;
      expect(t.number, isEmpty, reason: 'le formulaire propose le numéro');
      expect(t.clientName, 'ONG');
      expect(t.status, DocStatus.pending);
      expect(t.dateMs, day(2026, 12, 22));
      expect(t.id, isEmpty);
      expect(docs.creates, 0);
      expect((await db.collection('workspaces/$_ws/documents').get()).size, 1);
    });

    testWidgets('pour le mois suivant : date et désignations avancées', (
      tester,
    ) async {
      final d = await put(
        doc(
          id: 'a',
          number: '7/X/2026',
          dateMs: day(2026, 12, 15),
          lines: [line(100, 10000, 'Abonnement décembre 2026')],
          footnote: 'Période de décembre 2026',
        ),
      );
      await pump(tester, d, me: _fin);
      await tapAction(tester, 'detail-next-month');
      final t = tester
          .widget<DocumentFormPage>(find.byType(DocumentFormPage))
          .template!;
      expect(t.dateMs, day(2027, 1, 15));
      expect(t.lines.single.designation, 'Abonnement janvier 2027');
      expect(t.footnote, 'Période de janvier 2027');
      expect(t.number, isEmpty);
      expect(t.type, DocType.invoice);
    });

    testWidgets('un devis dupliqué reste un devis', (tester) async {
      final d = await put(
        doc(
          id: 'q',
          type: DocType.quote,
          number: '1/D',
          sections: quoteSections,
        ),
      );
      await pump(tester, d, me: _fin);
      await tapAction(tester, 'detail-duplicate');
      final form = tester.widget<DocumentFormPage>(
        find.byType(DocumentFormPage),
      );
      expect(form.type, DocType.quote);
      expect(form.template!.type, DocType.quote);
      expect(form.template!.sections.single.items.single.designation, 'Micro');
    });
  });

  group('modifier', () {
    testWidgets('ouvre le formulaire de modification', (tester) async {
      final d = await put(doc(id: 'a', number: '1/X'));
      await pump(tester, d, me: _fin);
      await tapAction(tester, 'detail-edit');
      final form = tester.widget<DocumentFormPage>(
        find.byType(DocumentFormPage),
      );
      expect(form.editing?.id, 'a');
    });
  });

  group('doublon', () {
    testWidgets('pastille et chemin pour corriger le numéro', (tester) async {
      await put(doc(id: 'a', number: '7/X/2026'));
      final b = await put(doc(id: 'b', number: '7/x/2026'));
      await pump(tester, b, me: _fin);
      expect(key('duplicate-badge-b'), findsOneWidget);
      expect(find.text('Doublon'), findsOneWidget);
      expect(key('detail-duplicate-note'), findsOneWidget);
      expect(find.textContaining('Modifier'), findsWidgets);
      await tapAction(tester, 'detail-edit');
      expect(find.byType(DocumentFormPage), findsOneWidget);
    });

    testWidgets('le caissier voit l\'alerte sans bouton de correction', (
      tester,
    ) async {
      await put(doc(id: 'a', number: '7/X/2026'));
      final b = await put(doc(id: 'b', number: '7/X/2026'));
      await pump(tester, b, me: _cai);
      expect(key('duplicate-badge-b'), findsOneWidget);
      expect(key('detail-edit'), findsNothing);
      expect(key('detail-duplicate-note'), findsOneWidget);
    });

    testWidgets('sans doublon : ni pastille ni alerte', (tester) async {
      final a = await put(doc(id: 'a', number: '7/X/2026'));
      await pump(tester, a, me: _fin);
      expect(key('duplicate-badge-a'), findsNothing);
      expect(key('detail-duplicate-note'), findsNothing);
    });
  });

  group('PDF', () {
    // Fabriquer le PDF lit des polices : il lui faut le vrai temps.
    Future<void> press(WidgetTester tester, String k) async {
      await tester.ensureVisible(key(k));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(key(k));
        await Future<void>.delayed(const Duration(milliseconds: 900));
      });
      await tester.pumpAndSettle();
    }

    for (final (label, me) in [('Caissier', _cai), ('Chargé', _fin)]) {
      testWidgets('$label : partager, imprimer, enregistrer', (tester) async {
        final d = await put(
          doc(
            id: 'a',
            number: '7/X/2026',
            clientName: 'WCS/PNKB',
            dateMs: day(2026, 12, 15),
          ),
        );
        await pump(tester, d, me: me);
        for (final k in readKeys) {
          await press(tester, k);
        }
        const name = 'Facture_WCS_PNKB_décembre_2026.pdf';
        for (final list in [
          platform.shared,
          platform.printed,
          platform.saved,
        ]) {
          expect(list, hasLength(1));
          expect(list.single.$2, name);
          expect(String.fromCharCodes(list.single.$1.take(4)), '%PDF');
        }
      });
    }

    testWidgets('le cachet n\'est lu que s\'il est coché', (tester) async {
      final d = await put(doc(id: 'a', number: '7/X/2026'));
      await pump(tester, d, me: _fin);
      await press(tester, 'detail-share');
      expect(orgs.seals, isNotEmpty);
      expect(orgs.seals, everyElement(isTrue));
    });

    testWidgets('un document annulé s\'exporte aussi', (tester) async {
      final d = await put(
        doc(id: 'a', number: '7/X/2026', status: DocStatus.cancelled),
      );
      await pump(tester, d, me: _cai);
      await press(tester, 'detail-save');
      expect(platform.saved, hasLength(1));
    });

    testWidgets('un devis s\'exporte avec son nom de fichier', (tester) async {
      final d = await put(
        doc(
          id: 'q',
          type: DocType.quote,
          number: '1/D',
          clientName: 'ONG',
          sections: quoteSections,
          dateMs: day(2026, 12, 15),
        ),
      );
      await pump(tester, d, me: _cai);
      await press(tester, 'detail-share');
      expect(platform.shared.single.$2, 'Devis_ONG_décembre_2026.pdf');
    });

    testWidgets('un échec de partage s\'affiche en français', (tester) async {
      platform.failWith = StateError('boom');
      final d = await put(doc(id: 'a', number: '7/X/2026'));
      await pump(tester, d, me: _cai);
      await press(tester, 'detail-share');
      expect(
        find.textContaining('le PDF n’a pas pu être partagé. Réessayez.'),
        findsOneWidget,
      );
    });

    testWidgets('enregistrement abandonné : aucun message d\'erreur', (
      tester,
    ) async {
      platform.saveResult = false;
      final d = await put(doc(id: 'a', number: '7/X/2026'));
      await pump(tester, d, me: _cai);
      await press(tester, 'detail-save');
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('l\'aperçu est affiché', (tester) async {
      final d = await put(doc(id: 'a', number: '7/X/2026'));
      await pump(tester, d, me: _cai);
      expect(find.text('APERCU'), findsOneWidget);
    });
  });

  group('document suivi seul (hors de la fenêtre de la liste)', () {
    for (final quote in [false, true]) {
      testWidgets(
        '${quote ? 'devis' : 'facture'} sorti de la liste puis annulé : figé',
        (tester) async {
          final a = await put(
            doc(
              id: 'a',
              type: quote ? DocType.quote : DocType.invoice,
              number: '1/X',
              clientName: 'ONG',
              dateMs: day(2026, 12, 1),
              sections: quote ? quoteSections : const [],
            ),
          );
          await pump(tester, a, me: _fin, listLimit: 1);
          expect(key('detail-edit'), findsOneWidget);
          // Un document plus récent : A sort de la fenêtre d'un document.
          await put(doc(id: 'b', number: '2/X', dateMs: day(2026, 12, 20)));
          await settleStreams(tester);
          await db.doc('workspaces/$_ws/documents/a').update({
            'status': 'cancelled',
            'rev': 2,
          });
          await settleStreams(tester);
          for (final k in writeKeys) {
            expect(key(k), findsNothing, reason: k);
          }
          expect(key('detail-cancelled-note'), findsOneWidget);
          expect(find.text('Annulé${quote ? '' : 'e'}'), findsWidgets);
          // Rien n'a été copié ni transformé.
          expect(docs.creates, 0);
          expect(docs.transforms, 0);
        },
      );
    }

    testWidgets('un document inconnu du cache n\'est ni annulé ni absent', (
      tester,
    ) async {
      // Le serveur n'a rien : le document reçu de la liste reste affiché,
      // sans être donné pour annulé.
      final d = doc(id: 'zz', number: '1/X', clientName: 'Hors liste');
      await pump(tester, d, me: _fin);
      expect(find.text('Hors liste'), findsWidgets);
      expect(key('detail-cancelled-note'), findsNothing);
    });
  });

  group('règlement de la facture', () {
    late _Payments payments;
    setUp(() => payments = _Payments(cash.payments));

    Future<void> putPayment(Payment p) =>
        db.doc('workspaces/$_ws/payments/${p.id}').set(p.toMap());

    Finder badge(String text) => find.descendant(
      of: key('settlement-badge-d1'),
      matching: find.text(text),
    );

    testWidgets('la pastille suit les paiements, un seul abonnement', (
      tester,
    ) async {
      final d = await put(doc());
      await pump(tester, d, me: _cai, payments: payments);
      expect(badge('En attente'), findsOneWidget);
      expect(key('status-badge-d1'), findsNothing);
      await putPayment(pay(amountCents: 4000));
      await settleStreams(tester);
      expect(badge('Partiellement payée'), findsOneWidget);
      await putPayment(pay(id: 'p2', amountCents: 6000));
      await settleStreams(tester);
      expect(badge('Payée'), findsOneWidget);
      expect(payments.asked, [
        ['d1'],
      ]);
    });

    testWidgets('échéance passée : « En retard »', (tester) async {
      final d = await put(doc(dueMs: day(2026, 12, 21)));
      await pump(tester, d, payments: payments);
      expect(badge('En retard'), findsOneWidget);
      await putPayment(pay(amountCents: 10000));
      await settleStreams(tester);
      expect(badge('En retard'), findsNothing);
    });

    testWidgets(
      'échéance passée, paiement d\'une autre devise : « À vérifier », '
      'jamais « En retard »',
      (tester) async {
        final d = await put(doc(dueMs: day(2026, 12, 21)));
        await putPayment(pay(creditCurrency: Currency.cdf));
        await pump(tester, d, payments: payments);
        expect(badge('En attente'), findsOneWidget);
        expect(badge('En retard'), findsNothing);
        final toCheck = find.descendant(
          of: key('mismatched-badge-d1'),
          matching: find.text('À vérifier'),
        );
        expect(toCheck, findsOneWidget);
        await putPayment(pay(cancelled: true, creditCurrency: Currency.cdf));
        await settleStreams(tester);
        expect(toCheck, findsNothing);
        expect(badge('En retard'), findsOneWidget);
      },
    );

    testWidgets(
      'paiement d\'une autre devise, non confirmé : ni « En attente », '
      'ni « En retard »',
      (tester) async {
        payments.answer = () => Stream.value(
          Loaded([pay(creditCurrency: Currency.cdf)], fromCache: true),
        );
        final d = await put(doc(dueMs: day(2026, 12, 21)));
        await pump(tester, d, payments: payments);
        await settleStreams(tester);
        expect(key('payments-unknown-badge-d1'), findsOneWidget);
        expect(find.text('En attente'), findsNothing);
        expect(find.text('En retard'), findsNothing);
        expect(key('mismatched-badge-d1'), findsOneWidget);
      },
    );

    testWidgets('annulée : « Annulée » ; devis : son statut, sans lecture', (
      tester,
    ) async {
      final d = await put(doc(status: DocStatus.cancelled));
      await pump(tester, d, payments: payments);
      expect(key('settlement-badge-d1'), findsNothing);
      expect(
        find.descendant(
          of: key('status-badge-d1'),
          matching: find.text('Annulée'),
        ),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      payments.asked.clear();
      await pump(tester, await put(quoteDoc()), payments: payments);
      expect(key('status-badge-a'), findsOneWidget);
      expect(key('settlement-badge-a'), findsNothing);
      expect(payments.asked, isEmpty);
    });

    for (final (name, paid, locked) in [
      ('actif', pay(), true),
      ('annulé', pay(cancelled: true), false),
    ]) {
      testWidgets('« Modifier » avec un paiement $name', (tester) async {
        final d = await put(doc());
        await putPayment(paid);
        await pump(tester, d, payments: payments);
        await settleStreams(tester);
        await tapAction(tester, 'detail-edit');
        final button = tester.widget<SegmentedButton<Currency>>(
          key('doc-currency'),
        );
        expect(button.onSelectionChanged, locked ? isNull : isNotNull);
      });
    }

    const missing =
        'Les paiements ne sont pas confirmés : le PDF sort sans les paiements '
        'ni le reste à payer.';

    testWidgets('paiements incertains : l\'aperçu et l\'export le disent', (
      tester,
    ) async {
      payments.answer = () => Stream.value(Loaded([pay()], skipped: 1));
      final d = await put(doc());
      await pump(tester, d, me: _cai, payments: payments);
      await settleStreams(tester);
      expect(
        tester.widget<Text>(key('detail-preview-note')).data,
        'Aperçu provisoire. $missing',
      );
      expect(
        tester.widget<Text>(key('payments-unconfirmed')).data,
        startsWith('Un paiement de cette facture est illisible'),
      );
      await tapAction(tester, 'detail-share');
      final dialog = key('pdf-incomplete-dialog');
      expect(dialog, findsOneWidget);
      expect(platform.shared, isEmpty);
      expect(
        find.descendant(of: dialog, matching: find.textContaining(missing)),
        findsOneWidget,
      );
      // Le profil, lui, est complet : rien ne le met en cause.
      expect(
        find.descendant(of: dialog, matching: find.textContaining('profil')),
        findsNothing,
      );
    });

    group('écart de taux marqué vu', () {
      const gap = 'payment-gap-p1';
      const mark = 'payment-gap-seen-p1', unmark = 'payment-gap-unseen-p1';
      const seenHere = 'Vu sur cet appareil.';

      /// 1 000 FC reçus, 100,00 \$ retirés de la facture.
      Payment odd({String id = 'p1', bool cancelled = false}) => pay(
        id: id,
        currency: Currency.cdf,
        amountCents: 100000,
        creditCents: 10000,
        cancelled: cancelled,
      );

      late SeenRateGaps gaps;
      // Lue dans chaque test : son temps simulé n'attend pas un futur de setUp.
      setUp(() {
        final prefs = FlakyPrefs();
        gaps = SeenRateGaps(
          uid: 'dir',
          workspaceId: _ws,
          prefs: () async => prefs,
        );
      });

      for (final me in [_dir, _fin]) {
        testWidgets('${me.role.name} : marquer, puis signaler à nouveau', (
          tester,
        ) async {
          await gaps.load();
          final d = await put(doc());
          await putPayment(odd());
          await pump(
            tester,
            d,
            me: me,
            payments: payments,
            seenRateGaps: gaps,
            scale: 1.6,
          );
          await settleStreams(tester);
          final text = tester.widget<Text>(key(gap)).data;
          void check({required bool seen}) {
            // L'écart reste écrit, vu ou non.
            expect(tester.widget<Text>(key(gap)).data, text);
            expect(key(mark), seen ? findsNothing : findsOneWidget);
            expect(key(unmark), seen ? findsOneWidget : findsNothing);
            expect(find.text(seenHere), seen ? findsOneWidget : findsNothing);
            final button = seen ? unmark : mark;
            expect(
              find.descendant(
                of: key(button),
                matching: find.text(
                  seen ? 'Signaler à nouveau' : 'Marquer comme vu',
                ),
              ),
              findsOneWidget,
            );
            expect(
              tester.getSize(key(button)).height,
              greaterThanOrEqualTo(48),
            );
            expect(tester.takeException(), isNull);
          }

          check(seen: false);
          await tapAction(tester, mark);
          check(seen: true);
          expect(gaps.isSeen('p1'), isTrue);
          await tapAction(tester, unmark);
          check(seen: false);
          expect(gaps.isSeen('p1'), isFalse);
        });
      }

      testWidgets('le lecteur d\'écran sait de quel paiement il s\'agit', (
        tester,
      ) async {
        await gaps.load();
        final semantics = tester.ensureSemantics();
        final d = await put(doc());
        await putPayment(odd());
        await putPayment(odd(id: 'p2'));
        await pump(tester, d, payments: payments, seenRateGaps: gaps);
        await settleStreams(tester);
        for (final rank in [1, 2]) {
          expect(
            find.bySemanticsLabel(
              RegExp(
                r'^Marquer comme vu : écart de taux du paiement de 1.000.FC du '
                '15/12/2026, paiement $rank sur 2\$',
              ),
            ),
            findsOneWidget,
          );
        }
        semantics.dispose();
      });

      testWidgets('Caissier : l\'écart, aucun bouton', (tester) async {
        final d = await put(doc());
        await putPayment(odd());
        await gaps.load();
        await gaps.mark('p1', _noon);
        await pump(tester, d, me: _cai, payments: payments, seenRateGaps: gaps);
        await settleStreams(tester);
        expect(key(gap), findsOneWidget);
        expect(key(mark), findsNothing);
        expect(key(unmark), findsNothing);
        expect(find.text(seenHere), findsNothing);
      });

      testWidgets('sans mémoire donnée, ou pas encore lue : aucun bouton', (
        tester,
      ) async {
        final d = await put(doc());
        await putPayment(odd());
        for (final seen in [null, SeenRateGaps(uid: 'x', workspaceId: _ws)]) {
          await tester.pumpWidget(const SizedBox.shrink());
          await pump(tester, d, payments: payments, seenRateGaps: seen);
          await settleStreams(tester);
          expect(key(gap), findsOneWidget);
          expect(key(mark), findsNothing);
        }
      });

      testWidgets('paiement sans écart ou annulé : rien', (tester) async {
        final d = await put(doc());
        await gaps.load();
        await putPayment(odd(cancelled: true));
        await putPayment(pay(id: 'p2'));
        await pump(tester, d, payments: payments, seenRateGaps: gaps);
        await settleStreams(tester);
        expect(key('payment-p1'), findsOneWidget);
        expect(key('payment-p2'), findsOneWidget);
        for (final id in ['p1', 'p2']) {
          expect(key('payment-gap-$id'), findsNothing);
          expect(key('payment-gap-seen-$id'), findsNothing);
          expect(key('payment-gap-unseen-$id'), findsNothing);
        }
      });
    });

    group('paiements sur le PDF', skip: !_hasPdftotext, () {
      /// Textes de l'aperçu et des trois exports.
      Future<List<String>> pdfTexts(
        WidgetTester tester, {
        bool anyway = false,
      }) async {
        Future<void> real() => tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 900)),
        );
        final shown = await tester.runAsync(() => preview!(PdfPageFormat.a4));
        for (final k in readKeys) {
          await tapAction(tester, k);
          if (anyway) await tapAction(tester, 'pdf-anyway');
          await real();
          await tester.pumpAndSettle();
        }
        return [
          _pdfText(shown!),
          for (final list in [
            platform.shared,
            platform.printed,
            platform.saved,
          ])
            _pdfText(list.single.$1),
        ];
      }

      testWidgets(
        'aperçu et exports : les paiements, et le reste de la fiche',
        (tester) async {
          final d = await put(doc());
          await putPayment(
            pay(
              currency: Currency.cdf,
              amountCents: 10000000,
              dateMs: day(2026, 12, 20),
            ),
          );
          await putPayment(pay(id: 'p2', cancelled: true));
          await putPayment(pay(id: 'p3', creditCurrency: Currency.cdf));
          await pump(tester, d, payments: payments);
          await settleStreams(tester);
          String plain(String? s) =>
              s!.replaceAll(RegExp('[\u00a0\u202f]'), ' ');
          expect(
            plain(tester.widget<Text>(key('payments-remaining')).data),
            'Reste à payer : 64,86 \$',
          );
          expect(
            find.byWidgetPredicate(
              (w) =>
                  w is Text &&
                  plain(w.data ?? '') == 'Retiré de la facture : 35,14 \$',
            ),
            findsOneWidget,
          );
          for (final t in await pdfTexts(tester)) {
            expect(
              t,
              contains(
                'Payé le 20/12/2026 (Espèces, 100 000 FC) -35,14 USD '
                'Reste à payer 64,86 USD '
                'Paiement (autre devise) non déduit du reste 142 275 CDF',
              ),
            );
            expect('Payé le'.allMatches(t), hasLength(1));
            expect(t, isNot(contains('Paiements non joints')));
          }
        },
      );

      final full = pay(amountCents: 10000);
      for (final (name, answer)
          in <(String, Stream<Loaded<List<Payment>>> Function())>[
            ('du cache', () => Stream.value(Loaded([full], fromCache: true))),
            (
              'en attente du serveur',
              () {
                final f = ScriptedFirestore()
                  ..emitQuery('workspaces/$_ws/payments', {
                    'p1': full.toMap(),
                  }, pending: true);
                return CashServices.fromFirestore(f).payments
                    .watchForDocs(_ws, ['d1']);
              },
            ),
            (
              'dont un illisible',
              () => Stream.value(Loaded([full], skipped: 1)),
            ),
            (
              'en erreur après une réponse',
              () async* {
                yield Loaded([full]);
                throw StateError('x');
              },
            ),
          ]) {
        testWidgets('$name : exporté quand même, ni paiement ni reste', (
          tester,
        ) async {
          payments.answer = answer;
          final d = await put(doc());
          await pump(tester, d, payments: payments);
          await tester.pump(const Duration(seconds: 3));
          // La personne sait ce qui manquera au PDF avant de l'exporter.
          expect(
            tester.widget<Text>(key('detail-preview-note')).data,
            'Aperçu provisoire. $missing',
          );
          await tapAction(tester, 'detail-share');
          await tester.pump(const Duration(seconds: 3));
          await tester.pumpAndSettle();
          expect(
            find.descendant(
              of: key('pdf-incomplete-dialog'),
              matching: find.textContaining(missing),
            ),
            findsOneWidget,
          );
          await tapAction(tester, 'pdf-incomplete-cancel');
          for (final t in await pdfTexts(tester, anyway: true)) {
            expect(t, contains('Total 100 USD'));
            expect(t, isNot(contains('Payé')));
            expect(t, isNot(contains('Reste à payer')));
            // Le client ne lit pas « rien n'est payé ».
            expect('Paiements non joints'.allMatches(t), hasLength(1));
          }
        });
      }
    });

    const notLoaded =
        'les paiements de cette facture ne sont pas encore confirmés. Réessayez '
        'quand la connexion est revenue.';

    /// Flux muets, à fermer par le test.
    Stream<Loaded<List<Payment>>> silent() {
      final c = StreamController<Loaded<List<Payment>>>();
      addTearDown(c.close);
      return c.stream;
    }

    Stream<Loaded<List<Payment>>> failing() => Stream.error(StateError('x'));

    Future<void> tapEdit(WidgetTester tester) async {
      await tester.ensureVisible(key('detail-edit'));
      await tester.pumpAndSettle();
      await tester.tap(key('detail-edit'));
      await tester.pump();
    }

    for (final (name, answer) in [('muets', silent), ('en erreur', failing)]) {
      testWidgets('paiements $name : ni « En attente », ni « En retard »', (
        tester,
      ) async {
        payments.answer = answer;
        final d = await put(doc(dueMs: day(2026, 12, 1)));
        await pump(tester, d, payments: payments);
        expect(find.text('Paiements non chargés'), findsOneWidget);
        expect(key('settlement-badge-d1'), findsNothing);
        expect(find.text('En attente'), findsNothing);
        expect(find.text('En retard'), findsNothing);
      });

      testWidgets('paiements $name : « Modifier » refuse, puis reprend', (
        tester,
      ) async {
        payments.answer = answer;
        final d = await put(doc());
        await putPayment(pay());
        await pump(tester, d, payments: payments);
        await tapEdit(tester);
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        expect(find.byType(DocumentFormPage), findsNothing);
        expect(find.textContaining(notLoaded), findsOneWidget);

        // Le réseau revient : un nouvel essai relit, et la devise est bloquée.
        payments.answer = null;
        await tapEdit(tester);
        await settleStreams(tester);
        expect(
          tester
              .widget<SegmentedButton<Currency>>(key('doc-currency'))
              .onSelectionChanged,
          isNull,
        );
      });
    }

    testWidgets('paiements arrivés pendant l\'attente : devise bloquée', (
      tester,
    ) async {
      late StreamController<Loaded<List<Payment>>> last;
      payments.answer = () {
        last = StreamController<Loaded<List<Payment>>>();
        addTearDown(last.close);
        return last.stream;
      };
      final d = await put(doc());
      await pump(tester, d, payments: payments);
      await tapEdit(tester);
      expect(find.byType(DocumentFormPage), findsNothing);
      last.add(Loaded([pay()]));
      await settleStreams(tester);
      expect(
        tester
            .widget<SegmentedButton<Currency>>(key('doc-currency'))
            .onSelectionChanged,
        isNull,
      );
    });

    testWidgets('facture annulée pendant l\'attente : pas de formulaire', (
      tester,
    ) async {
      payments.answer = silent;
      final d = await put(doc());
      await pump(tester, d, payments: payments);
      await tapEdit(tester);
      await put(d.copyWith(status: DocStatus.cancelled));
      await settleStreams(tester);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.byType(DocumentFormPage), findsNothing);
      expect(find.textContaining(': ce document est annulé :'), findsOneWidget);
    });

    testWidgets('seul un paiement annulé est connu, non confirmé : ni « En '
        'attente », ni « En retard »', (tester) async {
      payments.answer = () =>
          Stream.value(Loaded([pay(cancelled: true)], fromCache: true));
      final d = await put(doc(dueMs: day(2026, 12, 1)));
      await pump(tester, d, payments: payments);
      expect(find.text('Paiements non chargés'), findsOneWidget);
      expect(key('settlement-badge-d1'), findsNothing);
      expect(find.text('En attente'), findsNothing);
      expect(find.text('En retard'), findsNothing);
      expect(key('payments-remaining'), findsNothing);
      expect(key('payment-p1'), findsOneWidget);
    });

    testWidgets(
      'paiement que le serveur n\'a pas encore accepté : la page le dit '
      'provisoire, puis confirmé',
      (tester) async {
        final f = ScriptedFirestore();
        void answer({required bool pending}) => f.emitQuery(
          'workspaces/$_ws/payments',
          {'p1': pay(amountCents: 4000).toMap()},
          pending: pending,
        );
        answer(pending: true);
        final d = await put(doc());
        await pump(tester, d, payments: CashServices.fromFirestore(f).payments);
        expect(badge('Partiellement payée (non confirmé)'), findsOneWidget);
        expect(key('payments-unconfirmed'), findsOneWidget);
        expect(
          tester.widget<Text>(key('payments-remaining')).data,
          endsWith('(provisoire)'),
        );
        expect(
          tester.widget<Text>(key('detail-preview-note')).data,
          'Aperçu provisoire. $missing',
        );
        answer(pending: false);
        await tester.pumpAndSettle();
        expect(badge('Partiellement payée'), findsOneWidget);
        expect(key('payments-unconfirmed'), findsNothing);
        expect(key('detail-preview-note'), findsNothing);
        expect(
          tester.widget<Text>(key('payments-remaining')).data,
          isNot(contains('provisoire')),
        );
      },
    );

    testWidgets('paiement du cache : état montré sans « En retard », devise '
        'bloquée', (tester) async {
      payments.answer = () => Stream.value(Loaded([pay()], fromCache: true));
      final d = await put(doc(dueMs: day(2026, 12, 1)));
      await pump(tester, d, payments: payments);
      expect(badge('Partiellement payée (non confirmé)'), findsOneWidget);
      expect(badge('En retard'), findsNothing);
      await tapEdit(tester);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<SegmentedButton<Currency>>(key('doc-currency'))
            .onSelectionChanged,
        isNull,
      );
    });

    testWidgets(
      '400 px, texte à 160 % : les pastilles non confirmées tiennent, '
      'avec le trop-perçu et « À vérifier »',
      (tester) async {
        final other = pay(id: 'x', creditCurrency: Currency.cdf);
        var paid = <Payment>[];
        payments.answer = () => Stream.value(Loaded(paid, fromCache: true));
        final d = await put(doc(dueMs: day(2026, 12, 1)));
        for (final (cents, label) in [
          (4000, 'Partiellement payée (non confirmé)'),
          (99999999999, 'Payée (non confirmé)'),
        ]) {
          paid = [pay(amountCents: cents), other];
          await tester.pumpWidget(const SizedBox.shrink());
          await pump(
            tester,
            d,
            payments: payments,
            size: const Size(400, 2400),
            scale: 1.6,
          );
          expect(tester.takeException(), isNull);
          expect(badge(label), findsOneWidget);
          expect(key('mismatched-badge-d1'), findsOneWidget);
          expect(
            key('overpaid-badge-d1'),
            cents > 10000 ? findsOneWidget : findsNothing,
          );
          for (final k in ['settlement-badge-d1', 'mismatched-badge-d1']) {
            expect(tester.getRect(key(k)).right, lessThanOrEqualTo(400));
          }
          final edit = tester.getSize(key('detail-edit'));
          expect(edit.height, greaterThanOrEqualTo(48));
        }
      },
    );

    String plain(String? s) =>
        (s ?? '').replaceAll(RegExp('[\u00a0\u202f]'), ' ');
    String? warning(WidgetTester tester) =>
        key('detail-payment-warning').evaluate().isEmpty
        ? null
        : plain(tester.widget<Text>(key('detail-payment-warning')).data);

    Future<void> putBook() => db
        .doc('workspaces/$_ws/books/b1')
        .set(
          Book(
            id: 'b1',
            name: 'Caisse principale',
            type: BookType.caisseEspeces,
            color: 0xFF1565C0,
            archived: false,
            openingUsdCents: 0,
            openingCdfCents: 0,
            balanceUsdCents: 0,
            balanceCdfCents: 0,
            createdAt: DateTime.utc(2026),
          ).toCreateMap(lastAuditId: 'a0'),
        );

    testWidgets('le reçu d\'un paiement s\'ouvre, et ramène à la facture', (
      tester,
    ) async {
      await putBook();
      final d = await put(doc());
      await db.doc('workspaces/$_ws/receipts/p1-1').set(receipt().toMap());
      await putPayment(pay(amountCents: 10000, receiptId: 'p1-1'));
      await pump(tester, d);
      await tapAction(tester, 'payment-receipt-p1');
      expect(find.byType(ReceiptDetailPage), findsOneWidget);
      await tapAction(tester, 'receipt-open-invoice');
      expect(find.byType(ReceiptDetailPage), findsNothing);
      expect(key('payment-receipt-p1'), findsOneWidget);
    });

    testWidgets('annuler le seul paiement : « En attente », boutons suivis', (
      tester,
    ) async {
      await putBook();
      final d = await put(doc());
      await putPayment(pay(amountCents: 10000));
      await pump(tester, d);
      expect(badge('Payée'), findsOneWidget);
      expect(find.text('Encaisser un autre paiement'), findsOneWidget);
      await tapAction(tester, 'payment-cancel-p1');
      await tester.enterText(key('payment-cancel-reason'), 'Erreur');
      await tapAction(tester, 'payment-cancel-yes');
      expect(badge('En attente'), findsOneWidget);
      expect(find.text('Encaisser'), findsOneWidget);
      expect(key('payment-cancel-p1'), findsNothing);
    });

    testWidgets('payée deux fois : excédent exact, puis un des deux annulé', (
      tester,
    ) async {
      await putBook();
      final d = await put(doc());
      await putPayment(pay(amountCents: 10000));
      await putPayment(pay(id: 'p2', amountCents: 10000));
      await pump(tester, d);
      Finder over() => find.descendant(
        of: key('overpaid-badge-d1'),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Text &&
              plain(w.data) == 'Payé en trop de 100,00 \$ — à examiner',
        ),
      );
      expect(over(), findsOneWidget);
      expect(key('excess-accept'), findsOneWidget);
      await tapAction(tester, 'payment-cancel-p2');
      await tester.enterText(key('payment-cancel-reason'), 'Doublon');
      await tapAction(tester, 'payment-cancel-yes');
      expect(key('overpaid-badge-d1'), findsNothing);
      expect(key('excess-accept'), findsNothing);
      expect(badge('Payée'), findsOneWidget);
    });

    testWidgets('payée en trop : le Caissier voit la pastille, pas le bouton', (
      tester,
    ) async {
      final d = await put(doc());
      await putPayment(pay(amountCents: 12000));
      await pump(tester, d, me: _cai);
      expect(key('overpaid-badge-d1'), findsOneWidget);
      expect(key('excess-accept'), findsNothing);
    });

    testWidgets('facture annulée avec un paiement actif : avertie, sans '
        'pastille d\'excédent', (tester) async {
      final d = await put(doc(status: DocStatus.cancelled));
      await putPayment(pay(amountCents: 12000));
      await pump(tester, d);
      expect(warning(tester), contains('annulée'));
      expect(warning(tester), contains('paiement'));
      expect(key('overpaid-badge-d1'), findsNothing);
      expect(key('payment-add'), findsNothing);
      await putPayment(pay(amountCents: 12000, cancelled: true));
      await settleStreams(tester);
      expect(warning(tester), isNull);
    });

    testWidgets('paiement d\'une autre devise : averti, non compté', (
      tester,
    ) async {
      final d = await put(doc());
      await pump(tester, d);
      expect(warning(tester), isNull);
      await putPayment(pay(creditCurrency: Currency.cdf));
      await settleStreams(tester);
      expect(warning(tester), contains('ne le compte pas'));
      expect(badge('En attente'), findsOneWidget);
    });

    testWidgets(
      '« Annuler le document » refusé tant qu\'un paiement est actif',
      (tester) async {
        const refusal = "annulez d'abord les paiements de cette facture.";
        final d = await put(doc());
        await putPayment(pay());
        await pump(tester, d);
        await tapAction(tester, 'detail-cancel');
        expect(key('confirm-cancel-yes'), findsNothing);
        expect(find.textContaining(refusal), findsOneWidget);
        expect((await raw('d1'))['status'], 'pending');
        expect(await audits(), isEmpty);
      },
    );

    testWidgets('un paiement arrive pendant la question : rien n\'est annulé', (
      tester,
    ) async {
      final d = await put(doc());
      await pump(tester, d);
      await tapAction(tester, 'detail-cancel');
      expect(find.textContaining('peuvent manquer sur cet'), findsNothing);
      await putPayment(pay());
      await settleStreams(tester);
      await tester.tap(key('confirm-cancel-yes'));
      await settleStreams(tester);
      expect(find.textContaining("annulez d'abord"), findsOneWidget);
      expect((await raw('d1'))['status'], 'pending');
    });

    testWidgets('paiements non confirmés : le dialogue d\'annulation le dit', (
      tester,
    ) async {
      payments.answer = silent;
      final d = await put(doc());
      await pump(tester, d, payments: payments);
      await tapAction(tester, 'detail-cancel');
      expect(
        find.textContaining(
          'Des paiements récents peuvent manquer sur cet appareil.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('échéance écrite si la facture en porte une', (tester) async {
      final d = await put(doc(dueMs: day(2027, 1, 15)));
      await pump(tester, d);
      expect(find.text('Échéance'), findsOneWidget);
      expect(find.text('15/01/2027'), findsOneWidget);
      await put(d.copyWith(dueMs: null));
      await settleStreams(tester);
      expect(find.text('Échéance'), findsNothing);
    });

    testWidgets('écran tourné pendant la question : l\'annulation part', (
      tester,
    ) async {
      await putBook();
      final d = await put(doc());
      await putPayment(pay());
      await pump(tester, d, size: const Size(700, 1200));
      await tapAction(tester, 'payment-cancel-p1');
      await tester.enterText(key('payment-cancel-reason'), 'Erreur');
      tester.view.physicalSize = const Size(1200, 700);
      await tester.pumpAndSettle();
      await tester.tap(key('payment-cancel-yes'));
      await settleStreams(tester);
      final p = (await db.doc('workspaces/$_ws/payments/p1').get()).data()!;
      expect(p['status'], 'cancelled');
    });

    testWidgets('profil et paiements incertains : le dialogue dit les deux', (
      tester,
    ) async {
      payments.answer = () => Stream.error(StateError('x'));
      orgs.orgFactory = () => Stream.error(StateError('x'));
      final d = await put(doc());
      await pump(tester, d, me: _cai, payments: payments);
      await tapAction(tester, 'detail-share');
      final dialog = key('pdf-incomplete-dialog');
      for (final text in ['profil de la radio', missing]) {
        expect(
          find.descendant(of: dialog, matching: find.textContaining(text)),
          findsOneWidget,
        );
      }
    });
  });

  group('PDF : jamais d\'envoi incomplet sans le dire', () {
    Future<void> press(WidgetTester tester, String k) async {
      await tester.ensureVisible(key(k));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(key(k));
        await Future<void>.delayed(const Duration(milliseconds: 900));
      });
      await tester.pumpAndSettle();
    }

    Stream<Loaded<Organization?>> orgDown() => Stream.error(
      FirebaseException(plugin: 'cloud_firestore', code: 'unavailable'),
    );

    testWidgets('profil illisible : rien ne part sans choix', (tester) async {
      orgs.orgFactory = orgDown;
      final d = await put(doc(id: 'a', number: '7/X/2026'));
      await pump(tester, d, me: _cai);
      await press(tester, 'detail-share');
      expect(key('pdf-incomplete-dialog'), findsOneWidget);
      expect(platform.shared, isEmpty);
      // Renoncer : toujours rien.
      await tester.tap(key('pdf-incomplete-cancel'));
      await tester.pumpAndSettle();
      expect(platform.shared, isEmpty);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('« Exporter quand même » exporte, avec ce qu\'on a', (
      tester,
    ) async {
      orgs.orgFactory = orgDown;
      final d = await put(doc(id: 'a', number: '7/X/2026'));
      await pump(tester, d, me: _cai);
      await press(tester, 'detail-save');
      expect(platform.saved, isEmpty);
      await tester.runAsync(() async {
        await tester.tap(key('pdf-anyway'));
        await Future<void>.delayed(const Duration(milliseconds: 900));
      });
      await tester.pumpAndSettle();
      expect(platform.saved, hasLength(1));
      expect(String.fromCharCodes(platform.saved.single.$1.take(4)), '%PDF');
    });

    testWidgets('« Réessayer » relit : le profil arrive, l\'export suit', (
      tester,
    ) async {
      var calls = 0;
      orgs.orgFactory = () => ++calls == 1
          ? orgDown()
          : Stream<Loaded<Organization?>>.value(
              Loaded<Organization?>(
                Organization.fromMap({'legalName': 'Radio'}),
              ),
            );
      final d = await put(doc(id: 'a', number: '7/X/2026'));
      await pump(tester, d, me: _cai);
      await press(tester, 'detail-print');
      expect(key('pdf-incomplete-dialog'), findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(key('pdf-retry'));
        await Future<void>.delayed(const Duration(milliseconds: 1200));
      });
      await tester.pumpAndSettle();
      expect(key('pdf-incomplete-dialog'), findsNothing);
      expect(platform.printed, hasLength(1));
      expect(calls, 2);
    });

    testWidgets(
      '« Exporter quand même » prend le profil arrivé pendant le dialogue',
      (tester) async {
        final c = StreamController<Loaded<Organization?>>();
        addTearDown(c.close);
        orgs.orgFactory = () => c.stream;
        final d = await put(
          doc(id: 'a', number: '7/X/2026', dateMs: day(2026, 12, 15)),
        );
        await pump(tester, d, me: _cai);
        c.add(const Loaded<Organization?>(null, fromCache: true));
        await settleStreams(tester);
        await tester.ensureVisible(key('detail-save'));
        await tester.pumpAndSettle();
        await tester.tap(key('detail-save'));
        await tester.pump();
        // Le serveur reste muet : l'attente de 3 s s'épuise.
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();
        expect(key('pdf-incomplete-dialog'), findsOneWidget);
        // Le profil arrive pendant que le dialogue est ouvert.
        final org = Organization.fromMap({
          'legalName': 'Radio Mali',
          'address': 'Avenue du Fleuve ' * 8,
          'footerNote': 'Note de pied ' * 20,
        });
        c.add(Loaded<Organization?>(org));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.tap(key('pdf-anyway'));
        // Fabriquer le PDF prend plus ou moins de temps selon la charge ;
        // le dialogue a besoin d'images pour se fermer.
        for (var i = 0; i < 100 && platform.saved.isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.pumpAndSettle();
        expect(platform.saved, hasLength(1));
        final withOrg = await tester.runAsync(
          () => buildDocumentPdf(
            doc: d,
            org: org,
            branding: const Branding(),
            settings: DocSettings.defaults,
            // Le document et sa fiche sont confirmés, le profil aussi.
            qr: QrState.shown,
          ),
        );
        final fallback = await tester.runAsync(
          () => buildDocumentPdf(
            doc: d,
            org: Organization.initial(),
            branding: const Branding(),
            settings: DocSettings.defaults,
          ),
        );
        final saved = platform.saved.single.$1.length;
        expect(saved, withOrg!.length);
        expect(saved, isNot(fallback!.length));
      },
    );

    testWidgets('l\'aperçu dit qu\'il est provisoire', (tester) async {
      orgs.orgFactory = orgDown;
      final d = await put(doc(id: 'a', number: '7/X/2026'));
      await pump(tester, d, me: _cai);
      expect(key('detail-preview-note'), findsOneWidget);
    });

    testWidgets('profil complet : pas de note, pas de dialogue', (
      tester,
    ) async {
      final d = await put(doc(id: 'a', number: '7/X/2026'));
      await pump(tester, d, me: _cai);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();
      expect(key('detail-preview-note'), findsNothing);
      await press(tester, 'detail-share');
      expect(key('pdf-incomplete-dialog'), findsNothing);
      expect(platform.shared, hasLength(1));
    });

    testWidgets('images partielles puis complètes : le PDF a les sceaux', (
      tester,
    ) async {
      final c = StreamController<Loaded<Branding>>();
      addTearDown(c.close);
      orgs.brandingFactory = () => c.stream;
      Uint8List ink(bool oval) {
        final m = img.Image(width: 300, height: 170, numChannels: 4);
        final col = img.ColorRgba8(40, 60, 200, 255);
        if (oval) {
          for (var r = 0; r < 4; r++) {
            img.drawCircle(m, x: 150, y: 85, radius: 80 - r, color: col);
          }
        } else {
          img.drawLine(m, x1: 5, y1: 150, x2: 290, y2: 20, color: col);
        }
        return img.encodePng(m);
      }

      final d = await put(doc(id: 'a', number: '7/X/2026'));
      await pump(tester, d, me: _fin);
      // Première lecture : le logo seulement, confirmée par le serveur.
      c.add(Loaded(Branding(logo: ink(false))));
      await settleStreams(tester);
      await press(tester, 'detail-share');
      final partial = platform.shared.single.$1.length;
      // La lecture complète arrive ensuite : le même écran, un second envoi.
      c.add(
        Loaded(
          Branding(
            logo: ink(false),
            stamp: ink(true),
            signatures: [ink(false), ink(false)],
          ),
        ),
      );
      await settleStreams(tester);
      await press(tester, 'detail-share');
      final full = platform.shared.last.$1.length;
      expect(platform.shared, hasLength(2));
      expect(full, greaterThan(partial));
    });

    testWidgets('droits insuffisants pour les sceaux : dit, sans bloquer', (
      tester,
    ) async {
      orgs.brandingFactory = () => Stream.error(
        FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'),
      );
      final d = await put(doc(id: 'a', number: '7/X/2026'));
      await pump(tester, d, me: _cai);
      expect(key('detail-no-seals-note'), findsOneWidget);
      await press(tester, 'detail-share');
      expect(key('pdf-incomplete-dialog'), findsNothing);
      expect(platform.shared, hasLength(1));
    });
  });

  group('messages d\'échec : aucun n\'en efface un autre', () {
    testWidgets('un refus local ne retire pas un échec non lu', (tester) async {
      final d = await put(quoteDoc());
      await pump(tester, d, me: _fin);
      // Échec tardif du serveur : barre persistante.
      docs.statusScript = (onSent) {
        onSent?.call();
        return Future.error(
          FirebaseException(
            plugin: 'cloud_firestore',
            code: 'permission-denied',
          ),
        );
      };
      await tapAction(tester, 'detail-toggle');
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(find.textContaining('action refusée'), findsOneWidget);
      // Refus local sur la même action : il se met derrière, rien n'est perdu.
      docs.statusScript = (_) =>
          Future.error(const DocumentException('Ce document est introuvable.'));
      await tapAction(tester, 'detail-toggle');
      expect(find.textContaining('action refusée'), findsOneWidget);
      await tester.tap(find.text('Fermer'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('ce document est introuvable.'),
        findsOneWidget,
      );
    });

    testWidgets('un échec de PDF ne retire pas un échec non lu', (
      tester,
    ) async {
      platform.failWith = StateError('boom');
      final d = await put(quoteDoc());
      await pump(tester, d, me: _fin);
      docs.statusScript = (onSent) {
        onSent?.call();
        return Future.error(
          FirebaseException(
            plugin: 'cloud_firestore',
            code: 'permission-denied',
          ),
        );
      };
      await tapAction(tester, 'detail-toggle');
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      await tester.ensureVisible(key('detail-share'));
      await tester.runAsync(() async {
        await tester.tap(key('detail-share'));
        await Future<void>.delayed(const Duration(milliseconds: 900));
      });
      await tester.pumpAndSettle();
      expect(find.textContaining('action refusée'), findsOneWidget);
      await tester.tap(find.text('Fermer'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('le PDF n’a pas pu être partagé'),
        findsOneWidget,
      );
    });
  });

  group('doublon annulé', () {
    testWidgets('le gérant n\'est pas renvoyé à lui-même', (tester) async {
      await put(doc(id: 'a', number: '7/X/2026'));
      final b = await put(
        doc(id: 'b', number: '7/X/2026', status: DocStatus.cancelled),
      );
      await pump(tester, b, me: _dir);
      final note = tester.widget<Text>(key('detail-duplicate-note'));
      expect(note.data, isNot(contains('Signalez-le')));
      expect(note.data, contains('annulé'));
      expect(key('detail-edit'), findsNothing);
    });
  });

  group('lecture', () {
    testWidgets('le document suit ses changements', (tester) async {
      final d = await put(doc(id: 'a', number: '1/X', clientName: 'Ancien'));
      await pump(tester, d, me: _fin);
      expect(find.text('Ancien'), findsWidgets);
      await db.doc('workspaces/$_ws/documents/a').update({
        'clientName': 'Nouveau',
        'rev': 2,
      });
      await tester.pumpAndSettle();
      expect(find.text('Nouveau'), findsWidgets);
      expect(find.text('Ancien'), findsNothing);
    });

    testWidgets('hors de la liste lue : le dernier état connu reste affiché', (
      tester,
    ) async {
      // La liste ne contient pas ce document (limite) : on garde celui reçu.
      final d = doc(id: 'zz', number: '1/X', clientName: 'Hors liste');
      await pump(tester, d, me: _cai);
      expect(find.text('Hors liste'), findsWidgets);
    });
  });

  group('cases du cachet et des signatures', () {
    const all = SealChoice(stamp: true, signatures: true);
    const signaturesOnly = SealChoice(stamp: false, signatures: true);
    late List<(DocStatus, SealChoice, Branding)> built;
    late List<(bool, QrState)> drafts;
    setUp(() {
      built = [];
      drafts = [];
    });

    Future<Uint8List> record({
      required Document doc,
      required Organization org,
      required Branding branding,
      required DocSettings settings,
      required List<Payment> payments,
      required bool paymentsOmitted,
      required QrState qr,
      required SealChoice seals,
      required bool draft,
    }) async {
      built.add((doc.status, seals, branding));
      drafts.add((draft, qr));
      return Uint8List(1);
    }

    Future<void> images() => orgs.saveBranding(
      _ws,
      Branding(
        logo: Uint8List(3),
        stamp: Uint8List(4),
        signatures: [Uint8List(5), Uint8List(6)],
      ),
    );

    bool ticked(WidgetTester tester, String k) =>
        tester.widget<CheckboxListTile>(key(k)).value!;

    Future<void> previewed(WidgetTester tester) async {
      final done = preview!(PdfPageFormat.a4);
      await settleStreams(tester);
      // Non confirmé : l'attente du serveur s'épuise.
      await tester.pump(const Duration(seconds: 4));
      await done;
    }

    testWidgets('Directeur : cochées ; en décocher une refait tout sans elle', (
      tester,
    ) async {
      await images();
      final d = await put(doc(id: 'a', number: '7/X'));
      await pump(tester, d, buildPdf: record);
      await settleStreams(tester);
      expect(find.text('Mettre le cachet'), findsOneWidget);
      expect(find.text('Mettre les signatures'), findsOneWidget);
      expect(ticked(tester, 'seal-stamp'), isTrue);
      expect(ticked(tester, 'seal-signatures'), isTrue);
      await previewed(tester);
      expect(built.last.$2, all);
      final before = preview;
      await tapAction(tester, 'seal-stamp');
      expect(ticked(tester, 'seal-stamp'), isFalse);
      // L'aperçu est un autre.
      expect(preview, isNot(same(before)));
      await previewed(tester);
      for (final k in readKeys) {
        await tapAction(tester, k);
      }
      expect(built, hasLength(5));
      for (final (_, seals, _) in built.skip(1)) {
        expect(seals, signaturesOnly);
      }
      expect([
        platform.shared,
        platform.printed,
        platform.saved,
      ], everyElement(hasLength(1)));
    });

    testWidgets('web : décochées, rien n\'est lu avant d\'en cocher une', (
      tester,
    ) async {
      await images();
      final d = await put(doc(id: 'a', number: '7/X'));
      await pump(tester, d, buildPdf: record, isWeb: true);
      expect(ticked(tester, 'seal-stamp'), isFalse);
      expect(ticked(tester, 'seal-signatures'), isFalse);
      expect(orgs.seals, [false]);
      await tapAction(tester, 'seal-stamp');
      expect(orgs.seals, [false, true]);
      await tapAction(tester, 'detail-share');
      final (_, seals, branding) = built.last;
      expect(seals, const SealChoice(stamp: true, signatures: false));
      expect(branding.stamp, isNotNull);
    });

    testWidgets('web : cochée, puis réseau coupé : dit avant l\'export', (
      tester,
    ) async {
      final logo = Branding(logo: Uint8List(3));
      orgs.brandingFactory = () =>
          orgs.seals.last ? const Stream.empty() : Stream.value(Loaded(logo));
      final d = await put(doc(id: 'a', number: '7/X'));
      await pump(tester, d, buildPdf: record, isWeb: true);
      await tapAction(tester, 'seal-stamp');
      await tapAction(tester, 'detail-share');
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(key('pdf-incomplete-dialog'), findsOneWidget);
      expect(find.textContaining('cachet, mention'), findsOneWidget);
      expect(platform.shared, isEmpty);
    });

    testWidgets('Caissier : aucune case, ni cachet ni signatures', (
      tester,
    ) async {
      await images();
      final d = await put(doc(id: 'a', number: '7/X'));
      await pump(tester, d, me: _cai, buildPdf: record);
      expect(key('seal-stamp'), findsNothing);
      expect(key('seal-signatures'), findsNothing);
      await tapAction(tester, 'detail-share');
      expect(built.last.$2, SealChoice.none);
      expect(orgs.seals, [false]);
    });

    /// Le serveur a refusé une écriture de [d], faite ici par le Directeur.
    Future<void> refuse(Document d, {String action = 'create'}) async {
      await docs.outbox.add(
        DocumentOutboxEntry(
          workspaceId: _ws,
          docId: d.id,
          byUid: 'dir',
          byName: 'Awa',
          action: action,
          snapshot: d.copyWith(lastAuditId: 'x1').toMap(),
          label: 'Facture',
          firedAtMs: 1,
        ),
      );
      await docs.outbox.refuse(d.id, 'Refusé.', auditId: 'x1');
    }

    /// Partage sans confirmation du serveur.
    Future<void> shareAnyway(WidgetTester tester) async {
      await tapAction(tester, 'detail-share');
      await tester.pump(const Duration(seconds: 4));
      await settleStreams(tester);
      for (final k in ['document-unconfirmed-export', 'pdf-anyway']) {
        if (key(k).evaluate().isNotEmpty) {
          await tester.tap(key(k));
          await settleStreams(tester);
        }
      }
    }

    Future<void> expectDraft(WidgetTester tester) async {
      for (final k in ['seal-stamp', 'seal-signatures', 'seal-cancelled']) {
        expect(key(k), findsNothing, reason: k);
      }
      expect(orgs.seals.last, isFalse);
      await previewed(tester);
      expect(built.last.$2, SealChoice.none);
      expect(drafts.last, (true, QrState.unconfirmed));
      final before = built.length;
      await shareAnyway(tester);
      expect(built.length, greaterThan(before));
      expect(built.last.$2, SealChoice.none);
      expect(built.last.$3.stamp, isNull);
      expect(drafts.last, (true, QrState.unconfirmed));
      expect(platform.shared, hasLength(1));
    }

    testWidgets('disparu du serveur : ni case ni cachet, un brouillon', (
      tester,
    ) async {
      await images();
      final d = await put(doc(id: 'a', number: '7/X'));
      await pump(tester, d, buildPdf: record);
      expect(ticked(tester, 'seal-stamp'), isTrue);
      await previewed(tester);
      expect(drafts.last, (false, QrState.shown));
      final before = preview;
      await db.doc('workspaces/$_ws/documents/a').delete();
      await settleStreams(tester);
      expect(key('detail-gone-note'), findsOneWidget);
      expect(preview, isNot(same(before)));
      await expectDraft(tester);
    });

    for (final (label, vague) in [
      ('en cache', const Loaded<Document?>(null, fromCache: true)),
      ('illisible', const Loaded<Document?>(null, incomplete: true)),
    ]) {
      testWidgets('disparu, puis une absence $label : reste un brouillon', (
        tester,
      ) async {
        await images();
        final d = doc(id: 'a', number: '7/X');
        final reads = StreamController<Loaded<Document?>>.broadcast();
        addTearDown(reads.close);
        docs.one = reads.stream;
        await pump(tester, d, buildPdf: record);
        reads.add(Loaded<Document?>(d));
        await settleStreams(tester);
        expect(ticked(tester, 'seal-stamp'), isTrue);
        reads.add(const Loaded<Document?>(null));
        await settleStreams(tester);
        expect(key('detail-gone-note'), findsOneWidget);
        reads.add(vague);
        await settleStreams(tester);
        expect(key('detail-gone-note'), findsOneWidget);
        await expectDraft(tester);
        // Le document revenu, ses cases reviennent.
        reads.add(Loaded<Document?>(d));
        await settleStreams(tester);
        expect(key('detail-gone-note'), findsNothing);
        expect(ticked(tester, 'seal-stamp'), isTrue);
      });
    }

    testWidgets('refusé, encore montré par l\'appareil : un brouillon', (
      tester,
    ) async {
      await images();
      final d = doc(id: 'a', number: '7/X');
      docs.one = Stream.value(Loaded<Document?>(d, fromCache: true));
      await pump(tester, d, buildPdf: record);
      expect(ticked(tester, 'seal-stamp'), isTrue);
      await refuse(d);
      await settleStreams(tester);
      await expectDraft(tester);
    });

    testWidgets('modification refusée, document confirmé : reste l\'original', (
      tester,
    ) async {
      await images();
      final d = await put(doc(id: 'a', number: '7/X'));
      await pump(tester, d, buildPdf: record);
      await refuse(d, action: 'update');
      await settleStreams(tester);
      expect(ticked(tester, 'seal-stamp'), isTrue);
      await tapAction(tester, 'detail-share');
      expect(built.last.$2, all);
      expect(drafts.last, (false, QrState.shown));
    });

    testWidgets('annulé : pas de case, une phrase', (tester) async {
      final d = await put(doc(id: 'a', status: DocStatus.cancelled));
      await pump(tester, d, buildPdf: record);
      expect(key('seal-stamp'), findsNothing);
      expect(key('seal-signatures'), findsNothing);
      expect(
        find.text('Un document annulé sort sans cachet ni signatures.'),
        findsOneWidget,
      );
      await tapAction(tester, 'detail-share');
      expect(built.last.$2, SealChoice.none);
    });

    testWidgets('annulé pendant l\'affichage : les cases s\'en vont', (
      tester,
    ) async {
      final d = await put(doc(id: 'a', number: '7/X'));
      await pump(tester, d, buildPdf: record);
      expect(key('seal-stamp'), findsOneWidget);
      await db.doc('workspaces/$_ws/documents/a').update({
        'status': 'cancelled',
        'rev': 2,
      });
      await settleStreams(tester);
      expect(key('seal-stamp'), findsNothing);
      expect(key('seal-cancelled'), findsOneWidget);
      await tapAction(tester, 'detail-share');
      expect(built.last.$1, DocStatus.cancelled);
      expect(built.last.$2, SealChoice.none);
    });

    testWidgets('Chargé devenu Caissier : cases retirées, choix oublié', (
      tester,
    ) async {
      await images();
      final d = await put(doc(id: 'a', number: '7/X'));
      final member = ValueNotifier(_fin);
      await pump(tester, d, member: member, buildPdf: record);
      expect(key('seal-stamp'), findsOneWidget);
      member.value = _m('fin', Role.caissier);
      await settleStreams(tester);
      expect(key('seal-stamp'), findsNothing);
      await tapAction(tester, 'detail-share');
      expect(built.last.$2, SealChoice.none);
      expect(built.last.$3.stamp, isNull);
      // Le droit revenu, rien n'est coché à sa place.
      member.value = _fin;
      await settleStreams(tester);
      expect(ticked(tester, 'seal-stamp'), isFalse);
    });

    testWidgets('droit perdu pendant « PDF incomplet » : aucun cachet', (
      tester,
    ) async {
      orgs.orgFactory = () => Stream.error(
        FirebaseException(plugin: 'cloud_firestore', code: 'unavailable'),
      );
      await images();
      final d = await put(doc(id: 'a', number: '7/X'));
      final member = ValueNotifier(_fin);
      await pump(tester, d, member: member, buildPdf: record);
      await tapAction(tester, 'detail-share');
      expect(key('pdf-incomplete-dialog'), findsOneWidget);
      member.value = _m('fin', Role.caissier);
      await settleStreams(tester);
      await tester.tap(key('pdf-anyway'));
      await settleStreams(tester);
      expect(built.last.$2, SealChoice.none);
      expect(platform.shared, hasLength(1));
    });

    testWidgets('aucun logo enregistré : dit si une case est cochée', (
      tester,
    ) async {
      await orgs.save(_ws, Organization.initial());
      await directory.saveSettings(_ws, DocSettings.defaults);
      final d = await put(doc(id: 'a', number: '7/X'));
      await pump(tester, d, buildPdf: record);
      await settleStreams(tester);
      expect(key('logo-missing'), findsOneWidget);
      expect(
        find.text(
          "Aucun logo n'est enregistré : celui de l'application sera imprimé.",
        ),
        findsOneWidget,
      );
      await tapAction(tester, 'seal-stamp');
      expect(key('logo-missing'), findsOneWidget);
      await tapAction(tester, 'seal-signatures');
      await settleStreams(tester);
      expect(key('logo-missing'), findsNothing);
      await tapAction(tester, 'seal-stamp');
      await settleStreams(tester);
      expect(key('logo-missing'), findsOneWidget);
      await images();
      await settleStreams(tester);
      expect(key('logo-missing'), findsNothing);
    });

    testWidgets('logo peut-être seulement absent du cache : rien n\'est dit', (
      tester,
    ) async {
      final sealsOnly = Branding(
        stamp: Uint8List(3),
        signatures: [Uint8List(3), Uint8List(3)],
      );
      orgs.brandingFactory = () =>
          Stream.value(Loaded(sealsOnly, fromCache: true));
      final d = await put(doc(id: 'a', number: '7/X'));
      await pump(tester, d, buildPdf: record);
      await settleStreams(tester);
      expect(ticked(tester, 'seal-stamp'), isTrue);
      expect(key('logo-missing'), findsNothing);
      orgs
        ..brandingFactory = null
        ..orgFactory = () => Stream.value(const Loaded(null, fromCache: true));
      await tester.pumpWidget(const SizedBox());
      await pump(tester, d, buildPdf: record);
      await settleStreams(tester);
      expect(ticked(tester, 'seal-stamp'), isTrue);
      expect(key('logo-missing'), findsNothing);
    });

    testWidgets('400 px, texte à 1,6 : l\'une sous l\'autre, 48 px', (
      tester,
    ) async {
      final d = await put(doc(id: 'a', number: '7/X'));
      await pump(tester, d, scale: 1.6);
      final stamp = tester.getRect(key('seal-stamp'));
      final signatures = tester.getRect(key('seal-signatures'));
      expect(stamp.height, greaterThanOrEqualTo(48));
      expect(signatures.height, greaterThanOrEqualTo(48));
      expect(signatures.top, greaterThanOrEqualTo(stamp.bottom));
      expect(signatures.right, lessThanOrEqualTo(400));
      expect(
        tester.getRect(find.text('APERCU')).top,
        greaterThan(signatures.bottom),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('à deux colonnes : au-dessus de l\'aperçu, une seule fois', (
      tester,
    ) async {
      final d = await put(doc(id: 'a', number: '7/X'));
      await pump(tester, d, size: const Size(1200, 500), scale: 1.6);
      expect(key('seal-stamp'), findsOneWidget);
      final signatures = tester.getRect(key('seal-signatures'));
      final shown = tester.getRect(find.text('APERCU'));
      expect(shown.top, greaterThan(signatures.bottom));
      expect(shown.left, greaterThan(signatures.left));
      expect(tester.takeException(), isNull);
    });
  });

  group('mise en page', () {
    for (final size in [const Size(400, 800), const Size(1000, 800)]) {
      for (final scale in [1.0, 1.6]) {
        testWidgets('$size, échelle $scale', (tester) async {
          final long =
              'Organisation non gouvernementale de très longue dénomination ' *
              3;
          final d = await put(
            doc(
              id: 'a',
              number: '0001/DIRECTION/RTC-MALI/RADIO-KINDU/2026',
              clientName: long.substring(0, 120),
              dueMs: day(2027, 1, 15),
              discountCents: 500,
              lines: [line(100, 99999999999, 'x' * 300)],
            ),
          );
          await pump(tester, d, me: _fin, size: size, scale: scale);
          expect(tester.takeException(), isNull);
          await tester.drag(
            find.byType(Scrollable).first,
            const Offset(0, -2000),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          // La liste ne construit que ce qui est proche de l'écran : on
          // remonte vers « Modifier », puis on redescend vers « Partager ».
          for (final (k, step) in [
            ('detail-edit', 200.0),
            ('detail-share', -200.0),
          ]) {
            await tester.dragUntilVisible(
              key(k),
              find.byType(Scrollable).first,
              Offset(0, step),
            );
            expect(
              tester.getSize(key(k)).height,
              greaterThanOrEqualTo(48),
              reason: k,
            );
          }
        });
      }
    }

    testWidgets('devis, statut annulé, doublon : rien ne déborde', (
      tester,
    ) async {
      await put(
        doc(id: 'x', type: DocType.quote, number: '1', sections: quoteSections),
      );
      final d = await put(
        doc(
          id: 'q',
          type: DocType.quote,
          number: '1',
          status: DocStatus.cancelled,
          sections: quoteSections,
          validUntilMs: day(2026, 1, 1),
        ),
      );
      await pump(tester, d, me: _fin, scale: 1.6);
      expect(tester.takeException(), isNull);
    });
  });
}
