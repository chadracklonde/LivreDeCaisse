import '../helpers/offline_firestore.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/data/team_repository.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../helpers/import_firestore.dart';

const _ws = 'w1';

Member _m(String uid, Role role, {MemberStatus status = MemberStatus.active}) =>
    Member(
      uid: uid,
      displayName: 'Nom $uid',
      email: '$uid@radio.cd',
      role: role,
      status: status,
      interimFrom: role == Role.caissierInterim
          ? DateTime.utc(2026, 12, 1)
          : null,
      interimUntil: role == Role.caissierInterim
          ? DateTime.utc(2026, 12, 15)
          : null,
    );

void main() {
  late FakeFirebaseFirestore db;
  late TeamRepository repo;

  Future<void> put(Member m) =>
      db.doc('workspaces/$_ws/members/${m.uid}').set(m.toMap());

  Future<Map<String, dynamic>> raw(String uid) async =>
      (await db.doc('workspaces/$_ws/members/$uid').get()).data()!;

  setUp(() async {
    db = FakeFirebaseFirestore();
    repo = TeamRepository(db);
    await put(_m('dir', Role.directeur));
    await put(_m('fin', Role.chargeFinances));
    await put(_m('cai', Role.caissier));
    await put(_m('int', Role.caissierInterim));
  });

  test('watchMembers émet tous les membres, le Directeur en premier', () async {
    final members = await repo.watchMembers(_ws).first;
    expect(members.map((m) => m.uid).toSet(), {'dir', 'fin', 'cai', 'int'});
    expect(members.first.role, Role.directeur);
  });

  test('watchMembers ignore une fiche illisible et la compte', () async {
    await db.doc('workspaces/$_ws/members/bad').set({
      'displayName': 'Cassé',
      'email': 'x@radio.cd',
      'role': 'caissier',
      'status': 'active',
      'interimFrom': 9000000000000000000,
    });
    await db.doc('workspaces/$_ws/members/bad2').set({'role': 42});
    final loaded = await repo.watchMembersLoaded(_ws).first;
    expect(loaded.value.map((m) => m.uid).toSet(), {
      'dir',
      'fin',
      'cai',
      'int',
    });
    expect(loaded.skipped, 2);
    final plain = await repo.watchMembers(_ws).first;
    expect(plain, hasLength(4));
  });

  test('revoke met status: revoked, restore le remet à active', () async {
    await repo.revoke(_ws, 'cai');
    expect((await raw('cai'))['status'], 'revoked');
    await repo.restore(_ws, 'cai');
    expect((await raw('cai'))['status'], 'active');
  });

  group('invitations en attente à la même adresse', () {
    Future<void> invite(
      String code,
      String email, {
      String status = 'pending',
    }) => db.doc('workspaces/$_ws/invites/$code').set({
      'email': email,
      'createdByUid': 'dir',
      'role': 'chargeFinances',
      'status': status,
      'bookIds': <String>[],
      'interimFrom': null,
      'interimUntil': null,
      'claimedByUid': null,
    });
    Future<Set<String>> codes() async => {
      for (final d
          in (await db.collection('workspaces/$_ws/invites').get()).docs)
        d.id,
    };

    final from = DateTime.utc(2027, 3, 1), until = DateTime.utc(2027, 3, 8);
    for (final (name, uid, change)
        in <(String, String, Future<void> Function())>[
          ('revoke', 'cai', () => repo.revoke(_ws, 'cai')),
          (
            'setRole',
            'cai',
            () => repo.setRole(_ws, 'cai', Role.chargeFinances),
          ),
          ('setInterim', 'cai', () => repo.setInterim(_ws, 'cai', from, until)),
          (
            'setInterimWindow',
            'int',
            () => repo.setInterimWindow(_ws, 'int', from, until),
          ),
        ]) {
      test('$name les retire, et elles seules', () async {
        await invite('A', '$uid@radio.cd');
        await invite('B', '$uid@radio.cd');
        await invite('UTILISEE', '$uid@radio.cd', status: 'used');
        await invite('AUTRE', 'autre@radio.cd');
        await change();
        expect(await codes(), {'UTILISEE', 'AUTRE'});
      });
    }

    test("l'adresse de la fiche en majuscules : retirée aussi", () async {
      await db.doc('workspaces/$_ws/members/cai').update({
        'email': 'Cai@Radio.cd',
      });
      await invite('A', 'cai@radio.cd');
      await repo.revoke(_ws, 'cai');
      expect(await codes(), isEmpty);
    });

    test('le Directeur : refusé, rien ne change', () async {
      await invite('A', 'dir@radio.cd');
      await expectLater(
        repo.revoke(_ws, 'dir'),
        throwsA(isA<CannotModifyDirector>()),
      );
      expect(await codes(), {'A'});
    });
  });

  test('setRole change le rôle et efface la période hors intérim', () async {
    await repo.setRole(_ws, 'int', Role.caissier);
    final data = await raw('int');
    expect(data['role'], 'caissier');
    expect(data['interimFrom'], isNull);
    expect(data['interimUntil'], isNull);
    expect(data.containsKey('interimGraceDays'), isFalse);
    await repo.setRole(_ws, 'cai', Role.chargeFinances);
    expect((await raw('cai'))['role'], 'chargeFinances');
  });

  test('setRole(..., Role.directeur) lève ArgumentError', () async {
    await expectLater(
      repo.setRole(_ws, 'cai', Role.directeur),
      throwsArgumentError,
    );
    expect((await raw('cai'))['role'], 'caissier');
  });

  group('le Directeur ne peut pas être modifié', () {
    test('revoke', () async {
      await expectLater(
        repo.revoke(_ws, 'dir'),
        throwsA(isA<CannotModifyDirector>()),
      );
      expect((await raw('dir'))['status'], 'active');
    });

    test('setRole', () async {
      await expectLater(
        repo.setRole(_ws, 'dir', Role.caissier),
        throwsA(isA<CannotModifyDirector>()),
      );
      expect((await raw('dir'))['role'], 'directeur');
    });

    test('restore', () async {
      await expectLater(
        repo.restore(_ws, 'dir'),
        throwsA(isA<CannotModifyDirector>()),
      );
    });

    test('setInterimWindow', () async {
      await expectLater(
        repo.setInterimWindow(
          _ws,
          'dir',
          DateTime.utc(2026, 1, 1),
          DateTime.utc(2026, 2, 1),
        ),
        throwsA(isA<CannotModifyDirector>()),
      );
      expect((await raw('dir'))['interimFrom'], isNull);
    });
  });

  group('setInterimWindow', () {
    test('enregistre les bornes en millisecondes UTC', () async {
      final from = DateTime.utc(2027, 1, 1, 8);
      final until = DateTime.utc(2027, 1, 10);
      await repo.setInterimWindow(_ws, 'int', from, until);
      final data = await raw('int');
      expect(data['interimFrom'], from.millisecondsSinceEpoch);
      expect(data['interimUntil'], until.millisecondsSinceEpoch);
      final m = Member.fromMap('int', data);
      expect(m.interimFrom, from);
      expect(m.interimUntil, until);
    });

    test('until <= from lève ArgumentError', () async {
      final d = DateTime.utc(2027, 1, 1);
      await expectLater(
        repo.setInterimWindow(_ws, 'int', d, d),
        throwsArgumentError,
      );
      await expectLater(
        repo.setInterimWindow(
          _ws,
          'int',
          d,
          d.subtract(const Duration(milliseconds: 1)),
        ),
        throwsArgumentError,
      );
      expect(
        (await raw('int'))['interimFrom'],
        DateTime.utc(2026, 12, 1).millisecondsSinceEpoch,
      );
    });

    test(
      'lève ArgumentError pour un membre qui n\'est pas intérimaire',
      () async {
        await expectLater(
          repo.setInterimWindow(
            _ws,
            'cai',
            DateTime.utc(2027, 1, 1),
            DateTime.utc(2027, 1, 2),
          ),
          throwsArgumentError,
        );
        expect((await raw('cai'))['interimFrom'], isNull);
      },
    );
  });

  group('setInterim (passage en intérim, une seule écriture)', () {
    test('écrit le rôle et la période ensemble', () async {
      final from = DateTime.utc(2027, 3, 1);
      final until = DateTime.utc(2027, 3, 8);
      await repo.setInterim(_ws, 'cai', from, until);
      final m = Member.fromMap('cai', await raw('cai'));
      expect(m.role, Role.caissierInterim);
      expect(m.interimFrom, from);
      expect(m.interimUntil, until);
    });

    test('until <= from lève ArgumentError sans rien écrire', () async {
      final d = DateTime.utc(2027, 3, 1);
      await expectLater(repo.setInterim(_ws, 'cai', d, d), throwsArgumentError);
      expect((await raw('cai'))['role'], 'caissier');
    });

    test('refusé pour le Directeur', () async {
      await expectLater(
        repo.setInterim(
          _ws,
          'dir',
          DateTime.utc(2027, 3, 1),
          DateTime.utc(2027, 3, 8),
        ),
        throwsA(isA<CannotModifyDirector>()),
      );
      expect((await raw('dir'))['role'], 'directeur');
    });
  });

  group('délai d\'envoi de l\'intérim', () {
    final from = DateTime.utc(2027, 3, 1), until = DateTime.utc(2027, 3, 8);
    for (final (name, uid, write) in [
      ('setInterim', 'cai', () => repo.setInterim),
      ('setInterimWindow', 'int', () => repo.setInterimWindow),
    ]) {
      test('$name : 7 jours par défaut, sinon le délai choisi', () async {
        await write()(_ws, uid, from, until);
        expect((await raw(uid))['interimGraceDays'], 7);
        for (final n in [0, 3, 30]) {
          await write()(_ws, uid, from, until, graceDays: n);
          expect((await raw(uid))['interimGraceDays'], n);
        }
      });

      test('$name : hors de 0 à 30, rien n\'est écrit', () async {
        final before = await raw(uid);
        for (final n in [-1, 31]) {
          await expectLater(
            write()(_ws, uid, from, until, graceDays: n),
            throwsArgumentError,
          );
        }
        expect(await raw(uid), before);
      });
    }

    test('quitter l\'intérim efface le délai', () async {
      await repo.setInterimWindow(_ws, 'int', from, until, graceDays: 3);
      await repo.setRole(_ws, 'int', Role.caissier);
      expect((await raw('int')).containsKey('interimGraceDays'), isFalse);
    });
  });

  group('leave', () {
    for (final uid in ['fin', 'cai', 'int']) {
      test('$uid : sa fiche seulement, et deux fois sans erreur', () async {
        await repo.leave(_ws, uid);
        await repo.leave(_ws, uid);
        final left = await db.collection('workspaces/$_ws/members').get();
        expect({
          for (final d in left.docs) d.id,
        }, {'dir', 'fin', 'cai', 'int'}..remove(uid));
      });
    }

    Future<Set<String>> reports() async => {
      for (final d
          in (await db.collection('workspaces/$_ws/crashReports').get()).docs)
        d.id,
    };

    test(
      'ses dix rapports de plantage partent aussi, pas les autres',
      () async {
        for (final id in [for (var i = 0; i < 10; i++) 'cai_$i', 'fin_0']) {
          await db.doc('workspaces/$_ws/crashReports/$id').set({'count': 1});
        }
        await repo.leave(_ws, 'cai');
        expect(await reports(), {'fin_0'});
      },
    );

    test('fiche déjà partie : ses rapports partent quand même', () async {
      await repo.leave(_ws, 'cai');
      for (final id in ['cai_0', 'cai_9', 'fin_0']) {
        await db.doc('workspaces/$_ws/crashReports/$id').set({'count': 1});
      }
      await repo.leave(_ws, 'cai');
      expect(await reports(), {'fin_0'});
    });

    test('le Directeur : refusé, sa fiche reste', () async {
      await db.doc('workspaces/$_ws/crashReports/dir_0').set({'count': 1});
      await expectLater(
        repo.leave(_ws, 'dir'),
        throwsA(isA<CannotModifyDirector>()),
      );
      expect((await raw('dir'))['role'], 'directeur');
      expect(await reports(), {'dir_0'});
    });

    test('serveur injoignable : une erreur, et rien en file', () async {
      final offline = ImportFirestore()
        ..beforeCommit = () => throw FirebaseException(
          plugin: 'cloud_firestore',
          code: 'unavailable',
        );
      await offline
          .doc('workspaces/$_ws/members/cai')
          .set(_m('cai', Role.caissier).toMap());
      await expectLater(
        TeamRepository(offline).leave(_ws, 'cai'),
        throwsA(isA<FirebaseException>()),
      );
      expect(
        (await offline.doc('workspaces/$_ws/members/cai').get()).exists,
        isTrue,
      );
    });
  });

  test('ne modifie que des champs permis par les règles', () async {
    final before = await raw('int');
    await repo.setInterimWindow(
      _ws,
      'int',
      DateTime.utc(2027, 1, 1),
      DateTime.utc(2027, 1, 8),
      graceDays: 3,
    );
    await repo.setRole(_ws, 'int', Role.caissier);
    await repo.revoke(_ws, 'int');
    final after = await raw('int');
    const allowed = {
      'role',
      'status',
      'bookIds',
      'interimFrom',
      'interimUntil',
      'interimGraceDays',
    };
    for (final key in {...before.keys, ...after.keys}) {
      if (!allowed.contains(key)) expect(after[key], before[key], reason: key);
    }
  });

  test('sans réseau : retrait, rétablissement, rôle et période échouent, fiche '
      'intacte', () async {
    final offline = OfflineFirestore();
    final repo = TeamRepository(offline);
    final member = Member(
      uid: 'u',
      displayName: 'Awa',
      email: 'a@radio.cd',
      role: Role.caissierInterim,
    );
    final ref = offline.doc('workspaces/w/members/u');
    await ref.set(member.toMap());
    offline.offline = true;
    final from = DateTime.utc(2026, 12, 1), until = DateTime.utc(2026, 12, 2);
    for (final send in <Future<void> Function()>[
      () => repo.revoke('w', 'u'),
      () => repo.restore('w', 'u'),
      () => repo.setRole('w', 'u', Role.caissier),
      () => repo.setInterim('w', 'u', from, until),
      () => repo.setInterimWindow('w', 'u', from, until),
    ]) {
      await expectLater(
        send().timeout(const Duration(seconds: 2)),
        throwsA(
          isA<FirebaseException>().having((e) => e.code, 'code', 'unavailable'),
        ),
      );
    }
    expect((await ref.get()).data(), member.toMap());
  });
}
