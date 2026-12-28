import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/domain/client.dart';
import 'package:livre_de_caisse/domain/debt.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart' show OpKind;
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/debt_detail_page.dart';
import 'package:livre_de_caisse/ui/directory_pages.dart';
import 'package:livre_de_caisse/ui/party_page.dart';

import '../domain/doc_fixtures.dart';
import '../domain/payment_fixtures.dart';
import '../helpers/debt_screens.dart';
import '../helpers/receipt_screens.dart';

const _client = Client(
  id: 'c1',
  name: 'Étoile ONG',
  address: 'Avenue Fictive 12, Kindu',
  phone: '0812 000 000',
  kind: ClientKind.both,
);
const _offline = "D'après cet appareil, peut-être incomplet.";
const _notLinked =
    'Les documents saisis sans choisir ce client dans la liste '
    "n'apparaissent pas ici.";
const _limit = 'Les 100 derniers documents sont montrés.';

void main() {
  late FakeFirebaseFirestore db;
  late DebtWorld world;
  late ValueNotifier<Member> me;
  late List<String> opened;
  late DateTime clock;
  Future<void> Function()? whileOpen;

  setUp(() async {
    db = FakeFirebaseFirestore();
    world = DebtWorld(db);
    me = ValueNotifier(member(Role.chargeFinances));
    opened = [];
    clock = receiptNow;
    whileOpen = null;
    await world.putBook(book('b1', 'Caisse'));
    await world.putBook(book('b2', 'Studio'));
  });

  Future<void> putDoc(Document d, {String? clientId = 'c1'}) => db
      .doc('$root/documents/${d.id}')
      .set({...d.toMap(), 'clientId': clientId});

  Future<void> putPay(Payment p) =>
      db.doc('$root/payments/${p.id}').set(p.toMap());

  PartyPage page([Client client = _client]) => PartyPage(
    client: client,
    member: me,
    workspaceId: ws,
    cash: world.cash,
    onOpenDocument: (d) async {
      opened.add(d.id);
      await whileOpen?.call();
    },
    now: () => clock,
  );

  Future<void> open(
    WidgetTester tester, {
    double scale = 1,
    Client client = _client,
  }) async {
    await pumpHome(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context)
                .push(MaterialPageRoute<void>(builder: (_) => page(client))),
            child: const Text('ouvrir'),
          ),
        ),
      ),
      size: const Size(400, 6000),
      scale: scale,
    );
    await tester.tap(find.text('ouvrir'));
    await settle(tester);
    await settle(tester);
  }

  /// Total dû par le tiers (`in`) ou au tiers (`out`), `null` s'il n'y est pas.
  String? total(WidgetTester tester, String side, String code) {
    final f = k('party-total-$side-$code');
    return f.evaluate().isEmpty ? null : plain(tester.widget<Text>(f).data!);
  }

  Finder within(String key, String part) =>
      find.descendant(of: k(key), matching: saying(part));

  testWidgets('depuis le répertoire, un tiers ouvre sa fiche ; le crayon, sa '
      'modification', (tester) async {
    await db.doc('$root/clients/c1').set(_client.toMap());
    await pumpHome(
      tester,
      Builder(
        builder: (context) => Scaffold(
          body: DirectoryPage(
            me: me.value,
            workspaceId: ws,
            directory: world.cash.directory,
            onOpenClient: (c) =>
                Navigator.of(context)
                    .push(MaterialPageRoute<void>(builder: (_) => page(c))),
          ),
        ),
      ),
    );
    await settle(tester);
    await tapKey(tester, 'edit-clients-c1');
    expect(find.text('Modifier le tiers'), findsOneWidget);
    await tester.tap(find.text('Annuler'));
    await settle(tester);
    await tapKey(tester, 'clients-c1');
    await settle(tester);
    expect(find.byType(PartyPage), findsOneWidget);
    expect(find.text('Étoile ONG'), findsOneWidget);
  });

  testWidgets('coordonnées, factures, pro forma et devis, dettes, totaux par '
      'devise', (tester) async {
    await putDoc(doc(id: 'f1', number: '1/X/2026', dueMs: day(2026, 12, 20)));
    await putPay(pay(docId: 'f1', amountCents: 4000));
    await putDoc(
      doc(
        id: 'f2',
        number: '2/X/2026',
        currency: Currency.cdf,
        lines: [line(100, 500000)],
      ),
    );
    await putDoc(doc(id: 'annulee', status: DocStatus.cancelled));
    await putDoc(doc(id: 'pf', type: DocType.proforma));
    await putDoc(
      doc(
        id: 'dv',
        type: DocType.quote,
        sections: [
          QuoteSection(name: 'A', items: [line(100, 700)]),
        ],
      ),
    );
    await putDoc(doc(id: 'ailleurs'), clientId: 'c2');
    await putDoc(doc(id: 'sans', clientName: 'Étoile ONG'), clientId: null);
    await world.put(debt(clientId: 'c1'));
    await world.putPaid('d1', repayment('o1', 3000));
    await world.put(
      debt(id: 'd2', clientId: 'c1', side: DebtSide.payable, amountCents: 2500),
    );
    await world.put(
      debt(id: 'close', clientId: 'c1', status: DebtStatus.closed),
    );
    await open(tester);

    for (final text in [
      'Étoile ONG',
      'Client et fournisseur',
      '0812 000 000',
      'Avenue Fictive 12, Kindu',
      _notLinked,
    ]) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
    expect(within('party-doc-f1', 'Reste : 60,00 \$'), findsOneWidget);
    expect(within('party-doc-f1', 'En retard'), findsOneWidget);
    expect(within('party-doc-f2', 'Reste : 5 000 FC'), findsOneWidget);
    expect(within('party-doc-annulee', 'Reste'), findsNothing);
    expect(within('party-doc-annulee', 'Annulée'), findsOneWidget);
    expect(within('party-doc-pf', 'Reste'), findsNothing);
    expect(k('party-doc-pf'), findsOneWidget);
    expect(k('party-doc-dv'), findsOneWidget);
    expect(k('party-doc-ailleurs'), findsNothing);
    expect(k('party-doc-sans'), findsNothing);
    expect(within('debt-d1', 'Reste : 50,00 \$'), findsOneWidget);
    expect(within('debt-close', 'Classée'), findsOneWidget);
    // 60 de facture et 50 de dette ; la dette classée ne compte pas.
    expect(total(tester, 'in', 'USD'), '110,00 \$');
    expect(total(tester, 'in', 'CDF'), '5 000 FC');
    expect(total(tester, 'out', 'USD'), '25,00 \$');
    expect(total(tester, 'out', 'CDF'), isNull);
    expect(saying('à confirmer'), findsNothing);
    expect(find.text(_offline), findsNothing);
    expect(find.text(_limit), findsNothing);
  });

  testWidgets('rien pour ce tiers : dit « aucun », et rien de dû', (
    tester,
  ) async {
    await open(
      tester,
      client: const Client(id: 'c1', name: 'Régie'),
    );
    expect(find.text('Aucune coordonnée enregistrée.'), findsOneWidget);
    expect(find.text('Aucune facture.'), findsOneWidget);
    expect(find.text('Aucune facture pro forma ni devis.'), findsOneWidget);
    expect(find.text('Aucune dette dans vos livres.'), findsOneWidget);
    expect(find.text('Rien de dû.'), findsOneWidget);
  });

  group('dettes de mes livres', () {
    setUp(() async {
      await world.put(debt(clientId: 'c1'));
      await world.put(debt(id: 'd2', bookId: 'b2', clientId: 'c1'));
    });

    testWidgets('celles d\'un livre fermé au membre ne sont ni lues ni '
        'comptées', (tester) async {
      await open(tester);
      expect(k('debt-d1'), findsOneWidget);
      expect(k('debt-d2'), findsNothing);
      expect(total(tester, 'in', 'USD'), '80,00 \$');
      expect(world.debts.askedForClient, [
        ['b1'],
      ]);
    });

    testWidgets('le Directeur les voit toutes, avec leur livre', (
      tester,
    ) async {
      me.value = member(Role.directeur);
      await open(tester);
      expect(total(tester, 'in', 'USD'), '160,00 \$');
      expect(within('debt-d2', 'Livre : Studio'), findsOneWidget);
    });

    testWidgets('livre retiré : ses dettes et son total disparaissent, même si '
        'la relecture échoue', (tester) async {
      me.value = member(Role.chargeFinances, books: const ['b1', 'b2']);
      await open(tester);
      expect(total(tester, 'in', 'USD'), '160,00 \$');
      world.debts.failing = true;
      me.value = member(Role.chargeFinances);
      await tester.pump();
      expect(k('debt-d2'), findsNothing);
      expect(total(tester, 'in', 'USD'), isNull);
      await settle(tester);
      expect(k('debt-d2'), findsNothing);
      expect(total(tester, 'in', 'USD'), isNull);
      expect(find.text('Impossible de charger les dettes.'), findsOneWidget);
    });

    testWidgets('livre retiré et liste des livres muette : ses dettes '
        'disparaissent quand même', (tester) async {
      me.value = member(Role.chargeFinances, books: const ['b1', 'b2']);
      await open(tester);
      expect(k('debt-d2'), findsOneWidget);
      world.books.silent = true;
      me.value = member(Role.chargeFinances);
      await settle(tester);
      expect(k('debt-d2'), findsNothing);
      expect(total(tester, 'in', 'USD'), isNull);
    });

    testWidgets('droit perdu avec une dette ouverte dessus : tout se ferme', (
      tester,
    ) async {
      await open(tester);
      await tapKey(tester, 'debt-d1');
      await settle(tester);
      expect(find.byType(DebtDetailPage), findsOneWidget);
      // Un caissier garde le livre : la fiche de la dette ne se ferme pas seule.
      me.value = member(Role.caissier);
      await settle(tester);
      await settle(tester);
      expect(find.byType(DebtDetailPage), findsNothing);
      expect(find.byType(PartyPage, skipOffstage: false), findsNothing);
    });

    testWidgets('livre retiré pendant la lecture : la réponse en retard est '
        'ignorée', (tester) async {
      me.value = member(Role.chargeFinances, books: const ['b1', 'b2']);
      final hold = world.debts.holding = Completer<void>();
      await open(tester);
      world.debts.holding = null;
      me.value = member(Role.chargeFinances);
      await settle(tester);
      expect(k('debt-d1'), findsOneWidget);
      hold.complete();
      await settle(tester);
      expect(k('debt-d2'), findsNothing);
      expect(total(tester, 'in', 'USD'), '80,00 \$');
    });

    testWidgets('dernier livre ou droit perdu : la fiche se ferme', (
      tester,
    ) async {
      for (final m in [
        member(Role.chargeFinances, books: const []),
        member(Role.caissier),
      ]) {
        me.value = member(Role.chargeFinances);
        await open(tester);
        expect(find.byType(PartyPage), findsOneWidget);
        me.value = m;
        await settle(tester);
        await settle(tester);
        expect(find.byType(PartyPage), findsNothing);
        expect(
          find.text("Cette fiche ne vous est plus accessible."),
          findsOneWidget,
        );
      }
    });

    testWidgets('sans droit dès l\'ouverture : rien n\'est lu', (tester) async {
      me.value = member(Role.chargeFinances, books: const []);
      await open(tester);
      expect(find.byType(PartyPage), findsNothing);
      expect(world.documents.reads, 0);
      expect(world.debts.askedForClient, isEmpty);
    });
  });

  group('ce qui n\'est pas sûr', () {
    setUp(() async {
      await putDoc(doc(id: 'f1'));
      await world.put(debt(clientId: 'c1'));
    });

    testWidgets('hors ligne : dit, montants et totaux à confirmer', (
      tester,
    ) async {
      world.documents.offline = world.payments.offline = world.debts.offline =
          true;
      await open(tester);
      expect(find.text(_offline), findsOneWidget);
      expect(saying('Dû par ce tiers (à confirmer)'), findsOneWidget);
      expect(total(tester, 'in', 'USD'), '180,00 \$');
      expect(
        within('party-doc-f1', 'Reste : 100,00 \$ (à confirmer)'),
        findsOneWidget,
      );
      // « En attente » dirait qu'aucun paiement n'est arrivé.
      expect(within('party-doc-f1', 'En attente'), findsNothing);
      expect(within('debt-d1', 'Reste à confirmer'), findsOneWidget);
      expect(find.text('Aucune facture pro forma ni devis.'), findsNothing);
    });

    for (final what in ['documents', 'payments', 'debts']) {
      testWidgets('une seule lecture du cache ($what) : total à confirmer', (
        tester,
      ) async {
        switch (what) {
          case 'documents':
            world.documents.offline = true;
          case 'payments':
            world.payments.offline = true;
          default:
            world.debts.offline = true;
        }
        await open(tester);
        expect(find.text(_offline), findsOneWidget);
        expect(saying('Dû par ce tiers (à confirmer)'), findsOneWidget);
      });
    }

    testWidgets('hors ligne et rien reçu : jamais « aucun » ni « rien »', (
      tester,
    ) async {
      await db.doc('$root/documents/f1').delete();
      await db.doc('$root/books/b1/debts/d1').delete();
      world.documents.offline = world.payments.offline = world.debts.offline =
          true;
      await open(tester);
      expect(saying('Aucune facture'), findsNothing);
      expect(saying('Aucune dette'), findsNothing);
      expect(find.text('Rien de dû.'), findsNothing);
      expect(find.text('Montants dus à confirmer.'), findsOneWidget);
    });

    testWidgets('paiements illisibles pour le moment : reste inconnu, aucun '
        'total, puis réessayer', (tester) async {
      world.payments.failing = true;
      await open(tester);
      expect(within('party-doc-f1', 'Reste :'), findsNothing);
      expect(within('party-doc-f1', 'Paiements non chargés'), findsOneWidget);
      expect(total(tester, 'in', 'USD'), isNull);
      expect(saying('Totaux non calculés'), findsOneWidget);
      world.payments.failing = false;
      await tapKey(tester, 'party-retry-docs');
      expect(total(tester, 'in', 'USD'), '180,00 \$');
    });

    testWidgets('actualisation refusée : les anciens montants ne restent pas', (
      tester,
    ) async {
      await open(tester);
      expect(total(tester, 'in', 'USD'), '180,00 \$');
      world.documents.failing = world.debts.failing = true;
      await tapKey(tester, 'party-refresh');
      expect(k('party-doc-f1'), findsNothing);
      expect(k('debt-d1'), findsNothing);
      expect(total(tester, 'in', 'USD'), isNull);
      expect(find.text('Impossible de charger les documents.'), findsOneWidget);
      world.documents.failing = world.debts.failing = false;
      await tapKey(tester, 'party-retry-docs');
      await tapKey(tester, 'party-retry-debts');
      expect(total(tester, 'in', 'USD'), '180,00 \$');
    });

    testWidgets('pendant l\'actualisation : montants à confirmer', (
      tester,
    ) async {
      await open(tester);
      final hold = world.debts.holding = Completer<void>();
      await tapKey(tester, 'party-refresh');
      expect(saying('Dû par ce tiers (à confirmer)'), findsOneWidget);
      expect(within('debt-d1', 'Reste à confirmer'), findsOneWidget);
      hold.complete();
      await settle(tester);
      expect(saying('à confirmer'), findsNothing);
    });

    testWidgets('document ou dette illisible : dit, total à confirmer', (
      tester,
    ) async {
      await db.doc('$root/documents/x').set({'clientId': 'c1'});
      await open(tester);
      expect(saying('1 document illisible'), findsOneWidget);
      expect(saying('Dû par ce tiers (à confirmer)'), findsOneWidget);
      await db.doc('$root/documents/x').delete();
      await db.doc('$root/books/b1/debts/x').set({'clientId': 'c1'});
      await tapKey(tester, 'party-refresh');
      expect(saying('1 document illisible'), findsNothing);
      expect(saying('1 dette illisible'), findsOneWidget);
      expect(saying('Dû par ce tiers (à confirmer)'), findsOneWidget);
    });

    testWidgets('livre illisible : dit, total à confirmer', (tester) async {
      me.value = member(Role.directeur);
      await db.doc('$root/books/b3').set({'name': 3});
      await open(tester);
      expect(saying('Un livre est illisible'), findsOneWidget);
      expect(saying('Dû par ce tiers (à confirmer)'), findsOneWidget);
    });

    for (final (what, op) in [
      ('de devise', repayment('o1', 3000, currency: Currency.cdf)),
      ('de sens', repayment('o1', 3000, kind: OpKind.sortie)),
    ]) {
      testWidgets('remboursement qui a changé $what : total à confirmer', (
        tester,
      ) async {
        await world.putPaid('d1', op);
        await open(tester);
        expect(within('debt-d1', 'a changé $what'), findsOneWidget);
        expect(saying('Dû par ce tiers (à confirmer)'), findsOneWidget);
      });
    }

    testWidgets(
      'heure de lecture : la plus ancienne des deux ; absente si rien '
      "n'est lu",
      (tester) async {
        clock = DateTime(2026, 12, 22, 9, 5);
        await open(tester);
        expect(find.text('Lu à 09:05'), findsOneWidget);
        // Seuls les documents sont relus.
        clock = DateTime(2026, 12, 22, 9, 30);
        await tapKey(tester, 'party-doc-f1');
        await settle(tester);
        expect(find.text('Lu à 09:05'), findsOneWidget);
        await tapKey(tester, 'party-refresh');
        expect(find.text('Lu à 09:30'), findsOneWidget);
        world.documents.failing = world.debts.failing = true;
        await tapKey(tester, 'party-refresh');
        expect(saying('Lu à'), findsNothing);
      },
    );

    testWidgets('paiement dans une autre devise : à vérifier, total à '
        'confirmer', (tester) async {
      await putPay(pay(docId: 'f1', creditCurrency: Currency.cdf));
      await open(tester);
      expect(within('party-doc-f1', 'À vérifier'), findsOneWidget);
      expect(within('party-doc-f1', 'En retard'), findsNothing);
      expect(saying('Dû par ce tiers (à confirmer)'), findsOneWidget);
    });
  });

  testWidgets('100 documents atteints : dit, et aucun total ; à 99, le total', (
    tester,
  ) async {
    for (var i = 0; i < 99; i++) {
      await putDoc(doc(id: 'f$i', number: '$i/X/2026'));
    }
    await open(tester);
    expect(find.text(_limit), findsNothing);
    expect(total(tester, 'in', 'USD'), '9 900,00 \$');
    await putDoc(doc(id: 'f99'));
    await world.put(debt(clientId: 'c1'));
    await tapKey(tester, 'party-refresh');
    expect(find.text(_limit), findsOneWidget);
    expect(total(tester, 'in', 'USD'), isNull);
    expect(saying('Dû par'), findsNothing);
  });

  testWidgets('au retour d\'une facture ou d\'une dette, les montants sont '
      'relus', (tester) async {
    await putDoc(doc(id: 'f1'));
    await world.put(debt(clientId: 'c1'));
    await open(tester);
    whileOpen = () => putPay(pay(docId: 'f1', amountCents: 4000));
    await tapKey(tester, 'party-doc-f1');
    await settle(tester);
    expect(opened, ['f1']);
    expect(total(tester, 'in', 'USD'), '140,00 \$');
    await tapKey(tester, 'debt-d1');
    await settle(tester);
    expect(find.text('Étoile ONG'), findsNothing);
    await tester.runAsync(() => world.putPaid('d1', repayment('o1', 3000)));
    await settle(tester);
    await tester.tap(find.byType(BackButton).last);
    await settle(tester);
    await settle(tester);
    expect(total(tester, 'in', 'USD'), '110,00 \$');
  });

  testWidgets('400 px de large, texte à 160 %', (tester) async {
    await putDoc(doc(id: 'f1', number: '0146/DR-RTC-MALI/2026'));
    await putPay(
      pay(docId: 'f1', amountCents: 999999999, creditCents: 999999999),
    );
    await putDoc(
      doc(id: 'f2', lines: [line(100, 99999999999)], dueMs: day(2026, 12, 16)),
    );
    await putDoc(doc(id: 'pf', type: DocType.proforma));
    await world.put(
      debt(clientId: 'c1', amountCents: 99999999999, dueMs: day(2026, 12, 2)),
    );
    world.debts.offline = true;
    await open(
      tester,
      scale: 1.6,
      client: Client(
        id: 'c1',
        name: 'Association fictive ' * 6,
        address: 'Avenue très longue ' * 12,
        phone: '+243 812 000 000',
      ),
    );
    await expectUsable(tester, [
      'party-refresh',
      'party-doc-f1',
      'party-doc-f2',
      'party-doc-pf',
      'debt-d1',
    ]);
  });
}
