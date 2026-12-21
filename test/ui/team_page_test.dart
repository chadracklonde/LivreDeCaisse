import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/team_repository.dart';
import 'package:livre_de_caisse/data/workspace_repository.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/team_page.dart';

const _ws = 'w1';

Member _m(
  String uid,
  String name,
  Role role, {
  MemberStatus status = MemberStatus.active,
}) => Member(
  uid: uid,
  displayName: name,
  email: '$uid@radio.cd',
  role: role,
  status: status,
  interimFrom: role == Role.caissierInterim ? DateTime.utc(2026, 12, 1) : null,
  interimUntil: role == Role.caissierInterim
      ? DateTime.utc(2026, 12, 15)
      : null,
);

final _director = _m('dir', 'Le Directeur', Role.directeur);

void main() {
  late FakeFirebaseFirestore db;
  late TeamRepository team;
  late WorkspaceRepository workspaces;
  late List<DateTime?> nextDates;

  setUp(() async {
    db = FakeFirebaseFirestore();
    team = TeamRepository(db);
    workspaces = WorkspaceRepository(db);
    nextDates = [];
    for (final m in [
      _director,
      _m('cai', 'Awa', Role.caissier),
      _m('rev', 'Bola', Role.chargeFinances, status: MemberStatus.revoked),
      _m('int', 'Chantal', Role.caissierInterim),
    ]) {
      await db.doc('workspaces/$_ws/members/${m.uid}').set(m.toMap());
    }
  });

  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: Scaffold(
          body: TeamPage(
            me: _director,
            team: team,
            workspaces: workspaces,
            workspaceId: _ws,
            pickDate: (context, {required initial, required help}) async =>
                nextDates.isEmpty ? null : nextDates.removeAt(0),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<Map<String, dynamic>> raw(String uid) async =>
      (await db.doc('workspaces/$_ws/members/$uid').get()).data()!;

  testWidgets('liste les membres ; la ligne du Directeur est protégée', (
    tester,
  ) async {
    await pumpPage(tester);

    expect(find.text('Le Directeur'), findsOneWidget);
    expect(find.text('Awa'), findsOneWidget);
    expect(find.text('Bola'), findsOneWidget);
    expect(find.text('Chantal'), findsOneWidget);

    expect(find.byKey(const Key('revoke-dir')), findsNothing);
    expect(find.byKey(const Key('role-dir')), findsNothing);
    expect(find.byKey(const Key('restore-dir')), findsNothing);

    expect(find.byKey(const Key('role-cai')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('revoke-cai')),
        matching: find.text('Révoquer'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('restore-rev')),
        matching: find.text('Rétablir'),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const Key('revoke-rev')), findsNothing);
    expect(find.byKey(const Key('interim-int')), findsOneWidget);
    expect(find.byKey(const Key('interim-cai')), findsNothing);
    expect(find.textContaining('Révoqué'), findsOneWidget);
  });

  testWidgets('Révoquer puis Rétablir changent le statut', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.byKey(const Key('revoke-cai')));
    await tester.pumpAndSettle();
    expect((await raw('cai'))['status'], 'revoked');
    expect(find.byKey(const Key('restore-cai')), findsOneWidget);

    await tester.tap(find.byKey(const Key('restore-rev')));
    await tester.pumpAndSettle();
    expect((await raw('rev'))['status'], 'active');
  });

  testWidgets('le sélecteur de rôle change le rôle, sans Directeur', (
    tester,
  ) async {
    await pumpPage(tester);
    await tester.tap(find.byKey(const Key('role-cai')));
    await tester.pumpAndSettle();
    expect(find.text('Directeur'), findsNothing);
    await tester.tap(find.text('Chargé des finances').last);
    await tester.pumpAndSettle();
    expect((await raw('cai'))['role'], 'chargeFinances');
  });

  testWidgets('passer un membre en intérim demande la période', (tester) async {
    await pumpPage(tester);
    nextDates = [DateTime(2027, 5, 2), DateTime(2027, 5, 9)];
    await tester.tap(find.byKey(const Key('role-cai')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Caissier par intérim').last);
    await tester.pumpAndSettle();
    final data = await raw('cai');
    expect(data['role'], 'caissierInterim');
    expect(data['interimFrom'], dateToMs(DateTime(2027, 5, 2)));
    expect(data['interimUntil'], dateToMs(DateTime(2027, 5, 9)));
  });

  testWidgets('annuler le choix des dates ne change pas le rôle', (
    tester,
  ) async {
    await pumpPage(tester);
    await tester.tap(find.byKey(const Key('role-cai')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Caissier par intérim').last);
    await tester.pumpAndSettle();
    expect((await raw('cai'))['role'], 'caissier');
  });

  group('bornes du sélecteur de date', () {
    final today = DateTime(2026, 12, 21);

    test('par défaut : un an avant, trois ans après', () {
      final (first, last) = datePickerBounds(DateTime(2026, 12, 25), today);
      expect(first, DateTime(2025));
      expect(last, DateTime(2029));
    });

    test('une date ancienne reste choisissable', () {
      final old = DateTime(2020, 3, 4, 15, 30);
      final (first, last) = datePickerBounds(old, today);
      expect(first, DateTime(2020, 3, 4));
      expect(first.isAfter(old), isFalse);
      expect(last, DateTime(2029));
    });

    test('une date lointaine reste choisissable', () {
      final far = DateTime(2035, 6, 1);
      final (first, last) = datePickerBounds(far, today);
      expect(first, DateTime(2025));
      expect(last.isBefore(far), isFalse);
    });
  });

  testWidgets("modifie la période d'un intérimaire", (tester) async {
    await pumpPage(tester);
    nextDates = [DateTime(2027, 1, 4), DateTime(2027, 1, 9)];
    await tester.tap(find.byKey(const Key('interim-int')));
    await tester.pumpAndSettle();
    final data = await raw('int');
    expect(data['interimFrom'], dateToMs(DateTime(2027, 1, 4)));
    expect(data['interimUntil'], dateToMs(DateTime(2027, 1, 9)));
  });

  testWidgets('invitation simple : affiche le code et le copie', (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await pumpPage(tester);
    await tester.enterText(
      find.byKey(const Key('invite-email')),
      'Nouveau@Radio.cd',
    );
    await tester.tap(find.byKey(const Key('invite-submit')));
    await tester.pumpAndSettle();

    final invites = await db.collection('workspaces/$_ws/invites').get();
    expect(invites.docs, hasLength(1));
    final code = invites.docs.single.id;
    expect(invites.docs.single.data()['email'], 'nouveau@radio.cd');
    expect(invites.docs.single.data()['role'], 'caissier');
    expect(invites.docs.single.data()['createdByUid'], 'dir');

    expect(find.text(code), findsOneWidget);
    expect(find.textContaining('Transmettez ce code'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Copier'));
    await tester.pumpAndSettle();
    expect(copied, code);
  });

  testWidgets("l'intérim exige les deux dates, la fin après le début", (
    tester,
  ) async {
    await pumpPage(tester);
    await tester.enterText(find.byKey(const Key('invite-email')), 'i@radio.cd');
    await tester.tap(find.byKey(const Key('invite-role')));
    await tester.pumpAndSettle();
    expect(find.text('Directeur'), findsNothing);
    await tester.tap(find.text('Caissier par intérim').last);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('invite-from')), findsOneWidget);
    expect(find.byKey(const Key('invite-until')), findsOneWidget);

    // Sans dates : refusé.
    await tester.tap(find.byKey(const Key('invite-submit')));
    await tester.pumpAndSettle();
    expect(
      find.text("Choisissez les dates de début et de fin de l'intérim."),
      findsOneWidget,
    );

    // Fin avant le début : refusé.
    nextDates = [DateTime(2027, 2, 10)];
    await tester.tap(find.byKey(const Key('invite-from')));
    await tester.pumpAndSettle();
    nextDates = [DateTime(2027, 2, 10)];
    await tester.tap(find.byKey(const Key('invite-until')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('invite-submit')));
    await tester.pumpAndSettle();
    expect(
      find.text("La fin de l'intérim doit suivre son début."),
      findsOneWidget,
    );
    expect(
      (await db.collection('workspaces/$_ws/invites').get()).docs,
      isEmpty,
    );

    nextDates = [DateTime(2027, 2, 20)];
    await tester.tap(find.byKey(const Key('invite-until')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('invite-submit')));
    await tester.pumpAndSettle();

    final invites = await db.collection('workspaces/$_ws/invites').get();
    expect(invites.docs, hasLength(1));
    final data = invites.docs.single.data();
    expect(data['role'], 'caissierInterim');
    expect(data['interimFrom'], dateToMs(DateTime(2027, 2, 10)));
    expect(data['interimUntil'], dateToMs(DateTime(2027, 2, 20)));
    expect(find.text(invites.docs.single.id), findsOneWidget);
  });

  testWidgets('adresse e-mail vide : message en français', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.byKey(const Key('invite-submit')));
    await tester.pumpAndSettle();
    expect(find.text('Saisissez une adresse e-mail valide.'), findsOneWidget);
  });
}
