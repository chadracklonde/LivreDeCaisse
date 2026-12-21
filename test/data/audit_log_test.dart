import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/domain/audit_entry.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';

Member _m(String uid, Role role) => Member(
  uid: uid,
  displayName: 'Nom $uid',
  email: '$uid@radio.cd',
  role: role,
);

void main() {
  late FakeFirebaseFirestore db;
  late AuditLog audit;

  setUp(() {
    db = FakeFirebaseFirestore();
    audit = AuditLog(db);
  });

  test('entryMap porte les champs attendus par les règles', () {
    final e = audit.entryMap(
      by: _m('dir', Role.directeur),
      action: AuditAction.bookCreated,
      bookId: 'b1',
      targetId: 'b1',
      detail: 'Caisse',
    );
    expect(e.keys.toSet(), {
      'at',
      'uid',
      'name',
      'role',
      'asInterim',
      'action',
      'bookId',
      'targetId',
      'detail',
    });
    expect(e['uid'], 'dir');
    expect(e['name'], 'Nom dir');
    expect(e['role'], 'directeur');
    expect(e['asInterim'], false);
    expect(e['action'], 'bookCreated');
    expect(e['bookId'], 'b1');
    expect(e['at'], isA<FieldValue>());
  });

  test('entryMap d\'un intérimaire donne asInterim: true', () {
    final e = audit.entryMap(
      by: _m('i', Role.caissierInterim),
      action: AuditAction.rateSet,
    );
    expect(e['asInterim'], true);
    expect(e['role'], 'caissierInterim');
    expect(e['bookId'], isNull);
    expect(e['targetId'], isNull);
  });

  test('entryMap borne le détail à 300 caractères', () {
    final e = audit.entryMap(
      by: _m('dir', Role.directeur),
      action: AuditAction.bookUpdated,
      detail: 'x' * 500,
    );
    expect((e['detail'] as String).length, 300);
  });

  test(
    'addTo + watchRecent : du plus récent au plus ancien, avec limite',
    () async {
      for (var i = 0; i < 3; i++) {
        final batch = db.batch();
        final id = audit.newId('w1');
        audit.addTo(
          batch,
          'w1',
          id,
          audit.entryMap(
            by: _m('dir', Role.directeur),
            action: AuditAction.rateSet,
            targetId: 'r$i',
          ),
        );
        await batch.commit();
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final all = await audit.watchRecent('w1').first;
      expect(all.map((e) => e.targetId), ['r2', 'r1', 'r0']);
      final two = await audit.watchRecent('w1', limit: 2).first;
      expect(two.length, 2);
    },
  );
}
