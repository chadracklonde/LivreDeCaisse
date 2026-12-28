import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../helpers/checked_operations.dart';
import '../helpers/flaky_prefs.dart';
import '../helpers/gated_firestore.dart';
import '../helpers/scripted_firestore.dart';

const _ws = 'w1';
const _cai = Member(
  uid: 'cai',
  displayName: 'Bob',
  email: 'cai@radio.cd',
  role: Role.caissier,
  bookIds: ['b1'],
);

OutboxEntry _entry(String id, {int at = 1, String by = 'cai'}) => OutboxEntry(
  opId: id,
  bookId: 'b1',
  bookName: 'Caisse',
  label: 'Entrée « $id » de 10,00 \$',
  dateLabel: '21/12/2026',
  firedAtMs: at,
  byUid: by,
);

List<String> _ids(List<OutboxEntry> list) => [for (final e in list) e.opId];

void main() {
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  /// L'application redémarre : tout est relu depuis l'appareil.
  Future<Outbox> restart() async {
    await prefs.reload();
    return Outbox(prefs);
  }

  Future<void> sent() async {}
  Future<void> never() => Completer<void>().future;
  Future<bool> absent(String b, String o) async => false;
  Future<bool> unasked(String b, String o) => fail('serveur interrogé');

  group('Outbox', () {
    test("ajout puis confirmation : l'entrée disparaît", () async {
      final box = Outbox(prefs);
      await box.add(_entry('a'));
      expect(_ids(box.pending), ['a']);
      expect(_ids((await restart()).pending), ['a']);
      await box.acknowledge('a');
      expect(box.pending, isEmpty);
      expect(box.refused, isEmpty);
      expect((await restart()).pending, isEmpty);
    });

    test('une nouvelle instance relit chaque champ, dans l\'ordre', () async {
      final box = Outbox(prefs);
      await box.add(_entry('b', at: 2));
      await box.add(_entry('a', at: 1));
      final again = await restart();
      expect(_ids(again.pending), ['a', 'b']);
      final e = again.pending.first;
      expect(e.bookId, 'b1');
      expect(e.bookName, 'Caisse');
      expect(e.label, 'Entrée « a » de 10,00 \$');
      expect(e.dateLabel, '21/12/2026');
      expect(e.firedAtMs, 1);
      expect(e.byUid, 'cai');
    });

    group('compte supprimé', () {
      final receipt = OutboxEntry.receiptKey('r1', 'cai', 3);
      Future<Outbox> filled(SharedPreferences p) async {
        final box = Outbox(p);
        await box.add(_entry('attente'));
        await box.add(_entry('refusee', at: 2));
        await box.refuse('refusee');
        await box.add(_entry('autre', by: 'fin'));
        await box.add(_entry('autreRefus', by: 'fin'));
        await box.refuse('autreRefus');
        return box;
      }

      test('tout ce qui est à elle part, et rien aux autres', () async {
        await prefs.setString('reglage', 'gardé');
        final box = await filled(prefs);
        final shown = <List<String>>[];
        final sub = box.refusedChanges.listen((l) => shown.add(_ids(l)));
        expect(await box.eraseFor('cai'), isTrue);
        await pumpEventQueue();
        await sub.cancel();
        for (final b in [box, await restart()]) {
          expect(_ids(b.pending), ['autre']);
          expect(_ids(b.refused), ['autreRefus']);
        }
        expect(shown.last, ['autreRefus']);
        expect(prefs.getKeys(), {
          'reglage',
          'outbox.autre',
          'outbox.autreRefus',
        });
        // Une réponse tardive ne la fait pas revenir.
        expect(await box.refuse('attente'), isFalse);
        expect(_ids((await restart()).refused), ['autreRefus']);
      });

      test("écrites par un autre onglet, ou abîmées : aussi", () async {
        final device = FlakyPrefs();
        final box = Outbox(device);
        device.device.addAll({
          'outbox.onglet': '{"opId":"onglet","byUid":"cai"}',
          'outbox.$receipt': 'illisible',
          'outbox.fin': '{"opId":"fin","byUid":"fin"}',
        });
        expect(await box.eraseFor('cai'), isTrue);
        expect(device.device.keys, ['outbox.fin']);
      });

      test("l'appareil refuse : faux, puis refait", () async {
        final device = FlakyPrefs();
        final box = await filled(device);
        device.keeps = true;
        expect(await box.eraseFor('cai'), isFalse);
        expect(device.device, contains('outbox.attente'));
        device.keeps = false;
        expect(await box.eraseFor('cai'), isTrue);
        expect(device.device.keys, ['outbox.autre', 'outbox.autreRefus']);
      });
    });

    group('copie d\'un déplacement', () {
      const move = OutboxMove(bookId: 'b0', opId: 'o0', auditId: 'aud');
      final entry = OutboxEntry(
        opId: 'a',
        bookId: 'b1',
        bookName: 'Studio',
        label: 'Déplacement : x',
        dateLabel: '21/12/2026',
        firedAtMs: 1,
        byUid: 'cai',
        move: move,
      );

      Future<Outbox> judged(Future<String?> Function(OutboxEntry)? n) async {
        await Outbox(prefs).add(entry);
        final box = await restart();
        await box.reconcile(
          waitForPendingWrites: sent,
          existsOnServer: (_, _) async => true,
          byUid: 'cai',
          stillSignedIn: () => true,
          moveNotice: n,
        );
        return box;
      }

      test('relue après un redémarrage, puis confirmée', () async {
        OutboxMove? asked;
        final box = await judged((e) async {
          asked = e.move;
          return null;
        });
        expect(
          (asked!.bookId, asked!.opId, asked!.auditId),
          ('b0', 'o0', 'aud'),
        );
        expect(box.pending, isEmpty);
        expect(box.refused, isEmpty);
        expect(box.openMove('b0', 'o0'), isNull);
      });

      test('sans preuve ou livre d\'origine fermé : à vérifier', () async {
        for (final n in <Future<String?> Function(OutboxEntry)?>[
          null,
          (_) async => throw FirebaseException(
            plugin: 'cloud_firestore',
            code: 'permission-denied',
          ),
        ]) {
          await judged(n);
          final box = await restart();
          expect(box.refused.single.notice, originalKeptNotice('Studio'));
          expect(box.openMove('b0', 'o0'), isNotNull);
          expect(box.openMove('b1', 'o0'), isNull);
          await box.dismiss('a');
          expect(box.openMove('b0', 'o0'), isNull);
        }
      });

      test('serveur muet : reste en attente et bloque', () async {
        final box = await judged(
          (_) async => throw FirebaseException(
            plugin: 'cloud_firestore',
            code: 'unavailable',
          ),
        );
        expect(_ids(box.pending), ['a']);
        expect(box.openMove('b0', 'o0'), isNotNull);
      });

      test('copie refusée : ne bloque pas un nouvel essai', () async {
        final box = Outbox(prefs);
        await box.add(entry);
        await box.refuse('a');
        expect(box.openMove('b0', 'o0'), isNull);
      });
    });

    test('redémarrage, opération présente : retirée sans bruit', () async {
      await Outbox(prefs).add(_entry('a'));
      final box = await restart();
      final asked = <String>[];
      final moved = await box.reconcile(
        waitForPendingWrites: sent,
        existsOnServer: (b, o) async {
          asked.add('$b/$o');
          return true;
        },
        byUid: 'cai',
        stillSignedIn: () => true,
      );
      expect(moved, 0);
      expect(asked, ['b1/a']);
      expect(box.pending, isEmpty);
      expect(box.refused, isEmpty);
      expect((await restart()).pending, isEmpty);
    });

    test(
      "redémarrage, opération absente : refusée jusqu'à « Fermer »",
      () async {
        await Outbox(prefs).add(_entry('a'));
        final box = await restart();
        expect(
          await box.reconcile(
            waitForPendingWrites: sent,
            existsOnServer: absent,
            byUid: 'cai',
            stillSignedIn: () => true,
          ),
          1,
        );
        expect(box.pending, isEmpty);
        expect(_ids(box.refused), ['a']);

        final again = await restart();
        expect(_ids(again.refused), ['a']);
        // Un refus établi n'est plus rejugé.
        await again.reconcile(
          waitForPendingWrites: sent,
          existsOnServer: unasked,
          byUid: 'cai',
          stillSignedIn: () => true,
        );
        expect(_ids(again.refused), ['a']);

        await again.dismiss('a');
        expect(again.refused, isEmpty);
        final last = await restart();
        expect(last.refused, isEmpty);
        expect(last.pending, isEmpty);
      },
    );

    test("le serveur n'est interrogé qu'après l'attente", () async {
      await Outbox(prefs).add(_entry('a'));
      final box = await restart();
      final wait = Completer<void>();
      var asked = 0;
      final done = box.reconcile(
        waitForPendingWrites: () => wait.future,
        existsOnServer: (_, _) async {
          asked++;
          return false;
        },
        byUid: 'cai',
        stillSignedIn: () => true,
      );
      await pumpEventQueue();
      expect(asked, 0);
      expect(_ids(box.pending), ['a']);
      expect(box.refused, isEmpty);
      wait.complete();
      expect(await done, 1);
      expect(asked, 1);
    });

    test('hors ligne : rien ne passe en refusé', () async {
      await Outbox(prefs).add(_entry('a'));
      final box = await restart();
      unawaited(
        box.reconcile(
          waitForPendingWrites: never,
          existsOnServer: unasked,
          byUid: 'cai',
          stillSignedIn: () => true,
        ),
      );
      await pumpEventQueue();
      expect(_ids(box.pending), ['a']);
      expect(box.refused, isEmpty);
    });

    test('attente en erreur, ou serveur injoignable : rien ne bouge', () async {
      await Outbox(prefs).add(_entry('a'));
      await Outbox(prefs).add(_entry('b', at: 2));
      final box = await restart();
      expect(
        await box.reconcile(
          waitForPendingWrites: () async => throw StateError('annulé'),
          existsOnServer: unasked,
          byUid: 'cai',
          stillSignedIn: () => true,
        ),
        0,
      );
      expect(_ids(box.pending), ['a', 'b']);
      // Une lecture en échec n'empêche pas de juger la suivante.
      expect(
        await box.reconcile(
          waitForPendingWrites: sent,
          existsOnServer: (_, o) async => o == 'a'
              ? throw FirebaseException(plugin: 'f', code: 'unavailable')
              : false,
          byUid: 'cai',
          stillSignedIn: () => true,
        ),
        1,
      );
      expect(_ids(box.pending), ['a']);
      expect(_ids(box.refused), ['b']);
    });

    test("une saisie en cours d'envoi n'est jamais jugée", () async {
      await Outbox(prefs).add(_entry('old'));
      final box = await restart();
      await box.add(_entry('before', at: 2));
      final asked = <String>[];
      await box.reconcile(
        waitForPendingWrites: () => box.add(_entry('during', at: 3)),
        existsOnServer: (_, o) async {
          asked.add(o);
          return false;
        },
        byUid: 'cai',
        stillSignedIn: () => true,
      );
      expect(asked, ['old']);
      expect(_ids(box.pending), ['before', 'during']);
      expect(_ids(box.refused), ['old']);
    });

    test("seules les saisies de l'auteur connecté sont jugées", () async {
      await Outbox(prefs).add(_entry('a'));
      await Outbox(prefs).add(_entry('b', by: 'autre'));
      final box = await restart();
      await box.reconcile(
        waitForPendingWrites: sent,
        existsOnServer: absent,
        byUid: 'cai',
        stillSignedIn: () => true,
      );
      expect(_ids(box.refused), ['a']);
      expect(_ids(box.pending), ['b']);
    });

    test('refuse : tout de suite refusée ; sans effet si inconnue', () async {
      final box = Outbox(prefs);
      await box.add(_entry('a'));
      expect(await box.refuse('a'), isTrue);
      expect(await box.refuse('a'), isFalse);
      expect(await box.refuse('x'), isFalse);
      expect(box.pending, isEmpty);
      expect(_ids((await restart()).refused), ['a']);
    });

    test('fermer une saisie en attente ne la perd pas', () async {
      final box = Outbox(prefs);
      await box.add(_entry('a'));
      await box.dismiss('a');
      expect(_ids(box.pending), ['a']);
    });

    test('refusedChanges : liste actuelle, puis chaque changement', () async {
      final box = Outbox(prefs);
      final seen = <List<String>>[];
      final sub = box.refusedChanges.listen((l) => seen.add(_ids(l)));
      await box.add(_entry('a'));
      await box.add(_entry('b', at: 2));
      await box.refuse('a');
      await box.refuse('b');
      await box.dismiss('a');
      await pumpEventQueue();
      expect(seen, [
        <String>[],
        ['a'],
        ['a', 'b'],
        ['b'],
      ]);
      expect(_ids(await box.refusedChanges.first), ['b']);
      await sub.cancel();
    });

    test('deux instances (deux onglets) ne s\'effacent pas', () async {
      final one = Outbox(prefs), two = Outbox(prefs);
      await one.add(_entry('a'));
      await two.add(_entry('b', at: 2));
      expect(_ids((await restart()).pending), ['a', 'b']);
    });

    test('entrée illisible ignorée, les autres restent', () async {
      await Outbox(prefs).add(_entry('a'));
      await prefs.setString('outbox.zzz', '{pas du JSON');
      await prefs.setString('outbox.yyy', '{"opId":3}');
      await prefs.setInt('outbox.xxx', 4);
      await prefs.setString('displayCurrency', 'USD');
      expect(_ids((await restart()).pending), ['a']);
    });

    group('accès au livre retiré', () {
      Future<bool> denied(String b, String o) async =>
          throw FirebaseException(plugin: 'f', code: 'permission-denied');

      test('à vérifier, même après un redémarrage', () async {
        await Outbox(prefs).add(_entry('a'));
        final box = await restart();
        expect(
          await box.reconcile(
            waitForPendingWrites: sent,
            existsOnServer: denied,
            byUid: 'cai',
            stillSignedIn: () => true,
          ),
          1,
        );
        expect(box.pending, isEmpty);
        expect(box.refused.single.toVerify, isTrue);
        final again = await restart();
        expect(again.refused.single.toVerify, isTrue);
        expect(again.refused.single.label, contains('« a »'));
        await again.dismiss('a');
        expect((await restart()).refused, isEmpty);
      });

      test('session finie entre-temps : rien ne bouge', () async {
        await Outbox(prefs).add(_entry('a'));
        final box = await restart();
        expect(
          await box.reconcile(
            waitForPendingWrites: sent,
            existsOnServer: denied,
            byUid: 'cai',
            stillSignedIn: () => false,
          ),
          0,
        );
        expect(_ids(box.pending), ['a']);
        expect(box.refused, isEmpty);
      });

      test("un refus établi n'est pas « à vérifier »", () async {
        final box = Outbox(prefs);
        await box.add(_entry('a'));
        await box.refuse('a');
        expect((await restart()).refused.single.toVerify, isFalse);
      });
    });

    test("une entrée d'avant l'indicateur « à vérifier » se relit", () async {
      await prefs.setString(
        'outbox.a',
        '{"opId":"a","bookId":"b1","bookName":"Caisse","label":"Entrée",'
            '"dateLabel":"21/12/2026","firedAtMs":1,"byUid":"cai",'
            '"refused":true}',
      );
      final e = (await restart()).refused.single;
      expect((e.opId, e.toVerify), ('a', false));
    });

    test('la facture et la saisie d\'un paiement sont gardées, même à vérifier ; une entrée '
        'd\'avant se relit sans elle', () async {
      final box = Outbox(prefs);
      await box.add(
        const OutboxEntry(
          opId: 'p',
          bookId: 'b1',
          bookName: 'Caisse',
          label: 'Paiement',
          dateLabel: '21/12/2026',
          firedAtMs: 1,
          byUid: 'cai',
          docId: 'd1',
          details: 'Mode : Espèces\nPayeur : ONG',
        ),
      );
      await box.add(_entry('a', at: 2));
      expect(
        prefs.getString('outbox.a'),
        allOf(isNot(contains('docId')), isNot(contains('details'))),
      );
      final again = await restart();
      expect(
        [for (final e in again.pending) (e.docId, e.details)],
        [('d1', 'Mode : Espèces\nPayeur : ONG'), (null, null)],
      );
      await again.refuse('p', toVerify: true);
      final kept = (await restart()).refused.single;
      expect(
        (kept.docId, kept.details),
        ('d1', 'Mode : Espèces\nPayeur : ONG'),
      );
    });

    group('reçu', () {
      OutboxEntry receiptEntry(String id, {int at = 1}) => OutboxEntry(
        opId: id,
        bookId: 'b1',
        bookName: 'Caisse',
        label: 'Reçu n° 1',
        dateLabel: '21/12/2026',
        firedAtMs: at,
        byUid: 'cai',
        receipt: true,
        docId: 'd1',
        details: 'Reçu n° 1',
      );

      test(
        'se relit comme tel ; une entrée d\'avant n\'en est pas un',
        () async {
          final box = Outbox(prefs);
          await box.add(receiptEntry('p1-1'));
          await box.add(_entry('a', at: 2));
          expect(prefs.getString('outbox.a'), isNot(contains('receipt')));
          final again = await restart();
          expect([for (final e in again.pending) e.receipt], [true, false]);
          await again.refuse('p1-1', toVerify: true);
          expect((await restart()).refused.single.receipt, isTrue);
        },
      );

      test('cherché parmi les reçus, avec toute son entrée', () async {
        await Outbox(prefs).add(receiptEntry('p1-1', at: 7));
        final box = await restart();
        Future<int> judge(Future<bool> Function(OutboxEntry)? find) =>
            box.reconcile(
              waitForPendingWrites: sent,
              existsOnServer: (_, _) => fail('cherché parmi les opérations'),
              closureExistsOnServer: (_, _) => fail('parmi les clôtures'),
              receiptExistsOnServer: find,
              byUid: 'cai',
              stillSignedIn: () => true,
            );
        expect(await judge(null), 0);
        expect(_ids(box.pending), ['p1-1']);
        final asked = <(String, int)>[];
        expect(
          await judge((e) async {
            asked.add((e.opId, e.firedAtMs));
            return false;
          }),
          1,
        );
        expect(asked, [('p1-1', 7)]);
        expect(_ids(box.refused), ['p1-1']);
      });

      test('reçu, relecture refusée : à vérifier', () async {
        await Outbox(prefs).add(receiptEntry('p1-1'));
        final box = await restart();
        expect(
          await box.reconcile(
            waitForPendingWrites: sent,
            existsOnServer: (_, _) => fail('cherché parmi les opérations'),
            receiptExistsOnServer: (_) async => throw FirebaseException(
              plugin: 'firestore',
              code: 'permission-denied',
            ),
            byUid: 'cai',
            stillSignedIn: () => true,
          ),
          1,
        );
        expect(box.pending, isEmpty);
        expect(box.refused.single.toVerify, isTrue);
        expect((await restart()).refused.single.toVerify, isTrue);
      });

      test(
        'refait : chaque envoi a son entrée, le premier refus reste',
        () async {
          String key(int at) => OutboxEntry.receiptKey('p1-1', 'cai', at);
          final box = Outbox(prefs);
          await box.add(receiptEntry(key(1), at: 1));
          await box.refuse(key(1));
          await box.add(receiptEntry(key(2), at: 2));
          expect(box.pending.single.receiptId, 'p1-1');
          await box.acknowledge(key(2));
          final again = await restart();
          expect(again.pending, isEmpty);
          expect([for (final e in again.refused) e.firedAtMs], [1]);
        },
      );

      test('en cours d\'envoi : pour son auteur seul, jamais après un '
          'redémarrage ou un effacement', () async {
        final box = Outbox(prefs);
        await box.add(receiptEntry(OutboxEntry.receiptKey('p1-1', 'cai', 1)));
        expect(box.isSendingReceipt('p1-1', 'cai'), isTrue);
        expect(box.isSendingReceipt('p1-1', 'fin'), isFalse);
        expect(box.isSendingReceipt('p1-2', 'cai'), isFalse);
        expect((await restart()).isSendingReceipt('p1-1', 'cai'), isFalse);
        box.releaseAll();
        expect(box.isSendingReceipt('p1-1', 'cai'), isFalse);
        expect(box.pending, hasLength(1));
      });
    });

    test('release : la saisie peut être jugée sans redémarrer', () async {
      final box = Outbox(prefs);
      await box.add(_entry('a'));
      box.release('a');
      expect(_ids(box.pending), ['a']);
      await box.reconcile(
        waitForPendingWrites: sent,
        existsOnServer: absent,
        byUid: 'cai',
        stillSignedIn: () => true,
      );
      expect(_ids(box.refused), ['a']);
    });
  });

  group('OperationRepository.record', () {
    late GatedFirestore db;
    late Outbox box;
    late CashServices cash;
    late CheckedOperations ops;

    setUp(() async {
      db = GatedFirestore();
      box = Outbox(prefs);
      cash = CashServices.fromFirestore(db, outbox: box);
      ops = CheckedOperations(
        db,
        cash.audit,
        pending: cash.pendingWrites,
        outbox: box,
      );
      await db.doc('workspaces/$_ws/books/b1').set({
        'balanceUsdCents': 0,
        'balanceCdfCents': 0,
      });
    });

    Future<String> record({int amountCents = 1000}) => ops.record(
      _ws,
      _cai,
      bookId: 'b1',
      bookName: 'Caisse',
      kind: OpKind.entree,
      title: ' Don ',
      currency: Currency.usd,
      amountCents: amountCents,
      rateX100: 280000,
      date: DateTime(2026, 12, 21),
      categoryId: 'autre',
    );

    test("en attente avant l'envoi, retirée à la confirmation", () async {
      final gate = db.gate = Completer<void>();
      final done = record();
      await pumpEventQueue();
      expect(cash.pendingWrites.current, 1);
      final e = (await restart()).pending.single;
      expect(e.label.replaceAll('\u00a0', ' '), 'Entrée « Don » de 10,00 \$');
      expect((e.bookId, e.bookName), ('b1', 'Caisse'));
      expect((e.dateLabel, e.byUid), ('21/12/2026', 'cai'));
      expect(box.refused, isEmpty); // une simple attente n'est pas un refus
      gate.complete();
      expect(await done, e.opId);
      expect(box.pending, isEmpty);
      expect((await restart()).pending, isEmpty);
      expect(await cash.operations.existsOnServer(_ws, 'b1', e.opId), isTrue);
      expect(await cash.operations.existsOnServer(_ws, 'b1', 'x'), isFalse);
    });

    test('la vérification lit le serveur, jamais le cache', () async {
      final scripted = ScriptedFirestore();
      final ops = CashServices.fromFirestore(scripted).operations;
      expect(await ops.existsOnServer(_ws, 'b1', 'o1'), isFalse);
      expect(scripted.gets, [
        ('workspaces/$_ws/books/b1/operations/o1', Source.server),
      ]);
    });

    test('un document encore en attente ici ne prouve rien', () async {
      final scripted = ScriptedFirestore()..getData = {'x': 1};
      final real = CashServices.fromFirestore(scripted).operations;
      expect(await real.existsOnServer(_ws, 'b1', 'o1'), isTrue);
      scripted.getPending = true;
      await expectLater(real.existsOnServer(_ws, 'b1', 'o1'), throwsStateError);
    });

    test('confirmation perdue, renvoi refusé : déjà sur le serveur, '
        'donc enregistrée', () async {
      final gate = db.gate = Completer<void>();
      final done = record();
      await pumpEventQueue();
      final id = box.pending.single.opId;
      await db.doc('workspaces/$_ws/books/b1/operations/$id').set({'x': 1});
      gate.completeError(
        FirebaseException(plugin: 'firestore', code: 'permission-denied'),
      );
      expect(await done, id);
      expect(box.pending, isEmpty);
      expect(box.refused, isEmpty);
      expect(prefs.getKeys(), isEmpty);
    });

    for (final code in ['unavailable', 'permission-denied']) {
      test('refus, vérification en échec ($code) : en attente', () async {
        ops.check = (_, _) async =>
            throw FirebaseException(plugin: 'firestore', code: code);
        final gate = db.gate = Completer<void>();
        final failure = expectLater(
          record(),
          throwsA(isA<OperationUnconfirmedException>()),
        );
        await pumpEventQueue();
        gate.completeError(
          FirebaseException(plugin: 'firestore', code: 'permission-denied'),
        );
        await failure;
        expect(box.pending, hasLength(1));
        expect(box.refused, isEmpty);
        await box.reconcile(
          waitForPendingWrites: sent,
          existsOnServer: absent,
          byUid: 'cai',
          stillSignedIn: () => true,
        );
        expect(box.refused, hasLength(1));
      });
    }

    group('autre erreur : le serveur est interrogé avant de conclure', () {
      for (final error in <Object>[
        FirebaseException(plugin: 'firestore', code: 'aborted'),
        StateError('boom'),
      ]) {
        Future<Object?> fail(
          Future<bool> Function(String, String) check,
        ) async {
          ops.check = check;
          final gate = db.gate = Completer<void>();
          final result = record().then<Object?>(
            (_) => null,
            onError: (Object e) => e,
          );
          await pumpEventQueue();
          gate.completeError(error);
          return result;
        }

        test('$error', () async {
          // Présente : enregistrée.
          expect(await fail((_, _) async => true), isNull);
          expect(prefs.getKeys(), isEmpty);
          // Vérification impossible : on ne sait pas.
          expect(
            await fail((_, _) async => throw StateError('coupure')),
            isA<OperationUnconfirmedException>(),
          );
          expect(box.pending, hasLength(1));
          expect(box.refused, isEmpty);
          // Absente : refusée, avec l'erreur d'origine.
          expect(await fail(absent), same(error));
          expect(box.pending, hasLength(1));
          expect(box.refused, hasLength(1));
        });
      }
    });

    test('refus du serveur : passe aussitôt en refusé', () async {
      final gate = db.gate = Completer<void>();
      final failure = expectLater(record(), throwsA(isA<FirebaseException>()));
      await pumpEventQueue();
      gate.completeError(
        FirebaseException(plugin: 'firestore', code: 'permission-denied'),
      );
      await failure;
      expect(box.pending, isEmpty);
      expect(box.refused.single.label, contains('« Don »'));
      expect((await restart()).refused, hasLength(1));
      expect(cash.pendingWrites.current, 0);
    });

    test(
      'connexion indisponible : reste en attente, jugée plus tard',
      () async {
        final gate = db.gate = Completer<void>();
        final failure = expectLater(
          record(),
          throwsA(isA<OperationUnconfirmedException>()),
        );
        await pumpEventQueue();
        gate.completeError(
          FirebaseException(plugin: 'firestore', code: 'unavailable'),
        );
        await failure;
        expect(box.pending, hasLength(1));
        expect(box.refused, isEmpty);
        // Le prochain retour du réseau peut la juger.
        await box.reconcile(
          waitForPendingWrites: sent,
          existsOnServer: absent,
          byUid: 'cai',
          stillSignedIn: () => true,
        );
        expect(box.refused, hasLength(1));
      },
    );

    test("refus avant l'envoi : rien dans la file", () async {
      await expectLater(
        record(amountCents: 0),
        throwsA(isA<OperationException>()),
      );
      expect(prefs.getKeys(), isEmpty);
    });

    test("redémarrage après un refus jamais vu : signalé", () async {
      db.gate = Completer<void>(); // l'application se ferme avant la réponse
      unawaited(record());
      await pumpEventQueue();
      final box = await restart();
      await box.reconcile(
        waitForPendingWrites: sent,
        existsOnServer: (b, o) => cash.operations.existsOnServer(_ws, b, o),
        byUid: 'cai',
        stillSignedIn: () => true,
      );
      expect(box.refused, hasLength(1));
    });
  });
}
