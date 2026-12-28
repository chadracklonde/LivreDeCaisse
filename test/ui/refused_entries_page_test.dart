import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/app_lock.dart';
import 'package:livre_de_caisse/data/auth_service.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/member_session.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/data/team_repository.dart';
import 'package:livre_de_caisse/data/workspace_repository.dart';
import 'package:livre_de_caisse/domain/link_state.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/app_root.dart';
import 'package:livre_de_caisse/ui/home_shell.dart';
import 'package:livre_de_caisse/ui/refused_entries_page.dart';

import '../helpers/checked_operations.dart';
import '../helpers/fake_auth_service.dart';
import '../helpers/fake_reminders.dart';
import '../helpers/gated_firestore.dart';

const _dir = AuthUser(uid: 'dir', email: 'directeur@radio.cd');
const _bob = AuthUser(uid: 'cai', email: 'caissier@radio.cd');
const _cashier = Member(
  uid: 'cai',
  displayName: 'Bob',
  email: 'caissier@radio.cd',
  role: Role.caissier,
);
const _director = Member(
  uid: 'dir',
  displayName: 'Awa',
  email: 'directeur@radio.cd',
  role: Role.directeur,
);
const _one = "1 saisie n'a pas été acceptée";
const _two = "2 saisies n'ont pas été acceptées";
const _toVerify =
    "À vérifier : vous n'avez plus accès à ce livre. Demandez au Directeur si "
    'cette saisie y figure.';
const _redo =
    "Cette saisie n'est pas dans le livre. Notez-la ou refaites-la avant de "
    'la fermer.';
const _empty = 'Aucune saisie refusée';

class _FakeWipe implements LocalWipe {
  @override
  Future<void> wipe() async {}
}

OutboxEntry _entry(
  String id, {
  int at = 1,
  String by = 'dir',
  String bookName = 'Caisse principale',
  String? label,
  OutboxMove? move,
  String? docId,
  String? details,
  int? firedAtMs,
  bool receipt = false,
}) => OutboxEntry(
  opId: id,
  bookId: 'b1',
  bookName: bookName,
  label: label ?? 'Entrée « $id » de 10,00 \$',
  dateLabel: '2$at/12/2026',
  firedAtMs: firedAtMs ?? at,
  byUid: by,
  move: move,
  docId: docId,
  details: details,
  receipt: receipt,
);

const _move = OutboxMove(bookId: 'b0', opId: 'o0', auditId: 'aud');

void main() {
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  /// File relue après un redémarrage.
  Future<Outbox> restarted({
    List<OutboxEntry> pending = const [],
    List<OutboxEntry> refused = const [],
    List<OutboxEntry> toVerify = const [],
  }) async {
    final old = Outbox(prefs);
    for (final e in [...pending, ...refused, ...toVerify]) {
      await old.add(e);
    }
    for (final e in refused) {
      await old.refuse(e.opId);
    }
    for (final e in toVerify) {
      await old.refuse(e.opId, toVerify: true);
    }
    return Outbox(prefs);
  }

  void setView(WidgetTester tester, Size size, double textScale) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  group('page', () {
    Future<void> pumpPage(
      WidgetTester tester,
      Outbox box, {
      Size size = const Size(1000, 900),
      double textScale = 1,
    }) async {
      setView(tester, size, textScale);
      await tester.pumpWidget(
        LivreDeCaisseApp(
          home: RefusedEntriesPage(outbox: box, uid: 'dir'),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('échéance : à valider de nouveau, pas à refaire à la '
        'main', (tester) async {
      await pumpPage(tester, await restarted(refused: [_entry('rec_r1_0')]));
      expect(find.textContaining('dans « Récurrences »'), findsOneWidget);
      expect(find.textContaining('refaites-la'), findsNothing);
    });

    testWidgets('livre, libellé, date ; « Fermer » retire la ligne', (
      tester,
    ) async {
      final box = await restarted(
        pending: [_entry('attente', at: 3)],
        refused: [
          _entry('a'),
          _entry('b', at: 2, bookName: 'Projets'),
          _entry('autre', by: 'x'),
        ],
      );
      await pumpPage(tester, box);
      expect(find.text('Entrée « a » de 10,00 \$'), findsOneWidget);
      expect(find.text('Caisse principale'), findsOneWidget);
      expect(find.textContaining('21/12/2026'), findsOneWidget);
      expect(find.text('Projets'), findsOneWidget);
      expect(find.textContaining('22/12/2026'), findsOneWidget);
      // Ni les saisies en attente, ni celles d'une autre personne.
      expect(find.text('Fermer'), findsNWidgets(2));
      expect(find.text(_empty), findsNothing);

      await tester.tap(find.byKey(const Key('refused-close-a')));
      await tester.pumpAndSettle();
      expect(find.text('Entrée « a » de 10,00 \$'), findsNothing);
      expect(find.text('Entrée « b » de 10,00 \$'), findsOneWidget);
      await tester.tap(find.text('Fermer'));
      await tester.pumpAndSettle();
      expect(find.text(_empty), findsOneWidget);
      expect([for (final e in Outbox(prefs).refused) e.opId], ['autre']);
    });

    testWidgets('vide : « Aucune saisie refusée »', (tester) async {
      await pumpPage(tester, Outbox(prefs));
      expect(find.text(_empty), findsOneWidget);
      expect(find.text('Fermer'), findsNothing);
    });

    testWidgets('360×640, texte ×1,5 : rien ne déborde', (tester) async {
      final box = await restarted(
        toVerify: [_entry('flag', at: 5, bookName: 'Projets ' * 12)],
        refused: [
          for (var i = 1; i <= 4; i++)
            _entry(
              'op$i',
              at: i,
              bookName: 'Caisse des projets et des partenaires ' * 2,
              label: 'Sortie « ${'M' * 120} » de 1 000 000 000 FC',
            ),
        ],
      );
      await pumpPage(tester, box, size: const Size(360, 640), textScale: 1.5);
      expect(tester.takeException(), isNull);
      final close = find.byKey(const Key('refused-close-op4'));
      await tester.scrollUntilVisible(close, 200);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.getSize(close).height, greaterThanOrEqualTo(48));
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(box.refused, hasLength(4));
      final flagged = find.byKey(const Key('refused-close-flag'));
      await tester.scrollUntilVisible(flagged, 200);
      await tester.pumpAndSettle();
      expect(find.text(_toVerify), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('à vérifier : ne dit pas refusée ni « refaites-la »', (
      tester,
    ) async {
      final box = await restarted(
        refused: [_entry('a')],
        toVerify: [_entry('b', at: 2)],
      );
      await pumpPage(tester, box);
      expect(find.text('Saisies refusées'), findsOneWidget);
      expect(find.text(_redo), findsOneWidget);
      expect(find.text(_toVerify), findsOneWidget);
      await tester.tap(find.byKey(const Key('refused-close-a')));
      await tester.pumpAndSettle();
      expect(find.text('Saisies refusées'), findsNothing);
      expect(find.text('Saisies à vérifier'), findsOneWidget);
      expect(find.text(_redo), findsNothing);
      expect(find.text(_toVerify), findsOneWidget);
    });
  });

  group('paiement et intérim', () {
    const payment =
        "Cette écriture n'a pas été acceptée : ni la facture ni le livre n'ont "
        'changé. Ouvrez la facture, vérifiez, puis refaites-la si besoin.';
    const rule =
        'seules les saisies faites pendant votre période sont acceptées, '
        "jusqu'à 7 jours après la fin. Remettez-la à un responsable.";
    const ended = 'Votre intérim est terminé : $rule';

    Future<void> pump(
      WidgetTester tester,
      Outbox box, {
      Member? me,
      void Function(String docId)? onOpenInvoice,
      DateTime? now,
      double textScale = 1,
    }) async {
      setView(tester, const Size(360, 640), textScale);
      await tester.pumpWidget(
        LivreDeCaisseApp(
          home: RefusedEntriesPage(
            key: UniqueKey(),
            outbox: box,
            uid: 'dir',
            me: me,
            onOpenInvoice: onOpenInvoice,
            now: () => now ?? DateTime.utc(2026, 12, 24),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    /// Intérim du 1er au 22 décembre ; envoi possible jusqu'au 29.
    Member interim([Role role = Role.caissierInterim, int? days]) => Member(
      uid: 'dir',
      displayName: 'Awa',
      email: 'a@radio.cd',
      role: role,
      interimFrom: DateTime.utc(2026, 12, 1),
      interimUntil: DateTime.utc(2026, 12, 22),
      interimGraceDays: days,
    );
    int at(int month, int day) =>
        DateTime.utc(2026, month, day).millisecondsSinceEpoch;

    testWidgets('paiement refusé : ouvre la facture', (tester) async {
      final opened = <String>[];
      final box = await restarted(refused: [_entry('a', docId: 'd1')]);
      await pump(tester, box, onOpenInvoice: opened.add, textScale: 2);
      expect(find.text(payment), findsOneWidget);
      expect(find.text(_redo), findsNothing);
      final open = find.byKey(const Key('refused-open-invoice-a'));
      await tester.ensureVisible(open);
      await tester.pumpAndSettle();
      expect(tester.getSize(open).height, greaterThanOrEqualTo(48));
      await tester.tap(open);
      expect(opened, ['d1']);
    });

    testWidgets('reçu refusé : ses champs, la facture, quoi vérifier', (
      tester,
    ) async {
      const details =
          'Reçu n° 0151/DR/RTC-MALI/2026\n'
          'Reçu de : Fondation X\n'
          'La somme de : 180,00 \$ (Cent quatre-vingts dollars américains.)\n'
          'Pour : Diffusion de spots\n'
          'Date : 01/12/2026';
      final opened = <String>[];
      final box = await restarted(
        refused: [
          _entry('p1-1', docId: 'd1', details: details, receipt: true),
          _entry('o1-1', details: details, receipt: true),
        ],
      );
      setView(tester, const Size(400, 2400), 1.6);
      await tester.pumpWidget(
        LivreDeCaisseApp(
          home: RefusedEntriesPage(
            outbox: box,
            uid: 'dir',
            onOpenInvoice: opened.add,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Reçu refusé'), findsNWidgets(2));
      expect(find.text(details), findsNWidgets(2));
      expect(
        find.text(
          "Ce reçu n'existe pas. Si vous avez remis un PDF provisoire au "
          "client, prévenez-le. Vérifiez d'abord qu'un autre reçu n'a pas été "
          'émis pour ce paiement.',
        ),
        findsNWidgets(2),
      );
      expect(find.text(payment), findsNothing);
      // Une entrée de caisse n'a pas de facture à ouvrir.
      expect(find.byKey(const Key('refused-open-invoice-o1-1')), findsNothing);
      await tester.tap(find.byKey(const Key('refused-open-invoice-p1-1')));
      expect(opened, ['d1']);
    });

    testWidgets('paiement refusé : la saisie est rappelée, pour la refaire', (
      tester,
    ) async {
      final details = [
        'Retiré de la facture : 35,14 \$',
        'Mode : Mobile money',
        'Payeur : ${'Organisation au nom très long ' * 4}',
        'Note : ${'reçu remis au gardien ' * 20}',
      ].join('\n');
      final box = await restarted(
        refused: [
          _entry('a', docId: 'd1', details: details),
          _entry('b'),
        ],
      );
      await pump(tester, box, textScale: 2);
      expect(find.text(details), findsOneWidget);
      expect(find.byKey(const Key('refused-details-a')), findsOneWidget);
      expect(find.byKey(const Key('refused-details-b')), findsNothing);
    });

    testWidgets('saisie sans facture : rien ne change', (tester) async {
      final box = await restarted(refused: [_entry('a')]);
      await pump(tester, box, onOpenInvoice: (_) {});
      expect(find.text(_redo), findsOneWidget);
      expect(find.byKey(const Key('refused-open-invoice-a')), findsNothing);
    });

    testWidgets('paiement à vérifier : pas dit refusé, la facture s\'ouvre', (
      tester,
    ) async {
      final box = await restarted(toVerify: [_entry('a', docId: 'd1')]);
      await pump(tester, box, onOpenInvoice: (_) {});
      expect(find.text(_toVerify), findsOneWidget);
      expect(find.text(payment), findsNothing);
      expect(find.byKey(const Key('refused-open-invoice-a')), findsOneWidget);
    });

    for (final (name, fired, now, role, shown) in [
      ('après la fin', at(12, 23), at(12, 24), Role.caissierInterim, true),
      ('à la fin exacte', at(12, 22), at(12, 24), Role.caissierInterim, true),
      ('avant le début', at(11, 30), at(12, 24), Role.caissierInterim, true),
      ('dans la période', at(12, 10), at(12, 24), Role.caissierInterim, false),
      ('délai passé', at(12, 10), at(12, 30), Role.caissierInterim, true),
      ('autre rôle', at(12, 23), at(12, 30), Role.caissier, false),
    ]) {
      testWidgets('intérim, saisie $name', (tester) async {
        final box = await restarted(refused: [_entry('a', firedAtMs: fired)]);
        await pump(
          tester,
          box,
          me: interim(role),
          now: DateTime.fromMillisecondsSinceEpoch(now, isUtc: true),
        );
        expect(find.text(_redo), findsOneWidget);
        expect(find.text(ended), shown ? findsOneWidget : findsNothing);
      });
    }

    for (final (days, until) in [
      (0, 'si elles sont envoyées avant la fin'),
      (1, "jusqu'à 1 jour après la fin"),
      (3, "jusqu'à 3 jours après la fin"),
    ]) {
      testWidgets('intérim, délai de $days : le texte le dit', (tester) async {
        final box = await restarted(
          refused: [_entry('a', firedAtMs: at(12, 23))],
        );
        await pump(
          tester,
          box,
          me: interim(Role.caissierInterim, days),
          textScale: 1.6,
        );
        expect(
          find.text(
            'Votre intérim est terminé : seules les saisies faites pendant '
            'votre période sont acceptées, $until. '
            'Remettez-la à un responsable.',
          ),
          findsOneWidget,
        );
      });
    }

    for (final (day, shown) in [(24, false), (26, true)]) {
      testWidgets('délai de 3 jours, le $day/12 : '
          '${shown ? 'passé' : 'en cours'}', (tester) async {
        final box = await restarted(
          refused: [_entry('a', firedAtMs: at(12, 10))],
        );
        await pump(
          tester,
          box,
          me: interim(Role.caissierInterim, 3),
          now: DateTime.utc(2026, 12, day),
        );
        expect(
          find.textContaining('Votre intérim est terminé'),
          shown ? findsOneWidget : findsNothing,
        );
      });
    }

    testWidgets('intérim en cours, saisie d\'avant : pas dit terminé', (
      tester,
    ) async {
      final box = await restarted(
        refused: [_entry('a', firedAtMs: at(11, 30))],
      );
      await pump(tester, box, me: interim(), now: DateTime.utc(2026, 12, 10));
      expect(find.text(ended), findsNothing);
      expect(find.text('S${rule.substring(1)}'), findsOneWidget);
    });
  });

  testWidgets('copie d\'un déplacement refusée : l\'originale compte encore', (
    tester,
  ) async {
    final box = await restarted(refused: [_entry('a', move: _move)]);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: RefusedEntriesPage(outbox: box, uid: 'dir'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(_redo), findsNothing);
    expect(find.textContaining('Refaites le déplacement'), findsOneWidget);
  });

  group('bandeau de la coquille', () {
    late GatedFirestore db;
    late FakeAuthService auth;
    late CashServices cash;
    late String ws;
    late StreamController<LinkState> links;
    late Future<void> Function() waitForServer;

    setUp(() async {
      db = GatedFirestore();
      auth = FakeAuthService()..signedInUser = _dir;
      waitForServer = () async {};
      links = StreamController<LinkState>.broadcast();
      addTearDown(links.close);
      ws = await WorkspaceRepository(db)
          .createWorkspace(director: _dir, name: 'Radio', displayName: 'Awa');
    });

    Future<void> pumpApp(
      WidgetTester tester,
      Outbox? box, {
      LinkState link = LinkState.online,
      Size size = const Size(1000, 900),
      double textScale = 1,
      Future<bool> Function(String, String)? check,
    }) async {
      final real = CashServices.fromFirestore(db);
      cash = CashServices(
        books: real.books,
        operations: CheckedOperations(
          db,
          real.audit,
          pending: real.pendingWrites,
          outbox: box,
        )..check = check,
        transfers: real.transfers,
        payments: real.payments,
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
        outbox: box,
      );
      setView(tester, size, textScale);
      await tester.pumpWidget(
        LivreDeCaisseApp(
          home: AppRoot(
            services: AppServices(
              auth: auth,
              workspaces: WorkspaceRepository(db),
              session: FirestoreMemberSession(db),
              wipe: _FakeWipe(),
              organizations: OrganizationRepository(db),
              team: TeamRepository(db),
              cash: cash,
              lock: AppLock(),
              reminders: noReminders(cash),
              link: () => Stream.multi((l) {
                l.add(link);
                final sub = links.stream.listen(l.add);
                l.onCancel = sub.cancel;
              }),
              pendingWrites: () => cash.pendingWrites.count,
              waitForPendingWrites: () => waitForServer(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(HomeShell), findsOneWidget);
    }

    testWidgets('sans refus, ou sans file : pas de bandeau', (tester) async {
      await pumpApp(tester, Outbox(prefs));
      expect(find.textContaining('accepté'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpApp(tester, null);
      expect(find.textContaining('accepté'), findsNothing);
    });

    testWidgets("ouvre la page ; reste jusqu'à la dernière ligne fermée", (
      tester,
    ) async {
      final box = await restarted(
        refused: [
          _entry('a'),
          _entry('b', at: 2),
          _entry('autre', by: 'x'),
        ],
      );
      await pumpApp(tester, box);
      expect(find.text(_two), findsOneWidget);
      await tester.tap(find.text(_two));
      await tester.pumpAndSettle();
      expect(find.byType(RefusedEntriesPage), findsOneWidget);
      await tester.tap(find.byKey(const Key('refused-close-a')));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text(_one), findsOneWidget);
      // Visible aussi hors de l'accueil.
      await tester.tap(find.text('Journal').first);
      await tester.pumpAndSettle();
      expect(find.text(_one), findsOneWidget);
      await box.dismiss('b');
      await tester.pumpAndSettle();
      expect(find.textContaining('accepté'), findsNothing);
    });

    testWidgets('après un redémarrage : absente signalée, présente retirée', (
      tester,
    ) async {
      await db.doc('workspaces/$ws/books/b1/operations/la').set({'x': 1});
      final box = await restarted(
        pending: [
          _entry('la'),
          _entry('perdue', at: 2),
          _entry('autre', by: 'x'),
        ],
      );
      await pumpApp(tester, box);
      expect(find.text(_one), findsOneWidget);
      expect([for (final e in box.refused) e.opId], ['perdue']);
      expect([for (final e in box.pending) e.opId], ['autre']);
    });

    testWidgets('reçu après un redémarrage : le sien ou celui d\'un autre', (
      tester,
    ) async {
      for (final (id, at) in [('p1-1', 1), ('p2-1', 99)]) {
        await db.doc('workspaces/$ws/receipts/$id').set({
          'createdByUid': 'dir',
          'createdAt': at,
        });
      }
      final box = await restarted(
        pending: [
          _entry('p1-1', receipt: true),
          _entry('p2-1', at: 2, receipt: true),
        ],
      );
      await pumpApp(tester, box);
      expect(box.pending, isEmpty);
      expect([for (final e in box.refused) e.opId], ['p2-1']);
      expect(find.text(_one), findsOneWidget);
    });

    testWidgets('hors ligne : jugé seulement au retour du réseau', (
      tester,
    ) async {
      var waits = 0;
      waitForServer = () async => waits++;
      final box = await restarted(pending: [_entry('a')]);
      await pumpApp(tester, box, link: LinkState.offline);
      expect(waits, 0);
      expect(find.textContaining('accepté'), findsNothing);
      links.add(LinkState.online);
      await tester.pumpAndSettle();
      expect(waits, 1);
      expect(find.text(_one), findsOneWidget);
      // Une seule fois : plus rien à juger au retour suivant.
      links
        ..add(LinkState.offline)
        ..add(LinkState.online);
      await tester.pumpAndSettle();
      expect(waits, 1);
    });

    testWidgets("vérification manquée : reprise au retour du réseau", (
      tester,
    ) async {
      waitForServer = () async => throw StateError('coupure');
      final box = await restarted(pending: [_entry('a')]);
      await pumpApp(tester, box);
      expect(find.textContaining('accepté'), findsNothing);
      waitForServer = () async {};
      links.add(LinkState.online);
      await tester.pumpAndSettle();
      expect(find.text(_one), findsOneWidget);
    });

    /// Lance une saisie dont le test dicte la réponse.
    Completer<void> startRecord() {
      final gate = db.gate = Completer<void>();
      unawaited(
        cash.operations
            .record(
              ws,
              _director,
              bookId: 'b1',
              bookName: 'Caisse',
              kind: OpKind.entree,
              title: 'Don',
              currency: Currency.usd,
              amountCents: 1000,
              rateX100: 280000,
              date: DateTime(2026, 12, 21),
              categoryId: 'autre',
            )
            .then<void>((_) {}, onError: (Object _) {}),
      );
      return gate;
    }

    final denied = FirebaseException(
      plugin: 'firestore',
      code: 'permission-denied',
    );

    testWidgets('refus reçu en direct : bandeau aussitôt', (tester) async {
      await pumpApp(tester, Outbox(prefs));
      final gate = startRecord();
      // Un retour du réseau pendant l'envoi ne la juge pas.
      links.add(LinkState.online);
      await tester.pumpAndSettle();
      expect(find.textContaining('accepté'), findsNothing);
      gate.completeError(
        FirebaseException(plugin: 'firestore', code: 'permission-denied'),
      );
      await tester.pumpAndSettle();
      expect(find.text(_one), findsOneWidget);
    });

    /// Ferme puis rouvre l'application avec le compte [user].
    Future<Outbox> reopen(WidgetTester tester, AuthUser user) async {
      await tester.pumpWidget(const SizedBox.shrink());
      auth.signedInUser = user;
      final box = Outbox(prefs);
      await pumpApp(tester, box);
      return box;
    }

    Future<void> setStatus(WidgetTester tester, String uid, String s) async {
      await db.doc('workspaces/$ws/members/$uid').update({'status': s});
      await tester.pumpAndSettle();
    }

    testWidgets('déconnexion et révocation : gardées', (tester) async {
      final box = await restarted(refused: [_entry('a')]);
      await pumpApp(tester, box);
      await tester.tap(find.text('Se déconnecter'));
      await tester.pumpAndSettle();
      expect(find.byType(HomeShell), findsNothing);
      expect(Outbox(prefs).refused, hasLength(1));

      await reopen(tester, _dir);
      await setStatus(tester, 'dir', 'revoked');
      expect(find.byType(HomeShell), findsNothing);
      expect(Outbox(prefs).refused, hasLength(1));
    });

    testWidgets("deux personnes : la révocation de l'une n'efface rien", (
      tester,
    ) async {
      await db.doc('workspaces/$ws/members/cai').set(_cashier.toMap());
      // Awa a une saisie sans réponse, Bob un refus et une saisie en attente.
      final box = await restarted(
        pending: [
          _entry('awa'),
          _entry('bob', at: 2, by: 'cai'),
        ],
        refused: [_entry('lu', at: 3, by: 'cai')],
      );
      // Bob ne voit que les siennes ; hors ligne, rien n'est jugé.
      auth.signedInUser = _bob;
      await pumpApp(tester, box, link: LinkState.offline);
      expect(find.text(_one), findsOneWidget);
      await tester.tap(find.text(_one));
      await tester.pumpAndSettle();
      expect(find.textContaining('« lu »'), findsOneWidget);
      expect(find.textContaining('« awa »'), findsNothing);

      await setStatus(tester, 'cai', 'revoked');
      expect(find.byType(HomeShell), findsNothing);
      final kept = Outbox(prefs);
      expect([for (final e in kept.pending) e.opId], ['awa', 'bob']);
      expect([for (final e in kept.refused) e.opId], ['lu']);

      // Awa retrouve la sienne, et elle seule.
      final awas = await reopen(tester, _dir);
      expect(find.text(_one), findsOneWidget);
      expect([for (final e in awas.refused) e.opId], ['awa', 'lu']);
      expect([for (final e in awas.pending) e.opId], ['bob']);

      // L'accès de Bob revient : ses deux saisies aussi.
      await setStatus(tester, 'cai', 'active');
      await reopen(tester, _bob);
      expect(find.text(_two), findsOneWidget);
    });

    testWidgets('déplacement interrompu : jugé sur l\'audit de l\'originale', (
      tester,
    ) async {
      final original = db.doc('workspaces/$ws/books/b0/operations/o0');
      for (final (status, audit, text) in [
        ('active', null, "l'originale n'a pas été supprimée"),
        ('deleted', 'autre', 'la copie est peut-être en trop'),
        ('deleted', 'aud', null),
      ]) {
        await original.set({'status': status, 'lastAuditId': audit});
        final box = await restarted(pending: [_entry('a', move: _move)]);
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpApp(tester, box, check: (_, _) async => true);
        expect(box.pending, isEmpty);
        if (text == null) {
          expect(box.refused, isEmpty);
          expect(find.textContaining('à vérifier'), findsNothing);
          continue;
        }
        await tester.tap(find.text('1 saisie à vérifier'));
        await tester.pumpAndSettle();
        expect(find.textContaining(text), findsOneWidget);
        await box.dismiss('a');
      }
    });

    testWidgets('accès au livre retiré : « à vérifier », pas « refusée »', (
      tester,
    ) async {
      final box = await restarted(pending: [_entry('a')]);
      await pumpApp(
        tester,
        box,
        check: (_, _) async =>
            throw FirebaseException(plugin: 'f', code: 'permission-denied'),
      );
      expect(find.text('1 saisie à vérifier'), findsOneWidget);
      expect(find.textContaining('accepté'), findsNothing);
      await tester.tap(find.text('1 saisie à vérifier'));
      await tester.pumpAndSettle();
      expect(find.text(_toVerify), findsOneWidget);
    });

    testWidgets('livre retiré pendant un envoi : bandeau sans nouvel événement '
        'réseau', (tester) async {
      await pumpApp(tester, Outbox(prefs), check: (_, _) async => throw denied);
      final gate = startRecord();
      await tester.pumpAndSettle();
      expect(find.textContaining('à vérifier'), findsNothing);
      gate.completeError(denied);
      await tester.pumpAndSettle();
      expect(find.text('1 saisie à vérifier'), findsOneWidget);
    });

    testWidgets('issue inconnue pendant une vérification : reprise ensuite', (
      tester,
    ) async {
      final slow = Completer<bool>();
      final box = await restarted(pending: [_entry('vieille')]);
      await pumpApp(
        tester,
        box,
        check: (_, o) =>
            o == 'vieille' ? slow.future : Future<bool>.error(denied),
      );
      final gate = startRecord();
      await tester.pumpAndSettle();
      gate.completeError(denied);
      await tester.pumpAndSettle();
      expect(box.pending, hasLength(2));
      slow.complete(true);
      await tester.pumpAndSettle();
      expect(box.pending, isEmpty);
      expect(find.text('1 saisie à vérifier'), findsOneWidget);
    });

    testWidgets('déconnexion pendant la vérification : rien de signalé', (
      tester,
    ) async {
      final slow = Completer<bool>();
      final box = await restarted(pending: [_entry('a')]);
      await pumpApp(tester, box, check: (_, _) => slow.future);
      await tester.tap(find.text('Se déconnecter'));
      await tester.pumpAndSettle();
      expect(find.byType(HomeShell), findsNothing);
      // Refusée parce que plus personne n'est connecté.
      slow.completeError(denied);
      await tester.pumpAndSettle();
      expect([for (final e in box.pending) e.opId], ['a']);
      expect(box.refused, isEmpty);
    });

    testWidgets('bandeau : plusieurs à vérifier, puis liste mêlée', (
      tester,
    ) async {
      final box = await restarted(
        pending: [_entry('c', at: 3)],
        toVerify: [_entry('a'), _entry('b', at: 2)],
      );
      await pumpApp(
        tester,
        box,
        link: LinkState.offline,
        size: const Size(360, 640),
        textScale: 1.5,
      );
      expect(find.text('2 saisies à vérifier'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await box.refuse('c');
      await tester.pumpAndSettle();
      expect(find.text("3 saisies n'ont pas été acceptées"), findsOneWidget);
      expect(find.textContaining('à vérifier'), findsNothing);
    });

    testWidgets('360×640, texte ×1,5 : le bandeau ne déborde pas', (
      tester,
    ) async {
      final box = await restarted(
        refused: [for (var i = 1; i <= 12; i++) _entry('op$i', at: i)],
      );
      await pumpApp(tester, box, size: const Size(360, 640), textScale: 1.5);
      expect(tester.takeException(), isNull);
      final banner = find.byKey(const Key('refused-banner'));
      expect(tester.getSize(banner).height, greaterThanOrEqualTo(48));
      await tester.tap(find.text("12 saisies n'ont pas été acceptées"));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(RefusedEntriesPage), findsOneWidget);
    });
  });
}
