import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/book_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/data/payment_repository.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/data/rate_repository.dart';
import 'package:livre_de_caisse/data/verification_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/exchange_rate.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/receipt.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/domain/verification.dart';
import 'package:livre_de_caisse/ui/payments_section.dart';

import '../domain/doc_fixtures.dart';
import '../domain/payment_fixtures.dart';
import '../domain/receipt_fixtures.dart';
import '../helpers/gated_firestore.dart';
import '../helpers/receipt_screens.dart' show ReceiptRepos, typed;

const _ws = 'w1';
const _root = 'workspaces/$_ws';
final _now = DateTime(2026, 12, 22, 12);

Member _m(
  Role role, {
  List<String> books = const ['b1'],
  DateTime? from,
  DateTime? until,
}) => Member(
  uid: role.name,
  displayName: 'Awa',
  email: 'awa@radio.cd',
  role: role,
  bookIds: role == Role.directeur ? const [] : books,
  interimFrom: from,
  interimUntil: until,
);

final _dir = _m(Role.directeur);
final _fin = _m(Role.chargeFinances);
final _cai = _m(Role.caissier);
final _interim = _m(
  Role.caissierInterim,
  from: DateTime.utc(2026, 12, 1),
  until: DateTime.utc(2027, 1, 30),
);
final _interimOver = _m(
  Role.caissierInterim,
  from: DateTime.utc(2026, 11, 1),
  until: DateTime.utc(2026, 11, 30),
);

Book _book(String id, String name) => Book(
  id: id,
  name: name,
  type: BookType.caisseEspeces,
  color: 0xFF1565C0,
  archived: false,
  openingUsdCents: 100000,
  openingCdfCents: 0,
  balanceUsdCents: 100000,
  balanceCdfCents: 0,
  createdAt: DateTime.utc(2026, 1, 1),
);

/// Compte les abonnements aux livres.
class _Books extends BookRepository {
  _Books(super.db, super.audit);

  int asked = 0;

  /// Vrai : réponses du cache, comme hors ligne.
  bool offline = false;

  /// Vrai : la lecture échoue.
  bool failing = false;

  @override
  Stream<Loaded<List<Book>>> watchBooksLoaded(String ws, Member me) {
    asked++;
    if (failing) return Stream.error(StateError('refusé'));
    return super
        .watchBooksLoaded(ws, me)
        .map((l) => offline ? Loaded(l.value, fromCache: true) : l);
  }
}

/// Taux du jour gardé par l'appareil.
class _Rates extends RateRepository {
  _Rates(super.db, super.audit);

  @override
  Stream<Loaded<ExchangeRate?>> watchCurrentLoaded(String ws) => Stream.value(
    Loaded(
      ExchangeRate(
        id: 'r',
        rateX100: 284550,
        at: DateTime.utc(2026, 12, 20),
        setByName: 'Dir',
        note: '',
      ),
      fromCache: true,
    ),
  );
}

String _plain(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');

void main() {
  late GatedFirestore db;
  late _Books books;
  late RateRepository rates;
  late Outbox box;
  late PaymentRepository payments;
  late ValueNotifier<Document> invoice;
  late ValueNotifier<Member> me;
  late ValueNotifier<bool> confirmed;
  late int unreadable;
  late ReceiptRepos repos;
  late List<String> opened;

  setUp(() async {
    db = GatedFirestore();
    final audit = AuditLog(db);
    final pending = PendingWrites();
    books = _Books(db, audit);
    rates = _Rates(db, audit);
    SharedPreferences.setMockInitialValues({});
    box = Outbox(await SharedPreferences.getInstance());
    payments = PaymentRepository(
      db,
      pending,
      operations: OperationRepository(db, audit, pending: pending, outbox: box),
      verifications: VerificationRepository(db, audit, pending),
      now: () => _now,
    );
    // Facture de 180,00 $.
    invoice = ValueNotifier(doc(lines: [line(100, 18000)]));
    me = ValueNotifier(_dir);
    confirmed = ValueNotifier(true);
    unreadable = 0;
    repos = ReceiptRepos(db, outbox: box);
    opened = [];
    for (final b in [_book('b1', 'Caisse principale'), _book('b2', 'Studio')]) {
      await db
          .doc('$_root/books/${b.id}')
          .set(b.toCreateMap(lastAuditId: 'a0'));
    }
  });

  Future<void> put(Payment p) =>
      db.doc('$_root/payments/${p.id}').set(p.toMap());

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> pump(
    WidgetTester tester, {
    Size size = const Size(400, 2400),
    double scale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final list = payments.watchForDocs(_ws, ['d1']);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        key: UniqueKey(),
        home: Scaffold(
          body: StreamBuilder(
            stream: list,
            builder: (_, snap) => ListenableBuilder(
              listenable: Listenable.merge([invoice, me, confirmed]),
              builder: (_, _) => ListView(
                children: [
                  PaymentsSection(
                    invoice: invoice.value,
                    payments: snap.data?.value ?? const [],
                    confirmed: snap.hasData && confirmed.value,
                    unreadable: unreadable,
                    me: me.value,
                    workspaceId: _ws,
                    repository: payments,
                    books: books,
                    rates: rates,
                    receipts: repos.receipts,
                    onOpenReceipt: opened.add,
                    now: () => _now,
                  ),
                  // De quoi faire sortir la section de l'écran.
                  const SizedBox(height: 4000),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  Finder k(String key) => find.byKey(Key(key));

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.ensureVisible(k(key));
    await tester.pumpAndSettle();
    await tester.tap(k(key));
    await tester.pumpAndSettle();
  }

  /// Textes affichés sous [key], espaces ordinaires.
  List<String> texts(WidgetTester tester, String key) => [
    for (final t in tester.widgetList<Text>(
      find.descendant(of: k(key), matching: find.byType(Text), matchRoot: true),
    ))
      _plain(t.data ?? ''),
  ];

  bool enabled(WidgetTester tester, String key) =>
      tester.widget<ButtonStyleButton>(k(key)).onPressed != null;

  Finder saying(String part) => find.byWidgetPredicate(
    (w) => w is Text && _plain(w.data ?? '').contains(part),
  );

  Future<Payment> stored(String id) async =>
      Payment.fromMap(id, (await db.doc('$_root/payments/$id').get()).data()!);

  Future<int> balance() async =>
      (await db.doc('$_root/books/b1').get()).data()!['balanceUsdCents'] as int;

  Future<int> operations() async =>
      (await db.collection('$_root/books/b1/operations').get()).size;

  Future<void> cancelWith(WidgetTester tester, String id, String reason) async {
    await tapKey(tester, 'payment-cancel-$id');
    await tester.enterText(k('payment-cancel-reason'), reason);
    await tapKey(tester, 'payment-cancel-yes');
    await settle(tester);
  }

  group('lignes', () {
    testWidgets('date, montant, mode, payeur, livre, encaisseur', (
      tester,
    ) async {
      await put(
        pay(
          amountCents: 8000,
          payer: 'ONG Lumière',
          method: PaymentMethod.mobileMoney,
          createdByName: 'Marie',
          createdAsInterim: true,
        ),
      );
      await pump(tester);
      expect(texts(tester, 'payment-p1'), [
        '15/12/2026 — 80,00 \$',
        'Mobile money · Caisse principale',
        'Payeur : ONG Lumière',
        'Encaissé par Marie (intérim)',
        'Émettre un reçu',
        'Annuler le paiement',
      ]);
      expect(texts(tester, 'payments-remaining'), [
        'Reste à payer : 100,00 \$',
      ]);
    });

    testWidgets('autre devise : le montant retiré de la facture est écrit', (
      tester,
    ) async {
      await put(pay(currency: Currency.cdf, amountCents: 28455000, payer: ''));
      await pump(tester);
      final row = texts(tester, 'payment-p1');
      expect(row.first, '15/12/2026 — 284 550 FC');
      expect(row[1], 'Retiré de la facture : 100,00 \$');
      expect(row.where((t) => t.startsWith('Payeur')), isEmpty);
    });

    group('écart avec le taux du jour', () {
      // 1 000 FC reçus, 180,00 $ retirés de la facture.
      Payment odd({bool cancelled = false}) => pay(
        currency: Currency.cdf,
        amountCents: 100000,
        creditCents: 18000,
        cancelled: cancelled,
      );
      const shown =
          'Écart de taux : 99,8 % (1 \$ = 5,56 FC au lieu de 2 845,50 FC)';

      for (final member in [_dir, _fin, _cai, _interimOver]) {
        testWidgets('dit à tous, intérim fini compris : ${member.role.name}', (
          tester,
        ) async {
          me.value = member;
          await put(odd());
          await pump(tester);
          expect(texts(tester, 'payment-gap-p1'), [shown]);
        });
      }

      testWidgets('rien au taux du jour, à l\'arrondi près, ou annulé', (
        tester,
      ) async {
        await put(pay(currency: Currency.cdf, amountCents: 28455000));
        await put(pay(id: 'p2', currency: Currency.cdf, amountCents: 4000));
        await put(pay(id: 'p3'));
        await pump(tester);
        expect(saying('Écart de taux'), findsNothing);
        await put(odd(cancelled: true));
        await settle(tester);
        expect(saying('Annulé le'), findsOneWidget);
        expect(saying('Écart de taux'), findsNothing);
      });

      testWidgets('320 px, texte à 200 % : rien ne déborde', (tester) async {
        await put(odd());
        await pump(tester, size: const Size(320, 1600), scale: 2);
        expect(k('payment-gap-p1'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets('annulé : barré, avec qui, quand et pourquoi', (tester) async {
      await put(
        pay(
          cancelled: true,
          cancelledByName: 'Jean',
          cancelledAsInterim: true,
          cancelReason: 'erreur de saisie',
          cancelledAtMs: day(2026, 12, 1),
          cancelStampedAt: DateTime.utc(2026, 12, 22, 10),
        ),
      );
      await pump(tester);
      final row = texts(tester, 'payment-p1');
      expect(
        row,
        contains('Annulé le 22/12/2026 par Jean (intérim) : erreur de saisie'),
      );
      final amount = tester.widget<Text>(
        find.descendant(of: k('payment-p1'), matching: saying('50,00')),
      );
      expect(amount.style!.decoration, TextDecoration.lineThrough);
      expect(k('payment-cancel-p1'), findsNothing);
      expect(texts(tester, 'payments-remaining'), [
        'Reste à payer : 180,00 \$',
      ]);
    });

    testWidgets(
      'annulé, pas encore envoyé : la date est celle de l\'appareil',
      (tester) async {
        final p = pay(cancelled: true, cancelledAtMs: day(2026, 12, 20));
        await db.doc('$_root/payments/p1').set({
          ...p.toMap(),
          'cancelStampedAt': null,
        });
        await pump(tester);
        expect(
          texts(tester, 'payment-p1'),
          contains(
            'Annulé le 20/12/2026 (date de cet appareil, pas encore confirmée '
            'par le serveur) par Chargé : Erreur de saisie',
          ),
        );
      },
    );

    testWidgets('du plus ancien au plus récent, puis le reste', (tester) async {
      await put(pay(id: 'p2', amountCents: 3000, dateMs: day(2026, 12, 18)));
      await put(pay(id: 'p1', amountCents: 2000, dateMs: day(2026, 12, 16)));
      await put(pay(id: 'p3', dateMs: day(2026, 12, 17), cancelled: true));
      await pump(tester);
      final ys = [
        for (final key in [
          'payment-p1',
          'payment-p3',
          'payment-p2',
          'payments-remaining',
        ])
          tester.getTopLeft(k(key)).dy,
      ];
      expect(ys, [...ys]..sort());
      expect(texts(tester, 'payments-remaining'), [
        'Reste à payer : 130,00 \$',
      ]);
    });

    testWidgets('livre fermé au lecteur : « Autre livre », sans son nom', (
      tester,
    ) async {
      me.value = _cai;
      await put(pay(bookId: 'b2'));
      await pump(tester);
      expect(texts(tester, 'payment-p1'), contains('Espèces · Autre livre'));
      expect(find.textContaining('Studio'), findsNothing);
      expect(k('payment-cancel-p1'), findsNothing);
    });

    testWidgets('livre retiré pendant l\'affichage : son nom disparaît', (
      tester,
    ) async {
      me.value = _cai;
      await put(pay());
      await pump(tester);
      expect(find.textContaining('Caisse principale'), findsOneWidget);
      me.value = _m(Role.caissier, books: const []);
      await settle(tester);
      expect(find.textContaining('Caisse principale'), findsNothing);
      expect(texts(tester, 'payment-p1'), contains('Espèces · Autre livre'));
      expect(k('payment-cancel-p1'), findsNothing);
    });

    testWidgets('livre ouvert pendant l\'affichage : nom et bouton arrivent', (
      tester,
    ) async {
      me.value = _cai;
      await put(pay(bookId: 'b2'));
      await pump(tester);
      me.value = _m(Role.caissier, books: const ['b1', 'b2']);
      await settle(tester);
      expect(texts(tester, 'payment-p1'), contains('Espèces · Studio'));
      expect(enabled(tester, 'payment-cancel-p1'), isTrue);
    });

    testWidgets('un seul abonnement aux livres', (tester) async {
      await put(pay());
      await pump(tester);
      await put(pay(id: 'p2'));
      await settle(tester);
      expect(books.asked, 1);
    });

    testWidgets('livres illisibles : on dit quoi faire, puis plus rien quand '
        'ils arrivent', (tester) async {
      const message =
          "Les livres n'ont pas pu être chargés : rouvrez la facture.";
      books.failing = true;
      await put(pay());
      await pump(tester);
      expect(find.text(message), findsOneWidget);
      expect(enabled(tester, 'payment-cancel-p1'), isFalse);
      books.failing = false;
      await pump(tester);
      expect(find.text(message), findsNothing);
      expect(enabled(tester, 'payment-cancel-p1'), isTrue);
      // Le livre d'un autre n'est jamais lu : rien à charger ici.
      books.failing = true;
      me.value = _cai;
      await put(pay(bookId: 'b9'));
      await pump(tester);
      expect(find.text(message), findsNothing);
    });

    testWidgets('aucun paiement : on le dit, seulement si c\'est confirmé', (
      tester,
    ) async {
      await pump(tester);
      expect(find.text('Aucun paiement enregistré.'), findsOneWidget);
      confirmed.value = false;
      await tester.pumpAndSettle();
      expect(find.text('Aucun paiement enregistré.'), findsNothing);
      expect(k('payments-remaining'), findsNothing);
      expect(k('payments-unconfirmed'), findsOneWidget);
    });
  });

  group('encaisser', () {
    for (final (name, member, visible) in [
      ('Directeur', _dir, true),
      ('Chargé', _fin, true),
      ('Caissier', _cai, true),
      ('intérim en période', _interim, true),
      ('intérim hors période', _interimOver, false),
    ]) {
      testWidgets('$name : boutons ${visible ? 'visibles' : 'absents'}', (
        tester,
      ) async {
        me.value = member;
        await put(pay());
        await pump(tester);
        final found = visible ? findsOneWidget : findsNothing;
        expect(k('payment-add'), found);
        expect(k('payment-cancel-p1'), found);
      });
    }

    testWidgets(
      'absent d\'une facture annulée, d\'une pro forma, d\'un devis',
      (tester) async {
        await put(pay());
        for (final d in [
          doc(status: DocStatus.cancelled),
          doc(type: DocType.proforma),
          doc(type: DocType.quote),
        ]) {
          invoice.value = d;
          await pump(tester);
          expect(k('payment-add'), findsNothing, reason: '${d.type}');
        }
      },
    );

    testWidgets('ouvre la feuille avec le reste ; payée : « un autre »', (
      tester,
    ) async {
      await put(pay(amountCents: 8000));
      await pump(tester);
      expect(find.text('Encaisser'), findsOneWidget);
      await tapKey(tester, 'payment-add');
      expect(texts(tester, 'pay-remaining'), ['Reste à payer : 100,00 \$']);
      await tapKey(tester, 'pay-cancel');
      await put(pay(id: 'p2', amountCents: 10000));
      await settle(tester);
      expect(find.text('Encaisser un autre paiement'), findsOneWidget);
      expect(enabled(tester, 'payment-add'), isTrue);
    });

    testWidgets('paiement illisible : on le dit, sans promettre que la '
        'connexion y changera quelque chose', (tester) async {
      confirmed.value = false;
      unreadable = 1;
      await put(pay(amountCents: 20000));
      await pump(tester);
      expect(texts(tester, 'payments-unconfirmed'), [
        'Un paiement de cette facture est illisible : il n\'est pas compté ici. '
            "L'excédent ne pourra pas être accepté tant qu'il reste illisible.",
      ]);
      expect(enabled(tester, 'excess-accept'), isFalse);
      unreadable = 2;
      me.value = _cai;
      await pump(tester);
      expect(texts(tester, 'payments-unconfirmed'), [
        '2 paiements de cette facture sont illisibles : ils ne sont pas comptés '
            'ici.',
      ]);
    });

    testWidgets('paiements non confirmés : possible, reste provisoire', (
      tester,
    ) async {
      confirmed.value = false;
      await put(pay());
      await pump(tester);
      expect(enabled(tester, 'payment-add'), isTrue);
      expect(k('payments-unconfirmed'), findsOneWidget);
      expect(texts(tester, 'payments-remaining'), [
        'Reste à payer : 130,00 \$ (provisoire)',
      ]);
      confirmed.value = true;
      await tester.pumpAndSettle();
      expect(enabled(tester, 'payment-add'), isTrue);
      expect(k('payments-unconfirmed'), findsNothing);
    });

    testWidgets(
      'hors ligne : le paiement est saisi, mis en file, puis envoyé',
      (tester) async {
        me.value = _cai;
        books.offline = true;
        confirmed.value = false;
        final gate = db.gate = Completer<void>();
        await pump(tester);
        expect(find.text('Encaisser'), findsOneWidget);
        await tapKey(tester, 'payment-add');
        expect(k('pay-unconfirmed'), findsOneWidget);
        await tester.enterText(
          find.descendant(
            of: k('pay-amount'),
            matching: find.byType(EditableText),
          ),
          '80',
        );
        await tapKey(tester, 'pay-save');
        await settle(tester);
        expect(saying('Paiement de 80,00 \$ enregistré'), findsOneWidget);
        expect(_plain(box.pending.single.label), contains('80,00 \$'));
        expect(await operations(), 0);
        gate.complete();
        await settle(tester);
        expect(box.pending, isEmpty);
        expect(await operations(), 1);
        expect(await balance(), 100000 + 8000);
        expect(texts(tester, 'payments-remaining').single, contains('100,00'));
      },
    );

    testWidgets('paiements confirmés pendant la saisie : la feuille suit', (
      tester,
    ) async {
      confirmed.value = false;
      await pump(tester);
      // Un double appui n'ouvre qu'une feuille, qui suit quand même.
      final add = tester.widget<ButtonStyleButton>(k('payment-add'));
      add.onPressed!();
      add.onPressed!();
      await tester.pumpAndSettle();
      expect(texts(tester, 'pay-remaining'), ['Reste à payer : 180,00 \$']);
      expect(k('pay-unconfirmed'), findsOneWidget);
      await put(pay(amountCents: 8000));
      confirmed.value = true;
      await settle(tester);
      expect(k('pay-unconfirmed'), findsNothing);
      expect(texts(tester, 'pay-remaining'), ['Reste à payer : 100,00 \$']);
      // Ensuite, comme une feuille ouverte sur des paiements confirmés.
      confirmed.value = false;
      await tester.pumpAndSettle();
      expect(k('pay-unconfirmed'), findsNothing);
      await tapKey(tester, 'pay-cancel');
    });

    testWidgets(
      'devise de la facture changée avant la confirmation : la feuille '
      'reste non confirmée',
      (tester) async {
        confirmed.value = false;
        await pump(tester);
        await tapKey(tester, 'payment-add');
        invoice.value = doc(
          lines: [line(100, 50000000)],
          currency: Currency.cdf,
        );
        await tester.pumpAndSettle();
        confirmed.value = true;
        await settle(tester);
        expect(k('pay-unconfirmed'), findsOneWidget);
        expect(texts(tester, 'pay-remaining'), ['Reste à payer : 180,00 \$']);
        expect(
          tester
              .widget<EditableText>(
                find.descendant(
                  of: k('pay-amount'),
                  matching: find.byType(EditableText),
                ),
              )
              .controller
              .text,
          '',
        );
        // Rouverte, la feuille est dans la nouvelle devise.
        await tapKey(tester, 'pay-cancel');
        await tapKey(tester, 'payment-add');
        expect(k('pay-unconfirmed'), findsNothing);
        expect(texts(tester, 'pay-remaining'), ['Reste à payer : 500 000 FC']);
      },
    );
  });

  group('annuler', () {
    const warned = 'Le Directeur et le Chargé des finances en seront avertis.';

    testWidgets('le Caissier : texte, motif obligatoire, contre-écriture', (
      tester,
    ) async {
      me.value = _cai;
      await put(pay(amountCents: 18000));
      await pump(tester);
      await tapKey(tester, 'payment-cancel-p1');
      expect(
        saying(
          '180,00 \$ sortiront du livre « Caisse principale » aujourd\'hui. '
          'Le paiement reste visible, marqué annulé.',
        ),
        findsOneWidget,
      );
      expect(saying(warned), findsOneWidget);
      for (final blank in ['', '  ', '\u00a0 \u00a0']) {
        await tester.enterText(k('payment-cancel-reason'), blank);
        await tapKey(tester, 'payment-cancel-yes');
        expect(find.text('Indiquez le motif.'), findsOneWidget);
      }
      expect((await stored('p1')).isActive, isTrue);
      await tester.enterText(k('payment-cancel-reason'), ' erreur ');
      await tapKey(tester, 'payment-cancel-yes');
      await settle(tester);
      final p = await stored('p1');
      expect((p.isActive, p.cancelReason), (false, 'erreur'));
      expect(p.cancelledByUid, _cai.uid);
      expect(await balance(), 100000 - 18000);
      expect(k('payment-cancel-p1'), findsNothing);
      expect(saying('Paiement de 180,00 \$ annulé'), findsOneWidget);
    });

    testWidgets('lecteur d\'écran : chaque bouton dit son paiement', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await put(pay(amountCents: 8000));
      await put(pay(id: 'p2', dateMs: day(2026, 12, 18)));
      await pump(tester);
      for (final (key, label) in [
        ('p1', 'Annuler le paiement de 80,00 \$ du 15/12/2026'),
        ('p2', 'Annuler le paiement de 50,00 \$ du 18/12/2026'),
      ]) {
        final node = tester.getSemantics(k('payment-cancel-$key'));
        expect(_plain(node.label), label);
      }
      handle.dispose();
    });

    testWidgets('lecteur d\'écran : même jour, même montant, le rang en plus', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await put(pay(createdAt: day(2026, 12, 15)));
      await put(
        pay(id: 'p2', createdAt: day(2026, 12, 15) + 1, cancelled: true),
      );
      await put(pay(id: 'p3', createdAt: day(2026, 12, 15) + 2));
      await pump(tester);
      for (final (key, rank) in [('p1', 1), ('p3', 3)]) {
        final node = tester.getSemantics(k('payment-cancel-$key'));
        expect(
          _plain(node.label),
          'Annuler le paiement de 50,00 \$ du 15/12/2026, paiement $rank sur 3',
        );
      }
      handle.dispose();
    });

    testWidgets('motif de plus de 200 caractères : refusé, dit', (
      tester,
    ) async {
      await put(pay());
      await pump(tester);
      await tapKey(tester, 'payment-cancel-p1');
      // Un collage peut dépasser la limite du champ (saisie en composition).
      tester.widget<TextField>(k('payment-cancel-reason')).controller!.text =
          'x' * 201;
      await tapKey(tester, 'payment-cancel-yes');
      expect(find.text('Au plus 200 caractères.'), findsOneWidget);
      expect((await stored('p1')).isActive, isTrue);
      expect(await operations(), 0);
      await tester.enterText(k('payment-cancel-reason'), 'x' * 200);
      await tapKey(tester, 'payment-cancel-yes');
      await settle(tester);
      expect((await stored('p1')).cancelReason, 'x' * 200);
    });

    testWidgets('l\'intérimaire est prévenu aussi, pas le Directeur', (
      tester,
    ) async {
      await put(pay());
      for (final (member, found) in [
        (_interim, findsOneWidget),
        (_fin, findsNothing),
        (_dir, findsNothing),
      ]) {
        me.value = member;
        await pump(tester);
        await tapKey(tester, 'payment-cancel-p1');
        expect(saying(warned), found, reason: member.role.name);
      }
    });

    testWidgets('« Garder le paiement » n\'écrit rien', (tester) async {
      await put(pay());
      await pump(tester);
      await tapKey(tester, 'payment-cancel-p1');
      await tester.enterText(k('payment-cancel-reason'), 'x');
      await tapKey(tester, 'payment-cancel-no');
      expect((await stored('p1')).isActive, isTrue);
      expect(await operations(), 0);
    });

    testWidgets('livre archivé : dit quoi faire, sans rien écrire', (
      tester,
    ) async {
      await db.doc('$_root/books/b1').update({'archived': true});
      await put(pay());
      await pump(tester);
      await tapKey(tester, 'payment-cancel-p1');
      expect(k('payment-cancel-reason'), findsNothing);
      expect(
        saying('le Directeur doit le désarchiver avant d\'annuler ce paiement'),
        findsOneWidget,
      );
      expect((await stored('p1')).isActive, isTrue);
      expect(await operations(), 0);
    });

    testWidgets('livre archivé ou droit perdu pendant la question', (
      tester,
    ) async {
      me.value = _cai;
      await put(pay());
      await pump(tester);
      await tapKey(tester, 'payment-cancel-p1');
      await db.doc('$_root/books/b1').update({'archived': true});
      await settle(tester);
      await tester.enterText(k('payment-cancel-reason'), 'x');
      await tapKey(tester, 'payment-cancel-yes');
      await settle(tester);
      expect(saying('désarchiver'), findsOneWidget);
      await tester.tap(find.text('Fermer'));
      await tester.pumpAndSettle();

      await db.doc('$_root/books/b1').update({'archived': false});
      await settle(tester);
      await tapKey(tester, 'payment-cancel-p1');
      me.value = _m(Role.caissier, books: const []);
      await settle(tester);
      await tester.enterText(k('payment-cancel-reason'), 'x');
      await tapKey(tester, 'payment-cancel-yes');
      await settle(tester);
      expect(saying('vous n\'avez pas accès au livre'), findsOneWidget);
      expect((await stored('p1')).isActive, isTrue);
      expect(await operations(), 0);
    });

    testWidgets('annulé ailleurs pendant la question : refusé, dit', (
      tester,
    ) async {
      await put(pay());
      await pump(tester);
      await tapKey(tester, 'payment-cancel-p1');
      await put(pay(cancelled: true));
      await settle(tester);
      await tester.enterText(k('payment-cancel-reason'), 'x');
      await tapKey(tester, 'payment-cancel-yes');
      await settle(tester);
      expect(saying('ce paiement est déjà annulé'), findsOneWidget);
      expect(await operations(), 0);
    });

    testWidgets('pendant l\'envoi : bouton désactivé, et on le dit', (
      tester,
    ) async {
      final gate = db.gate = Completer<void>();
      await put(pay());
      await pump(tester);
      await cancelWith(tester, 'p1', 'x');
      expect(enabled(tester, 'payment-cancel-p1'), isFalse);
      expect(
        saying('Hors ligne, elle partira au retour du réseau'),
        findsOneWidget,
      );
      gate.complete();
      await settle(tester);
      expect((await stored('p1')).isActive, isFalse);
      expect(k('payment-cancel-p1'), findsNothing);
      expect(saying('Hors ligne, elle partira'), findsNothing);
    });

    testWidgets(
      'fiche rouverte pendant l\'envoi : le second essai est refusé',
      (tester) async {
        final gate = db.gate = Completer<void>();
        await put(pay());
        await pump(tester);
        await cancelWith(tester, 'p1', 'x');
        await pump(tester);
        await cancelWith(tester, 'p1', 'y');
        expect(
          saying('annulation de ce paiement est déjà en cours d\'envoi'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        gate.complete();
        await settle(tester);
        expect((await stored('p1')).cancelReason, 'x');
        expect(await operations(), 1);
      },
    );

    testWidgets('refus du serveur : dit, et le bouton revient', (tester) async {
      final gate = db.gate = Completer<void>();
      await put(pay());
      await pump(tester);
      await cancelWith(tester, 'p1', 'x');
      gate.completeError(
        FirebaseException(plugin: 'firestore', code: 'permission-denied'),
      );
      await settle(tester);
      expect(saying('Vérifiez aussi la date et l\'heure'), findsOneWidget);
      expect(enabled(tester, 'payment-cancel-p1'), isTrue);
    });

    testWidgets('section sortie de l\'écran pendant la question : rien n\'est '
        'perdu', (tester) async {
      await put(pay());
      await pump(tester, size: const Size(400, 800));
      await tapKey(tester, 'payment-cancel-p1');
      await tester.enterText(k('payment-cancel-reason'), 'x');
      tester
          .state<ScrollableState>(
            find.byType(Scrollable, skipOffstage: false).first,
          )
          .position
          .jumpTo(3000);
      await tester.pumpAndSettle();
      await tester.tap(k('payment-cancel-yes'));
      await settle(tester);
      expect((await stored('p1')).isActive, isFalse);
    });

    testWidgets('facture annulée avec un paiement : il s\'annule encore', (
      tester,
    ) async {
      invoice.value = doc(status: DocStatus.cancelled);
      await put(pay());
      await pump(tester);
      expect(k('payments-remaining'), findsNothing);
      await cancelWith(tester, 'p1', 'x');
      expect((await stored('p1')).isActive, isFalse);
    });
  });

  group('excédent', () {
    /// 200,00 $ reçus sur 180,00 $. Le plus récent n'est pas le dernier saisi
    /// et un paiement d'une autre devise de facture est plus récent encore.
    Future<void> overpaid() async {
      await put(pay(id: 'p2', amountCents: 8000, dateMs: day(2026, 12, 20)));
      await put(
        pay(
          id: 'p1',
          amountCents: 12000,
          dateMs: day(2026, 12, 16),
          createdAt: day(2026, 12, 21),
        ),
      );
      await put(
        pay(id: 'p3', creditCurrency: Currency.cdf, dateMs: day(2026, 12, 21)),
      );
      await put(pay(id: 'p4', cancelled: true, dateMs: day(2026, 12, 22)));
    }

    for (final (member, visible) in [
      (_dir, true),
      (_fin, true),
      (_cai, false),
      (_interim, false),
    ]) {
      testWidgets('${member.role.name} : bouton ${visible ? 'vu' : 'absent'}', (
        tester,
      ) async {
        me.value = member;
        await overpaid();
        await pump(tester);
        expect(k('excess-accept'), visible ? findsOneWidget : findsNothing);
      });
    }

    testWidgets('accepté sur le paiement actif le plus récent, en entier', (
      tester,
    ) async {
      me.value = _fin;
      await overpaid();
      await pump(tester);
      await tapKey(tester, 'excess-accept');
      expect(
        saying(
          '20,00 \$ resteront en avoir pour ce client. Rien n\'est remboursé.',
        ),
        findsOneWidget,
      );
      await tapKey(tester, 'excess-no');
      expect((await stored('p2')).excessAcceptedCents, isNull);
      await tapKey(tester, 'excess-accept');
      await tapKey(tester, 'excess-yes');
      await settle(tester);
      expect((await stored('p2')).excessAcceptedCents, 2000);
      expect((await stored('p1')).excessAcceptedCents, isNull);
      expect((await stored('p3')).excessAcceptedCents, isNull);
      expect(k('excess-accept'), findsNothing);
      expect(texts(tester, 'excess-accepted'), [
        'Accepté le 22/12/2026 par Awa.',
      ]);
      // Un nouvel excédent rallume la demande.
      await put(pay(id: 'p5', amountCents: 500, dateMs: day(2026, 12, 22)));
      await settle(tester);
      expect(k('excess-accept'), findsOneWidget);
      expect(k('excess-accepted'), findsNothing);
    });

    testWidgets('deux paiements du même jour : le dernier saisi le porte', (
      tester,
    ) async {
      // L'ordre des identifiants est l'inverse de celui des saisies.
      final at = day(2026, 12, 20);
      await put(
        pay(id: 'p1', amountCents: 10000, dateMs: at, createdAt: at + 2),
      );
      await put(
        pay(id: 'p2', amountCents: 10000, dateMs: at, createdAt: at + 1),
      );
      await pump(tester);
      await tapKey(tester, 'excess-accept');
      await tapKey(tester, 'excess-yes');
      await settle(tester);
      expect((await stored('p1')).excessAcceptedCents, 2000);
      expect((await stored('p2')).excessAcceptedCents, isNull);
    });

    testWidgets(
      'Directeur, 400 px, échelle 1.6 : bouton et question tiennent',
      (tester) async {
        invoice.value = doc(lines: [line(100, 100)], currency: Currency.cdf);
        await put(
          pay(
            currency: Currency.cdf,
            creditCurrency: Currency.cdf,
            amountCents: maxAmountCents,
          ),
        );
        await pump(tester, size: const Size(400, 800), scale: 1.6);
        expect(tester.takeException(), isNull);
        expect(
          tester.getSize(k('excess-accept')).height,
          greaterThanOrEqualTo(48),
        );
        await tapKey(tester, 'excess-accept');
        expect(tester.takeException(), isNull);
        for (final key in ['excess-no', 'excess-yes']) {
          final box = tester.getRect(k(key));
          expect(box.height, greaterThanOrEqualTo(48));
          expect(box.left, greaterThanOrEqualTo(0));
          expect(box.right, lessThanOrEqualTo(400));
          expect(box.bottom, lessThanOrEqualTo(800));
        }
      },
    );

    testWidgets('l\'excédent change pendant la question : rien n\'est écrit', (
      tester,
    ) async {
      await overpaid();
      await pump(tester);
      await tapKey(tester, 'excess-accept');
      await put(pay(id: 'p5', amountCents: 500));
      await settle(tester);
      await tapKey(tester, 'excess-yes');
      await settle(tester);
      expect(saying('l\'excédent a changé'), findsOneWidget);
      for (final id in ['p1', 'p2', 'p5']) {
        expect((await stored(id)).excessAcceptedCents, isNull);
      }
    });

    testWidgets('non confirmés : désactivé ; à l\'envoi : désactivé', (
      tester,
    ) async {
      confirmed.value = false;
      await overpaid();
      await pump(tester);
      expect(enabled(tester, 'excess-accept'), isFalse);
      expect(k('payments-unconfirmed'), findsOneWidget);
      confirmed.value = true;
      await tester.pumpAndSettle();
      final gate = db.gate = Completer<void>();
      await tapKey(tester, 'excess-accept');
      await tapKey(tester, 'excess-yes');
      await settle(tester);
      expect(enabled(tester, 'excess-accept'), isFalse);
      gate.completeError(
        FirebaseException(plugin: 'firestore', code: 'permission-denied'),
      );
      await settle(tester);
      expect(saying('accord refusé'), findsOneWidget);
      expect(enabled(tester, 'excess-accept'), isTrue);
    });
  });

  group('reçus', () {
    Future<void> collect(WidgetTester tester) async {
      await tapKey(tester, 'payment-add');
      await settle(tester);
      if (k('pay-save').evaluate().isEmpty) fail('feuille fermée');
      await tapKey(tester, 'pay-save');
      await settle(tester);
    }

    Future<Receipt?> storedReceipt(String id) async {
      final data = (await db.doc('$_root/receipts/$id').get()).data();
      return data == null ? null : Receipt.fromMap(id, data);
    }

    /// Paiement p1 et son reçu.
    Future<void> withReceipt({bool cancelled = false}) async {
      await put(pay(receiptId: 'p1-1'));
      await db
          .doc('$_root/receipts/p1-1')
          .set(receipt(cancelled: cancelled).toMap());
    }

    testWidgets('proposé dès l\'encaissement, puis émis en un geste', (
      tester,
    ) async {
      me.value = _cai;
      await db
          .doc('$_root/receipts/x-1')
          .set(receipt(id: 'x-1', sourceId: 'x').toMap());
      await pump(tester, size: const Size(400, 900));
      await collect(tester);
      expect(k('receipt-offer-issue'), findsOneWidget);
      expect(typed(tester, 'receipt-offer-number'), '0152/DR-RTC-MALI/2026');
      await tapKey(tester, 'receipt-offer-issue');
      await settle(tester);
      expect(k('receipt-offer-issue'), findsNothing);
      final p = (await db.collection('$_root/payments').get()).docs.single;
      expect(p.data()['receiptId'], '${p.id}-1');
      expect(find.text('Reçu n° 0152/DR-RTC-MALI/2026'), findsOneWidget);
      expect(k('payment-issue-receipt-${p.id}'), findsNothing);
      await tapKey(tester, 'payment-receipt-${p.id}');
      expect(opened, ['${p.id}-1']);
    });

    testWidgets('« Plus tard » : la ligne garde « Émettre un reçu »', (
      tester,
    ) async {
      me.value = _cai;
      await pump(tester, size: const Size(400, 900));
      await collect(tester);
      await tapKey(tester, 'receipt-offer-later');
      await settle(tester);
      final p = (await db.collection('$_root/payments').get()).docs.single;
      expect(p.data()['receiptId'], isNull);
      expect((await db.collection('$_root/receipts').get()).docs, isEmpty);
      expect(k('payment-issue-receipt-${p.id}'), findsOneWidget);
    });

    testWidgets('depuis la ligne : le formulaire, sans série', (tester) async {
      me.value = _interim;
      await put(pay());
      await pump(tester, size: const Size(400, 900));
      await tapKey(tester, 'payment-issue-receipt-p1');
      await settle(tester);
      expect(typed(tester, 'receipt-payer'), 'Client');
      await tester.enterText(k('receipt-number'), '0001/DR-RTC-MALI/2026');
      await tapKey(tester, 'receipt-submit');
      await settle(tester);
      expect((await storedReceipt('p1-1'))!.number, '0001/DR-RTC-MALI/2026');
      expect(find.text('Reçu n° 0001/DR-RTC-MALI/2026'), findsOneWidget);
    });

    for (final (name, member, visible) in [
      ('Directeur', _dir, true),
      ('Chargé', _fin, true),
      ('Caissier', _cai, true),
      ('intérim en période', _interim, true),
      ('intérim fini', _interimOver, false),
      ('livre fermé', _m(Role.caissier, books: const ['b2']), false),
    ]) {
      testWidgets('$name : émettre ${visible ? 'visible' : 'absent'}', (
        tester,
      ) async {
        me.value = member;
        await put(pay());
        await put(pay(id: 'p2', cancelled: true));
        await pump(tester);
        expect(
          k('payment-issue-receipt-p1'),
          visible ? findsOneWidget : findsNothing,
        );
        expect(k('payment-issue-receipt-p2'), findsNothing);
      });
    }

    testWidgets('annuler le paiement : son reçu suit, et c\'est dit avant', (
      tester,
    ) async {
      await withReceipt();
      await pump(tester);
      await tapKey(tester, 'payment-cancel-p1');
      expect(
        saying(
          'Son reçu n° 0151/DR/RTC-MALI/2026 sera aussi annulé et restera '
          'visible, marqué « ANNULÉ ».',
        ),
        findsOneWidget,
      );
      await tapKey(tester, 'payment-cancel-no');
    });

    testWidgets('annuler : numéro absent du cache, ou pas de reçu', (
      tester,
    ) async {
      await put(pay(receiptId: 'p1-1'));
      await put(pay(id: 'p2'));
      await pump(tester);
      expect(find.text('Voir le reçu'), findsOneWidget);
      expect(k('payment-issue-receipt-p1'), findsNothing);
      await tapKey(tester, 'payment-cancel-p1');
      expect(saying('Son reçu sera aussi annulé'), findsOneWidget);
      await tapKey(tester, 'payment-cancel-no');
      await tapKey(tester, 'payment-cancel-p2');
      // « Voir le reçu » et « Émettre un reçu », rien dans la question.
      expect(saying('reçu'), findsNWidgets(2));
    });

    testWidgets('reçu annulé seul : un nouveau peut être émis, au rang 2', (
      tester,
    ) async {
      await withReceipt(cancelled: true);
      await pump(tester, size: const Size(400, 900));
      expect(
        find.text('Reçu n° 0151/DR/RTC-MALI/2026 (annulé)'),
        findsOneWidget,
      );
      expect(saying('un nouveau reçu peut être émis'), findsOneWidget);
      await tapKey(tester, 'payment-cancel-p1');
      expect(saying('sera aussi annulé'), findsNothing);
      await tapKey(tester, 'payment-cancel-no');
      // La fiche publique que le nouveau reçu remplace.
      await db
          .doc('verifications/p1-1')
          .set(
            receiptVerification(
              _ws,
              receipt(cancelled: true).toMap(),
              signer: '',
            )..addAll({
              'replacedBy': null,
              'withdrawn': false,
              'withdrawAuditId': null,
            }),
          );
      await tapKey(tester, 'payment-issue-receipt-p1');
      await settle(tester);
      expect(typed(tester, 'receipt-number'), '0152/DR-RTC-MALI/2026');
      await tapKey(tester, 'receipt-submit');
      await settle(tester);
      expect((await storedReceipt('p1-2'))!.issue, 2);
      expect(find.text('Reçu n° 0152/DR-RTC-MALI/2026'), findsOneWidget);
    });
  });

  for (final scale in [1.0, 1.6]) {
    testWidgets('petit écran, échelle $scale : rien ne déborde', (
      tester,
    ) async {
      final long = 'Organisation de très longue dénomination ' * 3;
      me.value = _cai;
      await put(
        pay(
          currency: Currency.cdf,
          amountCents: maxAmountCents,
          payer: long,
          createdByName: long,
          createdAsInterim: true,
        ),
      );
      await put(pay(id: 'p2', cancelled: true, cancelReason: 'x' * 200));
      await put(pay(id: 'p3', receiptId: 'p1-1'));
      await pump(tester, size: const Size(320, 640), scale: scale);
      expect(tester.takeException(), isNull);
      await tapKey(tester, 'payment-cancel-p1');
      expect(tester.takeException(), isNull);
      for (final key in ['payment-cancel-no', 'payment-cancel-yes']) {
        expect(tester.getSize(k(key)).height, greaterThanOrEqualTo(48));
      }
    });
  }
}
