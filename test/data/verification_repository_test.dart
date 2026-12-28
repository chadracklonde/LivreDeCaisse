import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/data/verification_repository.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/domain/verification.dart';

import '../domain/doc_fixtures.dart';
import '../helpers/recording_firestore.dart';
import '../helpers/scripted_firestore.dart';

const _ws = 'w1';

Member _m(String uid, Role role) => Member(
  uid: uid,
  displayName: 'Nom $uid',
  email: '$uid@radio.cd',
  role: role,
);

Map<String, Object?> _projection() =>
    documentVerification(_ws, doc().toMap(), signer: 'Awa, Directeur');

const Map<String, Object?> _own = {
  'replacedBy': null,
  'withdrawn': false,
  'withdrawAuditId': null,
};

void main() {
  late RecordingFirestore db;
  late PendingWrites pending;
  late VerificationRepository repo;

  setUp(() {
    db = RecordingFirestore();
    pending = PendingWrites();
    repo = VerificationRepository(db, AuditLog(db), pending);
  });

  Future<Map<String, Object?>?> raw(String id) async =>
      (await db.doc('verifications/$id').get()).data();

  Future<void> seed() async {
    final batch = db.batch();
    repo.addCreate(batch, 'd1', _projection());
    await batch.commit();
  }

  test('addCreate : la projection et les trois clés propres', () async {
    await seed();
    expect(await raw('d1'), {..._projection(), ..._own});
    expect(await raw('d1'), hasLength(22));
  });

  test(
    'addSync n\'écrit jamais les clés figées ni celles du retrait',
    () async {
      await seed();
      final batch = db.batch();
      repo.addSync(batch, 'd1', {
        ..._projection(),
        'ws': 'autre',
        'kind': 'quote',
        'docNumber': '7',
        'replacedBy': 'x',
        'withdrawn': true,
        'withdrawAuditId': 'x',
        'subject': 'Corrigé',
        'rev': 2,
      });
      await batch.commit();
      expect(await raw('d1'), {
        ..._projection(),
        ..._own,
        'subject': 'Corrigé',
        'rev': 2,
      });
      expect(db.batches.last.single['op'], 'update');
    },
  );

  group('watch', () {
    const path = 'verifications/d1';
    late ScriptedFirestore scripted;
    late List<Loaded<Verification?>> seen;

    setUp(() {
      scripted = ScriptedFirestore();
      seen = [];
      final sub = VerificationRepository(
        scripted,
        AuditLog(scripted),
        pending,
      ).watch('d1').listen(seen.add);
      addTearDown(sub.cancel);
    });

    Future<Loaded<Verification?>> next(void Function() emit) async {
      emit();
      await pumpEventQueue();
      return seen.last;
    }

    test('la fiche, avec sa provenance', () async {
      final data = {..._projection(), ..._own};
      var l = await next(() => scripted.emitDoc(path, data, cache: true));
      expect((l.value?.number, l.fromCache), ('1/X/2026', true));
      l = await next(() => scripted.emitDoc(path, data));
      expect(
        (l.value?.status, l.fromCache, l.incomplete),
        (VerificationStatus.valid, false, false),
      );
    });

    test('écriture de cet appareil en attente : pas confirmée', () async {
      final data = {..._projection(), ..._own};
      var l = await next(() => scripted.emitDoc(path, data, pending: true));
      expect((l.value?.withdrawn, l.fromCache), (false, true));
      l = await next(() => scripted.emitDoc(path, data));
      expect(l.fromCache, isFalse);
    });

    test('absente : inconnue du cache, puis confirmée', () async {
      var l = await next(() => scripted.emitDoc(path, null, cache: true));
      expect((l.value, l.fromCache, l.incomplete), (null, true, false));
      l = await next(() => scripted.emitDoc(path, null));
      expect((l.value, l.fromCache, l.incomplete), (null, false, false));
    });

    test('état inconnu ou manquant : illisible, jamais « valide »', () async {
      final data = {..._projection(), ..._own};
      for (final bad in [
        {...data, 'status': 'archived'},
        {...data, 'status': null},
        {...data}..remove('status'),
        {...data, 'amountCents': 5.5},
      ]) {
        final l = await next(() => scripted.emitDoc(path, bad));
        expect((l.value, l.incomplete), (null, true), reason: '$bad');
      }
    });

    test('lecture refusée : illisible, et le flux continue', () async {
      final l = await next(
        () => scripted.emitDocError(
          path,
          FirebaseException(plugin: 'f', code: 'permission-denied'),
        ),
      );
      expect((l.value, l.incomplete), (null, true));
    });
  });

  group('setWithdrawn', () {
    for (final by in [
      _m('dir', Role.directeur),
      _m('fin', Role.chargeFinances),
    ]) {
      test('${by.uid} retire puis rétablit, avec le journal', () async {
        await seed();
        for (final (withdrawn, action) in [
          (true, 'verificationWithdrawn'),
          (false, 'verificationRestored'),
        ]) {
          await repo.setWithdrawn(
            _ws,
            by,
            'd1',
            withdrawn: withdrawn,
            label: 'Facture n° 1/X/2026',
          );
          final [fiche, audit] = db.batches.last;
          final auditId = '${audit['path']}'.split('/').last;
          expect(audit['path'], 'workspaces/$_ws/audit/$auditId');
          expect(fiche['op'], 'update');
          expect(fiche['data'], {
            'withdrawn': withdrawn,
            'withdrawAuditId': auditId,
          });
          expect(
            audit['data'],
            allOf(
              containsPair('action', action),
              containsPair('targetId', 'd1'),
              containsPair('uid', by.uid),
              containsPair('bookId', null),
              containsPair('detail', 'Facture n° 1/X/2026'),
            ),
          );
          expect(Verification.fromMap((await raw('d1'))!).withdrawn, withdrawn);
        }
      });
    }

    test('sans le droit : OperationException, rien n\'est écrit', () async {
      await seed();
      final now = DateTime.now();
      for (final by in [
        _m('cai', Role.caissier),
        Member(
          uid: 'int',
          displayName: 'Nom',
          email: 'i@radio.cd',
          role: Role.caissierInterim,
          interimFrom: now.subtract(const Duration(days: 1)),
          interimUntil: now.add(const Duration(days: 1)),
        ),
      ]) {
        await expectLater(
          repo.setWithdrawn(_ws, by, 'd1', withdrawn: true, label: 'x'),
          throwsA(isA<OperationException>()),
        );
      }
      expect(db.batches, hasLength(1));
    });

    test('en attente du serveur : comptée, jamais annoncée faite', () async {
      final scripted = ScriptedFirestore();
      var done = false;
      unawaited(
        VerificationRepository(scripted, AuditLog(scripted), pending)
            .setWithdrawn(
              _ws,
              _m('dir', Role.directeur),
              'd1',
              withdrawn: true,
              label: 'x',
            )
            .then((_) => done = true),
      );
      await pumpEventQueue();
      expect(scripted.commits.single, hasLength(2));
      expect((pending.current, done), (1, false));
    });
  });

  test('CashServices donne le dépôt des fiches', () async {
    await seed();
    final cash = CashServices.fromFirestore(db);
    expect((await cash.verifications.watch('d1').first).value?.rev, 1);
  });
}
