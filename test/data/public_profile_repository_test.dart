import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/data/public_profile_repository.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/public_profile.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../helpers/scripted_firestore.dart';

const _ws = 'w1';
const _path = 'publicProfiles/$_ws';

Member _m(Role role) =>
    Member(uid: 'u', displayName: 'Nom', email: 'u@radio.cd', role: role);

const _profile = PublicProfile(
  name: 'Radio X',
  phone: '+243812345678',
  whatsapp: '243812345678',
  email: '',
  address: 'Kindu',
  rccm: '',
  idNat: '',
);

void main() {
  late FakeFirebaseFirestore db;
  late PendingWrites pending;
  late PublicProfileRepository repo;

  setUp(() {
    db = FakeFirebaseFirestore();
    pending = PendingWrites();
    repo = PublicProfileRepository(db, pending: pending);
  });

  test('save écrit les sept clés sur publicProfiles/{ws}', () async {
    await repo.save(_ws, _m(Role.directeur), _profile);
    expect((await db.doc(_path).get()).data(), _profile.toMap());
  });

  test('save attend le serveur, et compte en attente jusque-là', () async {
    final server = Completer<void>();
    repo = PublicProfileRepository(
      db,
      pending: pending,
      writer: (_, _) => server.future,
    );
    var done = false;
    final save = repo
        .save(_ws, _m(Role.directeur), _profile)
        .then((_) => done = true);
    await pumpEventQueue();
    expect((done, pending.current), (false, 1));
    server.complete();
    await save;
    expect((done, pending.current), (true, 0));
  });

  test('un refus du serveur revient à l\'appelant', () async {
    final denied = FirebaseException(
      plugin: 'firestore',
      code: 'permission-denied',
    );
    repo = PublicProfileRepository(
      db,
      pending: pending,
      writer: (_, _) async => throw denied,
    );
    await expectLater(
      repo.save(_ws, _m(Role.directeur), _profile),
      throwsA(denied),
    );
    expect(pending.current, 0);
  });

  test('save est refusé aux autres rôles, sans rien écrire', () async {
    for (final role in Role.values.where((r) => r != Role.directeur)) {
      await expectLater(
        repo.save(_ws, _m(role), _profile),
        throwsA(isA<OperationException>()),
      );
    }
    expect((await db.doc(_path).get()).exists, isFalse);
  });

  test('save refuse une valeur que le serveur refuserait', () async {
    final bad = PublicProfile.fromMap({
      ..._profile.toMap(),
      'phone': 'javascript:x',
    });
    await expectLater(
      repo.save(_ws, _m(Role.directeur), bad),
      throwsArgumentError,
    );
    expect((await db.doc(_path).get()).exists, isFalse);
  });

  group('watch', () {
    late ScriptedFirestore scripted;
    late List<Loaded<PublicProfile?>> seen;

    setUp(() {
      scripted = ScriptedFirestore();
      seen = [];
      final sub = PublicProfileRepository(scripted).watch(_ws).listen(seen.add);
      addTearDown(sub.cancel);
    });

    Future<Loaded<PublicProfile?>> last() async {
      await pumpEventQueue();
      return seen.last;
    }

    test('absente : inconnue du cache, puis confirmée', () async {
      scripted.emitDoc(_path, null, cache: true);
      var l = await last();
      expect((l.value, l.fromCache, l.incomplete), (null, true, false));
      scripted.emitDoc(_path, null);
      l = await last();
      expect((l.value, l.fromCache, l.incomplete), (null, false, false));
    });

    test('présente ; pas encore confirmée si elle attend l\'envoi', () async {
      scripted.emitDoc(_path, _profile.toMap());
      var l = await last();
      expect(l.value?.toMap(), _profile.toMap());
      expect(l.fromCache, isFalse);
      scripted.emitDoc(_path, _profile.toMap(), pending: true);
      l = await last();
      expect((l.value?.name, l.fromCache), ('Radio X', true));
    });

    test('illisible ou refusée : incomplète', () async {
      scripted.emitDoc(_path, {'name': 'Radio X'});
      var l = await last();
      expect((l.value, l.incomplete), (null, true));
      scripted.emitDocError(_path, StateError('refus'));
      l = await last();
      expect((l.value, l.incomplete), (null, true));
    });
  });

  test('CashServices partage le compteur d\'attente', () async {
    final cash = CashServices.fromFirestore(db);
    final save = cash.publicProfiles.save(_ws, _m(Role.directeur), _profile);
    expect(cash.pendingWrites.current, 1);
    await save;
    expect(cash.pendingWrites.current, 0);
  });
}
