import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/data/due_recurrences.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/recurrence.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/home_alerts.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/gated_firestore.dart';
import '../helpers/planning_screens.dart';
import '../helpers/receipt_screens.dart';
import '../helpers/whole_text.dart';

const _unverified = "Certaines alertes n'ont pas pu être vérifiées.";
const _unconfirmed = 'Des alertes restent à confirmer par le serveur.';

/// Suit les livres et les récurrences comme l'accueil.
class _Host extends StatefulWidget {
  const _Host(this.world, this.me, this.actions, {this.before = const []});

  final PlanningWorld world;
  final Member me;
  final List<String> actions;
  final List<Widget> before;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  Loaded<List<Book>>? _books;
  bool _failed = false;
  StreamSubscription<Object?>? _sub;
  late DueRecurrences? _due = _newDue();

  DueRecurrences? _newDue() => maySee
      ? (DueRecurrences(
          books: widget.world.books,
          recurrences: widget.world.recurrences,
          workspaceId: ws,
          me: widget.me,
        )..start())
      : null;

  bool get maySee =>
      widget.me.role == Role.directeur || widget.me.role == Role.chargeFinances;

  void _follow() {
    unawaited(_sub?.cancel());
    _sub = widget.world.books
        .watchBooksLoaded(ws, widget.me)
        .listen(
          (l) => setState(() {
            _books = l;
            _failed = false;
          }),
          onError: (Object _) => setState(() => _failed = true),
        );
  }

  @override
  void initState() {
    super.initState();
    _follow();
  }

  @override
  void didUpdateWidget(_Host old) {
    super.didUpdateWidget(old);
    if (old.me == widget.me) return;
    _due?.dispose();
    _due = _newDue();
    _books = null;
    _follow();
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    _due?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => HomeAlerts(
    me: widget.me,
    workspaceId: ws,
    books: _books,
    booksFailed: _failed,
    onRetryBooks: _follow,
    cash: widget.world.cash,
    due: _due,
    before: widget.before,
    onOpenBook: (b) => widget.actions.add('livre ${b.id}'),
    onOpenRecurrences: (b) => widget.actions.add('récurrences ${b.id}'),
    now: () => receiptNow,
  );
}

void main() {
  late GatedFirestore db;
  late PlanningWorld world;
  late List<String> actions;
  late ValueNotifier<Member> me;

  Future<void> putBook(
    String id,
    String name, {
    int usd = 0,
    int cdf = 0,
    bool archived = false,
  }) => db.doc('$root/books/$id').set({
    ...book(id, name, archived: archived).toCreateMap(lastAuditId: 'x'),
    'archived': archived,
    'balanceUsdCents': usd,
    'balanceCdfCents': cdf,
  });

  setUp(() async {
    db = GatedFirestore();
    world = PlanningWorld(db);
    actions = [];
    await putBook('b1', 'Caisse', usd: 1200, cdf: 900000);
  });

  Future<void> open(
    WidgetTester tester, {
    Role role = Role.chargeFinances,
    List<String> books = const ['b1', 'b2'],
    double scale = 1,
    List<Widget> before = const [],
  }) async {
    me = ValueNotifier(member(role, books: books));
    await pumpHome(
      tester,
      Scaffold(
        body: ListView(
          children: [
            ValueListenableBuilder<Member>(
              valueListenable: me,
              builder: (_, m, _) => _Host(world, m, actions, before: before),
            ),
          ],
        ),
      ),
      size: tall,
      scale: scale,
    );
    await settle(tester);
    await settle(tester);
  }

  void expectNothing() {
    expect(find.byType(AlertTile), findsNothing);
    expect(find.text('Alertes'), findsNothing);
    expect(saying('Aucun'), findsNothing);
    expect(saying('aucun'), findsNothing);
  }

  group('solde bas', () {
    testWidgets('dit le solde et le seuil, et ouvre le livre', (tester) async {
      await world.putThresholds('b1', usd: 5000, cdf: 900000);
      await open(tester);
      expect(
        find.descendant(
          of: k('alert-low-b1-USD'),
          matching: saying('Solde bas : Caisse, 12,00 \$ (seuil 50,00 \$)'),
        ),
        findsOneWidget,
      );
      // Au seuil exact, rien.
      expect(k('alert-low-b1-CDF'), findsNothing);
      expect(saying('à confirmer'), findsNothing);
      await tapKey(tester, 'alert-low-b1-USD');
      expect(actions, ['livre b1']);
    });

    testWidgets('chaque devise a sa ligne ; un livre archivé, aucune', (
      tester,
    ) async {
      await putBook('b2', 'Ancien', archived: true);
      await world.putThresholds('b1', usd: 5000, cdf: 1000000);
      await world.putThresholds('b2', usd: 5000);
      await open(tester);
      expect(k('alert-low-b1-USD'), findsOneWidget);
      expect(k('alert-low-b1-CDF'), findsOneWidget);
      expect(find.byType(AlertTile), findsNWidgets(2));
      expect(world.alertSettings.asked, ['b1']);
    });

    testWidgets('suit le solde et le seuil', (tester) async {
      await world.putThresholds('b1', usd: 1000);
      await open(tester);
      expectNothing();
      await world.putThresholds('b1', usd: 2000);
      await settle(tester);
      expect(k('alert-low-b1-USD'), findsOneWidget);
      await putBook('b1', 'Caisse', usd: 2000);
      await settle(tester);
      expectNothing();
    });

    for (final (name, set) in <(String, void Function(PlanningWorld))>[
      ('solde du cache', (w) => w.books.cut.offline = true),
      ('solde en cours d’envoi', (w) => w.books.cut.sending = true),
      ('seuil du cache', (w) => w.alertSettings.cut.offline = true),
      ('seuil en cours d’envoi', (w) => w.alertSettings.cut.sending = true),
    ]) {
      testWidgets('$name : à confirmer', (tester) async {
        await world.putThresholds('b1', usd: 5000);
        set(world);
        await open(tester);
        expect(saying('(seuil 50,00 \$) — à confirmer'), findsOneWidget);
        expect(find.text(_unconfirmed), findsOneWidget);
      });

      testWidgets('$name, au-dessus du seuil : pas tu', (tester) async {
        await world.putThresholds('b1', usd: 100);
        set(world);
        await open(tester);
        expect(find.byType(AlertTile), findsNothing);
        expect(find.text(_unconfirmed), findsOneWidget);
      });
    }

    testWidgets('seuils pas encore reçus : rien n’est dit', (tester) async {
      await world.putThresholds('b1', usd: 5000);
      world.alertSettings.cut.silent = true;
      await open(tester);
      expectNothing();
      expect(find.text(_unverified), findsNothing);
      expect(find.text(_unconfirmed), findsNothing);
    });

    testWidgets('seuils d’un livre en échec : dit, l’autre reste ; '
        '« Réessayer » ne relit que lui', (tester) async {
      await putBook('b2', 'Studio');
      await world.putThresholds('b1', usd: 5000);
      await world.putThresholds('b2', usd: 5000);
      world.alertSettings.refused.add('b1');
      await open(tester);
      expect(k('alert-low-b1-USD'), findsNothing);
      expect(k('alert-low-b2-USD'), findsOneWidget);
      expect(find.text(_unverified), findsOneWidget);
      world.alertSettings.refused.clear();
      await tapKey(tester, 'alerts-retry');
      expect(k('alert-low-b1-USD'), findsOneWidget);
      expect(find.text(_unverified), findsNothing);
      expect(k('alerts-retry'), findsNothing);
      expect(world.alertSettings.asked, ['b1', 'b2', 'b1']);
    });

    testWidgets('lecture coupée en route : l’ancienne alerte part', (
      tester,
    ) async {
      await world.putThresholds('b1', usd: 5000);
      await open(tester);
      expect(k('alert-low-b1-USD'), findsOneWidget);
      world.alertSettings.cut.fail();
      await settle(tester);
      expect(k('alert-low-b1-USD'), findsNothing);
      expect(find.text(_unverified), findsOneWidget);
    });

    testWidgets('seuils illisibles : dit, sans « Réessayer »', (tester) async {
      await db.doc('$root/alertSettings/b1').set({'lowUsdCents': 'abîmé'});
      await open(tester);
      expect(find.text(_unverified), findsOneWidget);
      expect(k('alerts-retry'), findsNothing);
    });

    testWidgets('livres en échec : solde plus sûr, dit, puis repris', (
      tester,
    ) async {
      await world.putThresholds('b1', usd: 5000);
      await open(tester, role: Role.caissier);
      world.books.cut.fail();
      await settle(tester);
      expect(k('alert-low-b1-USD'), findsNothing);
      expect(find.text(_unverified), findsOneWidget);
      await tapKey(tester, 'alerts-retry');
      expect(k('alert-low-b1-USD'), findsOneWidget);
      expect(find.text(_unverified), findsNothing);
      expect(world.alertSettings.asked, ['b1']);
    });
  });

  group('échéances', () {
    testWidgets('comptées par livre, et ouvrent ses récurrences', (
      tester,
    ) async {
      await putBook('b2', 'Studio');
      await world.putRecurrence(recurrence(nextIndex: 1));
      await world.putRecurrence(recurrence(bookId: 'b2', nextIndex: 2));
      await open(tester);
      expect(find.text('2 échéances à valider : Caisse'), findsOneWidget);
      expect(find.text('1 échéance à valider : Studio'), findsOneWidget);
      await tapKey(tester, 'alert-due-b2');
      expect(actions, ['récurrences b2']);
    });

    testWidgets('24 ou plus : dit', (tester) async {
      await world.putRecurrence(
        recurrence(frequency: Frequency.weekly, startMs: dayMs(2025, 1, 1)),
      );
      await open(tester);
      expect(
        find.text('24 échéances ou plus à valider : Caisse'),
        findsOneWidget,
      );
    });

    testWidgets('du cache : à confirmer', (tester) async {
      await world.putRecurrence(recurrence());
      world.recurrences.cut.offline = true;
      await open(tester);
      expect(
        find.text('3 échéances à valider : Caisse — à confirmer'),
        findsOneWidget,
      );
      expect(find.text(_unconfirmed), findsOneWidget);
    });

    testWidgets('pas encore reçues : rien n’est dit', (tester) async {
      await world.putRecurrence(recurrence());
      world.recurrences.cut.silent = true;
      await open(tester);
      expectNothing();
      expect(find.text(_unconfirmed), findsNothing);
    });

    testWidgets('en échec : dit, puis repris', (tester) async {
      await world.putRecurrence(recurrence());
      await open(tester);
      world.recurrences.cut.fail();
      await settle(tester);
      expect(k('alert-due-b1'), findsNothing);
      expect(find.text(_unverified), findsOneWidget);
      await tapKey(tester, 'alerts-retry');
      expect(k('alert-due-b1'), findsOneWidget);
      expect(find.text(_unverified), findsNothing);
    });

    testWidgets('une illisible : dit, le reste compté', (tester) async {
      await world.putRecurrence(recurrence());
      await db.doc('$root/books/b1/recurrences/x').set({'title': 'abîmée'});
      await open(tester);
      expect(find.text('3 échéances à valider : Caisse'), findsOneWidget);
      expect(find.text(_unverified), findsOneWidget);
      expect(find.text(_unconfirmed), findsNothing);
      expect(k('alerts-retry'), findsNothing);
    });

    testWidgets('Caissier : ni échéance ni lecture', (tester) async {
      await world.putRecurrence(recurrence());
      await open(tester, role: Role.caissier);
      expectNothing();
      expect(world.recurrences.asked, isEmpty);
    });
  });

  group('un livre du membre', () {
    for (final role in [Role.caissier, Role.chargeFinances]) {
      testWidgets('${role.name}, lecture refusée : dit, l’autre reste, puis '
          'repris', (tester) async {
        final due = role == Role.chargeFinances;
        await putBook('b2', 'Studio');
        for (final id in ['b1', 'b2']) {
          await world.putThresholds(id, usd: 5000);
          await world.putRecurrence(recurrence(bookId: id));
        }
        await open(tester, role: role);
        world.bookReads.refuse('$root/books/b1');
        await settle(tester);
        expect(k('alert-low-b1-USD'), findsNothing);
        expect(k('alert-due-b1'), findsNothing);
        expect(k('alert-low-b2-USD'), findsOneWidget);
        expect(k('alert-due-b2'), due ? findsOneWidget : findsNothing);
        expect(find.text(_unverified), findsOneWidget);
        expect(find.text(_unconfirmed), findsNothing);
        expect(saying('à confirmer'), findsNothing);
        world.bookReads.allow('$root/books/b1');
        await tapKey(tester, 'alerts-retry');
        await settle(tester);
        expect(k('alert-low-b1-USD'), findsOneWidget);
        expect(k('alert-due-b1'), due ? findsOneWidget : findsNothing);
        expect(find.text(_unverified), findsNothing);
        expect(k('alerts-retry'), findsNothing);
      });
    }

    testWidgets('refusé dès l’ouverture : dit', (tester) async {
      world.bookReads.refuse('$root/books/b1');
      await open(tester, role: Role.caissier, books: const ['b1']);
      expect(find.text(_unverified), findsOneWidget);
      expect(k('alerts-retry'), findsOneWidget);
    });

    testWidgets('illisible : dit une fois, sans « Réessayer », et les autres '
        'restent sûrs', (tester) async {
      await db.doc('$root/books/b2').set({'name': 'abîmé'});
      await world.putRecurrence(recurrence());
      await open(tester);
      expect(find.text('3 échéances à valider : Caisse'), findsOneWidget);
      expect(find.text(_unverified), findsOneWidget);
      expect(find.text(_unconfirmed), findsNothing);
      expect(k('alerts-retry'), findsNothing);
    });
  });

  testWidgets('livre retiré pendant l’affichage : ses alertes '
      'disparaissent', (tester) async {
    await putBook('b2', 'Studio');
    for (final id in ['b1', 'b2']) {
      await world.putThresholds(id, usd: 5000);
      await world.putRecurrence(recurrence(bookId: id));
    }
    await open(tester);
    expect(find.byType(AlertTile), findsNWidgets(4));
    me.value = member(Role.chargeFinances, books: const ['b2']);
    world.bookReads.refuse('$root/books/b1');
    await settle(tester);
    expect(k('alert-low-b1-USD'), findsNothing);
    expect(k('alert-due-b1'), findsNothing);
    expect(find.byType(AlertTile), findsNWidgets(2));
    // Retiré n'est pas « en échec ».
    expect(find.text(_unverified), findsNothing);
    // L'autre livre n'est pas relu.
    expect(world.alertSettings.asked, ['b1', 'b2']);
  });

  testWidgets('une lecture par livre et par source à l’ouverture', (
    tester,
  ) async {
    await putBook('b2', 'Studio');
    await putBook('b3', 'Ancien', archived: true);
    await open(tester, books: const ['b1', 'b2', 'b3']);
    expect(world.alertSettings.asked, ['b1', 'b2']);
    expect(world.recurrences.asked, ['b1', 'b2']);
    // Un changement de solde ne relit rien.
    await putBook('b1', 'Caisse', usd: 1);
    await settle(tester);
    expect(world.alertSettings.asked, ['b1', 'b2']);
    expect(world.recurrences.asked, ['b1', 'b2']);
  });

  testWidgets('les alertes déjà là restent devant, sous un seul titre', (
    tester,
  ) async {
    await world.putThresholds('b1', usd: 5000);
    await world.putRecurrence(recurrence());
    await open(tester, before: const [Text('déjà là')]);
    expect(find.text('Alertes'), findsOneWidget);
    final tops = [
      for (final f in [
        find.text('Alertes'),
        find.text('déjà là'),
        k('alert-low-b1-USD'),
        k('alert-due-b1'),
      ])
        tester.getTopLeft(f).dy,
    ];
    expect(tops, [...tops]..sort());
  });

  testWidgets('400 px, texte à 1,6 : tout se lit, cibles de 48 px', (
    tester,
  ) async {
    const name = 'Caisse principale de la radio de Kindu';
    await putBook('b1', name, usd: -99999999999);
    await world.putThresholds('b1', usd: 99999999999);
    await world.putRecurrence(recurrence());
    world.recurrences.cut
      ..offline = true
      ..skipped = 1;
    world.alertSettings.refused.add('b2');
    await putBook('b2', 'Studio');
    await open(tester, scale: 1.6);
    for (final key in ['alert-low-b1-USD', 'alert-due-b1']) {
      expectWhole(tester, find.descendant(of: k(key), matching: saying(name)));
    }
    await expectUsable(tester, [
      'alert-low-b1-USD',
      'alert-due-b1',
      'alerts-retry',
    ]);
  });
}
