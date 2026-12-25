import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/domain/audit_entry.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/audit_page.dart';

const _ws = 'w1';

AuditEntry _e(
  String id, {
  DateTime? at,
  String name = 'Chadrack',
  Role role = Role.directeur,
  bool asInterim = false,
  AuditAction action = AuditAction.rateSet,
  String detail = '',
}) => AuditEntry(
  id: id,
  at: at,
  uid: 'u-$id',
  name: name,
  role: role,
  asInterim: asInterim,
  action: action,
  bookId: null,
  targetId: null,
  detail: detail,
);

/// Journal factice : sert `all` (déjà trié du plus récent au plus ancien),
/// tronqué à la limite demandée, et compte les abonnements.
class _FakeAudit extends AuditLog {
  _FakeAudit(this.all) : super(FakeFirebaseFirestore());

  final List<AuditEntry> all;
  final limits = <int>[];
  int cancelled = 0;
  Stream<RecentAudit>? forced;

  /// Pour chaque appel : (entrées lisibles, documents lus) ou une erreur.
  RecentAudit Function(int limit)? serve;
  Object? Function(int limit)? failOn;

  @override
  Stream<RecentAudit> watchRecentPage(String ws, {int limit = 100}) {
    limits.add(limit);
    if (forced != null) return forced!;
    final c = StreamController<RecentAudit>(onCancel: () => cancelled++);
    final err = failOn?.call(limit);
    if (err != null) {
      c.addError(err);
    } else if (serve != null) {
      c.add(serve!(limit));
    } else {
      final t = all.take(limit).toList();
      c.add(RecentAudit(t, t.length));
    }
    return c.stream;
  }
}

Future<void> _pump(
  WidgetTester tester,
  AuditLog audit, {
  Size size = const Size(800, 1400),
  double textScale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(
            size: size,
            textScaler: TextScaler.linear(textScale),
          ),
          child: AuditPage(workspaceId: _ws, audit: audit),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

final _t1 = DateTime(2026, 12, 21, 14, 5);

void main() {
  testWidgets('liste vide', (tester) async {
    await _pump(tester, _FakeAudit([]));
    expect(find.text("Aucune action tracée pour l'instant"), findsOneWidget);
    expect(find.text('Voir plus'), findsNothing);
  });

  testWidgets('chargement : pastille de progression', (tester) async {
    final audit = _FakeAudit([])
      ..forced = StreamController<RecentAudit>().stream;
    await _pump(tester, audit);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  testWidgets('ordre : du plus récent au plus ancien', (tester) async {
    await _pump(
      tester,
      _FakeAudit([
        _e('a', name: 'Alice', at: DateTime(2026, 12, 21, 14, 5)),
        _e('b', name: 'Bob', at: DateTime(2026, 12, 20, 9, 30)),
        _e('c', name: 'Carole', at: DateTime(2026, 12, 19, 8, 0)),
      ]),
    );
    final ys = [
      for (final n in ['Alice', 'Bob', 'Carole'])
        tester.getTopLeft(find.text(n)).dy,
    ];
    expect(ys[0] < ys[1] && ys[1] < ys[2], isTrue);
    expect(find.text('21/12/2026 à 14:05'), findsOneWidget);
    expect(find.text('20/12/2026 à 09:30'), findsOneWidget);
    expect(find.text('19/12/2026 à 08:00'), findsOneWidget);
  });

  testWidgets('une phrase française distincte par action', (tester) async {
    const expected = {
      AuditAction.bookCreated: 'a créé un livre',
      AuditAction.bookUpdated: 'a modifié un livre',
      AuditAction.bookAccessChanged: "a changé l'accès aux livres d'un membre",
      AuditAction.rateSet: 'a fixé le taux du jour',
      AuditAction.operationEdited: 'a modifié une opération',
      AuditAction.operationDeleted: 'a supprimé une opération',
      AuditAction.transferCancelled: 'a annulé un transfert',
      AuditAction.closureValidated: 'a validé une clôture de caisse',
      AuditAction.closureDeleted: 'a supprimé une clôture de caisse',
      AuditAction.documentCreated: 'Document créé',
      AuditAction.documentEdited: 'Document modifié',
      AuditAction.documentCancelled: 'Document annulé',
      AuditAction.verificationWithdrawn: 'QR retiré',
      AuditAction.verificationRestored: 'QR rétabli',
      AuditAction.receiptCancelled: 'Reçu annulé',
      AuditAction.receiptRenumbered: 'Numéro de reçu corrigé',
      AuditAction.operationsImported: 'a importé un historique CashBook',
      AuditAction.debtEdited: 'Dette modifiée',
      AuditAction.debtCancelled: 'Dette annulée',
    };
    expect(expected.values.toSet().length, AuditAction.values.length);
    await _pump(
      tester,
      _FakeAudit([
        for (final a in AuditAction.values) _e(a.name, action: a, at: _t1),
      ]),
    );
    for (final s in expected.values) {
      expect(find.text(s, skipOffstage: false), findsOneWidget, reason: s);
    }
  });

  testWidgets('nom, rôle, détail et mention intérim', (tester) async {
    await _pump(
      tester,
      _FakeAudit([
        _e(
          'a',
          name: 'Chadrack',
          role: Role.chargeFinances,
          at: _t1,
          detail: 'Taux 2 845,50 FC',
        ),
        _e('b', name: 'Dora', role: Role.caissier, asInterim: true, at: _t1),
      ]),
    );
    expect(find.text('Chadrack'), findsOneWidget);
    expect(find.text('Chargé des finances'), findsOneWidget);
    expect(find.text('Taux 2 845,50 FC'), findsOneWidget);
    expect(find.text('Caissier'), findsOneWidget);
    expect(find.text('En intérim'), findsOneWidget);
  });

  testWidgets('horodatage inconnu : en attente de synchronisation', (
    tester,
  ) async {
    await _pump(tester, _FakeAudit([_e('a')]));
    expect(find.text('En attente de synchronisation'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('libellé sémantique naturel', (tester) async {
    final handle = tester.ensureSemantics();
    await _pump(tester, _FakeAudit([_e('a', at: _t1)]));
    expect(
      find.bySemanticsLabel(
        'Chadrack, Directeur, a fixé le taux du jour, le 21/12/2026 à 14:05',
      ),
      findsOneWidget,
    );
    handle.dispose();
  });

  testWidgets('« Voir plus » seulement si le nombre égale la limite', (
    tester,
  ) async {
    final few = _FakeAudit([for (var i = 0; i < 99; i++) _e('$i', at: _t1)]);
    await _pump(tester, few);
    expect(find.text('Voir plus', skipOffstage: false), findsNothing);

    final exact = _FakeAudit([for (var i = 0; i < 100; i++) _e('$i', at: _t1)]);
    await _pump(tester, exact);
    await tester.scrollUntilVisible(find.text('Voir plus'), 500);
    expect(find.text('Voir plus'), findsOneWidget);
  });

  testWidgets('« Voir plus » charge 100 de plus et annule l’ancien flux', (
    tester,
  ) async {
    final audit = _FakeAudit([
      for (var i = 0; i < 150; i++) _e('$i', name: 'N$i', at: _t1),
    ]);
    await _pump(tester, audit);
    expect(audit.limits, [100]);
    await tester.scrollUntilVisible(find.text('Voir plus'), 500);
    await tester.tap(find.text('Voir plus'));
    await tester.pump();
    await tester.pump();
    expect(audit.limits, [100, 200]);
    expect(audit.cancelled, 1);
    // 150 entrées < 200 : plus de bouton.
    await tester.scrollUntilVisible(find.text('N149'), 500);
    expect(find.text('Voir plus'), findsNothing);
    // Une reconstruction ne se réabonne pas.
    await tester.pump(const Duration(seconds: 1));
    expect(audit.limits, [100, 200]);
  });

  testWidgets('abonnement annulé à la fermeture de la page', (tester) async {
    final audit = _FakeAudit([_e('a', at: _t1)]);
    await _pump(tester, audit);
    await tester.pumpWidget(const SizedBox());
    expect(audit.cancelled, 1);
  });

  testWidgets('permission refusée : message du rôle', (tester) async {
    final audit = _FakeAudit([])
      ..forced = Stream.error(
        FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'),
      );
    await _pump(tester, audit);
    expect(find.text('Le journal est réservé au Directeur.'), findsOneWidget);
  });

  testWidgets('autre erreur : message générique', (tester) async {
    final audit = _FakeAudit([])..forced = Stream.error(StateError('x'));
    await _pump(tester, audit);
    expect(
      find.text('Impossible de charger le journal. Réessayez.'),
      findsOneWidget,
    );
  });

  for (final size in [const Size(360, 640), const Size(1200, 800)]) {
    testWidgets(
      'pas de débordement à ${size.width}×${size.height}, texte ×1,5',
      (tester) async {
        await _pump(
          tester,
          _FakeAudit([
            _e(
              'a',
              name: 'Un nom très très long écrit librement par le client' * 2,
              role: Role.caissierInterim,
              asInterim: true,
              at: _t1,
              action: AuditAction.bookAccessChanged,
              detail: 'Détail très long ' * 18,
            ),
            _e('b'),
            for (var i = 0; i < 100; i++) _e('$i', at: _t1),
          ]),
          size: size,
          textScale: 1.5,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('entrées illisibles ignorées : bonnes entrées en ordre, '
      '« Voir plus » selon les documents lus', (tester) async {
    final audit = _FakeAudit([])
      ..serve = (limit) => RecentAudit([
        for (var i = 0; i < 97; i++) _e('$i', name: 'N$i', at: _t1),
      ], 100);
    await _pump(tester, audit);
    expect(
      find.text('Impossible de charger le journal. Réessayez.'),
      findsNothing,
    );
    expect(find.text('N0'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Voir plus'), 500);
    expect(find.text('Voir plus'), findsOneWidget);
  });

  testWidgets('« Voir plus » : le pied reste, avec la liste, pendant le '
      'chargement', (tester) async {
    final c = StreamController<RecentAudit>();
    final audit = _FakeAudit([]);
    audit.serve = (limit) => RecentAudit([
      for (var i = 0; i < 100; i++) _e('$i', name: 'N$i', at: _t1),
    ], 100);
    await _pump(tester, audit);
    await tester.scrollUntilVisible(find.text('Voir plus'), 500);
    audit.forced = c.stream;
    await tester.tap(find.text('Voir plus'));
    await tester.pump();
    expect(
      find.byType(CircularProgressIndicator, skipOffstage: false),
      findsOneWidget,
    );
    expect(find.text('Voir plus'), findsNothing);
    expect(find.text('N99', skipOffstage: false), findsOneWidget);
    await c.close();
  });

  testWidgets('échec de la suite : liste gardée, message, bouton, limite '
      'restaurée', (tester) async {
    final audit = _FakeAudit([
      for (var i = 0; i < 150; i++) _e('$i', name: 'N$i', at: _t1),
    ])..failOn = (limit) => limit == 200 ? StateError('x') : null;
    await _pump(tester, audit);
    await tester.scrollUntilVisible(find.text('Voir plus'), 500);
    await tester.tap(find.text('Voir plus'));
    await tester.pump();
    await tester.pump();
    expect(audit.limits, [100, 200, 100]);
    expect(
      find.text('Impossible de charger le journal. Réessayez.'),
      findsNothing,
    );
    expect(find.text('N99', skipOffstage: false), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Voir plus'), 500);
    expect(find.text('Impossible de charger la suite.'), findsOneWidget);
    expect(find.text('Voir plus'), findsOneWidget);
    // Nouvel essai : la limite repart de 100 → 200.
    audit.failOn = null;
    await tester.tap(find.text('Voir plus'));
    await tester.pump();
    await tester.pump();
    expect(audit.limits.last, 200);
    expect(find.text('Impossible de charger la suite.'), findsNothing);
  });
}
