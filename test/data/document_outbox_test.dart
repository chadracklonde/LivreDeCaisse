import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/directory_repository.dart';
import 'package:livre_de_caisse/data/document_outbox.dart';
import 'package:livre_de_caisse/data/document_repository.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../domain/doc_fixtures.dart';
import '../helpers/flaky_prefs.dart';
import '../helpers/gated_firestore.dart';
import '../helpers/scripted_firestore.dart';

const _ws = 'w1';
const _docs = 'workspaces/$_ws/documents';
final _noon = DateTime(2026, 12, 22, 12);

const _fin = Member(
  uid: 'fin',
  displayName: 'Awa',
  email: 'fin@radio.cd',
  role: Role.chargeFinances,
);

FirebaseException _error(String code) =>
    FirebaseException(plugin: 'cloud_firestore', code: code);

DocumentOutboxEntry _entry(
  String id, {
  String by = 'fin',
  String ws = _ws,
  String action = 'create',
  int at = 1,
  int rev = 1,
  String audit = 'a1',
}) => DocumentOutboxEntry(
  workspaceId: ws,
  docId: id,
  byUid: by,
  byName: 'Awa',
  action: action,
  snapshot: doc(
    id: id,
    number: '$id/DR/2026',
    dueMs: day(2026, 12, 30),
  ).copyWith(rev: rev, lastAuditId: audit).toMap(),
  label: 'Facture $id/DR/2026',
  firedAtMs: at,
);

/// Journal dont la lecture est refusée, comme au Chargé des finances.
class _DeniedAudit extends AuditLog {
  _DeniedAudit(super.db);

  @override
  Future<bool> existsOnServer(String ws, String id) async =>
      throw _error('permission-denied');
}

void main() {
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  /// L'application redémarre : tout est relu depuis l'appareil.
  Future<DocumentOutbox> restart() async {
    await prefs.reload();
    return DocumentOutbox(prefs);
  }

  List<DocumentOutboxEntry> pending(DocumentOutbox b, [String uid = 'fin']) =>
      b.pendingFor(uid, workspaceId: _ws);
  List<DocumentOutboxEntry> refused(DocumentOutbox b, [String uid = 'fin']) =>
      b.refusedFor(uid, workspaceId: _ws);
  List<String> ids(List<DocumentOutboxEntry> l) => [for (final e in l) e.docId];

  Future<int> judge(
    DocumentOutbox b,
    Future<DocServerState> Function(DocumentOutboxEntry e) read, {
    Future<void> Function()? wait,
    String uid = 'fin',
    bool Function()? signedIn,
  }) => b.reconcile(
    uid: uid,
    workspaceId: _ws,
    waitForPendingWrites: wait ?? () async {},
    stillSignedIn: signedIn ?? () => true,
    readServer: read,
  );
  Future<DocServerState> Function(DocumentOutboxEntry) says(DocServerState s) =>
      (_) async => s;

  group('DocumentOutbox', () {
    test("ajout puis confirmation : l'entrée disparaît", () async {
      final box = DocumentOutbox(prefs);
      await box.add(_entry('a'));
      expect(ids(pending(await restart())), ['a']);
      await box.acknowledge('a');
      expect(pending(box), isEmpty);
      expect(refused(box), isEmpty);
      expect(pending(await restart()), isEmpty);
    });

    test('un redémarrage rend le document complet', () async {
      final sent = _entry('a', at: 7, action: 'update');
      await DocumentOutbox(prefs).add(sent);
      final e = pending(await restart()).single;
      expect(e.snapshot, sent.snapshot);
      expect(e.document!.id, 'a');
      expect(e.document!.toMap(), sent.snapshot);
      expect(
        (e.action, e.byUid, e.byName, e.label, e.firedAtMs, e.refusedReason),
        ('update', 'fin', 'Awa', 'Facture a/DR/2026', 7, null),
      );
    });

    test('présent sur le serveur : retiré', () async {
      await DocumentOutbox(prefs).add(_entry('a'));
      final box = await restart();
      expect(await judge(box, says(DocServerState.present)), 0);
      expect(pending(await restart()), isEmpty);
      expect(refused(box), isEmpty);
    });

    for (final state in [DocServerState.absent, DocServerState.behind]) {
      test('${state.name} : refusé, jusqu\'à « Fermer »', () async {
        final sent = _entry('a', action: 'update');
        await DocumentOutbox(prefs).add(sent);
        var box = await restart();
        expect(await judge(box, says(state)), 1);
        for (var i = 0; i < 3; i++) {
          box = await restart();
          expect(await judge(box, (_) => fail('déjà jugé')), 0);
          final e = refused(box).single;
          expect(e.snapshot, sent.snapshot);
          expect(e.refusedReason, isNotEmpty);
        }
        await box.dismiss('a');
        expect(refused(box), isEmpty);
        expect(refused(await restart()), isEmpty);
      });
    }

    test('illisible, erreur ou envoi inachevé : jamais refusé', () async {
      await DocumentOutbox(prefs).add(_entry('a'));
      final box = await restart();
      expect(await judge(box, says(DocServerState.unreadable)), 0);
      expect(await judge(box, (_) async => throw _error('unavailable')), 0);
      expect(
        await judge(
          box,
          (_) => fail('serveur interrogé'),
          wait: () async => throw StateError('coupure'),
        ),
        0,
      );
      unawaited(
        judge(
          box,
          (_) => fail('serveur interrogé'),
          wait: () => Completer<void>().future,
        ),
      );
      await pumpEventQueue();
      expect(ids(pending(await restart())), ['a']);
      expect(refused(box), isEmpty);
      expect(ids(box.stalledFor('fin', workspaceId: _ws)), ['a']);
    });

    test('invérifiable : reste visible, une lecture par session, se ferme à '
        'la main', () async {
      await DocumentOutbox(prefs).add(_entry('a', action: 'update'));
      final box = await restart();
      expect(await judge(box, says(DocServerState.unprovable)), 0);
      expect(await judge(box, (_) => fail('relu')), 0);
      expect(refused(box), isEmpty);
      final again = await restart();
      expect(pending(again).single.toVerify, isTrue);
      // Le Directeur, lui, peut trancher plus tard.
      expect(await judge(again, says(DocServerState.absent)), 1);
      expect(refused(again).single.toVerify, isFalse);

      await box.dismiss('a');
      expect(pending(box), isEmpty);
    });

    test('invérifiable : relue dans la même session après recheck', () async {
      await DocumentOutbox(prefs).add(_entry('a', action: 'update'));
      final box = await restart();
      await judge(box, says(DocServerState.unprovable));
      box.recheck();
      expect(await judge(box, says(DocServerState.absent)), 1);
      expect(refused(box).single.toVerify, isFalse);
    });

    test('dismiss ne retire jamais une attente ordinaire', () async {
      final box = DocumentOutbox(prefs);
      await box.add(_entry('a'));
      await box.dismiss('a');
      expect(ids(pending(await restart())), ['a']);
    });

    test('une écriture en cours n\'est pas jugée', () async {
      final box = DocumentOutbox(prefs);
      await box.add(_entry('a'));
      expect(await judge(box, (_) => fail('serveur interrogé')), 0);
      expect(box.stalledFor('fin', workspaceId: _ws), isEmpty);
      box.release('a');
      expect(await judge(box, says(DocServerState.absent)), 1);
    });

    test('données locales effacées : une écriture en cours est jugée au retour '
        'de son auteur, sans redémarrer', () async {
      final box = DocumentOutbox(prefs);
      final cash = CashServices.fromFirestore(
        FakeFirebaseFirestore(),
        documentOutbox: box,
      );
      await box.add(_entry('a'));
      expect(await judge(box, says(DocServerState.absent)), 0);
      var told = 0;
      box.addListener(() => told++);
      cash.onWiped();
      expect(told, 1);
      expect(ids(pending(box)), ['a']);
      expect(ids(pending(await restart())), ['a']);
      expect(await judge(box, says(DocServerState.absent), uid: 'dir'), 0);
      expect(await judge(box, says(DocServerState.absent)), 1);
      expect(ids(refused(box)), ['a']);
      expect(ids(refused(await restart())), ['a']);
    });

    test('plusieurs écritures du même document : une à la fois', () async {
      final box = DocumentOutbox(prefs);
      await box.add(_entry('a'));
      await box.add(_entry('a', action: 'update', rev: 2, audit: 'a2', at: 2));
      await box.add(_entry('a', action: 'status', rev: 3, audit: 'a3', at: 3));
      await box.acknowledge('a');
      expect(
        [for (final e in pending(await restart())) e.auditId],
        ['a2', 'a3'],
      );
      await box.refuse('a', 'non', auditId: 'a3');
      await box.refuse('a', 'non', auditId: 'a2');
      // Même révision, retentée après le refus : l'ancienne copie reste.
      await box.add(_entry('a', action: 'update', rev: 2, audit: 'b2', at: 4));
      await box.dismiss('a', auditId: 'a3');
      final after = await restart();
      expect([for (final e in refused(after)) e.auditId], ['a2']);
      expect([for (final e in pending(after)) e.auditId], ['b2']);
    });

    test('chacun les siens, par espace de travail', () async {
      final box = DocumentOutbox(prefs);
      await box.add(_entry('a'));
      await box.add(_entry('b', by: 'dir'));
      await box.add(_entry('c', ws: 'w2'));
      for (final id in ['a', 'b', 'c']) {
        await box.refuse(id, 'non');
      }
      final again = await restart();
      expect(ids(refused(again)), ['a']);
      expect(ids(refused(again, 'dir')), ['b']);
      expect(ids(again.refusedFor('fin', workspaceId: 'w2')), ['c']);
      expect(refused(again, 'cai'), isEmpty);
    });

    test('réconcilier pour l\'un ne juge pas l\'autre', () async {
      final old = DocumentOutbox(prefs);
      await old.add(_entry('a'));
      await old.add(_entry('b', by: 'dir'));
      final box = await restart();
      expect(await judge(box, says(DocServerState.absent)), 1);
      expect(ids(pending(box, 'dir')), ['b']);
    });

    test('compte changé pendant la vérification : rien n\'est jugé', () async {
      // La file de Firestore est par compte : celle du suivant est vide, et le
      // document encore à envoyer paraîtrait refusé.
      await DocumentOutbox(prefs).add(_entry('a'));
      final box = await restart();
      var here = true;
      await judge(
        box,
        (_) => fail('serveur interrogé'),
        wait: () async => here = false,
        signedIn: () => here,
      );
      here = true;
      await judge(box, (_) async {
        here = false;
        return DocServerState.absent;
      }, signedIn: () => here);
      expect(refused(box), isEmpty);
      expect(ids(pending(await restart())), ['a']);
    });

    test(
      'écriture normale : jamais dite « non gardée », même un instant',
      () async {
        final box = DocumentOutbox(FlakyPrefs());
        final seen = <int>{};
        box.addListener(
          () => seen.add(box.volatileFor('fin', workspaceId: _ws).length),
        );
        await box.add(_entry('a'));
        await box.refuse('a', 'non');
        expect(seen, {0});
      },
    );

    test('raison du refus non rangée : la copie, elle, est gardée', () async {
      final flaky = FlakyPrefs();
      final box = DocumentOutbox(flaky);
      await box.add(_entry('a'));
      flaky.refuses = true;
      await box.refuse('a', 'non');
      expect(box.volatileFor('fin', workspaceId: _ws), isEmpty);
      expect(ids(refused(box)), ['a']);
      await flaky.reload();
      // Perdue au redémarrage, la réponse sera redemandée au serveur.
      expect(ids(pending(DocumentOutbox(flaky))), ['a']);

      // Rangée à la prochaine vérification, dès que l'appareil l'accepte.
      flaky.refuses = false;
      await judge(box, (_) => fail('rien à juger'));
      expect(ids(refused(DocumentOutbox(flaky))), ['a']);
    });

    group('compte supprimé', () {
      Future<DocumentOutbox> filled(SharedPreferences? p) async {
        final box = DocumentOutbox(p);
        await box.add(_entry('attente'));
        await box.add(_entry('refus'));
        await box.refuse('refus', 'motif');
        await box.add(_entry('ailleurs', ws: 'w2'));
        await box.add(_entry('autre', by: 'dir'));
        return box;
      }

      test('tout ce qui est à elle part, et rien aux autres', () async {
        await prefs.setString('docOutbox.$_ws.fin.abime.a1', 'illisible');
        await prefs.setString('docOutbox.$_ws.dir.abime.a1', 'illisible');
        final box = await filled(prefs);
        var told = 0;
        box.addListener(() => told++);
        expect(await box.eraseFor('fin'), isTrue);
        expect(told, greaterThan(0));
        for (final b in [box, await restart()]) {
          expect(b.entriesFor('fin', workspaceId: _ws), isEmpty);
          expect(b.entriesFor('fin', workspaceId: 'w2'), isEmpty);
          expect(ids(pending(b, 'dir')), ['autre']);
          expect(ids(b.unreadableFor('dir', workspaceId: _ws)), ['abime']);
        }
        // Une réponse tardive ne la fait pas revenir.
        expect(await box.refuse('attente', 'tard'), isFalse);
        expect((await restart()).entriesFor('fin', workspaceId: _ws), isEmpty);
      });

      test('écrite par un autre onglet : aussi', () async {
        final device = FlakyPrefs();
        final box = DocumentOutbox(device);
        await DocumentOutbox(device).add(_entry('onglet'));
        expect(await box.eraseFor('fin'), isTrue);
        expect(device.device, isEmpty);
      });

      test("l'appareil refuse : faux, puis refait", () async {
        final device = FlakyPrefs();
        final box = await filled(device);
        device.keeps = true;
        expect(await box.eraseFor('fin'), isFalse);
        expect(device.device, hasLength(4));
        device.keeps = false;
        expect(await box.eraseFor('fin'), isTrue);
        expect(device.device.keys.single, contains('.dir.autre.'));
      });

      test('sans mémoire : vidée quand même', () async {
        final box = await filled(null);
        expect(await box.eraseFor('fin'), isTrue);
        expect(box.entriesFor('fin', workspaceId: _ws), isEmpty);
        expect(ids(pending(box, 'dir')), ['autre']);
      });
    });

    group('place comptée', () {
      DocumentOutboxEntry big(String id) {
        final e = _entry(id);
        return DocumentOutboxEntry(
          workspaceId: e.workspaceId,
          docId: id,
          byUid: e.byUid,
          byName: e.byName,
          action: e.action,
          snapshot: {...e.snapshot, 'footnote': 'x' * 5000},
          label: e.label,
          firedAtMs: e.firedAtMs,
        );
      }

      List<String> kept(FlakyPrefs p) => [
        for (final k in p.device.keys) k.split('.')[3],
      ];

      test('une grosse copie refusée n\'en bloque pas une petite', () async {
        final flaky = FlakyPrefs()..refuses = true;
        final box = DocumentOutbox(flaky);
        await box.add(big('gros'));
        await box.add(_entry('petit'));
        flaky
          ..refuses = false
          ..capacity = 4000;
        await judge(box, (_) => fail('rien à juger'));
        expect(kept(flaky), ['petit']);
        expect(ids(box.volatileFor('fin', workspaceId: _ws)), ['gros']);
      });

      test('une confirmation libère la place pour la suivante', () async {
        final flaky = FlakyPrefs()..capacity = 7000;
        final box = DocumentOutbox(flaky);
        await box.add(big('un'));
        await box.add(big('deux'));
        expect(kept(flaky), ['un']);
        await box.acknowledge('un');
        expect(kept(flaky), ['deux']);
        expect(box.volatileFor('fin', workspaceId: _ws), isEmpty);
      });
    });

    test('confirmée pendant une panne : ne revient pas ensuite', () async {
      final flaky = FlakyPrefs()..refuses = true;
      final box = DocumentOutbox(flaky);
      await box.add(_entry('a'));
      expect(box.keeps('a'), isFalse);
      await box.acknowledge('a');
      expect(box.keeps('a'), isTrue);
      flaky.refuses = false;
      await box.add(_entry('b'));
      expect(flaky.device.keys, ['docOutbox.w1.fin.b.a1']);
    });

    test('keptCount : chaque document une fois, sans les non gardés', () async {
      final flaky = FlakyPrefs()
        ..device['docOutbox.$_ws.fin.x.a1'] = '{'
        ..device['docOutbox.$_ws.dir.y.a1'] = '{';
      await flaky.reload();
      final box = DocumentOutbox(flaky);
      await box.add(_entry('a'));
      await box.add(_entry('a', action: 'update', rev: 2, audit: 'a2'));
      flaky.throws = true;
      await box.add(_entry('b'));
      expect(box.keptCount('fin', workspaceId: _ws), 2);
      expect(box.keptCount('dir', workspaceId: _ws), 1);
      expect(box.keptCount('cai', workspaceId: _ws), 0);
    });

    test('contenu d\'un autre sous une clé : illisible, pas mélangé', () async {
      await DocumentOutbox(prefs).add(_entry('a'));
      final raw = prefs.getString('docOutbox.w1.fin.a.a1')!;
      await prefs.setString('docOutbox.w1.dir.a.a1', raw);
      final box = await restart();
      expect(ids(pending(box)), ['a']);
      expect(ids(box.unreadableFor('dir', workspaceId: _ws)), ['a']);
      expect(pending(box, 'dir'), isEmpty);
    });

    test('watchRefusedCount suit les refus de la personne', () async {
      final box = DocumentOutbox(prefs);
      final seen = <int>[];
      final sub = box
          .watchRefusedCount('fin', workspaceId: _ws)
          .listen(seen.add);
      await box.add(_entry('a'));
      await box.add(_entry('b', by: 'dir'));
      await box.refuse('b', 'non');
      await box.refuse('a', 'non');
      await box.dismiss('a');
      await pumpEventQueue();
      expect(seen, [0, 1, 0]);
      await sub.cancel();
    });

    test('ne se mélange pas à la file des opérations', () async {
      final box = DocumentOutbox(prefs);
      await box.add(_entry('a'));
      await prefs.setString('docOutbox.illisible', '{');
      expect(Outbox(prefs).pending, isEmpty);
      expect(ids(pending(DocumentOutbox(prefs))), ['a']);
      expect(prefs.containsKey('docOutbox.illisible'), isTrue);
    });
  });

  group('DocumentRepository', () {
    late GatedFirestore db;
    late DocumentOutbox box;
    late DocumentRepository repo;

    DocumentRepository build(
      FirebaseFirestore db,
      DocumentOutbox box, {
      AuditLog? audit,
    }) => DocumentRepository(
      db,
      audit ?? AuditLog(db),
      DirectoryRepository(db),
      now: () => _noon,
      outbox: box,
    );

    setUp(() {
      db = GatedFirestore();
      box = DocumentOutbox(prefs);
      repo = build(db, box);
    });

    final draft = doc(
      id: '',
      number: '0146/DR-RTC-MALI/2026',
      clientName: 'Étoile ONG',
    );

    Future<Document> stored(Document d) async {
      await db.doc('$_docs/${d.id}').set(d.toMap());
      return d;
    }

    final quote = doc(
      id: 'q',
      type: DocType.quote,
      number: '9/Q/2026',
      sections: [
        QuoteSection(name: 'Studio', items: [line(100, 5000, 'Micro')]),
      ],
    );

    /// Redémarre et juge ce qui reste d'après le serveur [db].
    Future<DocumentOutbox> restartAndJudge({AuditLog? audit}) async {
      db.gate = null;
      final b = await restart();
      final r = build(db, b, audit: audit);
      await judge(b, (e) => r.serverState(_ws, e));
      return b;
    }

    test('chaque écriture est en file, complète, avant onSent', () async {
      final d = await stored(doc(id: 'd', number: '0001/DR-RTC-MALI/2026'));
      await stored(quote);
      final other = await stored(
        Document.fromMap('q2', {...quote.toMap(), 'number': '8/Q/2026'}),
      );
      db.gate = Completer<void>();
      final ws = _ws;
      final cases = <(List<String>, Future<Object?> Function(void Function()))>[
        (['create'], (s) => repo.create(ws, _fin, draft, onSent: s)),
        (
          ['update'],
          (s) => repo.update(
            ws,
            _fin,
            d,
            d.copyWith(footnote: 'Merci'),
            onSent: s,
          ),
        ),
        (
          ['status'],
          (s) => repo.setStatus(ws, _fin, other, DocStatus.accepted, onSent: s),
        ),
        (['cancel'], (s) => repo.cancel(ws, _fin, d, onSent: s)),
        (
          ['create'],
          (s) => repo.duplicate(
            ws,
            _fin,
            d,
            number: '0002/DR-RTC-MALI/2026',
            onSent: s,
          ),
        ),
        (
          ['create'],
          (s) => repo.duplicateForNextMonth(
            ws,
            _fin,
            d,
            number: '0003/DR-RTC-MALI/2026',
            onSent: s,
          ),
        ),
        (
          ['create', 'status'],
          (s) => repo.transform(
            ws,
            _fin,
            quote,
            DocType.invoice,
            number: '0004/DR-RTC-MALI/2026',
            onSent: s,
          ),
        ),
      ];
      for (final (actions, send) in cases) {
        final before = {for (final e in pending(box)) (e.docId, e.auditId)};
        final sent = Completer<List<DocumentOutboxEntry>>();
        unawaited(
          send(
            () => sent.complete([
              // Relu de l'appareil : c'est déjà écrit, pas seulement en mémoire.
              for (final e in pending(DocumentOutbox(prefs)))
                if (!before.contains((e.docId, e.auditId))) e,
            ]),
          ).then<void>((_) {}, onError: (Object _) {}),
        );
        final added = await sent.future;
        expect([for (final e in added) e.action], unorderedEquals(actions));
        for (final e in added) {
          expect((e.byUid, e.byName, e.workspaceId), ('fin', 'Awa', _ws));
          expect(e.firedAtMs, _noon.millisecondsSinceEpoch);
          expect(e.auditId, isNotEmpty);
          expect(e.document, isNotNull);
        }
      }
      final all = pending(box);
      Map<String, Object?> of(String action, String id) =>
          all.firstWhere((e) => e.action == action && e.docId == id).snapshot;
      expect(of('update', 'd')['footnote'], 'Merci');
      expect(of('update', 'd')['rev'], 2);
      expect(of('status', 'q2')['status'], 'accepted');
      expect(of('cancel', 'd')['status'], 'cancelled');
      expect(of('status', 'q')['status'], 'accepted');
      expect(all.first.label, 'Facture 0146/DR-RTC-MALI/2026');
    });

    test('la copie locale est exactement ce que le serveur reçoit', () async {
      DocumentOutboxEntry? e;
      final id = await repo.create(
        _ws,
        _fin,
        draft,
        onSent: () => e = pending(box).single,
      );
      expect(e!.snapshot, (await db.doc('$_docs/$id').get()).data());
      expect(e!.docId, id);

      final d = Document.fromMap(id, e!.snapshot);
      await repo.update(
        _ws,
        _fin,
        d,
        d.copyWith(footnote: 'Merci'),
        onSent: () => e = pending(box).single,
      );
      expect(e!.snapshot, (await db.doc('$_docs/$id').get()).data());
      expect(pending(await restart()), isEmpty, reason: 'confirmé');
      expect(refused(box), isEmpty);
    });

    test(
      'un refus local n\'entre pas en file ; sans changement non plus',
      () async {
        final d = await stored(doc(id: 'd', number: '0001/DR-RTC-MALI/2026'));
        await repo.update(_ws, _fin, d, d);
        await expectLater(
          repo.create(
            _ws,
            _fin,
            draft.copyWith(number: '0001/DR-RTC-MALI/2026'),
          ),
          throwsA(isA<NumberTaken>()),
        );
        expect(pending(box), isEmpty);
        expect(refused(box), isEmpty);
      },
    );

    test('refus en direct : rangé avec sa raison, l\'erreur ressort', () async {
      db.gate = Completer<void>();
      final check = expectLater(
        repo.create(_ws, _fin, draft),
        throwsA(isA<FirebaseException>()),
      );
      await pumpEventQueue();
      expect(pending(box), hasLength(1));
      db.gate!.completeError(_error('permission-denied'));
      await check;
      expect(pending(box), isEmpty);
      final e = refused(await restart()).single;
      expect(
        e.refusedReason,
        documentErrorMessage(_error('permission-denied')),
      );
      expect(e.document!.number, '0146/DR-RTC-MALI/2026');
    });

    test('transformation refusée : les deux écritures sont rangées', () async {
      await stored(quote);
      db.gate = Completer<void>();
      final check = expectLater(
        repo.transform(
          _ws,
          _fin,
          quote,
          DocType.invoice,
          number: '0004/DR-RTC-MALI/2026',
        ),
        throwsA(isA<FirebaseException>()),
      );
      await pumpEventQueue();
      db.gate!.completeError(_error('permission-denied'));
      await check;
      final all = refused(await restart());
      expect(
        {for (final e in all) (e.action, e.label)},
        {
          ('create', 'Facture 0004/DR-RTC-MALI/2026'),
          ('status', 'Devis 9/Q/2026'),
        },
      );
    });

    test('réseau coupé : reste en attente, puis jugé', () async {
      await stored(quote);
      db.gate = Completer<void>();
      final check = Future.wait([
        expectLater(
          repo.create(_ws, _fin, draft),
          throwsA(isA<OperationUnconfirmedException>()),
        ),
        expectLater(
          repo.setStatus(_ws, _fin, quote, DocStatus.accepted),
          throwsA(isA<OperationUnconfirmedException>()),
        ),
      ]);
      await pumpEventQueue();
      db.gate!.completeError(_error('unavailable'));
      await check;
      expect(refused(box), isEmpty);
      expect(pending(box), hasLength(2));
      await judge(box, (e) => repo.serverState(_ws, e));
      expect(pending(box), isEmpty);
      expect(refused(box), hasLength(2));
    });

    test('confirmation perdue : enregistré, jamais « refusé »', () async {
      final d = await stored(doc(id: 'd', number: '0001/DR-RTC-MALI/2026'));
      for (final send in <Future<Object?> Function()>[
        () => repo.create(_ws, _fin, draft),
        () => repo.update(_ws, _fin, d, d.copyWith(footnote: 'Merci')),
      ]) {
        db.gate = Completer<void>();
        final f = send();
        await pumpEventQueue();
        final e = pending(box).single;
        // Le serveur a pris le lot, mais répond « refusé » au second envoi.
        await db.doc('$_docs/${e.docId}').set(e.snapshot);
        db.gate!.completeError(_error('permission-denied'));
        await f;
        expect(pending(box), isEmpty);
        expect(refused(box), isEmpty);
      }
    });

    test('dernier livre retiré, relecture refusée : à vérifier, pas en attente '
        'sans fin', () async {
      db.gate = Completer<void>();
      final check = expectLater(
        repo.create(_ws, _fin, draft),
        throwsA(isA<OperationUnconfirmedException>()),
      );
      await pumpEventQueue();
      final denied = ScriptedFirestore()
        ..getError = _error('permission-denied');
      final e = pending(box).single;
      db.gate!.completeError(_error('unavailable'));
      await check;
      await judge(box, (e) => build(denied, box).serverState(_ws, e));
      expect(refused(box), isEmpty);
      expect(pending(box).single.toVerify, isTrue);
      final kept = pending(await restart()).single;
      expect(kept.toVerify, isTrue);
      expect(kept.snapshot, e.snapshot);
    });

    group('après un redémarrage', () {
      Future<DocumentOutboxEntry> lost(
        Future<Object?> Function() send, {
        String? action,
      }) async {
        db.gate = Completer<void>();
        unawaited(send().then<void>((_) {}, onError: (Object _) {}));
        await pumpEventQueue();
        return pending(box)
            .firstWhere((e) => action == null || e.action == action);
      }

      test('création refusée : le document entier est retrouvé', () async {
        final e = await lost(() => repo.create(_ws, _fin, draft));
        final again = await restartAndJudge();
        expect(refused(again).single.snapshot, e.snapshot);
      });

      test('création acceptée puis modifiée par un autre : retirée', () async {
        final e = await lost(() => repo.create(_ws, _fin, draft));
        await db.doc('$_docs/${e.docId}').set({
          ...e.snapshot,
          'rev': 5,
          'lastAuditId': 'autre',
          'number': 'X',
        });
        final again = await restartAndJudge(audit: _DeniedAudit(db));
        expect(pending(again), isEmpty);
        expect(refused(again), isEmpty);
      });

      test(
        'modification : même révision prise par un autre = refusée',
        () async {
          final d = await stored(doc(id: 'd', number: '0001/DR-RTC-MALI/2026'));
          await lost(
            () => repo.update(_ws, _fin, d, d.copyWith(footnote: 'M')),
          );
          await stored(d.copyWith(rev: 2, lastAuditId: 'autre', footnote: 'Z'));
          final again = await restartAndJudge(audit: _DeniedAudit(db));
          expect(refused(again).single.document!.footnote, 'M');
        },
      );

      test(
        'modification suivie d\'autres : contenu présent = retirée',
        () async {
          final d = await stored(doc(id: 'd', number: '0001/DR-RTC-MALI/2026'));
          final e = await lost(
            () => repo.update(_ws, _fin, d, d.copyWith(footnote: 'M')),
          );
          await db.doc('$_docs/d').set({
            ...e.snapshot,
            'rev': 3,
            'lastAuditId': 'suite',
            'subject': 'Suite',
          });
          final again = await restartAndJudge(audit: _DeniedAudit(db));
          expect(pending(again), isEmpty);
          expect(refused(again), isEmpty);
        },
      );

      test('contenu présent, clés dans un autre ordre : retirée', () async {
        final d = await stored(doc(id: 'd', number: '0001/DR-RTC-MALI/2026'));
        final e = await lost(
          () => repo.update(
            _ws,
            _fin,
            d,
            d.copyWith(lines: [line(200, 700, 'Jingle')], totalCents: 1400),
          ),
        );
        await db.doc('$_docs/d').set({
          ...e.snapshot,
          'lines': [
            for (final l in e.snapshot['lines']! as List)
              Map.fromEntries(
                (l as Map<String, Object?>).entries.toList().reversed,
              ),
          ],
          'rev': 3,
          'lastAuditId': 'suite',
        });
        final again = await restartAndJudge(audit: _DeniedAudit(db));
        expect(pending(again), isEmpty);
        expect(refused(again), isEmpty);
      });

      test('modification recouverte : le journal tranche pour le Directeur, '
          'sinon elle reste en attente', () async {
        final d = await stored(doc(id: 'd', number: '0001/DR-RTC-MALI/2026'));
        final e = await lost(
          () => repo.update(_ws, _fin, d, d.copyWith(footnote: 'M')),
        );
        await stored(d.copyWith(rev: 4, lastAuditId: 'x', footnote: 'Z'));
        Future<DocServerState> state([AuditLog? audit]) =>
            build(db, box, audit: audit).serverState(_ws, e);
        expect(await state(_DeniedAudit(db)), DocServerState.unprovable);
        expect(await state(), DocServerState.behind);
        await db.doc('workspaces/$_ws/audit/${e.auditId}').set({'x': 1});
        expect(await state(), DocServerState.present);

        final again = await restartAndJudge(audit: _DeniedAudit(db));
        expect(refused(again), isEmpty);
        expect(pending(again).single.toVerify, isTrue);
      });

      test(
        'transformation acceptée, réponse perdue : tout est retiré',
        () async {
          await stored(quote);
          await lost(
            () => repo.transform(
              _ws,
              _fin,
              quote,
              DocType.invoice,
              number: '0004/DR-RTC-MALI/2026',
            ),
          );
          for (final e in pending(box)) {
            await db.doc('$_docs/${e.docId}').set(e.snapshot);
          }
          final again = await restartAndJudge();
          expect(pending(again), isEmpty);
          expect(refused(again), isEmpty);
        },
      );

      test(
        'écriture encore dans l\'appareil : le serveur n\'a rien dit',
        () async {
          final e = await lost(() => repo.create(_ws, _fin, draft));
          final scripted = ScriptedFirestore()
            ..getData = e.snapshot
            ..getPending = true;
          expect(
            await build(scripted, box).serverState(_ws, e),
            DocServerState.unreadable,
          );
          expect(scripted.gets.single.$2, Source.server);
        },
      );
    });

    test('CashServices partage la file avec les documents', () {
      final cash = CashServices.fromFirestore(
        FakeFirebaseFirestore(),
        documentOutbox: box,
      );
      expect(cash.documents.outbox, same(box));
    });
  });
}
