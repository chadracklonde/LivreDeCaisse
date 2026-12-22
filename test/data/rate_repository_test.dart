import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/rate_repository.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';

const _ws = 'w1';

void main() {
  late FakeFirebaseFirestore db;
  late RateRepository repo;
  const fin = Member(
    uid: 'fin',
    displayName: 'Nom fin',
    email: 'fin@radio.cd',
    role: Role.chargeFinances,
  );

  setUp(() {
    db = FakeFirebaseFirestore();
    repo = RateRepository(db, AuditLog(db));
  });

  test('setRate refuse 0 et 10000001', () async {
    expect(() => repo.setRate(_ws, fin, 0), throwsArgumentError);
    expect(() => repo.setRate(_ws, fin, 10000001), throwsArgumentError);
    expect((await db.collection('workspaces/$_ws/rates').get()).docs, isEmpty);
  });

  test('setRate écrit le taux et son audit rateSet', () async {
    await repo.setRate(_ws, fin, 284550, note: 'Banque');
    final rates = (await db.collection('workspaces/$_ws/rates').get()).docs;
    expect(rates.length, 1);
    final r = rates.single.data();
    expect(r.keys.toSet(), {
      'at',
      'rateX100',
      'setByUid',
      'setByName',
      'note',
      'lastAuditId',
    });
    expect(r['rateX100'], 284550);
    expect(r['setByUid'], 'fin');
    expect(r['setByName'], 'Nom fin');
    expect(r['note'], 'Banque');
    final audit = (await db.collection('workspaces/$_ws/audit').get()).docs;
    expect(audit.length, 1);
    expect(audit.single.id, r['lastAuditId']);
    expect(audit.single.data()['action'], 'rateSet');
    expect(audit.single.data()['targetId'], rates.single.id);
    expect(audit.single.data()['uid'], 'fin');
    expect(audit.single.data()['detail'], 'Taux : 2\u202f845,50 FC pour 1 \$');
  });

  test('watchCurrent : null sans taux, puis le plus récent', () async {
    expect(await repo.watchCurrent(_ws).first, isNull);
    await repo.setRate(_ws, fin, 280000);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await repo.setRate(_ws, fin, 285000);
    final cur = await repo.watchCurrent(_ws).first;
    expect(cur!.rateX100, 285000);
  });

  test('watchHistory : du plus récent au plus ancien', () async {
    await repo.setRate(_ws, fin, 280000);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await repo.setRate(_ws, fin, 285000);
    final h = await repo.watchHistory(_ws).first;
    expect(h.map((r) => r.rateX100), [285000, 280000]);
  });

  Future<void> rate(String id, int ms, Object? rateX100) => db
      .doc('workspaces/$_ws/rates/$id')
      .set({'rateX100': rateX100, 'at': ms, 'setByName': 'N', 'note': ''});

  test(
    'watchHistory(Loaded) ignore un taux illisible, ordre conservé',
    () async {
      await rate('a', 3000, 285000);
      await rate('b', 2000, 'pas un nombre');
      await rate('c', 1000, 280000);
      final h = await repo.watchHistory(_ws).first;
      expect(h.map((r) => r.id), ['a', 'c']);
      final l = await repo.watchHistoryLoaded(_ws).first;
      expect(l.value.map((r) => r.id), ['a', 'c']);
      expect(l.fromCache, false);
      expect(l.skipped, 1);
    },
  );

  test('watchCurrent(Loaded) : un taux courant illisible donne null sans '
      'erreur', () async {
    await rate('a', 3000, null);
    await rate('c', 1000, 280000);
    expect(await repo.watchCurrent(_ws).first, isNull);
    final l = await repo.watchCurrentLoaded(_ws).first;
    expect(l.value, isNull);
  });
}
