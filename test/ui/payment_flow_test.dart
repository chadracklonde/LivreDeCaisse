import 'dart:async';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/app_lock.dart';
import 'package:livre_de_caisse/data/auth_service.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/document_outbox.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/member_session.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/data/payment_repository.dart';
import 'package:livre_de_caisse/data/team_repository.dart';
import 'package:livre_de_caisse/data/workspace_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/link_state.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart' show dayStart;
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/app_root.dart';
import 'package:livre_de_caisse/ui/book_page.dart';
import 'package:livre_de_caisse/ui/cancelled_payments_page.dart';
import 'package:livre_de_caisse/ui/document_detail_page.dart';
import 'package:livre_de_caisse/ui/home_shell.dart';
import 'package:livre_de_caisse/ui/receivables_page.dart';

import '../domain/doc_fixtures.dart';
import '../domain/payment_fixtures.dart';
import '../helpers/fake_auth_service.dart';
import '../helpers/fake_reminders.dart';
import '../helpers/gated_firestore.dart';

// L'encaissement de bout en bout, par l'écran : chaque parcours vérifie ce que
// la personne voit et ce qui est enregistré.

const _director = AuthUser(uid: 'dir', email: 'directeur@radio.cd');
const _rate = 284550; // 1 USD = 2 845,50 FC

/// Espaces insécables ramenées à des espaces simples.
String _plain(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');

class _NoWipe implements LocalWipe {
  @override
  Future<void> wipe() async {}
}

/// Paiements lus comme hors ligne tant que [cached] est vrai.
class _Payments extends PaymentRepository {
  _Payments(
    super.db,
    super.pending, {
    required super.operations,
    required super.verifications,
    super.now,
  });

  bool cached = false;

  @override
  Stream<Loaded<List<Payment>>> watchForDocs(String ws, List<String> docIds) =>
      super
          .watchForDocs(ws, docIds)
          .map(
            (l) => cached
                ? Loaded(l.value, fromCache: true, skipped: l.skipped)
                : l,
          );
}

/// Un lancement de l'application : ses dépôts et ses compteurs. La mémoire
/// durable (`SharedPreferences`), elle, est unique dans le test : la file et ce
/// qui a été vu y sont partagés par tous les « appareils », chaque entrée au
/// nom de son auteur. Deux appareils hors ligne sont donc simulés par leurs
/// écritures retenues, invisibles l'une à l'autre, pas par deux mémoires.
class _Device {
  _Device(this.cash, this.payments, this.outbox);

  final CashServices cash;
  final _Payments payments;
  final Outbox outbox;
}

void main() {
  late GatedFirestore db;
  late String ws;

  final today = dayStart(DateTime.now()).millisecondsSinceEpoch;
  const dayMs = Duration.millisecondsPerDay;

  Future<_Device> device({DateTime Function()? now}) async {
    final prefs = await SharedPreferences.getInstance();
    final outbox = Outbox(prefs);
    final real = CashServices.fromFirestore(
      db,
      outbox: outbox,
      documentOutbox: DocumentOutbox(prefs),
    );
    final payments = _Payments(
      db,
      real.pendingWrites,
      operations: real.operations,
      verifications: real.verifications,
      now: now ?? DateTime.now,
    );
    return _Device(
      CashServices(
        books: real.books,
        operations: real.operations,
        transfers: real.transfers,
        payments: payments,
        receipts: real.receipts,
        closures: real.closures,
        debts: real.debts,
        planning: real.planning,
        recurrences: real.recurrences,
        alertSettings: real.alertSettings,
        backups: real.backups,
        rates: real.rates,
        directory: real.directory,
        documents: real.documents,
        verifications: real.verifications,
        publicProfiles: real.publicProfiles,
        audit: real.audit,
        pendingWrites: real.pendingWrites,
        outbox: outbox,
      ),
      payments,
      outbox,
    );
  }

  Member member(
    String uid,
    String name,
    Role role, {
    List<String> books = const ['b1'],
    DateTime? from,
    DateTime? until,
  }) => Member(
    uid: uid,
    displayName: name,
    email: '$uid@radio.cd',
    role: role,
    bookIds: books,
    interimFrom: from,
    interimUntil: until,
  );
  final fin = member('fin', 'Fatou', Role.chargeFinances);
  final cai = member('cai', 'Bob', Role.caissier);

  Future<void> putMember(Member m) =>
      db.doc('workspaces/$ws/members/${m.uid}').set(m.toMap());

  Future<void> putBook(String id, String name, {int usd = 0, int cdf = 0}) => db
      .doc('workspaces/$ws/books/$id')
      .set(
        Book(
          id: id,
          name: name,
          type: BookType.caisseEspeces,
          color: 0xFF1565C0,
          archived: false,
          openingUsdCents: usd,
          openingCdfCents: cdf,
          balanceUsdCents: usd,
          balanceCdfCents: cdf,
          createdAt: DateTime.utc(2026),
        ).toCreateMap(lastAuditId: 'a'),
      );

  Future<void> putDoc(Document d) =>
      db.doc('workspaces/$ws/documents/${d.id}').set(d.toMap());

  Future<void> putPayment(Payment p) =>
      db.doc('workspaces/$ws/payments/${p.id}').set(p.toMap());

  /// Facture d1, de 180,00 $, datée d'aujourd'hui sauf avis contraire.
  Document invoice({int? dateMs, int? dueMs}) => doc(
    number: '145/DR/2026',
    clientName: 'WCS/PNKB',
    dateMs: dateMs ?? today,
    dueMs: dueMs,
    lines: [line(100, 18000)],
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = GatedFirestore();
    ws = await WorkspaceRepository(
      db,
    ).createWorkspace(director: _director, name: 'Radio', displayName: 'Awa');
    await putMember(fin);
    await putMember(cai);
    await putBook('b1', 'Caisse principale', usd: 10000, cdf: 1000000);
    await putBook('b2', 'Réserve secrète');
    await db.collection('workspaces/$ws/rates').add({
      'at': DateTime.utc(2026, 1, 2),
      'rateX100': _rate,
      'setByUid': 'dir',
      'setByName': 'Awa',
      'note': '',
      'lastAuditId': 'a',
    });
  });

  // ------------------------------------------------------- Ce qui est stocké

  Future<List<Map<String, dynamic>>> stored(String collection) async => [
    for (final d
        in (await db.collection('workspaces/$ws/$collection').get()).docs)
      {...d.data(), 'id': d.id},
  ];
  Future<Map<String, dynamic>> one(String path) async =>
      (await db.doc('workspaces/$ws/$path').get()).data()!;
  Future<(int, int)> balance([String book = 'b1']) async {
    final b = await one('books/$book');
    return (b['balanceUsdCents'] as int, b['balanceCdfCents'] as int);
  }

  // ------------------------------------------------------------------ Écran

  /// L'aperçu réel du PDF s'anime sans fin : on laisse couler le temps, le vrai
  /// d'abord, pour les écritures.
  Future<void> flow(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Ouvre l'application sur [device] au nom de [uid]. Avec [clock] (une autre
  /// heure), la coquille est ouverte directement pour [me].
  Future<void> open(
    WidgetTester tester,
    _Device device,
    String uid, {
    LinkState link = LinkState.online,
    Member? me,
    DateTime Function()? clock,
  }) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('net.nfet.printing'),
      (call) async => throw PlatformException(code: 'absent'),
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('net.nfet.printing'),
        null,
      ),
    );
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final cash = device.cash;
    Future<void> waitForPending() async => db.gate?.future;
    final Widget home;
    if (clock != null) {
      home = HomeShell(
        me: me!,
        workspaceId: ws,
        onSignOut: () {},
        organizations: OrganizationRepository(db),
        team: TeamRepository(db),
        cash: cash,
        lock: AppLock(),
        workspaces: WorkspaceRepository(db),
        link: () => Stream.value(link),
        pendingWrites: () => cash.pendingWrites.count,
        waitForPendingWrites: waitForPending,
        now: clock,
      );
    } else {
      home = AppRoot(
        services: AppServices(
          auth: FakeAuthService()
            ..signedInUser = AuthUser(uid: uid, email: '$uid@radio.cd'),
          workspaces: WorkspaceRepository(db),
          session: FirestoreMemberSession(db),
          wipe: _NoWipe(),
          organizations: OrganizationRepository(db),
          team: TeamRepository(db),
          cash: cash,
          lock: AppLock(),
          reminders: noReminders(cash),
          link: () => Stream.value(link),
          pendingWrites: () => cash.pendingWrites.count,
          waitForPendingWrites: waitForPending,
        ),
      );
    }
    await tester.pumpWidget(LivreDeCaisseApp(key: UniqueKey(), home: home));
    await flow(tester);
    expect(find.byType(HomeShell), findsOneWidget);
  }

  Finder k(String key) => find.byKey(Key(key));

  String text(WidgetTester tester, String key) =>
      _plain(tester.widget<Text>(k(key)).data!);

  /// Tous les textes sous [of], ou de toute la page affichée.
  String texts(WidgetTester tester, [Finder? of]) => [
    for (final w in tester.widgetList<Text>(
      of == null
          ? find.byType(Text)
          : find.descendant(of: of, matching: find.byType(Text)),
    ))
      _plain(w.data ?? w.textSpan?.toPlainText() ?? ''),
  ].join('\n');

  /// Pastille de règlement de la facture [id], sur la page affichée.
  String badge(WidgetTester tester, [String id = 'd1']) =>
      texts(tester, k('settlement-badge-$id'));

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(target);
    await flow(tester);
  }

  Future<void> go(WidgetTester tester, String label) => tap(
    tester,
    find.descendant(
      of: find.byType(NavigationRail),
      matching: find.text(label),
    ),
  );

  Future<void> back(WidgetTester tester) async {
    await tester.tap(find.byType(BackButton).last);
    await flow(tester);
  }

  /// La fiche de la facture [id], depuis la liste des documents.
  Future<void> openInvoice(WidgetTester tester, [String id = 'd1']) async {
    await go(tester, 'Documents');
    await tap(tester, k('document-$id'));
    expect(find.byType(DocumentDetailPage), findsOneWidget);
  }

  Future<void> openReceivables(WidgetTester tester) async {
    await tap(tester, k('open-receivables'));
    expect(find.byType(ReceivablesPage), findsOneWidget);
  }

  Finder field(String key) =>
      find.descendant(of: k(key), matching: find.byType(EditableText));

  String amountShown(WidgetTester tester) =>
      tester.widget<EditableText>(field('pay-amount')).controller.text;

  /// Annule par l'écran le paiement [id] de la fiche ouverte.
  Future<void> cancelPayment(
    WidgetTester tester,
    String id,
    String reason,
  ) async {
    await tap(tester, k('payment-cancel-$id'));
    await tester.enterText(k('payment-cancel-reason'), reason);
    await tap(tester, k('payment-cancel-yes'));
  }

  /// Le Chargé, puis le Caissier, encaissent d1 en entier, chacun hors ligne :
  /// aucun ne voit le paiement de l'autre. Puis tout part.
  Future<void> payTwiceApart(WidgetTester tester) async {
    await putDoc(invoice());
    final gates = <Completer<void>>[];
    for (final uid in ['fin', 'cai']) {
      gates.add(db.gate = Completer<void>());
      await open(tester, await device(), uid);
      await openInvoice(tester);
      expect(badge(tester), 'En attente');
      await tap(tester, k('payment-add'));
      await tap(tester, k('pay-save'));
      expect(await stored('payments'), isEmpty);
      // Le reçu se propose sans attendre le serveur.
      await tap(tester, k('receipt-offer-later'));
    }
    db.gate = null;
    for (final g in gates) {
      g.complete();
    }
    await flow(tester);
    expect(await stored('payments'), hasLength(2));
    expect(await balance(), (10000 + 2 * 18000, 1000000));
  }

  testWidgets(
    'facture de 180 USD créée par le Chargé, encaissée en francs par le '
    'Caissier : livre, fiche, « À encaisser » et accueil',
    (tester) async {
      await open(tester, await device(), 'fin');
      await go(tester, 'Documents');
      await tap(tester, k('new-document'));
      await tap(tester, k('new-invoice'));
      await tester.enterText(k('doc-number'), '0145/DR-RTC-MALI/2026');
      await tester.enterText(k('doc-client'), 'WCS/PNKB');
      await tap(
        tester,
        find.descendant(of: k('doc-currency'), matching: find.text('USD')),
      );
      await tester.enterText(k('line-qty-0'), '60');
      await tester.enterText(k('line-designation-0'), 'Diffusion');
      await tester.enterText(k('line-price-0'), '3');
      await tester.pump();
      await tap(tester, k('doc-save'));
      final created = (await stored('documents')).single;
      final id = created['id'] as String;
      expect((created['totalCents'], created['currency']), (18000, 'USD'));
      await go(tester, 'Accueil');
      expect(text(tester, 'dash-tocollect-USD'), r'180,00 $');
      expect(text(tester, 'dash-collected-USD'), r'0,00 $');
      final audit = await stored('audit');

      // Le Caissier encaisse en francs, au taux du jour.
      await open(tester, await device(), 'cai');
      await openInvoice(tester, id);
      expect(badge(tester, id), 'En attente');
      await tap(tester, k('payment-add'));
      await tap(tester, k('pay-currency-cdf'));
      expect(amountShown(tester), '512190');
      await tap(tester, k('pay-save'));
      await tap(tester, k('receipt-offer-later'));

      final p = (await stored('payments')).single;
      expect(p['docId'], id);
      expect((p['bookId'], p['status']), ('b1', 'active'));
      expect((p['currency'], p['amountCents']), ('CDF', 51219000));
      expect((p['creditCurrency'], p['creditCents']), ('USD', 18000));
      expect((p['rateX100'], p['createdByUid']), (_rate, 'cai'));
      final op = (await stored('books/b1/operations')).single;
      expect((op['id'], op['paymentId']), (p['opId'], p['id']));
      expect((op['kind'], op['amountCents']), ('in', 51219000));
      expect(await balance(), (10000, 1000000 + 51219000));
      // Ni la facture ni le journal ne sont touchés par un paiement.
      expect((await stored('documents')).single, created);
      expect(await stored('audit'), audit);

      expect(badge(tester, id), 'Payée');
      expect(text(tester, 'payments-remaining'), r'Reste à payer : 0,00 $');
      await back(tester);
      expect(badge(tester, id), 'Payée');
      await go(tester, 'Accueil');
      expect(text(tester, 'dash-tocollect-USD'), r'0,00 $');
      expect(text(tester, 'dash-collected-USD'), r'180,00 $');
      await openReceivables(tester);
      expect(k('receivables-empty'), findsOneWidget);
      expect(k('receivable-$id'), findsNothing);

      // Même le Directeur ne modifie ni ne supprime l'entrée dans le livre.
      await open(tester, await device(), 'dir');
      await tap(tester, k('book-b1'));
      expect(find.byType(BookPage), findsOneWidget);
      expect(
        texts(tester, k('op-${op['id']}')),
        allOf(
          contains('Paiement facture 0145/DR-RTC-MALI/2026'),
          contains('+ 512 190 FC'),
        ),
      );
      final menu = k('menu-${op['id']}');
      if (menu.evaluate().isNotEmpty) await tap(tester, menu);
      expect(find.text('Modifier'), findsNothing);
      expect(find.text('Supprimer'), findsNothing);
    },
  );

  testWidgets('le Caissier annule : le solde revient, les deux lignes restent, '
      'et le Directeur puis le Chargé sont avertis, chacun pour soi', (
    tester,
  ) async {
    await putDoc(invoice());
    await open(tester, await device(), 'cai');
    await openInvoice(tester);
    await tap(tester, k('payment-add'));
    await tap(tester, k('pay-save'));
    expect(await balance(), (28000, 1000000));
    final id = (await stored('payments')).single['id'] as String;

    // Le reçu, d'abord : aucune série connue, le formulaire demande le numéro.
    await tap(tester, k('receipt-offer-issue'));
    await tester.enterText(k('receipt-number'), '0001/DR-RTC-MALI/2026');
    await tap(tester, k('receipt-submit'));
    expect((await one('receipts/$id-1'))['status'], 'active');
    expect((await one('payments/$id'))['receiptId'], '$id-1');
    expect(find.text('Reçu n° 0001/DR-RTC-MALI/2026'), findsOneWidget);
    // Sans motif, rien ne part.
    await cancelPayment(tester, id, '  ');
    expect(find.text('Indiquez le motif.'), findsOneWidget);
    expect((await one('payments/$id'))['status'], 'active');
    await tester.enterText(k('payment-cancel-reason'), 'Billet refusé');
    await tap(tester, k('payment-cancel-yes'));

    final p = await one('payments/$id');
    expect((p['status'], p['cancelReason']), ('cancelled', 'Billet refusé'));
    expect(p['cancelledByUid'], 'cai');
    expect(p['cancelStampedAt'], isNotNull);
    // Le reçu est annulé avec lui, et le dit.
    expect((await one('receipts/$id-1'))['status'], 'cancelled');
    expect(find.text('Reçu n° 0001/DR-RTC-MALI/2026 (annulé)'), findsOneWidget);
    expect(await balance(), (10000, 1000000));
    final ops = await stored('books/b1/operations');
    expect(
      {for (final o in ops) o['id']: (o['kind'], o['amountCents'])},
      {p['opId']: ('in', 18000), p['cancelOpId']: ('out', 18000)},
    );
    expect(ops.map((o) => o['status']).toSet(), {'active'});
    expect(badge(tester), 'En attente');
    expect(texts(tester, k('payment-$id')), contains('Billet refusé'));

    await back(tester);
    await go(tester, 'Accueil');
    expect(k('nav-home-badge'), findsNothing);
    expect(k('alert-cancelled-payments'), findsNothing);
    await openReceivables(tester);
    expect(texts(tester, k('receivable-d1')), contains(r'Reste : 180,00 $'));

    // Même appareil : ce que l'un a vu reste à voir pour l'autre.
    for (final uid in ['dir', 'fin']) {
      await open(tester, await device(), uid);
      expect(texts(tester, k('nav-home-badge')), '1', reason: uid);
      await tap(tester, k('alert-cancelled-payments'));
      expect(find.byType(CancelledPaymentsPage), findsOneWidget);
      expect(
        texts(tester, k('cancelled-$id')),
        allOf(
          contains(r'180,00 $'),
          contains('Annulé par Bob'),
          contains('Motif : Billet refusé'),
          contains('Caisse principale'),
        ),
      );
      await back(tester);
      expect(k('nav-home-badge'), findsNothing, reason: uid);
      expect(k('alert-cancelled-payments'), findsNothing, reason: uid);
    }
  });

  testWidgets('deux appareils encaissent la même facture : l\'excédent est '
      'signalé, puis accepté sans toucher à la caisse', (tester) async {
    await payTwiceApart(tester);
    const review = r'Payé en trop de 180,00 $ — à examiner';
    await open(tester, await device(), 'fin');
    expect(
      texts(tester, k('alert-review-d1')),
      contains(r'Payée en trop de 180,00 $ — à examiner'),
    );
    await go(tester, 'Documents');
    expect(texts(tester, k('document-d1')), contains(review));
    await tap(tester, k('document-d1'));
    expect(badge(tester), 'Payée');
    expect(texts(tester, k('overpaid-badge-d1')), review);

    final before = await balance();
    final ops = await stored('books/b1/operations');
    await tap(tester, k('excess-accept'));
    await tap(tester, k('excess-yes'));
    expect(await balance(), before);
    expect(await stored('books/b1/operations'), ops);
    final accepted = [
      for (final p in await stored('payments'))
        if (p['excessAcceptedCents'] != null) p,
    ].single;
    expect(accepted['excessAcceptedCents'], 18000);
    expect(accepted['excessAcceptedByUid'], 'fin');
    expect(accepted['status'], 'active');
    const credit = r'Trop-perçu (avoir) : 180,00 $';
    expect(texts(tester, k('overpaid-badge-d1')), credit);
    expect(k('excess-accept'), findsNothing);
    await back(tester);
    expect(texts(tester, k('document-d1')), contains(credit));
    await go(tester, 'Accueil');
    expect(k('alert-review-d1'), findsNothing);
    expect(text(tester, 'dash-tocollect-USD'), r'0,00 $');
  });

  testWidgets('deux appareils encaissent la même facture : un paiement annulé, '
      'elle reste payée sans excédent', (tester) async {
    await payTwiceApart(tester);
    await open(tester, await device(), 'fin');
    await openInvoice(tester);
    final mine = [
      for (final p in await stored('payments'))
        if (p['createdByUid'] == 'cai') p['id'] as String,
    ].single;
    await cancelPayment(tester, mine, 'Encaissé deux fois');
    expect(await balance(), (28000, 1000000));
    expect(await stored('books/b1/operations'), hasLength(3));
    expect(badge(tester), 'Payée');
    expect(k('overpaid-badge-d1'), findsNothing);
    expect(k('excess-accept'), findsNothing);
    await back(tester);
    await go(tester, 'Accueil');
    expect(k('alert-review-d1'), findsNothing);
    expect(text(tester, 'dash-collected-USD'), r'180,00 $');
    expect(text(tester, 'dash-tocollect-USD'), r'0,00 $');
  });

  testWidgets('intérim fini hier, paiement d\'avant-hier encore en file : '
      'l\'accueil le dit, puis l\'envoi passe', (tester) async {
    DateTime before() => DateTime.now().subtract(const Duration(days: 2));
    final interim = member(
      'int',
      'Ida',
      Role.caissierInterim,
      from: DateTime.now().subtract(const Duration(days: 10)),
      until: DateTime.now().subtract(const Duration(days: 1)),
    );
    await putMember(interim);
    await putDoc(invoice(dateMs: today - 5 * dayMs));
    final gate = db.gate = Completer<void>();
    await open(
      tester,
      await device(now: before),
      'int',
      link: LinkState.offline,
      me: interim,
      clock: before,
    );
    await openInvoice(tester);
    await tap(tester, k('payment-add'));
    await tap(tester, k('pay-save'));
    expect(await stored('payments'), isEmpty);

    // Aujourd'hui, l'application est rouverte.
    final now = await device();
    expect(now.outbox.pending.single.docId, 'd1');
    await open(tester, now, 'int');
    const waiting = "1 saisie de votre intérim attend l'envoi.";
    expect(find.textContaining(waiting), findsOneWidget);
    await openInvoice(tester);
    expect(k('payment-add'), findsNothing); // rien de nouveau après la fin
    expect(badge(tester), 'En attente');
    await back(tester);
    await go(tester, 'Accueil');

    db.gate = null;
    gate.complete();
    await flow(tester);
    // La file est jugée au prochain départ, ou au retour du réseau.
    final later = await device();
    await open(tester, later, 'int');
    expect(later.outbox.pending, isEmpty);
    expect(later.outbox.refused, isEmpty);
    expect(find.textContaining(waiting), findsNothing);
    expect(find.textContaining('lecture seule'), findsOneWidget);
    final p = (await stored('payments')).single;
    expect((p['createdByUid'], p['createdAsInterim']), ('int', true));
    final at = p['createdAt'];
    final atMs = at is Timestamp ? at.millisecondsSinceEpoch : at as int;
    expect(atMs, lessThan(interim.interimUntil!.millisecondsSinceEpoch));
    expect(await balance(), (28000, 1000000));
    await openInvoice(tester);
    expect(badge(tester), 'Payée');
  });

  testWidgets('paiement refusé à l\'envoi : bandeau, « Saisies refusées », '
      'facture ouverte, rien n\'est écrit', (tester) async {
    await putDoc(invoice());
    final gate = db.gate = Completer<void>();
    final phone = await device();
    await open(tester, phone, 'cai', link: LinkState.offline);
    await openInvoice(tester);
    await tap(tester, k('payment-add'));
    await tap(tester, k('pay-save'));
    await back(tester);
    expect(k('refused-banner'), findsNothing);

    db.gate = null;
    gate.completeError(
      FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'),
    );
    await flow(tester);
    expect(await stored('payments'), isEmpty);
    expect(await stored('books/b1/operations'), isEmpty);
    expect(await balance(), (10000, 1000000));
    expect(phone.outbox.refused.single.docId, 'd1');

    // Le refus survit à un redémarrage.
    await open(tester, await device(), 'cai');
    await tap(tester, k('refused-banner'));
    expect(find.text('Saisies refusées'), findsOneWidget);
    expect(
      texts(tester),
      contains(r'Paiement de 180,00 $ sur la facture 145/DR/2026'),
    );
    await tap(tester, find.text('Ouvrir la facture'));
    expect(find.byType(DocumentDetailPage), findsOneWidget);
    expect(badge(tester), 'En attente');
  });

  testWidgets('facture annulée pendant qu\'un autre appareil l\'encaisse : '
      'l\'alerte reste jusqu\'à l\'annulation du paiement', (tester) async {
    await putDoc(invoice());
    final gate = db.gate = Completer<void>();
    await open(tester, await device(), 'fin');
    await openInvoice(tester);
    await tap(tester, k('detail-cancel'));
    await tap(tester, k('confirm-cancel-yes'));
    db.gate = null;
    await open(tester, await device(), 'cai');
    await openInvoice(tester);
    await tap(tester, k('payment-add'));
    await tap(tester, k('pay-save'));
    gate.complete();
    await flow(tester);
    expect((await one('documents/d1'))['status'], 'cancelled');
    expect(await balance(), (28000, 1000000));

    await open(tester, await device(), 'cai');
    await tap(tester, k('alert-review-d1'));
    expect(
      text(tester, 'detail-payment-warning'),
      contains('son argent est toujours dans la caisse'),
    );
    expect(k('payment-add'), findsNothing);
    final id = (await stored('payments')).single['id'] as String;
    await cancelPayment(tester, id, 'Facture annulée');
    expect(await balance(), (10000, 1000000));
    expect(k('detail-payment-warning'), findsNothing);
    await back(tester);
    expect(k('alert-review-d1'), findsNothing);
  });

  testWidgets(
    'paiements non confirmés : ni « En attente », ni « En retard », ni '
    'montant proposé ; encaissé quand même, l\'excédent est signalé après',
    (tester) async {
      await putDoc(invoice(dateMs: today - 60 * dayMs));
      final phone = await device();
      phone.payments.cached = true;
      await open(tester, phone, 'cai', link: LinkState.offline);
      // Le doute est dit à l'accueil, jamais transformé en zéro ni en retard.
      expect(texts(tester, k('dash-invoices-USD')), contains('total partiel'));
      expect(text(tester, 'dash-collected-USD'), 'Non connu');
      expect(k('alert-overdue'), findsNothing);
      expect(k('overdue-unknown'), findsOneWidget);
      await openInvoice(tester);
      expect(k('settlement-badge-d1'), findsNothing);
      expect(k('payments-unknown-badge-d1'), findsOneWidget);
      expect(k('payments-remaining'), findsNothing);

      // Un autre a déjà tout encaissé, sans que cet appareil le sache.
      await tap(tester, k('payment-add'));
      expect(k('pay-unconfirmed'), findsOneWidget);
      expect(amountShown(tester), '');
      final other = await device();
      await tester.runAsync(() async {
        final b = await one('books/b1');
        await other.payments.record(
          ws,
          fin,
          invoice: invoice(dateMs: today - 60 * dayMs),
          book: Book.fromMap('b1', b),
          method: PaymentMethod.cash,
          currency: Currency.usd,
          amountCents: 18000,
          creditCents: 18000,
          rateX100: _rate,
          date: DateTime.now(),
        );
      });
      await tester.enterText(field('pay-amount'), '50');
      await tap(tester, k('pay-save'));
      // La feuille s'est ouverte avant ce paiement : elle n'annonce
      // aucun excédent.
      expect(k('pay-excess-save'), findsNothing);
      expect(await stored('payments'), hasLength(2));
      expect(await balance(), (10000 + 18000 + 5000, 1000000));
      // Toujours non confirmé : l'excédent ne s'accepte pas d'ici.
      expect(k('payments-unconfirmed'), findsOneWidget);

      await open(tester, await device(), 'fin');
      expect(k('alert-review-d1'), findsOneWidget);
      expect(k('alert-overdue'), findsNothing);
      await openInvoice(tester);
      expect(
        texts(tester, k('overpaid-badge-d1')),
        r'Payé en trop de 50,00 $ — à examiner',
      );
    },
  );

  testWidgets('paiement imputé dans une autre devise que la facture : à '
      'vérifier partout, jamais « En retard », jamais déduit', (tester) async {
    await putDoc(invoice(dateMs: today - 60 * dayMs));
    await putPayment(
      pay(
        amountCents: 51219000,
        currency: Currency.cdf,
        creditCurrency: Currency.cdf,
        creditCents: 51219000,
        dateMs: today,
      ),
    );
    await open(tester, await device(), 'fin');
    expect(text(tester, 'dash-collected-USD'), r'0,00 $');
    expect(text(tester, 'dash-tocollect-USD'), r'180,00 $');
    expect(texts(tester), contains('1 facture à vérifier est comptée'));
    expect(k('alert-overdue'), findsNothing);
    expect(
      texts(tester, k('alert-review-d1')),
      contains('imputé dans une autre devise que la facture'),
    );
    await openReceivables(tester);
    expect(texts(tester, k('receivable-d1')), contains('À vérifier'));
    expect(texts(tester, k('receivable-d1')), isNot(contains('En retard')));
    await back(tester);
    await openInvoice(tester);
    expect(
      text(tester, 'detail-payment-warning'),
      contains('dans une autre devise'),
    );
    // Partout, les mêmes pastilles : l'argent est là, mais n'est pas compté.
    expect(badge(tester), 'En attente');
    expect(texts(tester, k('mismatched-badge-d1')), 'À vérifier');
    await back(tester);
    expect(badge(tester), 'En attente');
    expect(texts(tester, k('mismatched-badge-d1')), 'À vérifier');
    expect(texts(tester, k('document-d1')), isNot(contains('En retard')));
  });

  testWidgets('40 factures payées au hasard dans les deux devises : accueil = '
      '« À encaisser » = somme des fiches', (tester) async {
    const n = 40;
    final random = Random(20261223);
    final remaining = <String, int>{}, collected = <Currency, int>{};
    final currencies = <String, Currency>{};
    var usd = 10000, cdf = 1000000;
    var crossed = 0, cancelled = 0, overpaid = 0;
    final phone = await device();
    await tester.runAsync(() async {
      final book = Book.fromMap('b1', await one('books/b1'));
      for (var i = 0; i < n; i++) {
        final c = Currency.values[random.nextInt(2)];
        final d = doc(
          id: 'd$i',
          number: '$i/DR/2026',
          currency: c,
          dateMs: today - random.nextInt(70) * dayMs,
          lines: [
            line(
              100,
              1 + random.nextInt(c == Currency.usd ? 100000 : 90000000),
            ),
          ],
        );
        await putDoc(d);
        currencies[d.id] = c;
        var credited = 0;
        for (var j = random.nextInt(4); j > 0; j--) {
          final paid = Currency.values[random.nextInt(2)];
          // Parfois plus que le reste : un trop-perçu ne doit rien compenser.
          final credit = 1 + random.nextInt(d.totalCents);
          final amount = paid == c
              ? credit
              : max(
                  1,
                  convertCents(credit, from: c, to: paid, rateX100: _rate),
                );
          final id = await phone.payments.record(
            ws,
            fin,
            invoice: d,
            book: book,
            method: PaymentMethod.cash,
            currency: paid,
            amountCents: amount,
            creditCents: credit,
            rateX100: _rate,
            date: DateTime.now(),
          );
          if (paid != c) crossed++;
          if (random.nextInt(5) == 0) {
            cancelled++;
            await phone.payments.cancel(
              ws,
              fin,
              Payment.fromMap(id, await one('payments/$id')),
              book: book,
              reason: 'Tirage',
            );
          } else {
            credited += credit;
            if (paid == Currency.usd) {
              usd += amount;
            } else {
              cdf += amount;
            }
          }
        }
        if (credited > d.totalCents) overpaid++;
        remaining[d.id] = max(0, d.totalCents - credited);
        collected[c] = (collected[c] ?? 0) + credited;
      }
    });
    expect(await balance(), (usd, cdf));
    // Le tirage couvre bien les cas : soldées, à encaisser, deux devises.
    expect(remaining.values.where((r) => r == 0), isNotEmpty);
    expect(remaining.values.where((r) => r > 0).length, greaterThan(10));
    expect(currencies.values.toSet(), Currency.values.toSet());
    // Une autre graine ou un autre ordre de tirage ne doit pas les perdre.
    expect(crossed, greaterThan(0), reason: 'payées dans l\'autre devise');
    expect(cancelled, greaterThan(0), reason: 'paiements annulés');
    expect(overpaid, greaterThan(0), reason: 'factures payées en trop');

    int sumOf(Currency c) => [
      for (final e in remaining.entries)
        if (currencies[e.key] == c) e.value,
    ].fold(0, (a, b) => a + b);

    await open(tester, phone, 'fin');
    for (final c in Currency.values) {
      String money(int cents) => _plain(formatMoney(cents, c));
      expect(text(tester, 'dash-tocollect-${c.code}'), money(sumOf(c)));
      expect(text(tester, 'dash-collected-${c.code}'), money(collected[c]!));
    }

    // « À encaisser » : chaque ligne, puis les totaux.
    tester.view.physicalSize = const Size(1200, 12000);
    await openReceivables(tester);
    for (final e in remaining.entries) {
      final row = k('receivable-${e.key}');
      if (e.value == 0) {
        expect(row, findsNothing, reason: e.key);
      } else {
        expect(
          texts(tester, row).split('\n'),
          contains(
            'Reste : ${_plain(formatMoney(e.value, currencies[e.key]!))}',
          ),
          reason: e.key,
        );
      }
    }
    for (final c in Currency.values) {
      expect(
        text(tester, 'receivables-total-${c.code}'),
        _plain(formatMoney(sumOf(c), c)),
      );
    }

    // Chaque fiche, une par une.
    await back(tester);
    await go(tester, 'Documents');
    for (final e in remaining.entries) {
      await tap(tester, k('document-${e.key}'));
      final c = currencies[e.key]!;
      final shown = k('payments-remaining').evaluate().isEmpty
          // Sans aucun paiement, le reste est le total.
          ? text(tester, 'detail-total')
          : text(tester, 'payments-remaining').split(' : ').last;
      expect(shown, _plain(formatMoney(e.value, c)), reason: e.key);
      await back(tester);
    }
  });
}
