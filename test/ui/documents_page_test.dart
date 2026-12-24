import 'dart:async';
import 'dart:typed_data';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf/pdf.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/directory_repository.dart';
import 'package:livre_de_caisse/data/document_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/payment_repository.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/directory_pages.dart';
import 'package:livre_de_caisse/ui/document_detail_page.dart';
import 'package:livre_de_caisse/ui/document_form.dart';
import 'package:livre_de_caisse/ui/documents_page.dart';
import 'package:livre_de_caisse/ui/receipt_detail_page.dart';
import 'package:livre_de_caisse/ui/doc_settings_sheet.dart';
import 'package:livre_de_caisse/ui/numbering_sheet.dart';
import 'package:livre_de_caisse/ui/offline_notice.dart';

import '../domain/doc_fixtures.dart';
import '../domain/payment_fixtures.dart';
import '../helpers/scripted_firestore.dart';
import '../domain/receipt_fixtures.dart';

const _ws = 'w1';

/// Midi, heure de l'appareil : le jour est le même dans tous les fuseaux.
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

/// Un abonnement par appel, avec la limite demandée.
class _Docs extends DocumentRepository {
  _Docs(super.db, super.audit, super.directory, {super.now});

  final limits = <int>[];
  Stream<Loaded<List<Document>>> Function(int limit)? answer;

  /// La vraie lecture, pour les réponses qui n'en changent qu'une partie.
  Stream<Loaded<List<Document>>> superWatch(String ws, int limit) =>
      super.watch(ws, limit: limit);

  @override
  Stream<Loaded<List<Document>>> watch(String ws, {int limit = 150}) {
    limits.add(limit);
    return answer?.call(limit) ?? super.watch(ws, limit: limit);
  }
}

/// Peut dicter la réponse aux paiements demandés.
class _Payments implements PaymentRepository {
  _Payments(this._real);

  final PaymentRepository _real;
  final asked = <List<String>>[];
  Stream<Loaded<List<Payment>>> Function(List<String> ids)? answer;

  @override
  Stream<Loaded<List<Payment>>> watchForDocs(String ws, List<String> docIds) {
    asked.add(docIds);
    return answer?.call(docIds) ?? _real.watchForDocs(ws, docIds);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late FakeFirebaseFirestore db;
  late DirectoryRepository directory;
  late _Docs docs;
  late OrganizationRepository orgs;
  late CashServices cash;
  late _Payments payments;
  var created = 0;

  setUp(() {
    db = FakeFirebaseFirestore();
    directory = DirectoryRepository(db);
    docs = _Docs(db, AuditLog(db), directory, now: () => _noon);
    orgs = OrganizationRepository(db);
    cash = CashServices.fromFirestore(db);
    payments = _Payments(cash.payments);
    created = 0;
  });

  Future<void> put(Document d) {
    // Des dates de création distinctes : l'ordre de la liste est stable.
    created++;
    return db
        .doc('workspaces/$_ws/documents/${d.id}')
        .set(
          d
              .copyWith(
                createdAt: DateTime.utc(
                  2026,
                  12,
                  1,
                ).add(Duration(minutes: created)),
              )
              .toMap(),
        );
  }

  final opened = <String>[];

  Widget fakeView(
    BuildContext context,
    Future<Uint8List> Function(PdfPageFormat) build,
  ) => const Center(child: Text('APERCU'));

  Future<void> pump(
    WidgetTester tester, {
    Member? me,
    // Haut : tout ce qui est construit est aussi visible.
    Size size = const Size(400, 2400),
    double scale = 1,
    bool settle = true,
    String ws = _ws,
    PaymentRepository? from,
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
              body: DocumentsPage(
                me: me ?? _dir,
                workspaceId: ws,
                documents: docs,
                directory: directory,
                organizations: orgs,
                payments: from ?? payments,
                books: cash.books,
                rates: cash.rates,
                receipts: cash.receipts,
                verifications: cash.verifications,
                operations: cash.operations,
                onOpenInvoice: opened.add,
                onOpenBook: (b) => opened.add('livre ${b.id}'),
                previewBuilder: fakeView,
                now: () => _noon,
              ),
            ),
          ),
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump();
    }
  }

  Finder tile(String id) => find.byKey(Key('document-$id'));

  Future<void> scrollTo(WidgetTester tester, Finder f) async {
    await tester.scrollUntilVisible(
      f,
      600,
      maxScrolls: 300,
      scrollable: find
          .descendant(
            of: find.byKey(const Key('documents-list')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
  }

  group('liste', () {
    testWidgets('montre numéro, client, date, total et statut', (tester) async {
      await put(
        doc(
          id: 'a',
          number: '145/DR-RTCMALI/2026',
          clientName: 'WCS/PNKB',
          dateMs: day(2026, 12, 15),
          lines: [line(300, 6000)],
        ),
      );
      await pump(tester);
      final t = tile('a');
      expect(t, findsOneWidget);
      expect(
        find.descendant(
          of: t,
          matching: find.text('Facture n° 145/DR-RTCMALI/2026'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: t, matching: find.text('WCS/PNKB')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: t, matching: find.text('15/12/2026')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: t, matching: find.text('En attente')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: t, matching: find.textContaining('180,00')),
        findsOneWidget,
      );
    });

    testWidgets('la recherche « ong » trouve par client, sans accents', (
      tester,
    ) async {
      await put(doc(id: 'a', number: '1/X', clientName: 'Étoile ONG'));
      await put(doc(id: 'b', number: '2/X', clientName: 'WCS/PNKB'));
      await pump(tester);
      await tester.enterText(find.byKey(const Key('doc-search')), 'ong');
      await tester.pumpAndSettle();
      expect(tile('a'), findsOneWidget);
      expect(tile('b'), findsNothing);
      await tester.enterText(find.byKey(const Key('doc-search')), 'ETOILE');
      await tester.pumpAndSettle();
      expect(tile('a'), findsOneWidget);
    });

    testWidgets('la recherche trouve par numéro et par titre ou objet', (
      tester,
    ) async {
      await put(doc(id: 'a', number: '145/DR/2026', clientName: 'A'));
      await put(
        doc(
          id: 'b',
          type: DocType.quote,
          number: 'D-9',
          clientName: 'B',
          subject: 'Équipement du studio',
          sections: [
            QuoteSection(name: 'Matériel', items: [line(100, 100)]),
          ],
        ),
      );
      await pump(tester);
      await tester.enterText(find.byKey(const Key('doc-search')), '145');
      await tester.pumpAndSettle();
      expect(tile('a'), findsOneWidget);
      expect(tile('b'), findsNothing);
      await tester.enterText(find.byKey(const Key('doc-search')), 'equipement');
      await tester.pumpAndSettle();
      expect(tile('b'), findsOneWidget);
      expect(tile('a'), findsNothing);
      await tester.enterText(find.byKey(const Key('doc-search')), 'zzz');
      await tester.pumpAndSettle();
      expect(
        find.text('Aucun document ne correspond à cette recherche.'),
        findsOneWidget,
      );
    });

    testWidgets('le filtre « Facture pro forma » masque les factures', (
      tester,
    ) async {
      await put(doc(id: 'a', number: '1/X'));
      await put(doc(id: 'b', type: DocType.proforma, number: '2/X'));
      await put(
        doc(
          id: 'c',
          type: DocType.quote,
          number: '3/X',
          sections: [
            QuoteSection(name: 'S', items: [line(100, 100)]),
          ],
        ),
      );
      await pump(tester);
      await tester.tap(find.byKey(const Key('filter-type')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Facture pro forma').last);
      await tester.pumpAndSettle();
      expect(tile('b'), findsOneWidget);
      expect(tile('a'), findsNothing);
      expect(tile('c'), findsNothing);
    });

    testWidgets('le filtre de statut et le filtre de mois', (tester) async {
      await put(
        doc(
          id: 'a',
          type: DocType.proforma,
          number: '1/X',
          status: DocStatus.accepted,
        ),
      );
      await put(doc(id: 'b', number: '2/X'));
      await put(
        doc(
          id: 'c',
          type: DocType.proforma,
          number: '3/X',
          dateMs: day(2026, 11, 3),
          status: DocStatus.accepted,
        ),
      );
      await pump(tester);
      await tester.tap(find.byKey(const Key('filter-status')));
      await tester.pumpAndSettle();
      expect(find.text('Payée'), findsNothing);
      await tester.tap(find.text('Accepté(e)').last);
      await tester.pumpAndSettle();
      expect(tile('a'), findsOneWidget);
      expect(tile('c'), findsOneWidget);
      expect(tile('b'), findsNothing);
      await tester.tap(find.byKey(const Key('filter-month')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('novembre 2026').last);
      await tester.pumpAndSettle();
      expect(tile('c'), findsOneWidget);
      expect(tile('a'), findsNothing);
    });

    testWidgets('les annulés sont cachés, puis barrés avec la bascule', (
      tester,
    ) async {
      await put(doc(id: 'a', number: '1/X'));
      await put(doc(id: 'b', number: '2/X', status: DocStatus.cancelled));
      await pump(tester);
      expect(tile('a'), findsOneWidget);
      expect(tile('b'), findsNothing);
      await tester.tap(find.byKey(const Key('show-cancelled')));
      await tester.pumpAndSettle();
      expect(tile('b'), findsOneWidget);
      final title = tester.widget<Text>(
        find.descendant(of: tile('b'), matching: find.text('Facture n° 2/X')),
      );
      expect(title.style?.decoration, TextDecoration.lineThrough);
      expect(
        find.descendant(of: tile('b'), matching: find.text('Annulée')),
        findsOneWidget,
      );
      // Le numéro reste visible, l'autre n'est pas barré.
      final other = tester.widget<Text>(
        find.descendant(of: tile('a'), matching: find.text('Facture n° 1/X')),
      );
      expect(other.style?.decoration, isNot(TextDecoration.lineThrough));
    });

    testWidgets('choisir le statut Annulé montre les annulés', (tester) async {
      await put(doc(id: 'a', number: '1/X'));
      await put(doc(id: 'b', number: '2/X', status: DocStatus.cancelled));
      await pump(tester);
      await tester.tap(find.byKey(const Key('filter-status')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Annulé(e)').last);
      await tester.pumpAndSettle();
      expect(tile('b'), findsOneWidget);
      expect(tile('a'), findsNothing);
    });

    testWidgets('deux documents au même numéro portent « Doublon »', (
      tester,
    ) async {
      await put(doc(id: 'a', number: '7/X/2026'));
      await put(doc(id: 'b', number: ' 7/x/2026 '));
      await put(doc(id: 'c', number: '8/X/2026'));
      await put(doc(id: 'd', type: DocType.proforma, number: '7/X/2026'));
      await pump(tester);
      expect(
        find.descendant(of: tile('a'), matching: find.text('Doublon')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: tile('b'), matching: find.text('Doublon')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: tile('c'), matching: find.text('Doublon')),
        findsNothing,
      );
      expect(
        find.descendant(of: tile('d'), matching: find.text('Doublon')),
        findsNothing,
      );
    });

    testWidgets('un devis dont la validité est dépassée porte « Expiré »', (
      tester,
    ) async {
      final sections = [
        QuoteSection(name: 'S', items: [line(100, 100)]),
      ];
      await put(
        doc(
          id: 'q1',
          type: DocType.quote,
          number: '1/D',
          sections: sections,
          validUntilMs: day(2026, 12, 1),
        ),
      );
      await put(
        doc(
          id: 'q2',
          type: DocType.quote,
          number: '2/D',
          sections: sections,
          validUntilMs: day(2026, 12, 22),
        ),
      );
      await pump(tester);
      expect(
        find.descendant(of: tile('q1'), matching: find.text('Expiré')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: tile('q2'), matching: find.text('Expiré')),
        findsNothing,
      );
    });

    testWidgets('un appui ouvre le détail du document', (tester) async {
      await put(doc(id: 'a', number: '1/X'));
      await pump(tester);
      await tester.tap(tile('a'));
      await tester.pumpAndSettle();
      expect(find.byType(DocumentDetailPage), findsOneWidget);
    });
  });

  group('règlement des factures', () {
    Future<void> paid(Payment p) =>
        db.doc('workspaces/$_ws/payments/${p.id}').set(p.toMap());

    Finder inTile(String id, String text) =>
        find.descendant(of: tile(id), matching: find.textContaining(text));

    String plain(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');

    /// Libellé lu par un lecteur d'écran pour cette ligne.
    String spoken(WidgetTester tester, String id) => plain(
      tester
          .widget<Semantics>(
            find.ancestor(of: tile(id), matching: find.byType(Semantics)).first,
          )
          .properties
          .label!,
    );

    Future<void> choose(WidgetTester tester, String key, String text) async {
      await tester.tap(find.byKey(Key(key)));
      await tester.pumpAndSettle();
      await tester.tap(find.text(text).last);
      await tester.pumpAndSettle();
    }

    const none = 'Paiements non chargés';
    const stale = Key('documents-payments-stale');
    const unknownNote = Key('documents-unknown-note');

    /// Factures de 100,00 $ ; le 22/12/2026, celle du 01/11 est en retard.
    Future<void> seedAll() async {
      final old = day(2026, 11, 1);
      await put(doc(id: 'attente', number: '1/X'));
      await put(doc(id: 'partielle', number: '2/X'));
      await put(doc(id: 'payee', number: '3/X', dateMs: old));
      await put(doc(id: 'retard', number: '4/X', dateMs: old));
      await put(doc(id: 'trop', number: '5/X'));
      await put(
        doc(
          id: 'annulee',
          number: '6/X',
          dateMs: old,
          status: DocStatus.cancelled,
        ),
      );
      await put(doc(id: 'proforma', number: '7/X', type: DocType.proforma));
      await paid(pay(id: 'p1', docId: 'partielle'));
      await paid(pay(id: 'p2', docId: 'payee', amountCents: 10000));
      await paid(pay(id: 'p3', docId: 'trop', amountCents: 12000));
      await paid(pay(id: 'p4', docId: 'annulee', amountCents: 12000));
      await paid(pay(id: 'p5', docId: 'attente', cancelled: true));
    }

    testWidgets('pastilles : en attente, partielle, payée, en retard, payée en '
        'trop', (tester) async {
      await seedAll();
      await pump(tester);
      await tester.tap(find.byKey(const Key('show-cancelled')));
      await tester.pumpAndSettle();
      for (final (id, status, late) in [
        ('attente', 'En attente', false),
        ('partielle', 'Partiellement payée', false),
        ('payee', 'Payée', false),
        ('retard', 'En attente', true),
        ('trop', 'Payée', false),
      ]) {
        expect(
          find.descendant(of: tile(id), matching: find.text(status)),
          findsOneWidget,
          reason: id,
        );
        expect(
          inTile(id, 'En retard'),
          late ? findsOneWidget : findsNothing,
          reason: id,
        );
        expect(
          find.byKey(Key('overpaid-badge-$id')),
          id == 'trop' ? findsOneWidget : findsNothing,
        );
      }
      expect(inTile('trop', 'à examiner'), findsOneWidget);
      expect(spoken(tester, 'retard'), endsWith('En attente, en retard'));
      expect(
        spoken(tester, 'trop'),
        allOf(contains('Payée'), contains('payé en trop de 20,00')),
      );
      expect(find.byKey(stale), findsNothing);

      // Annulée : aucune pastille de règlement, malgré son paiement.
      expect(find.byKey(const Key('settlement-badge-annulee')), findsNothing);
      expect(find.byKey(const Key('overpaid-badge-annulee')), findsNothing);
      expect(inTile('annulee', 'En retard'), findsNothing);
      expect(inTile('annulee', 'Annulée'), findsOneWidget);
      expect(spoken(tester, 'annulee'), endsWith('Annulée'));
      // Pro forma : son propre statut.
      expect(find.byKey(const Key('settlement-badge-proforma')), findsNothing);
      expect(inTile('proforma', 'Envoyée'), findsOneWidget);
    });

    testWidgets('trop-perçu accepté : dit en avoir', (tester) async {
      await put(doc(id: 'a'));
      await paid(
        pay(docId: 'a', amountCents: 12000, excessAcceptedCents: 2000),
      );
      await pump(tester);
      expect(inTile('a', 'Trop-perçu (avoir)'), findsOneWidget);
      expect(spoken(tester, 'a'), contains('trop-perçu (avoir) : 20,00'));
    });

    testWidgets('un paiement arrive : la pastille suit', (tester) async {
      await put(doc(id: 'a'));
      await pump(tester);
      expect(inTile('a', 'En attente'), findsOneWidget);
      await paid(pay(docId: 'a', amountCents: 10000));
      await tester.pumpAndSettle();
      expect(inTile('a', 'Payée'), findsOneWidget);
      expect(inTile('a', 'En attente'), findsNothing);
    });

    testWidgets('échéance : le jour même n\'est pas en retard, la veille '
        'oui ; sans échéance, 30 jours', (tester) async {
      await put(doc(id: 'jour', number: '1/X', dueMs: day(2026, 12, 22)));
      await put(doc(id: 'veille', number: '2/X', dueMs: day(2026, 12, 21)));
      await put(doc(id: 'j30', number: '3/X', dateMs: day(2026, 11, 22)));
      await put(doc(id: 'j31', number: '4/X', dateMs: day(2026, 11, 21)));
      await pump(tester);
      expect(inTile('jour', 'En retard'), findsNothing);
      expect(inTile('veille', 'En retard'), findsOneWidget);
      expect(inTile('j30', 'En retard'), findsNothing);
      expect(inTile('j31', 'En retard'), findsOneWidget);
    });

    testWidgets('paiement imputé dans une autre devise : « À vérifier »', (
      tester,
    ) async {
      await put(doc(id: 'a', number: '1/X'));
      await put(doc(id: 'b', number: '2/X'));
      await put(doc(id: 'c', number: '3/X', status: DocStatus.cancelled));
      for (final id in ['a', 'c']) {
        await paid(pay(id: 'p$id', docId: id, creditCurrency: Currency.cdf));
      }
      await pump(tester);
      await tester.tap(find.byKey(const Key('show-cancelled')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const Key('mismatched-badge-a')),
          matching: find.text('À vérifier'),
        ),
        findsOneWidget,
      );
      expect(spoken(tester, 'a'), contains('à vérifier'));
      expect(inTile('b', 'À vérifier'), findsNothing);
      expect(inTile('c', 'À vérifier'), findsNothing);
    });

    group('filtre de statut', () {
      testWidgets('factures : les cinq états', (tester) async {
        await seedAll();
        await pump(tester);
        await choose(tester, 'filter-type', 'Facture');
        await tester.tap(find.byKey(const Key('filter-status')));
        await tester.pumpAndSettle();
        final items = tester
            .widgetList<DropdownMenuItem<Object?>>(
              find.byWidgetPredicate((w) => w is DropdownMenuItem),
            )
            .map((i) => (i.child as Text).data)
            .toSet();
        expect(
          items,
          containsAll([
            'En attente',
            'Partiellement payée',
            'Payée',
            'En retard',
            'Annulée',
          ]),
        );
        expect(items, isNot(contains('Envoyé(e)')));
        await tester.tap(find.text('Tous les statuts').last);
        await tester.pumpAndSettle();

        for (final (label, ids) in [
          ('En attente', {'attente', 'retard'}),
          ('Partiellement payée', {'partielle'}),
          ('Payée', {'payee', 'trop'}),
          ('En retard', {'retard'}),
          ('Annulée', {'annulee'}),
        ]) {
          await choose(tester, 'filter-status', label);
          for (final id in [
            'attente',
            'partielle',
            'payee',
            'retard',
            'trop',
            'annulee',
            'proforma',
          ]) {
            expect(
              tile(id),
              ids.contains(id) ? findsOneWidget : findsNothing,
              reason: '$label : $id',
            );
          }
        }
      });

      testWidgets('tous les types, « En attente » : les factures impayées '
          'seulement', (tester) async {
        await seedAll();
        await pump(tester);
        await choose(tester, 'filter-status', 'En attente');
        expect(tile('attente'), findsOneWidget);
        expect(tile('retard'), findsOneWidget);
        expect(tile('payee'), findsNothing);
        expect(tile('partielle'), findsNothing);
        expect(tile('proforma'), findsNothing);
      });

      testWidgets('factures aux paiements inconnus : comptées à part, jamais '
          'rangées', (tester) async {
        final old = day(2026, 11, 1);
        await put(doc(id: 'a', number: '1/X'));
        await put(doc(id: 'b', number: '2/X', dateMs: old));
        await put(doc(id: 'c', number: '3/X', dateMs: old));
        payments.answer = (_) =>
            Stream.value(Loaded([pay(docId: 'c')], fromCache: true));
        await pump(tester);
        await choose(tester, 'filter-type', 'Facture');
        expect(find.byKey(unknownNote), findsNothing);
        await choose(tester, 'filter-status', 'En attente');
        for (final id in ['a', 'b', 'c']) {
          expect(tile(id), findsNothing);
        }
        expect(
          find.text(
            '2 facture(s) aux paiements non confirmés ne sont pas dans ce '
            'filtre.',
          ),
          findsOneWidget,
        );
        expect(find.byKey(const Key('documents-no-match')), findsNothing);
        // « En retard » n'est jamais affirmé sans confirmation.
        await choose(tester, 'filter-status', 'En retard');
        expect(tile('b'), findsNothing);
        expect(tile('c'), findsNothing);
        expect(find.textContaining('2 facture(s) aux'), findsOneWidget);
        await choose(tester, 'filter-status', 'Annulée');
        expect(find.byKey(unknownNote), findsNothing);
        expect(find.byKey(const Key('documents-no-match')), findsOneWidget);
      });
    });

    for (final (label, answer)
        in <(String, Stream<Loaded<List<Payment>>> Function())>[
          ('pas encore reçus', () => StreamController<Never>().stream),
          ('en erreur', () => Stream.error(StateError('refusé'))),
          (
            'cache vide',
            () =>
                Stream.value(const Loaded<List<Payment>>([], fromCache: true)),
          ),
          (
            'illisibles',
            () => Stream.value(const Loaded<List<Payment>>([], skipped: 1)),
          ),
        ]) {
      testWidgets('paiements $label : « non chargés », jamais « En attente » '
          'ni « En retard »', (tester) async {
        await put(doc(id: 'a', number: '1/X', dateMs: day(2026, 11, 1)));
        await put(doc(id: 'q', number: '2/X', type: DocType.proforma));
        payments.answer = (_) => answer();
        await pump(tester);
        expect(inTile('a', none), findsOneWidget);
        expect(inTile('a', 'En attente'), findsNothing);
        expect(inTile('a', 'En retard'), findsNothing);
        expect(spoken(tester, 'a'), endsWith('paiements non chargés'));
        expect(inTile('q', none), findsNothing);
        expect(
          find.descendant(
            of: find.byKey(const Key('documents-list')),
            matching: find.byKey(stale),
          ),
          findsOneWidget,
        );
        expect(
          find.text('Des paiements récents peuvent manquer.'),
          findsOneWidget,
        );
      });
    }

    testWidgets('paiements du cache : montrés, sans « En retard »', (
      tester,
    ) async {
      await put(doc(id: 'a', dateMs: day(2026, 11, 1)));
      payments.answer = (_) =>
          Stream.value(Loaded([pay(docId: 'a')], fromCache: true));
      await pump(tester);
      expect(inTile('a', 'Partiellement payée (non confirmé)'), findsOneWidget);
      expect(
        spoken(tester, 'a'),
        endsWith('Partiellement payée (non confirmé)'),
      );
      expect(inTile('a', 'En retard'), findsNothing);
      expect(find.byKey(stale), findsOneWidget);
    });

    testWidgets('paiement en attente du serveur : « Payée (non confirmé) », '
        'comptée par le filtre « Payée », puis « Payée »', (tester) async {
      final f = ScriptedFirestore();
      void answer({required bool pending}) => f.emitQuery(
        'workspaces/$_ws/payments',
        {'p1': pay(docId: 'a', amountCents: 10000).toMap()},
        pending: pending,
      );
      Finder badge(String text) => find.descendant(
        of: find.byKey(const Key('settlement-badge-a')),
        matching: find.text(text),
      );
      answer(pending: true);
      await put(doc(id: 'a'));
      await pump(tester, from: CashServices.fromFirestore(f).payments);
      expect(badge('Payée (non confirmé)'), findsOneWidget);
      expect(spoken(tester, 'a'), endsWith('Payée (non confirmé)'));
      await choose(tester, 'filter-type', 'Facture');
      await choose(tester, 'filter-status', 'Payée');
      expect(tile('a'), findsOneWidget);
      expect(find.byKey(unknownNote), findsNothing);
      answer(pending: false);
      await tester.pumpAndSettle();
      expect(badge('Payée'), findsOneWidget);
      expect(spoken(tester, 'a'), endsWith('Payée'));
    });

    testWidgets('annulation en attente du serveur : ni « En attente », ni « En '
        'retard », et la liste le dit', (tester) async {
      final f = ScriptedFirestore();
      void answer({required bool pending}) => f.emitQuery(
        'workspaces/$_ws/payments',
        {'p1': pay(docId: 'a', cancelled: true).toMap()},
        pending: pending,
      );
      answer(pending: true);
      await put(doc(id: 'a', dateMs: day(2026, 11, 1)));
      await pump(tester, from: CashServices.fromFirestore(f).payments);
      expect(inTile('a', none), findsOneWidget);
      expect(inTile('a', 'En attente'), findsNothing);
      expect(inTile('a', 'En retard'), findsNothing);
      expect(find.byKey(stale), findsOneWidget);
      answer(pending: false);
      await tester.pumpAndSettle();
      expect(inTile('a', 'En attente'), findsOneWidget);
      expect(inTile('a', 'En retard'), findsOneWidget);
      expect(find.byKey(stale), findsNothing);
    });

    testWidgets('cache : un paiement annulé seul ne dit pas « En attente »', (
      tester,
    ) async {
      await put(doc(id: 'a'));
      payments.answer = (_) => Stream.value(
        Loaded([pay(docId: 'a', cancelled: true)], fromCache: true),
      );
      await pump(tester);
      expect(inTile('a', none), findsOneWidget);
      expect(inTile('a', 'En attente'), findsNothing);
    });

    testWidgets('cache : un paiement d\'une autre devise ne dit pas « En '
        'attente », mais « À vérifier »', (tester) async {
      await put(doc(id: 'a', dateMs: day(2026, 11, 1)));
      payments.answer = (_) => Stream.value(
        Loaded([
          pay(docId: 'a', creditCurrency: Currency.cdf),
        ], fromCache: true),
      );
      await pump(tester);
      expect(inTile('a', none), findsOneWidget);
      expect(inTile('a', 'À vérifier'), findsOneWidget);
      expect(inTile('a', 'En attente'), findsNothing);
      expect(
        spoken(tester, 'a'),
        endsWith('paiements non chargés, à vérifier'),
      );
      await choose(tester, 'filter-type', 'Facture');
      await choose(tester, 'filter-status', 'En attente');
      expect(tile('a'), findsNothing);
      expect(find.byKey(unknownNote), findsOneWidget);
      await choose(tester, 'filter-status', 'En retard');
      expect(tile('a'), findsNothing);
      expect(find.byKey(unknownNote), findsNothing);
    });

    testWidgets('payée dans une autre devise, échéance passée : jamais « En '
        'retard »', (tester) async {
      await put(doc(id: 'a', dateMs: day(2026, 11, 1)));
      await paid(pay(docId: 'a', creditCurrency: Currency.cdf));
      await pump(tester);
      expect(inTile('a', 'À vérifier'), findsOneWidget);
      expect(inTile('a', 'En retard'), findsNothing);
      expect(spoken(tester, 'a'), isNot(contains('en retard')));
      await choose(tester, 'filter-type', 'Facture');
      await choose(tester, 'filter-status', 'En retard');
      expect(tile('a'), findsNothing);
    });

    testWidgets('facture en francs payée en partie en dollars', (tester) async {
      await put(
        doc(id: 'a', currency: Currency.cdf, lines: [line(100, 5000000)]),
      );
      await paid(
        pay(
          docId: 'a',
          amountCents: 1000,
          rateX100: 280000,
          creditCurrency: Currency.cdf,
        ),
      );
      await pump(tester);
      expect(inTile('a', 'Partiellement payée'), findsOneWidget);
      expect(inTile('a', 'À vérifier'), findsNothing);
      // 10 \$ à 2 800 FC, puis 10 \$ de plus : 56 000 FC pour 50 000.
      await paid(
        pay(
          id: 'p2',
          docId: 'a',
          amountCents: 1000,
          rateX100: 280000,
          creditCurrency: Currency.cdf,
        ),
      );
      await tester.pumpAndSettle();
      expect(inTile('a', 'Payée'), findsOneWidget);
      expect(plain(spoken(tester, 'a')), contains('payé en trop de 6 000 FC'));
    });

    testWidgets('paiements en erreur : « Réessayer » les relit', (
      tester,
    ) async {
      await put(doc(id: 'a'));
      payments.answer = (_) => Stream.error(StateError('refusé'));
      await pump(tester);
      expect(inTile('a', none), findsOneWidget);
      payments.answer = null;
      await tester.tap(find.byKey(const Key('invoices-retry')));
      await tester.pumpAndSettle();
      expect(inTile('a', 'En attente'), findsOneWidget);
      expect(find.byKey(const Key('invoices-retry')), findsNothing);
      expect((docs.limits.length, payments.asked.length), (1, 2));
    });

    testWidgets('autre dépôt de paiements, puis autre espace : la liste suit', (
      tester,
    ) async {
      await put(doc(id: 'a'));
      await pump(tester);
      expect(inTile('a', 'En attente'), findsOneWidget);
      final other = _Payments(cash.payments)
        ..answer = (_) =>
            Stream.value(Loaded([pay(docId: 'a', amountCents: 10000)]));
      await pump(tester, from: other);
      expect(inTile('a', 'Payée'), findsOneWidget);

      await db.doc('workspaces/w2/documents/z').set(doc(id: 'z').toMap());
      // Seul l'espace change : c'est lui qui doit faire relire.
      await pump(tester, from: other, ws: 'w2');
      expect(tile('a'), findsNothing);
      expect(inTile('z', 'En attente'), findsOneWidget);
    });

    testWidgets('sans facture : rien à signaler ni à lire', (tester) async {
      await put(doc(id: 'q', type: DocType.proforma));
      await pump(tester);
      expect(payments.asked, isEmpty);
      expect(find.byKey(stale), findsNothing);
    });

    for (final width in [400.0, 1000.0]) {
      for (final scale in [1.0, 1.6]) {
        testWidgets('toutes les pastilles tiennent : $width, échelle $scale', (
          tester,
        ) async {
          await put(
            doc(
              id: 'a',
              currency: Currency.cdf,
              clientName: 'Organisation de très longue dénomination ' * 3,
              lines: [line(100, 100)],
              dueMs: day(2026, 12, 16),
            ),
          );
          await put(doc(id: 'b', dueMs: day(2026, 12, 16)));
          await paid(
            pay(
              id: 'p1',
              docId: 'a',
              currency: Currency.cdf,
              creditCurrency: Currency.cdf,
              amountCents: 99999999999,
            ),
          );
          await paid(pay(id: 'p2', docId: 'a'));
          await paid(pay(id: 'p3', docId: 'b', amountCents: 1000));
          await pump(tester, size: Size(width, 2400), scale: scale);
          await choose(tester, 'filter-type', 'Facture');
          expect(tester.takeException(), isNull);
          expect(find.byKey(const Key('mismatched-badge-a')), findsOneWidget);
          expect(find.byKey(const Key('overpaid-badge-a')), findsOneWidget);
          expect(inTile('b', 'Partiellement payée'), findsOneWidget);
          expect(inTile('b', 'En retard'), findsOneWidget);
        });
      }
    }
  });

  testWidgets('400 px, texte à 160 % : les pastilles non confirmées tiennent, '
      'avec le trop-perçu et « À vérifier »', (tester) async {
    await put(doc(id: 'a', number: '1/X', dueMs: day(2026, 12, 1)));
    await put(doc(id: 'b', number: '2/X', dueMs: day(2026, 12, 1)));
    Payment other(String id) =>
        pay(id: 'x$id', docId: id, creditCurrency: Currency.cdf);
    payments.answer = (_) => Stream.value(
      Loaded([
        pay(id: 'p1', docId: 'a'),
        other('a'),
        pay(id: 'p2', docId: 'b', amountCents: 99999999999),
        other('b'),
      ], fromCache: true),
    );
    await pump(tester, size: const Size(400, 2400), scale: 1.6);
    expect(tester.takeException(), isNull);
    for (final (id, label) in [
      ('a', 'Partiellement payée (non confirmé)'),
      ('b', 'Payée (non confirmé)'),
    ]) {
      expect(
        find.descendant(of: tile(id), matching: find.text(label)),
        findsOneWidget,
      );
      expect(find.byKey(Key('mismatched-badge-$id')), findsOneWidget);
      expect(tester.getSize(tile(id)).height, greaterThanOrEqualTo(48));
      expect(
        tester.getRect(find.byKey(Key('settlement-badge-$id'))).right,
        lessThanOrEqualTo(400),
      );
    }
    expect(find.byKey(const Key('overpaid-badge-b')), findsOneWidget);
  });

  testWidgets('aucun chiffre au-dessus de la liste', (tester) async {
    await put(doc(id: 'a', number: '1/X'));
    await pump(tester);
    expect(tile('a'), findsOneWidget);
    for (final stat in ['collected', 'tocollect', 'turnover']) {
      expect(find.byKey(Key('stat-$stat-USD')), findsNothing);
    }
    expect(find.byKey(const Key('stats-partial')), findsNothing);
  });

  group('limite de 150 documents', () {
    Future<void> putMany(int n) async {
      for (var i = 0; i < n; i++) {
        await db
            .doc('workspaces/$_ws/documents/m$i')
            .set(
              doc(
                    id: 'm$i',
                    number: '${i + 1}/X',
                    clientName: 'Client $i',
                    dateMs: day(2026, 1, 1) + i * 86400000,
                  )
                  .copyWith(
                    createdAt: DateTime.utc(
                      2026,
                      1,
                      1,
                    ).add(Duration(minutes: i)),
                  )
                  .toMap(),
            );
      }
    }

    testWidgets(
      '150 documents lus : le dit, « Voir plus » en demande 150 de plus',
      (tester) async {
        await putMany(160);
        await pump(tester);
        expect(docs.limits, [150]);
        await scrollTo(tester, find.byKey(const Key('load-more')));
        expect(
          find.text('Les 150 documents les plus récents sont affichés.'),
          findsOneWidget,
        );
        expect(
          find.text('Les plus anciens ne figurent pas dans la recherche.'),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('load-more')));
        await tester.pumpAndSettle();
        expect(docs.limits, [150, 300]);
        // 160 documents lus sur 300 demandés : la liste est complète.
        expect(find.byKey(const Key('limit-note')), findsNothing);
        expect(find.byKey(const Key('load-more')), findsNothing);
      },
    );

    testWidgets(
      '« Voir plus » : la mention des 150 reste tant que la suite n\'est pas là',
      (tester) async {
        await putMany(160);
        final pending = StreamController<Loaded<List<Document>>>();
        addTearDown(pending.close);
        docs.answer = (limit) =>
            limit == 150 ? docs.superWatch(_ws, 150) : pending.stream;
        await pump(tester);
        await scrollTo(tester, find.byKey(const Key('load-more')));
        await tester.tap(find.byKey(const Key('load-more')));
        await tester.pump();
        await tester.pump();
        // La lecture de 300 n'a pas répondu : les 150 lignes et leur mention
        // restent, avec la limite qui les a produites.
        expect(docs.limits, [150, 300]);
        expect(find.byKey(const Key('limit-note')), findsOneWidget);
        expect(
          find.text('Les 150 documents les plus récents sont affichés.'),
          findsOneWidget,
        );
        expect(find.byKey(const Key('documents-not-loaded')), findsNothing);
      },
    );

    testWidgets('« Voir plus » refusé : les lignes déjà lues restent', (
      tester,
    ) async {
      await putMany(160);
      docs.answer = (limit) => limit == 150
          ? docs.superWatch(_ws, 150)
          : Stream<Loaded<List<Document>>>.error(StateError('refusé'));
      await pump(tester);
      await scrollTo(tester, find.byKey(const Key('load-more')));
      await tester.tap(find.byKey(const Key('load-more')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('documents-not-loaded')), findsNothing);
      expect(find.byKey(const Key('limit-note')), findsOneWidget);
      await tester.fling(
        find.byKey(const Key('documents-list')),
        const Offset(0, 30000),
        20000,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('documents-stale')), findsOneWidget);
      expect(find.textContaining('Facture n°'), findsWidgets);
    });

    testWidgets('moins de 150 documents : aucune mention', (tester) async {
      await putMany(5);
      await pump(tester);
      expect(find.byKey(const Key('limit-note')), findsNothing);
      expect(find.byKey(const Key('load-more')), findsNothing);
    });
  });

  group('états de lecture : jamais une liste vide trompeuse', () {
    testWidgets('en attente de la première lecture', (tester) async {
      final never = StreamController<Loaded<List<Document>>>();
      addTearDown(never.close);
      docs.answer = (_) => never.stream;
      await pump(tester, settle: false);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byKey(const Key('documents-empty')), findsNothing);
    });

    testWidgets('lecture en erreur : non chargés, pas « aucun document »', (
      tester,
    ) async {
      docs.answer = (_) => Stream.error(StateError('refusé'));
      await pump(tester);
      expect(find.byKey(const Key('documents-not-loaded')), findsOneWidget);
      expect(find.byKey(const Key('documents-empty')), findsNothing);
    });

    for (final (label, answer)
        in <(String, Stream<Loaded<List<Document>>> Function(int))>[
          ('lecture en erreur', (_) => Stream.error(StateError('refusé'))),
          (
            'liste vide du cache',
            (_) =>
                Stream.value(const Loaded<List<Document>>([], fromCache: true)),
          ),
          (
            'illisibles',
            (_) => Stream.value(const Loaded<List<Document>>([], skipped: 2)),
          ),
        ]) {
      testWidgets('$label : le gérant garde « Nouveau document »', (
        tester,
      ) async {
        docs.answer = answer;
        await pump(tester);
        expect(find.byKey(const Key('new-document')), findsOneWidget);
        expect(find.byKey(const Key('documents-more')), findsOneWidget);
      });

      testWidgets('$label : le caissier n\'a aucun menu d\'écriture', (
        tester,
      ) async {
        docs.answer = answer;
        await pump(tester, me: _cai);
        expect(find.byKey(const Key('new-document')), findsNothing);
        expect(find.byKey(const Key('documents-more')), findsNothing);
        // Les reçus, eux, sont ouverts à tous.
        expect(find.byKey(const Key('menu-receipts')), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    for (final me in [_dir, _fin, _cai]) {
      testWidgets('« Reçus » ouvre la liste, puis une fiche : ${me.uid}', (
        tester,
      ) async {
        await db.doc('workspaces/$_ws/receipts/p1-1').set(receipt().toMap());
        await pump(tester, me: me);
        await tester.tap(find.byKey(const Key('menu-receipts')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('receipts-list')), findsOneWidget);
        await tester.tap(find.byKey(const Key('receipt-p1-1')));
        await tester.pumpAndSettle();
        expect(find.byType(ReceiptDetailPage), findsOneWidget);
        await tester.ensureVisible(
          find.byKey(const Key('receipt-open-invoice')),
        );
        await tester.tap(find.byKey(const Key('receipt-open-invoice')));
        expect(opened, ['d1']);
        opened.clear();
      });
    }

    testWidgets('en attente de la première lecture : le menu est là', (
      tester,
    ) async {
      final never = StreamController<Loaded<List<Document>>>();
      addTearDown(never.close);
      docs.answer = (_) => never.stream;
      await pump(tester, settle: false);
      expect(find.byKey(const Key('new-document')), findsOneWidget);
    });

    testWidgets('liste vide du cache : pas encore reçue', (tester) async {
      docs.answer = (_) =>
          Stream.value(const Loaded<List<Document>>([], fromCache: true));
      await pump(tester);
      expect(find.text(msgNotReceived), findsOneWidget);
      expect(find.byKey(const Key('documents-empty')), findsNothing);
    });

    testWidgets('liste vide mais documents illisibles : non chargés', (
      tester,
    ) async {
      docs.answer = (_) =>
          Stream.value(const Loaded<List<Document>>([], skipped: 3));
      await pump(tester);
      expect(find.byKey(const Key('documents-not-loaded')), findsOneWidget);
      expect(find.byKey(const Key('documents-empty')), findsNothing);
    });

    testWidgets('liste vide incomplète : non chargés', (tester) async {
      docs.answer = (_) =>
          Stream.value(const Loaded<List<Document>>([], incomplete: true));
      await pump(tester);
      expect(find.byKey(const Key('documents-not-loaded')), findsOneWidget);
    });

    testWidgets('liste vide du serveur : « aucun document »', (tester) async {
      await pump(tester);
      expect(find.byKey(const Key('documents-empty')), findsOneWidget);
      expect(find.textContaining('Nouveau document'), findsWidgets);
    });

    testWidgets('liste vide : le caissier n\'est pas invité à créer', (
      tester,
    ) async {
      await pump(tester, me: _cai);
      expect(find.byKey(const Key('documents-empty')), findsOneWidget);
      expect(find.textContaining('Nouveau document'), findsNothing);
    });

    testWidgets('documents du cache : avis hors ligne', (tester) async {
      docs.answer = (_) =>
          Stream.value(Loaded<List<Document>>([doc(id: 'a')], fromCache: true));
      await pump(tester);
      expect(find.byType(OfflineNotice), findsOneWidget);
      expect(tile('a'), findsOneWidget);
    });

    testWidgets('documents illisibles ignorés : la liste se dit incomplète', (
      tester,
    ) async {
      docs.answer = (_) =>
          Stream.value(Loaded<List<Document>>([doc(id: 'a')], skipped: 2));
      await pump(tester);
      expect(find.byKey(const Key('documents-skipped')), findsOneWidget);
    });
  });

  group('droits', () {
    testWidgets('Directeur et Chargé voient les entrées d\'écriture', (
      tester,
    ) async {
      for (final me in [_dir, _fin]) {
        await put(doc(id: 'a'));
        await pump(tester, me: me);
        expect(find.byKey(const Key('new-document')), findsOneWidget);
        expect(find.byKey(const Key('documents-more')), findsOneWidget);
      }
    });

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
      testWidgets('$label : la liste, aucune entrée d\'écriture', (
        tester,
      ) async {
        await put(doc(id: 'a'));
        await pump(tester, me: me);
        expect(tile('a'), findsOneWidget);
        expect(find.byKey(const Key('new-document')), findsNothing);
        expect(find.byKey(const Key('documents-more')), findsNothing);
        expect(find.byType(PopupMenuButton<DocType>), findsNothing);
      });
    }

    testWidgets('« Nouveau document » ouvre le formulaire du type choisi', (
      tester,
    ) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('new-document')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('new-quote')));
      await tester.pumpAndSettle();
      final form = tester.widget<DocumentFormPage>(
        find.byType(DocumentFormPage),
      );
      expect(form.type, DocType.quote);
      expect(form.editing, isNull);
    });

    testWidgets(
      'le menu ouvre le répertoire, la numérotation et les réglages',
      (tester) async {
        await pump(tester);
        Future<void> choose(String key) async {
          await tester.tap(find.byKey(const Key('documents-more')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(Key(key)));
          await tester.pumpAndSettle();
        }

        await tester.tap(find.byKey(const Key('documents-more')));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('menu-directory')),
            matching: find.text('Clients, tiers et articles'),
          ),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('menu-directory')));
        await tester.pumpAndSettle();
        expect(find.byType(DirectoryPage), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.text('Clients, tiers et articles'),
          ),
          findsOneWidget,
        );
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        await choose('menu-numbering');
        expect(find.byType(NumberingSheet), findsOneWidget);
        await tester.tap(find.text('Fermer'));
        await tester.pumpAndSettle();
        await choose('menu-settings');
        expect(find.byType(DocSettingsSheet), findsOneWidget);
      },
    );
  });

  group('mise en page', () {
    for (final size in [const Size(400, 800), const Size(1000, 800)]) {
      for (final scale in [1.0, 1.6]) {
        testWidgets('150 documents, noms très longs : $size, échelle $scale', (
          tester,
        ) async {
          for (var i = 0; i < 150; i++) {
            await db
                .doc('workspaces/$_ws/documents/m$i')
                .set(
                  doc(
                        id: 'm$i',
                        type: DocType.values[i % 3],
                        number: i % 2 == 0
                            ? '${i ~/ 2}/DR-RTCMALI/2026'
                            : '${i}0001/DIRECTION/RTC-MALI/2026',
                        clientName:
                            'Organisation non gouvernementale de très longue dénomination $i ' *
                            2,
                        dateMs: day(2026, 1, 1) + i * 86400000,
                        currency: i % 4 == 0 ? Currency.cdf : Currency.usd,
                        lines: [line(100, 99999999999)],
                        sections: i % 3 == 2
                            ? [
                                QuoteSection(
                                  name: 'S',
                                  items: [line(100, 100)],
                                ),
                              ]
                            : const [],
                        validUntilMs: i % 3 == 2 ? day(2026, 2, 1) : null,
                        status: i % 7 == 0 ? DocStatus.cancelled : null,
                      )
                      .copyWith(
                        createdAt: DateTime.utc(
                          2026,
                          1,
                          1,
                        ).add(Duration(minutes: i)),
                        lines: i % 3 == 2 ? const [] : null,
                      )
                      .toMap(),
                );
          }
          await pump(tester, size: size, scale: scale);
          expect(tester.takeException(), isNull);
          await scrollTo(tester, find.byKey(const Key('show-cancelled')));
          await tester.tap(find.byKey(const Key('show-cancelled')));
          await tester.pumpAndSettle();
          await tester.drag(
            find.byKey(const Key('documents-list')),
            const Offset(0, -3000),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('cibles tactiles d\'au moins 48 px', (tester) async {
      await put(doc(id: 'a'));
      await pump(tester);
      for (final k in ['new-document', 'documents-more', 'show-cancelled']) {
        expect(
          tester.getSize(find.byKey(Key(k))).height,
          greaterThanOrEqualTo(48),
          reason: k,
        );
      }
      expect(tester.getSize(tile('a')).height, greaterThanOrEqualTo(48));
    });
  });
}
