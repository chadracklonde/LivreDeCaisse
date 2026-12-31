import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
// ignore: depend_on_referenced_packages
import 'package:fake_async/fake_async.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/directory_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/member_session.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/data/receipt_repository.dart';
import 'package:livre_de_caisse/data/verification_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/numbering.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/organization.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/receipt.dart';
import 'package:livre_de_caisse/domain/role.dart';

import '../domain/doc_fixtures.dart';
import '../domain/payment_fixtures.dart';
import '../domain/receipt_fixtures.dart';
import '../helpers/gated_firestore.dart';
import '../helpers/recording_firestore.dart';
import '../helpers/scripted_firestore.dart';

const _ws = 'w1';
const _root = 'workspaces/$_ws';
const _first = '0151/DR-RTC-MALI/2026';

Member _m(
  String uid,
  Role role, {
  List<String> books = const ['b1'],
  MemberStatus status = MemberStatus.active,
}) => Member(
  uid: uid,
  displayName: 'Nom',
  email: '$uid@radio.cd',
  role: role,
  status: status,
  interimFrom: role == Role.caissierInterim ? DateTime.utc(2026, 11, 1) : null,
  interimUntil: role == Role.caissierInterim
      ? DateTime.utc(2026, 11, 30)
      : null,
  bookIds: books,
);

final _dir = _m('dir', Role.directeur, books: const []);
final _fin = _m('fin', Role.chargeFinances);
final _cai = _m('cai', Role.caissier);

Book _book({String id = 'b1', bool archived = false}) => Book(
  id: id,
  name: 'Caisse',
  type: BookType.caisseEspeces,
  color: 1,
  archived: archived,
  openingUsdCents: 10000,
  openingCdfCents: 20000,
  balanceUsdCents: 10000,
  balanceCdfCents: 20000,
  createdAt: DateTime.utc(2026, 1, 1),
);

Payment _pay(String id, {bool cancelled = false, String? receiptId}) => pay(
  id: id,
  docNumber: '145/DR/2026',
  amountCents: 18000,
  dateMs: day(2026, 12, 1),
  createdByUid: 'cai',
  createdByName: 'Nom',
  cancelled: cancelled,
  receiptId: receiptId,
);

Operation _op({
  String id = 'o1',
  OpKind kind = OpKind.entree,
  OpStatus status = OpStatus.active,
  int amountCents = 5000,
  String? paymentId,
  String? transferId,
}) => Operation(
  id: id,
  bookId: 'b1',
  kind: kind,
  title: 'Don',
  currency: Currency.usd,
  amountCents: amountCents,
  rateX100: 284550,
  date: DateTime.utc(2026, 12, 1),
  categoryId: 'autre',
  note: '',
  status: status,
  createdByUid: 'cai',
  createdByName: 'Nom',
  createdAt: DateTime.utc(2026, 12, 1, 9),
  createdAsInterim: false,
  updatedAt: null,
  lastAuditId: null,
  hasAttachment: false,
  rev: 1,
  transferId: transferId,
  paymentId: paymentId,
  toCurrency: null,
  toAmountCents: null,
);

ReceiptDraft _draft({
  String number = _first,
  int? dateMs,
  String payer = 'Fondation X',
  String words = 'Cent quatre-vingts dollars américains.',
}) => ReceiptDraft(
  number: number,
  dateMs: dateMs ?? day(2026, 12, 1),
  payer: payer,
  purpose: 'Diffusion de spots',
  amountWords: words,
);

Future<void> _renumberTo(
  ReceiptRepository repo,
  Future<Receipt> Function(String id) stored,
  String number,
) async => repo.renumber(_ws, _fin, await stored('p1-1'), number);

Matcher _refused([String text = '']) => throwsA(
  isA<OperationException>().having(
    (e) => e.messageFr,
    'messageFr',
    allOf(isNotEmpty, contains(text)),
  ),
);

String _plain(String s) => s.replaceAll(RegExp('[\u00a0\u202f]'), ' ');

FirebaseException _error(String code) =>
    FirebaseException(plugin: 'cloud_firestore', code: code);

/// Attend que tout ce qui ne dépend pas du serveur soit fait.
Future<void> _settle() async {
  for (var i = 0; i < 60; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late SharedPreferences prefs;
  late FakeFirebaseFirestore db;
  late GatedFirestore gated;
  late Outbox box;
  late PendingWrites pending;
  late ReceiptRepository repo;
  late DateTime now;

  ReceiptRepository on(FirebaseFirestore base, [Outbox? outbox]) {
    final audit = AuditLog(base);
    return ReceiptRepository(
      base,
      audit,
      pending,
      outbox,
      directory: DirectoryRepository(base),
      verifications: VerificationRepository(base, audit, pending),
      organizations: OrganizationRepository(base),
      now: () => now,
    );
  }

  Future<void> build(FakeFirebaseFirestore base) async {
    db = base;
    for (final id in ['p1', 'p2']) {
      await db.doc('$_root/payments/$id').set(_pay(id).toMap());
    }
    await db.doc('$_root/books/b1/operations/o1').set(_op().toMap());
    repo = on(db, box);
  }

  setUp(() async {
    now = DateTime.utc(2026, 12, 1, 12);
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    box = Outbox(prefs);
    pending = PendingWrites();
    await build(gated = GatedFirestore());
  });

  Future<Map<String, dynamic>> raw(String path) async =>
      (await db.doc(path).get()).data()!;
  Future<Receipt> stored(String id) async =>
      Receipt.fromMap(id, await raw('$_root/receipts/$id'));
  Future<int> count(String path) async =>
      (await db.collection('$_root/$path').get()).size;

  Future<String> issue({
    Member? by,
    Payment? p,
    Book? book,
    ReceiptDraft? draft,
    void Function()? onSent,
  }) => repo.issueForPayment(
    _ws,
    by ?? _cai,
    p ?? _pay('p1'),
    book: book ?? _book(),
    draft: draft ?? _draft(),
    onSent: onSent,
  );

  Future<void> cancel(String id, {Member? by, String reason = 'Erreur'}) async {
    await repo.cancel(_ws, by ?? _dir, await stored(id), reason: reason);
  }

  /// Rien n'est parti : ni reçu, ni file, ni écriture en attente.
  Future<void> untouched(
    Future<void> Function() action, [
    String text = '',
  ]) async {
    final receipts = await count('receipts');
    final audits = await count('audit');
    await expectLater(action(), _refused(text));
    expect(await count('receipts'), receipts);
    expect(await count('audit'), audits);
    expect([...box.pending, ...box.refused], isEmpty);
    expect(pending.current, 0);
  }

  group('correction hors ligne', () {
    for (final (name, send) in <(String, Future<void> Function())>[
      ('annulation', () => cancel('p1-1')),
      (
        'numéro corrigé',
        () => _renumberTo(repo, stored, '0152/DR-RTC-MALI/2026'),
      ),
    ]) {
      test('$name refusée : elle reste signalée', () async {
        await issue();
        gated.gate = Completer<void>();
        final done = send();
        unawaited(done.catchError((_) {}));
        await _settle();
        expect(box.pending.single.change, isNotNull);
        gated.gate!.completeError(_error('permission-denied'));
        await expectLater(done, _refused('refusée'));
        expect(box.pending, isEmpty);
        expect(box.refused.single.label, contains(_first));
      });

      test('$name confirmée : rien ne reste en file', () async {
        await issue();
        await send();
        expect([...box.pending, ...box.refused], isEmpty);
      });
    }
  });

  // Les lots exacts, rejoués sur les vraies règles par receipts.test.js.
  test('lots conformes à test/rules/receipt_batches.json', () async {
    final recording = RecordingFirestore();
    await build(recording);
    await db
        .doc('$_root/organization/main')
        .set(
          Organization(
            legalName: 'Radio',
            country: '',
            province: '',
            city: '',
            frequency: '',
            signatories: const [
              Signatory(name: 'Bob', title: 'Chargé des finances'),
              Signatory(name: 'Awa', title: 'Directeur'),
            ],
          ).toMap(),
        );
    void later() => now = now.add(const Duration(minutes: 1));
    final id = await issue(draft: _draft(number: ' $_first '));
    expect(id, 'p1-1');
    later();
    await repo.renumber(_ws, _fin, await stored(id), ' 0152/DR-RTC-MALI/2026 ');
    later();
    await cancel(id, reason: ' Erreur de payeur ');
    later();
    final second = await issue(
      p: _pay('p1', receiptId: 'p1-1'),
      draft: _draft(number: '0153/DR-RTC-MALI/2026'),
    );
    expect(second, 'p1-2');
    later();
    await repo.issueForEntry(
      _ws,
      _cai,
      _op(),
      book: _book(),
      draft: _draft(
        number: '0154/DR-RTC-MALI/2026',
        words: 'Cinquante dollars américains.',
      ),
    );

    var text = recording
        .batchesJson()
        .replaceAll('$_root/', 'workspaces/wsA/')
        .replaceAll('"ws":"$_ws"', '"ws":"wsA"')
        .replaceAll('p1', 'payment1')
        .replaceAll('o1', 'operation1');
    // Entrées d'audit : identifiants tirés au hasard, renommés dans l'ordre.
    var n = 0;
    for (final m in RegExp('/audit/([^"]+)"').allMatches(text).toList()) {
      text = text.replaceAll(m.group(1)!, 'audit${++n}');
    }
    expect(
      jsonDecode(text),
      jsonDecode(File('test/rules/receipt_batches.json').readAsStringSync()),
      reason: text,
    );
    expect([...box.pending, ...box.refused], isEmpty);
    expect(pending.current, 0);
  });

  group('suggestNumber', () {
    final december = day(2026, 12, 15);
    Future<void> seed(String number) =>
        DirectoryRepository(db).setReceiptSeed(_ws, number, _dir);
    Future<void> put(String id, String number, int at, {bool off = false}) =>
        db.doc('$_root/receipts/$id').set({
          ...receipt(number: number, cancelled: off).toMap(),
          'createdAt': at,
        });

    test('le départ, puis la suite du dernier créé, même annulé', () async {
      expect(await repo.suggestNumber(_ws, december), isNull);
      await seed('0150/DR/RTC-MALI/2026');
      expect(await repo.suggestNumber(_ws, december), _first);
      await put('a-1', '0163/DR-RTC-MALI/2026', 2, off: true);
      await put('b-1', '0170/DR-RTC-MALI/2026', 1);
      expect(await repo.suggestNumber(_ws, december), '0164/DR-RTC-MALI/2026');
      expect(
        await repo.suggestNumber(_ws, day(2027, 1, 2)),
        '0001/DR-RTC-MALI/2027',
      );
    });

    test('un numéro sans suite possible : à saisir, sans erreur', () async {
      await put('a-1', 'Sans chiffre', 1);
      expect(await repo.suggestNumber(_ws, december), isNull);
      await put('a-1', '1/${'9' * 40}', 1);
      expect(await repo.suggestNumber(_ws, december), isNull);
    });

    test('hors ligne : le cache après une seconde', () {
      fakeAsync((async) {
        final offline = ScriptedFirestore()
          ..hangingSources.add(Source.server)
          ..cacheDocs = {'a-1': receipt().toMap()};
        String? found;
        unawaited(
          on(offline).suggestNumber(_ws, december).then((n) => found = n),
        );
        async.elapse(const Duration(milliseconds: 999));
        expect(found, isNull);
        async.elapse(const Duration(milliseconds: 1));
        expect(found, '0152/DR-RTC-MALI/2026');
      });
    });

    test('serveur et cache muets : rien n\'est proposé', () {
      fakeAsync((async) {
        final mute = ScriptedFirestore()..getHangs = true;
        final found = <String?>[];
        unawaited(on(mute).suggestNumber(_ws, december).then(found.add));
        async.elapse(const Duration(seconds: 2));
        expect(found, [null]);
      });
    });
  });

  group('émission', () {
    test('paiement annulé, sur l\'écran ou sur l\'appareil : refusé', () async {
      await untouched(() => issue(p: _pay('p1', cancelled: true)), 'annulé');
      await db
          .doc('$_root/payments/p1')
          .set(_pay('p1', cancelled: true).toMap());
      await untouched(issue, 'annulé');
    });

    test('un reçu actif suffit ; annulé, le suivant prend le rang 2', () async {
      await issue();
      // L'écran ne connaît pas encore le lien : l'appareil, si.
      await untouched(
        () => issue(draft: _draft(number: '0152/DR-RTC-MALI/2026')),
        'déjà un reçu actif',
      );
      await cancel('p1-1');
      expect(
        await issue(draft: _draft(number: '0152/DR-RTC-MALI/2026')),
        'p1-2',
      );
      expect((await raw('verifications/p1-1'))['status'], 'replaced');
      expect((await raw('$_root/payments/p1'))['receiptId'], 'p1-2');
    });

    test('reçu nommé par le paiement mais introuvable : on ne devine pas', () {
      return untouched(
        () => issue(p: _pay('p1', receiptId: 'p1-1')),
        'ne peut pas le lire',
      );
    });

    test('droits, livre et valeurs', () async {
      await untouched(
        () => issue(by: _m('i', Role.caissierInterim)),
        'intérim',
      );
      await untouched(
        () => issue(by: _m('r', Role.caissier, status: MemberStatus.revoked)),
        'droit',
      );
      await untouched(
        () => issue(by: _m('x', Role.caissier, books: const ['b2'])),
        'accès',
      );
      await untouched(() => issue(book: _book(id: 'b2')), 'livre');
      await untouched(() => issue(draft: _draft(number: '  ')), 'numéro');
      await untouched(() => issue(draft: _draft(payer: ' ')), 'payeur');
      await untouched(
        () => issue(draft: _draft(dateMs: day(2026, 11, 30))),
        '01/12/2026',
      );
      await untouched(() => issue(draft: _draft(dateMs: 0)), 'date');
    });

    test(
      'livre archivé : le reçu d\'un encaissement passé reste permis',
      () async {
        expect(await issue(book: _book(archived: true)), 'p1-1');
      },
    );

    test('entrée : ni sortie, ni transfert, ni paiement, ni changée', () async {
      Future<void> entry(Operation op) =>
          repo.issueForEntry(_ws, _cai, op, book: _book(), draft: _draft());
      await untouched(() => entry(_op(kind: OpKind.sortie)), 'entrée');
      await untouched(() => entry(_op(paymentId: 'p1')), 'facture');
      await untouched(() => entry(_op(transferId: 't1')), 'transfert');
      await untouched(() => entry(_op(status: OpStatus.deleted)), 'supprimée');
      // Corrigée sur cet appareil depuis l'ouverture de l'écran.
      await untouched(() => entry(_op(amountCents: 4000)), 'modifiée');
      await entry(_op());
      final r = await stored('o1-1');
      expect((r.docId, r.method, r.amountCents), (null, null, 5000));
      await untouched(() => entry(_op()), 'déjà un reçu actif');
    });

    test(
      'numéro tapé à la main : au modèle seulement, la série suit',
      () async {
        for (final bad in ['Reçu 0900/Spécial/2026', '0900/DR/RTC-MALI/2026']) {
          await untouched(
            () => issue(draft: _draft(number: bad)),
            'suivre le modèle 0146/DR-RTC-MALI/2026',
          );
        }
        await issue(draft: _draft(number: ' 0900/DR-RTC-MALI/2026 '));
        expect((await stored('p1-1')).number, '0900/DR-RTC-MALI/2026');
        expect(
          await repo.suggestNumber(_ws, day(2026, 12, 2)),
          '0901/DR-RTC-MALI/2026',
        );
      },
    );

    test('même numéro deux fois sur cet appareil : refusé', () async {
      await issue();
      for (final same in [_first, ' $_first']) {
        await untouched(
          () => issue(
            p: _pay('p2'),
            draft: _draft(number: same),
          ),
          'Le numéro ${same.trim()} est déjà utilisé par un autre reçu.',
        );
      }
      // Même annulé, un numéro ne ressert pas.
      await cancel('p1-1');
      await untouched(() => issue(p: _pay('p2')), 'déjà utilisé');
    });

    test('deux appuis rapprochés : un seul reçu', () async {
      final one = issue();
      await expectLater(issue(), _refused('en cours d\'envoi'));
      expect(await one, 'p1-1');
      expect(await count('receipts'), 1);
    });

    test('encore en file : un second n\'écrase pas l\'entrée', () async {
      gated.gate = Completer<void>();
      final one = issue();
      await _settle();
      await expectLater(
        issue(draft: _draft(number: '0999/DR-RTC-MALI/2026')),
        _refused('en cours d\'envoi'),
      );
      expect(box.pending.single.details, contains(_first));
      gated.gate!.complete();
      await one;
      expect([...box.pending, ...box.refused], isEmpty);
    });
  });

  group('reçus de quelques sources', () {
    test('ceux des sources demandées, au-delà de 30', () async {
      await issue();
      final id = await issue(
        p: _pay('p2'),
        draft: _draft(number: '0152/DR-RTC-MALI/2026'),
      );
      final many = [for (var i = 0; i < 40; i++) 'x$i', 'p2'];
      final l = await repo.watchForSources(_ws, many).first;
      expect([for (final r in l.value) r.id], [id]);
      expect((await repo.watchForSources(_ws, []).first).value, isEmpty);
    });

    test('illisible : compté ; en attente : non confirmé', () async {
      final scripted = ScriptedFirestore();
      final seen = <Loaded<List<Receipt>>>[];
      final sub = on(scripted).watchForSources(_ws, ['p1']).listen(seen.add);
      addTearDown(sub.cancel);
      scripted.emitQuery('$_root/receipts', {
        'p1-1': receipt(id: 'p1-1', sourceId: 'p1').toMap(),
        'bad': {'number': 3},
      }, pending: true);
      await pumpEventQueue();
      final l = seen.single;
      expect((l.value.single.id, l.skipped, l.fromCache), ('p1-1', 1, true));
    });
  });

  test(
    'l\'id est donné à la remise ; en attente jusqu\'à la réponse',
    () async {
      gated.gate = Completer<void>();
      String? id;
      final done = repo.issueForPayment(
        _ws,
        _cai,
        _pay('p1'),
        book: _book(),
        draft: _draft(),
        onIssued: (v) => id = v,
      );
      await _settle();
      expect(id, 'p1-1');
      expect(repo.isAwaiting('p1-1', 'cai'), isTrue);
      expect(repo.isAwaiting('p1-1', 'dir'), isFalse);
      expect(repo.outbox, same(box));
      gated.gate!.complete();
      expect(await done, 'p1-1');
      expect(repo.isAwaiting('p1-1', 'cai'), isFalse);
    },
  );

  group('file durable', () {
    test('hors ligne : en file avant l\'envoi, annoncé ensuite', () async {
      final offline = ScriptedFirestore()..getHangs = true;
      final order = <String>[];
      final clock = FakeAsync()
        ..run(
          (_) => unawaited(
            on(offline, box).issueForPayment(
              _ws,
              _cai,
              _pay('p1'),
              book: _book(),
              draft: _draft(),
              onSent: () => order.add(
                '${box.pending.length} en file, ${offline.commits.length} lot',
              ),
            ),
          ),
        );
      clock.elapse(const Duration(milliseconds: 1400));
      expect(order, isEmpty);
      clock.elapse(const Duration(milliseconds: 200));
      // La fermeture d'un flux se termine hors du temps simulé.
      for (var i = 0; i < 5; i++) {
        await _settle();
        clock.flushMicrotasks();
      }
      expect(order, ['1 en file, 1 lot']);
      expect(Outbox(prefs).pending.single.receiptId, 'p1-1');
      expect(offline.commits.single, [
        '$_root/receipts/p1-1',
        '$_root/payments/p1',
        'verifications/p1-1',
      ]);
      expect(pending.current, 1);
    });

    test('deux appareils hors ligne, même paiement : le second est refusé, '
        'jamais perdu', () async {
      gated.gate = Completer<void>()..future.ignore();
      final check = expectLater(issue(), _refused('un autre reçu'));
      await _settle();
      // Le reçu de l'autre appareil est arrivé le premier.
      final other = receipt(number: '0151/AUTRE/2026').toMap();
      await db.doc('$_root/receipts/p1-1').set(other);
      gated.gate!.completeError(_error('permission-denied'));
      await check;
      expect(pending.current, 0);
      expect(await raw('$_root/receipts/p1-1'), other);
      for (final kept in [box, Outbox(prefs)]) {
        expect(kept.pending, isEmpty);
        final e = kept.refused.single;
        expect(
          (e.receiptId, e.receipt, e.toVerify, e.docId, e.byUid, e.bookName),
          ('p1-1', true, false, 'd1', 'cai', 'Caisse'),
        );
        expect(_plain(e.details!).split('\n'), [
          'Reçu n° $_first',
          'Reçu de : Fondation X',
          'La somme de : 180,00 \$ (Cent quatre-vingts dollars américains.)',
          'Pour : Diffusion de spots',
          'Date : 01/12/2026',
        ]);
      }
    });

    test(
      'réponse perdue : le sien est confirmé, celui d\'un autre non',
      () async {
        gated.gate = Completer<void>()..future.ignore();
        final check = expectLater(
          issue(),
          throwsA(isA<OperationUnconfirmedException>()),
        );
        await _settle();
        gated.gate!.completeError(_error('unavailable'));
        await check;
        final e = box.pending.single;
        expect(e.firedAtMs, now.millisecondsSinceEpoch);

        expect(await repo.existsOnServer(_ws, e), isFalse);
        final path = db.doc('$_root/receipts/p1-1');
        final mine = {'createdByUid': 'cai', 'createdAt': e.firedAtMs};
        for (final (data, found) in [
          (mine, true),
          ({...mine, 'createdByUid': 'fin'}, false),
          ({...mine, 'createdAt': e.firedAtMs + 1}, false),
        ]) {
          await path.set(data);
          expect(await repo.existsOnServer(_ws, e), found);
          final next = Outbox(prefs);
          await next.reconcile(
            waitForPendingWrites: () async {},
            existsOnServer: (_, _) => fail('cherché parmi les opérations'),
            receiptExistsOnServer: (e) => repo.existsOnServer(_ws, e),
            byUid: 'cai',
            stillSignedIn: () => true,
          );
          expect(next.pending, isEmpty);
          expect(next.refused, hasLength(found ? 0 : 1));
          for (final r in next.refused) {
            await next.dismiss(r.opId);
          }
          await Outbox(prefs).add(e);
        }
      },
    );

    test('refus reçu mais reçu bien arrivé : émis', () async {
      gated.gate = Completer<void>()..future.ignore();
      final sent = issue();
      await _settle();
      await db.doc('$_root/receipts/p1-1').set({
        ...receipt().toMap(),
        'createdByUid': 'cai',
        'createdAt': now.millisecondsSinceEpoch,
      });
      gated.gate!.completeError(_error('permission-denied'));
      expect(await sent, 'p1-1');
      expect([...box.pending, ...box.refused], isEmpty);
    });

    test('écriture locale en attente : ne prouve rien', () async {
      final scripted = ScriptedFirestore()
        ..getData = receipt().toMap()
        ..getPending = true;
      const e = OutboxEntry(
        opId: 'p1-1',
        bookId: 'b1',
        bookName: 'Caisse',
        label: '',
        dateLabel: '',
        firedAtMs: 1,
        byUid: 'u1',
        receipt: true,
      );
      await expectLater(on(scripted).existsOnServer(_ws, e), throwsStateError);
      expect(scripted.gets.single, ('$_root/receipts/p1-1', Source.server));
    });

    test('paiement refusé : son reçu aussi, et les deux sont signalés', () async {
      await db
          .doc('$_root/books/b1')
          .set(_book().toCreateMap(lastAuditId: 'a0'));
      final invoice = doc(number: '145/DR/2026', lines: [line(100, 18000)]);
      await db.doc('$_root/documents/d1').set(invoice.toMap());
      final cash = CashServices.fromFirestore(gated, outbox: box);
      final payGate = gated.gate = Completer<void>()..future.ignore();
      final paid = expectLater(
        cash.payments.record(
          _ws,
          _cai,
          invoice: invoice,
          book: _book(),
          method: PaymentMethod.cash,
          currency: Currency.usd,
          amountCents: 18000,
          creditCents: 18000,
          rateX100: 284550,
          date: DateTime(2026, 12, 1),
        ),
        _refused(),
      );
      await _settle();
      // Le reçu part ensuite, sans attendre la réponse au paiement. L'écriture
      // locale serait visible dans le vrai cache ; ici elle ne l'est pas.
      final receiptGate = gated.gate = Completer<void>()..future.ignore();
      final issued = expectLater(
        repo.issueForPayment(
          _ws,
          _cai,
          _pay('nouveau'),
          book: _book(),
          draft: _draft(),
        ),
        _refused('refusé'),
      );
      await _settle();
      expect(box.pending, hasLength(2));
      payGate.completeError(_error('permission-denied'));
      receiptGate.completeError(_error('not-found'));
      await paid;
      await issued;
      expect(box.pending, isEmpty);
      expect({for (final e in Outbox(prefs).refused) e.receipt}, {true, false});
      expect(await count('receipts'), 0);
    });
  });

  group('déconnexion pendant un envoi', () {
    late _Wipeable local;
    late Future<void> Function() wipe;
    setUp(() {
      local = _Wipeable();
      final cash = CashServices.fromFirestore(gated, outbox: box);
      wipe = FirestoreLocalWipe(local, onWiped: cash.onWiped).wipe;
    });

    /// Le Caissier émet hors ligne ; la réponse arrivera par le résultat.
    Future<Completer<void>> lostIssue() async {
      final lost = gated.gate = Completer<void>()..future.ignore();
      issue().ignore();
      await _settle();
      expect(box.pending, hasLength(1));
      gated.gate = null;
      now = now.add(const Duration(minutes: 1));
      return lost;
    }

    Future<int> judge(Outbox queue, String uid) => queue.reconcile(
      waitForPendingWrites: () async {},
      existsOnServer: (_, _) => fail('cherché parmi les opérations'),
      receiptExistsOnServer: (e) => repo.existsOnServer(_ws, e),
      byUid: uid,
      stillSignedIn: () => true,
    );
    final otherDraft = _draft(number: '0152/DR-RTC-MALI/2026');

    for (final restarted in [false, true]) {
      test('une autre personne n\'est pas bloquée ; l\'entrée laissée est '
          'jugée au retour de son auteur'
          '${restarted ? ', après un redémarrage' : ''}', () async {
        await lostIssue();
        await wipe();
        if (restarted) repo = on(db, box = Outbox(prefs));
        expect(await judge(box, 'fin'), 0);
        expect(await issue(by: _fin, draft: otherDraft), 'p1-1');
        expect(await count('receipts'), 1);
        expect((await stored('p1-1')).createdByUid, 'fin');
        for (final kept in [box, Outbox(prefs)]) {
          expect(kept.pending.single.byUid, 'cai');
          expect(kept.refused, isEmpty);
        }

        expect(await judge(box, 'cai'), 1);
        for (final kept in [box, Outbox(prefs)]) {
          expect(kept.pending, isEmpty);
          final e = kept.refused.single;
          expect((e.byUid, e.toVerify, e.docId), ('cai', false, 'd1'));
          expect(e.details, contains('Reçu n° $_first'));
        }
      });
    }

    test(
      'deux auteurs en attente : chaque réponse ne touche que son entrée',
      () async {
        final lost = await lostIssue();
        await wipe();
        final sending = gated.gate = Completer<void>();
        final second = issue(by: _fin, draft: otherDraft);
        await _settle();
        expect([for (final e in box.pending) e.byUid], ['cai', 'fin']);
        lost.completeError(_error('permission-denied'));
        await _settle();
        for (final kept in [box, Outbox(prefs)]) {
          expect(kept.pending.single.byUid, 'fin');
          expect(kept.refused.single.byUid, 'cai');
        }
        sending.complete();
        expect(await second, 'p1-1');
        expect(box.pending, isEmpty);
        expect(Outbox(prefs).refused.single.byUid, 'cai');
        expect(await count('receipts'), 1);
      },
    );

    test(
      'le reçu était parti : pas de second, et le premier est confirmé',
      () async {
        await lostIssue();
        await db.doc('$_root/receipts/p1-1').set({
          ...receipt().toMap(),
          'sourceId': 'p1',
          'createdByUid': 'cai',
          'createdAt': box.pending.single.firedAtMs,
        });
        await wipe();
        await expectLater(
          issue(by: _fin, draft: otherDraft),
          _refused('déjà un reçu actif'),
        );
        expect(await judge(box, 'cai'), 0);
        expect([...box.pending, ...box.refused], isEmpty);
      },
    );

    test('même personne, même session : elle peut refaire le reçu', () async {
      final lost = await lostIssue();
      // Effacement refusé : l'écriture peut encore partir, elle reste suivie.
      local.refused = true;
      await expectLater(wipe(), throwsA(isA<FirebaseException>()));
      await expectLater(issue(), _refused('en cours d\'envoi'));

      local.refused = false;
      await wipe();
      final sending = gated.gate = Completer<void>();
      final again = issue(draft: otherDraft);
      await _settle();
      expect(box.pending, hasLength(2));
      // La réponse tardive de l'ancien ne libère ni ne refuse le nouveau.
      lost.completeError(_error('permission-denied'));
      await _settle();
      expect(box.refused.single.details, contains(_first));
      expect(box.pending.single.details, contains(otherDraft.number));
      await expectLater(issue(), _refused('en cours d\'envoi'));
      sending.complete();
      expect(await again, 'p1-1');
      expect(box.pending, isEmpty);
      expect(await count('receipts'), 1);
    });

    test(
      'même session : l\'entrée laissée est jugée sans redémarrer',
      () async {
        await lostIssue();
        expect(await judge(box, 'cai'), 0);
        await wipe();
        expect(await judge(box, 'cai'), 1);
        expect(box.refused.single.receipt, isTrue);
      },
    );
  });

  group('annuler et renuméroter', () {
    setUp(() async => issue());

    test('annuler : Directeur seul, motif obligatoire, une fois', () async {
      for (final by in [_fin, _cai]) {
        await untouched(() => cancel('p1-1', by: by), 'Seul le Directeur');
      }
      await untouched(() => cancel('p1-1', reason: ' \u00a0 '), 'motif');
      await untouched(() => cancel('p1-1', reason: 'x' * 201), '200');
      await cancel('p1-1');
      expect((await stored('p1-1')).status, ReceiptStatus.cancelled);
      expect((await raw('verifications/p1-1'))['status'], 'cancelled');
      expect((await raw('$_root/payments/p1'))['status'], 'active');
      await untouched(() => cancel('p1-1'), 'déjà annulé');
    });

    test('renuméroter : Directeur ou Chargé, numéro libre', () async {
      await issue(
        p: _pay('p2'),
        draft: _draft(number: '0152/DR-RTC-MALI/2026'),
      );
      Future<void> to(String number, {Member? by}) async =>
          repo.renumber(_ws, by ?? _fin, await stored('p1-1'), number);
      await untouched(() => to('0153', by: _cai), 'Seuls le Directeur');
      await untouched(() => to('  '), 'Saisissez');
      await untouched(() => to('x' * 61), '60');
      await untouched(() => to(' $_first '), 'déjà ce numéro');
      await untouched(
        () => to(' 0152/DR-RTC-MALI/2026'),
        'Le numéro 0152/DR-RTC-MALI/2026 est déjà utilisé par un autre reçu.',
      );
      for (final bad in ['0153', '0151/dr-rtc-mali/2026']) {
        await untouched(
          () => to(bad),
          'suivre le modèle 0146/DR-RTC-MALI/2026',
        );
      }
      await to('0153/DR-RTC-MALI/2026', by: _dir);
      final r = await stored('p1-1');
      expect((r.number, r.rev), ('0153/DR-RTC-MALI/2026', 2));
      await cancel('p1-1');
      await untouched(() => to('0154/DR-RTC-MALI/2026'), 'déjà annulé');
    });

    test('reçu à l\'ancien numéro : corrigé vers le modèle, ou annulé tel '
        'quel', () async {
      const old = '0150/DR/RTC-MALI/2026';
      await db.doc('$_root/receipts/p1-1').update({'number': old});
      await untouched(() => _renumberTo(repo, stored, old), 'déjà ce numéro');
      await untouched(
        () => _renumberTo(repo, stored, '0149/DR/RTC-MALI/2026'),
        'suivre le modèle',
      );
      await _renumberTo(repo, stored, '0150/DR-RTC-MALI/2026');
      expect((await stored('p1-1')).number, '0150/DR-RTC-MALI/2026');

      await db.doc('$_root/receipts/p1-1').update({'number': old});
      await cancel('p1-1');
      final r = await stored('p1-1');
      expect((r.number, r.status), (old, ReceiptStatus.cancelled));
    });

    test('numéro pris, connu du serveur seul : refusé', () async {
      final scripted = ScriptedFirestore()
        ..queryDocs = {'p9-1': receipt(number: '0153/DR-RTC-MALI/2026').toMap()}
        ..cacheDocs = {};
      await expectLater(
        on(
          scripted,
        ).renumber(_ws, _dir, await stored('p1-1'), ' 0153/DR-RTC-MALI/2026'),
        _refused('Le numéro 0153/DR-RTC-MALI/2026 est déjà utilisé'),
      );
      expect(scripted.filters, [('number', '0153/DR-RTC-MALI/2026')]);
      expect(scripted.commits, isEmpty);
    });

    test('refusé par le serveur : dit, reçu inchangé, refus gardé', () async {
      final before = await raw('$_root/receipts/p1-1');
      for (final (send, text) in [
        (() => cancel('p1-1'), 'Annulation refusée'),
        (
          () async => repo.renumber(
            _ws,
            _fin,
            await stored('p1-1'),
            '0159/DR-RTC-MALI/2026',
          ),
          'Correction refusée',
        ),
      ]) {
        gated.gate = Completer<void>()..future.ignore();
        final check = expectLater(send(), _refused(text));
        await _settle();
        expect(pending.current, 1);
        gated.gate!.completeError(_error('permission-denied'));
        await check;
        expect(pending.current, 0);
        expect(await raw('$_root/receipts/p1-1'), before);
        expect(box.pending, isEmpty);
        expect(box.refused.last.change, isNotNull);
      }
    });
  });

  group('lecture', () {
    test('du plus récent au plus ancien, illisibles comptés', () async {
      final col = db.collection('$_root/receipts');
      for (final (id, at) in [('a-1', 1), ('c-1', 3), ('b-1', 2)]) {
        await col.doc(id).set({...receipt().toMap(), 'createdAt': at});
      }
      await col.doc('etat').set({
        ...receipt().toMap(),
        'createdAt': 4,
        'status': 'autre',
      });
      await col.doc('type').set({
        ...receipt().toMap(),
        'createdAt': 5,
        'cancelStampedAt': 'hier',
      });
      final all = await repo.watch(_ws).first;
      expect([for (final r in all.value) r.id], ['c-1', 'b-1', 'a-1']);
      expect((all.skipped, all.fromCache), (2, false));
      final page = await repo.watch(_ws, limit: 3).first;
      expect((page.value.length, page.skipped), (1, 2));
    });

    test('même numéro né sur deux appareils : les deux en double', () async {
      final col = db.collection('$_root/receipts');
      await col.doc('p1-1').set(receipt(number: _first).toMap());
      await col.doc('p2-1').set(receipt(number: _first).toMap());
      final all = await repo.watch(_ws).first;
      expect(duplicateReceiptIds(all.value), {'p1-1', 'p2-1'});
    });

    test('non confirmé tant que le cache ou une écriture attend', () async {
      final scripted = ScriptedFirestore();
      final seen = <Loaded<List<Receipt>>>[];
      final sub = on(scripted).watch(_ws).listen(seen.add);
      const path = '$_root/receipts';
      final docs = {'p1-1': receipt().toMap()};
      scripted
        ..emitQuery(path, docs, cache: true)
        ..emitQuery(path, docs, pending: true)
        ..emitQuery(path, docs);
      await _settle();
      expect([for (final l in seen) l.fromCache], [true, true, false]);
      await sub.cancel();
    });

    test('watchOne : absent, inconnu, en attente, illisible, refusé', () async {
      final scripted = ScriptedFirestore();
      final seen = <Loaded<Receipt?>>[];
      final sub = on(scripted).watchOne(_ws, 'p1-1').listen(seen.add);
      const path = '$_root/receipts/p1-1';
      final data = receipt().toMap();
      scripted
        ..emitDoc(path, null, cache: true)
        ..emitDoc(path, null)
        ..emitDoc(path, data, pending: true)
        ..emitDoc(path, data)
        ..emitDoc(path, {...data, 'rev': 'x'})
        ..emitDoc(path, {...data, 'status': 'autre'})
        ..emitDocError(path, _error('permission-denied'));
      await _settle();
      expect(
        [for (final l in seen) (l.value?.id, l.fromCache, l.incomplete)],
        [
          (null, true, false),
          (null, false, false),
          ('p1-1', true, false),
          ('p1-1', false, false),
          (null, false, true),
          (null, false, true),
          (null, false, true),
        ],
      );
      await sub.cancel();
    });

    test(
      'activeForEntry : l\'actif seulement, jamais « aucun » à tort',
      () async {
        expect(await repo.activeForEntry(_ws, 'o1'), isNull);
        final col = db.collection('$_root/receipts');
        await col
            .doc('o1-1')
            .set(receipt(entry: true, cancelled: true).toMap());
        expect(await repo.activeForEntry(_ws, 'o1'), isNull);
        final active = receipt(entry: true, issue: 2).toMap();
        await col.doc('o1-2').set(active);
        expect((await repo.activeForEntry(_ws, 'o1'))?.id, 'o1-2');
        // Le reçu d'un paiement n'est pas celui d'une entrée.
        await col.doc('p1-1').set(receipt().toMap());
        expect(await repo.activeForEntry(_ws, 'p1'), isNull);
        await col.doc('o1-2').set({...active, 'rev': 'x'});
        await expectLater(repo.activeForEntry(_ws, 'o1'), _refused('lire'));
        fakeAsync((async) {
          Object? error;
          on(ScriptedFirestore()..getHangs = true)
              .activeForEntry(_ws, 'o1')
              .then<void>((_) {}, onError: (Object e) => error = e);
          async.elapse(const Duration(seconds: 2));
          expect(error, isA<OperationException>());
        });
      },
    );
  });
}

/// Base locale dont l'effacement peut être refusé.
class _Wipeable extends Fake implements FirebaseFirestore {
  bool refused = false;

  @override
  Future<void> terminate() async {}

  @override
  Future<void> clearPersistence() async {
    if (refused) throw _error('failed-precondition');
  }
}
