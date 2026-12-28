import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/data/auth_service.dart';
import 'package:livre_de_caisse/data/workspace_repository.dart';
import 'package:livre_de_caisse/domain/invite.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';

const _director = AuthUser(uid: 'dir1', email: 'directeur@radio.cd');
const _alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

void main() {
  late FakeFirebaseFirestore db;
  late WorkspaceRepository repo;

  setUp(() {
    db = FakeFirebaseFirestore();
    repo = WorkspaceRepository(db);
  });

  Future<String> makeWorkspace() => repo.createWorkspace(
    director: _director,
    name: 'Radio',
    displayName: 'Le Directeur',
  );

  group('createWorkspace', () {
    test('crée config/app, l\'espace et le membre directeur actif', () async {
      expect(await repo.currentWorkspaceId(), isNull);
      final id = await makeWorkspace();

      expect((await db.doc('config/app').get()).data(), {'workspaceId': id});
      expect(await repo.currentWorkspaceId(), id);
      final ws = (await db.doc('workspaces/$id').get()).data()!;
      expect(ws['name'], 'Radio');
      expect(ws['ownerId'], 'dir1');
      final m = Member.fromMap(
        'dir1',
        (await db.doc('workspaces/$id/members/dir1').get()).data()!,
      );
      expect(m.role, Role.directeur);
      expect(m.status, MemberStatus.active);
      expect(m.displayName, 'Le Directeur');
      expect(m.email, 'directeur@radio.cd');
    });

    test(
      'un second appel lève WorkspaceAlreadyExists et ne modifie rien',
      () async {
        final id = await makeWorkspace();
        await expectLater(
          repo.createWorkspace(
            director: const AuthUser(uid: 'autre', email: 'x@y.cd'),
            name: 'Autre',
            displayName: 'Autre',
          ),
          throwsA(isA<WorkspaceAlreadyExists>()),
        );
        expect(await repo.currentWorkspaceId(), id);
        expect((await db.doc('workspaces/$id').get()).data()!['name'], 'Radio');
        expect((await db.collection('workspaces').get()).docs, hasLength(1));
        expect(
          (await db.doc('workspaces/$id/members/autre').get()).exists,
          isFalse,
        );
      },
    );
  });

  group('createInvite', () {
    test(
      'code de 10 caractères de l\'alphabet, adresse nettoyée, stocké',
      () async {
        final id = await makeWorkspace();
        final inv = await repo.createInvite(
          workspaceId: id,
          createdByUid: 'dir1',
          email: '  Jean.Dupont@Radio.CD ',
          role: Role.caissier,
          bookIds: ['b1'],
        );
        expect(inv.code, hasLength(10));
        expect(inv.code.split('').every(_alphabet.contains), isTrue);
        expect(inv.email, 'jean.dupont@radio.cd');
        expect(inv.status, InviteStatus.pending);
        final stored = Invite.fromMap(
          inv.code,
          (await db.doc('workspaces/$id/invites/${inv.code}').get()).data()!,
        );
        expect(stored.email, 'jean.dupont@radio.cd');
        expect(stored.bookIds, ['b1']);
        expect(stored.role, Role.caissier);
        expect(stored.interimFrom, isNull);
      },
    );

    test('refuse Role.directeur', () async {
      final id = await makeWorkspace();
      await expectLater(
        repo.createInvite(
          workspaceId: id,
          createdByUid: 'dir1',
          email: 'a@b.cd',
          role: Role.directeur,
        ),
        throwsArgumentError,
      );
    });

    test('intérim : dates obligatoires et fin > début', () async {
      final id = await makeWorkspace();
      final from = DateTime.utc(2026, 1, 1);
      Future<Invite> go({DateTime? f, DateTime? u}) => repo.createInvite(
        workspaceId: id,
        createdByUid: 'dir1',
        email: 'a@b.cd',
        role: Role.caissierInterim,
        interimFrom: f,
        interimUntil: u,
      );
      await expectLater(go(), throwsArgumentError);
      await expectLater(go(f: from), throwsArgumentError);
      await expectLater(go(u: from), throwsArgumentError);
      await expectLater(go(f: from, u: from), throwsArgumentError);
      await expectLater(
        go(f: from, u: from.subtract(const Duration(days: 1))),
        throwsArgumentError,
      );
      final ok = await go(f: from, u: from.add(const Duration(days: 7)));
      expect(ok.interimFrom, from);
      expect(ok.interimUntil, from.add(const Duration(days: 7)));
    });

    test('hors intérim, les dates sont ignorées', () async {
      final id = await makeWorkspace();
      final inv = await repo.createInvite(
        workspaceId: id,
        createdByUid: 'dir1',
        email: 'a@b.cd',
        role: Role.chargeFinances,
        interimFrom: DateTime.utc(2026, 1, 1),
        interimUntil: DateTime.utc(2026, 2, 1),
      );
      expect(inv.interimFrom, isNull);
      expect(inv.interimUntil, isNull);
      expect(inv.interimGraceDays, isNull);
      final data = (await db.doc('workspaces/$id/invites/${inv.code}').get())
          .data()!;
      expect(data.containsKey('interimGraceDays'), isFalse);
    });

    test('délai d\'envoi : 7 jours par défaut, de 0 à 30', () async {
      final id = await makeWorkspace();
      Future<Object?> stored({int? days}) async {
        final from = DateTime.utc(2026, 1, 1), until = DateTime.utc(2026, 1, 8);
        final inv = days == null
            ? await repo.createInvite(
                workspaceId: id,
                createdByUid: 'dir1',
                email: 'a@b.cd',
                role: Role.caissierInterim,
                interimFrom: from,
                interimUntil: until,
              )
            : await repo.createInvite(
                workspaceId: id,
                createdByUid: 'dir1',
                email: 'a@b.cd',
                role: Role.caissierInterim,
                interimFrom: from,
                interimUntil: until,
                graceDays: days,
              );
        final snap = await db.doc('workspaces/$id/invites/${inv.code}').get();
        expect(inv.interimGraceDays, snap.data()!['interimGraceDays']);
        return snap.data()!['interimGraceDays'];
      }

      expect(await stored(), 7);
      for (final n in [0, 3, 30]) {
        expect(await stored(days: n), n);
      }
      final before = await db.collection('workspaces/$id/invites').get();
      for (final n in [-1, 31]) {
        await expectLater(stored(days: n), throwsArgumentError);
      }
      final after = await db.collection('workspaces/$id/invites').get();
      expect(after.docs, hasLength(before.docs.length));
    });
  });

  group('claimInvite', () {
    test(
      'crée le membre (rôle, livres, période) et marque l\'invitation',
      () async {
        final id = await makeWorkspace();
        final from = DateTime.utc(2026, 1, 1), until = DateTime.utc(2026, 1, 8);
        final inv = await repo.createInvite(
          workspaceId: id,
          createdByUid: 'dir1',
          email: 'Marie@Radio.cd',
          role: Role.caissierInterim,
          bookIds: ['b1', 'b2'],
          interimFrom: from,
          interimUntil: until,
        );
        final member = await repo.claimInvite(
          workspaceId: id,
          user: const AuthUser(uid: 'u2', email: ' MARIE@radio.CD '),
          code: inv.code,
          displayName: 'Marie',
        );
        expect(member.uid, 'u2');
        expect(member.role, Role.caissierInterim);
        expect(member.status, MemberStatus.active);
        expect(member.bookIds, ['b1', 'b2']);
        expect(member.interimFrom, from);
        expect(member.interimUntil, until);
        final stored = Member.fromMap(
          'u2',
          (await db.doc('workspaces/$id/members/u2').get()).data()!,
        );
        expect(stored.displayName, 'Marie');
        expect(stored.role, Role.caissierInterim);
        // Les règles retrouvent l'invitation par ce code (firestore.rules).
        expect(
          (await db.doc('workspaces/$id/members/u2').get())
              .data()!['inviteCode'],
          inv.code,
        );
        final i = Invite.fromMap(
          inv.code,
          (await db.doc('workspaces/$id/invites/${inv.code}').get()).data()!,
        );
        expect(i.status, InviteStatus.used);
        expect(i.claimedByUid, 'u2');
      },
    );

    test('recopie le délai de l\'invitation, ou son absence', () async {
      final id = await makeWorkspace();
      final inv = await repo.createInvite(
        workspaceId: id,
        createdByUid: 'dir1',
        email: 'a@b.cd',
        role: Role.caissierInterim,
        interimFrom: DateTime.utc(2026, 1, 1),
        interimUntil: DateTime.utc(2026, 1, 8),
        graceDays: 3,
      );
      final old = inv.toMap()..remove('interimGraceDays');
      await db.doc('workspaces/$id/invites/ANCIENNE00').set(old);
      for (final (uid, code, days) in [
        ('u2', inv.code, 3),
        ('u3', 'ANCIENNE00', null),
      ]) {
        final member = await repo.claimInvite(
          workspaceId: id,
          user: AuthUser(uid: uid, email: 'a@b.cd'),
          code: code,
          displayName: 'Marie',
        );
        expect(member.interimGraceDays, days);
        final data = (await db.doc('workspaces/$id/members/$uid').get())
            .data()!;
        expect(data['interimGraceDays'], days);
        expect(data.containsKey('interimGraceDays'), days != null);
      }
    });

    Future<Map<String, Object?>> inviteData(String id, String code) async =>
        (await db.doc('workspaces/$id/invites/$code').get()).data()!;

    Future<void> expectNoMember(String id, String uid) async => expect(
      (await db.doc('workspaces/$id/members/$uid').get()).exists,
      isFalse,
    );

    test('code inconnu → notFound, aucun membre', () async {
      final id = await makeWorkspace();
      await expectLater(
        repo.claimInvite(
          workspaceId: id,
          user: const AuthUser(uid: 'u2', email: 'a@b.cd'),
          code: 'ZZZZZZZZZZ',
          displayName: 'X',
        ),
        throwsA(
          isA<InviteInvalid>().having(
            (e) => e.problem,
            'problem',
            InviteProblem.notFound,
          ),
        ),
      );
      await expectNoMember(id, 'u2');
    });

    test('second usage → alreadyUsed, aucun second membre', () async {
      final id = await makeWorkspace();
      final inv = await repo.createInvite(
        workspaceId: id,
        createdByUid: 'dir1',
        email: 'a@b.cd',
        role: Role.caissier,
      );
      await repo.claimInvite(
        workspaceId: id,
        user: const AuthUser(uid: 'u2', email: 'a@b.cd'),
        code: inv.code,
        displayName: 'A',
      );
      final before = await inviteData(id, inv.code);
      await expectLater(
        repo.claimInvite(
          workspaceId: id,
          user: const AuthUser(uid: 'u3', email: 'a@b.cd'),
          code: inv.code,
          displayName: 'B',
        ),
        throwsA(
          isA<InviteInvalid>().having(
            (e) => e.problem,
            'problem',
            InviteProblem.alreadyUsed,
          ),
        ),
      );
      await expectNoMember(id, 'u3');
      expect(await inviteData(id, inv.code), before);
    });

    test(
      'autre adresse → wrongEmail, aucun membre, invitation intacte',
      () async {
        final id = await makeWorkspace();
        final inv = await repo.createInvite(
          workspaceId: id,
          createdByUid: 'dir1',
          email: 'a@b.cd',
          role: Role.caissier,
        );
        final before = await inviteData(id, inv.code);
        await expectLater(
          repo.claimInvite(
            workspaceId: id,
            user: const AuthUser(uid: 'u2', email: 'autre@b.cd'),
            code: inv.code,
            displayName: 'X',
          ),
          throwsA(
            isA<InviteInvalid>().having(
              (e) => e.problem,
              'problem',
              InviteProblem.wrongEmail,
            ),
          ),
        );
        await expectNoMember(id, 'u2');
        expect(await inviteData(id, inv.code), before);
        expect(before['status'], 'pending');
      },
    );
  });

  group('invitations en attente', () {
    test(
      'watchPendingInvites ne garde que les invitations en attente',
      () async {
        final id = await makeWorkspace();
        final a = await repo.createInvite(
          workspaceId: id,
          createdByUid: 'dir1',
          email: 'a@radio.cd',
          role: Role.caissier,
        );
        final b = await repo.createInvite(
          workspaceId: id,
          createdByUid: 'dir1',
          email: 'b@radio.cd',
          role: Role.chargeFinances,
        );
        await db.doc('workspaces/$id/invites/${b.code}').update({
          'status': 'used',
          'claimedByUid': 'x',
        });
        final pending = await repo.watchPendingInvites(id).first;
        expect(pending.map((i) => i.code), [a.code]);
        expect(pending.single.email, 'a@radio.cd');
        expect(pending.single.role, Role.caissier);
      },
    );

    test(
      "une nouvelle invitation retire l'ancienne à la même adresse",
      () async {
        final id = await makeWorkspace();
        Future<Invite> to(String email) => repo.createInvite(
          workspaceId: id,
          createdByUid: 'dir1',
          email: email,
          role: Role.caissier,
        );
        final used = await to('a@radio.cd');
        await db.doc('workspaces/$id/invites/${used.code}').update({
          'status': 'used',
          'claimedByUid': 'x',
        });
        await to('a@radio.cd');
        final other = await to('b@radio.cd');
        final last = await to(' A@Radio.cd ');
        final all = await db.collection('workspaces/$id/invites').get();
        expect(
          {for (final d in all.docs) d.id},
          {used.code, other.code, last.code},
        );
      },
    );

    test('cancelInvite supprime l\'invitation', () async {
      final id = await makeWorkspace();
      final a = await repo.createInvite(
        workspaceId: id,
        createdByUid: 'dir1',
        email: 'a@radio.cd',
        role: Role.caissier,
      );
      await repo.cancelInvite(id, a.code);
      expect(
        (await db.doc('workspaces/$id/invites/${a.code}').get()).exists,
        isFalse,
      );
      expect(await repo.watchPendingInvites(id).first, isEmpty);
    });
  });
}
