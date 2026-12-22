import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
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

/// Dépôt dont le rétablissement attend un signal du test.
class _GatedTeam extends TeamRepository {
  _GatedTeam(super.db);

  final Completer<void> gate = Completer<void>();
  int restoreCalls = 0;

  @override
  Future<void> restore(String ws, String uid) async {
    restoreCalls++;
    await gate.future;
    return super.restore(ws, uid);
  }
}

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
            books: CashServices.fromFirestore(db).books,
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

  testWidgets('une fiche illisible est ignorée et signalée', (tester) async {
    await db.doc('workspaces/$_ws/members/bad').set({'role': 42});
    await pumpPage(tester);

    expect(find.text('Awa'), findsOneWidget);
    expect(find.byKey(const Key('skipped-members-notice')), findsOneWidget);
    expect(
      find.text('1 fiche de membre illisible — liste incomplète'),
      findsOneWidget,
    );
  });

  testWidgets('Révoquer puis Rétablir changent le statut', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.byKey(const Key('revoke-cai')));
    await tester.pumpAndSettle();
    expect(find.text("Retirer l'accès de Awa ?"), findsOneWidget);
    expect(
      find.text(
        'Son appareil sera déconnecté et ses données locales effacées.',
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Retirer'));
    await tester.pumpAndSettle();
    expect((await raw('cai'))['status'], 'revoked');
    expect(find.byKey(const Key('restore-cai')), findsOneWidget);

    await tester.tap(find.byKey(const Key('restore-rev')));
    await tester.pumpAndSettle();
    expect((await raw('rev'))['status'], 'active');
  });

  testWidgets('Révoquer puis « Annuler » ne change rien', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.byKey(const Key('revoke-cai')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Annuler'));
    await tester.pumpAndSettle();
    expect((await raw('cai'))['status'], 'active');
    expect(find.byKey(const Key('revoke-cai')), findsOneWidget);
  });

  testWidgets('action en cours : boutons du membre désactivés', (tester) async {
    final gated = _GatedTeam(db);
    team = gated;
    await pumpPage(tester);
    await tester.tap(find.byKey(const Key('restore-rev')));
    await tester.pump();
    final button = tester.widget<OutlinedButton>(
      find.byKey(const Key('restore-rev')),
    );
    expect(button.onPressed, isNull);
    await tester.tap(find.byKey(const Key('restore-rev')));
    await tester.pump();
    expect(gated.restoreCalls, 1);
    gated.gate.complete();
    await tester.pumpAndSettle();
    expect((await raw('rev'))['status'], 'active');
    expect(gated.restoreCalls, 1);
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
    await tester.tap(find.byKey(const Key('copy-code')));
    await tester.pumpAndSettle();
    expect(copied, code);
  });

  group('invitations en attente', () {
    late String pending;

    setUp(() async {
      final i = await workspaces.createInvite(
        workspaceId: _ws,
        createdByUid: 'dir',
        email: 'attente@radio.cd',
        role: Role.caissier,
      );
      pending = i.code;
      await workspaces
          .createInvite(
            workspaceId: _ws,
            createdByUid: 'dir',
            email: 'utilisee@radio.cd',
            role: Role.caissier,
          )
          .then(
            (u) => db.doc('workspaces/$_ws/invites/${u.code}').update({
              'status': 'used',
              'claimedByUid': 'x',
            }),
          );
    });

    testWidgets('liste les invitations en attente seulement', (tester) async {
      await pumpPage(tester);
      expect(find.text('Invitations en attente'), findsOneWidget);
      expect(find.text('attente@radio.cd'), findsOneWidget);
      expect(find.textContaining('Code : $pending'), findsOneWidget);
      expect(find.text('utilisee@radio.cd'), findsNothing);
    });

    testWidgets('« Copier » copie le code de l\'invitation', (tester) async {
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
      await tester.tap(find.byKey(Key('copy-invite-$pending')));
      await tester.pumpAndSettle();
      expect(copied, pending);
    });

    testWidgets('« Annuler » demande confirmation puis supprime', (
      tester,
    ) async {
      await pumpPage(tester);
      await tester.tap(find.byKey(Key('cancel-invite-$pending')));
      await tester.pumpAndSettle();
      expect(
        find.text("Annuler l'invitation de attente@radio.cd ?"),
        findsOneWidget,
      );
      await tester.tap(find.text('Non'));
      await tester.pumpAndSettle();
      expect(
        (await db.doc('workspaces/$_ws/invites/$pending').get()).exists,
        isTrue,
      );

      await tester.tap(find.byKey(Key('cancel-invite-$pending')));
      await tester.pumpAndSettle();
      await tester.tap(find.text("Annuler l'invitation"));
      await tester.pumpAndSettle();
      expect(
        (await db.doc('workspaces/$_ws/invites/$pending').get()).exists,
        isFalse,
      );
      expect(find.text('attente@radio.cd'), findsNothing);
      expect(find.text('Aucune invitation en attente.'), findsOneWidget);
    });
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
