import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/member_session.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/data/payment_repository.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/data/seen_cancellations.dart';
import 'package:livre_de_caisse/data/verification_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/receipt.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/domain/settlement.dart';
import 'package:livre_de_caisse/domain/verification.dart';

import '../domain/doc_fixtures.dart';
import '../domain/payment_fixtures.dart';
import '../domain/receipt_fixtures.dart';
import '../helpers/checked_operations.dart';
import '../helpers/gated_firestore.dart';
import '../helpers/recording_firestore.dart';
import '../helpers/scripted_firestore.dart';

const _ws = 'w1';
const _root = 'workspaces/$_ws';
const _payments = '$_root/payments';
const _number = '145/DR/2026';

Member _m(
  String uid,
  Role role, {
  List<String> books = const ['b1', 'b2'],
  MemberStatus status = MemberStatus.active,
  DateTime? from,
  DateTime? until,
}) => Member(
  uid: uid,
  displayName: 'Nom',
  email: '$uid@radio.cd',
  role: role,
  status: status,
  interimFrom: from,
  interimUntil: until,
  bookIds: books,
);

final _dir = _m('dir', Role.directeur, books: const []);
final _fin = _m('fin', Role.chargeFinances);
final _cai = _m('cai', Role.caissier);
final _int = _m(
  'int',
  Role.caissierInterim,
  from: DateTime.utc(2026, 11, 20),
  until: DateTime.utc(2026, 12, 20),
);

Book _book(String id, String name, {bool archived = false}) => Book(
  id: id,
  name: name,
  type: BookType.caisseEspeces,
  color: 1,
  archived: archived,
  openingUsdCents: 10000,
  openingCdfCents: 20000,
  balanceUsdCents: 10000,
  balanceCdfCents: 20000,
  createdAt: DateTime.utc(2026, 1, 1),
);

final _b1 = _book('b1', 'Caisse');
final _b2 = _book('b2', 'Studio');
final _old = _book('b1', 'Caisse', archived: true);

/// Facture de 180,00 $.
Document _invoice({DocStatus? status, Currency currency = Currency.usd}) => doc(
  number: _number,
  lines: [line(100, 18000)],
  currency: currency,
  status: status,
).copyWith(clientId: 'client1');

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

/// Base dont l'effacement peut être refusé.
class _Wipeable extends FakeFirebaseFirestore {
  bool refused = false;

  @override
  Future<void> terminate() async {}

  @override
  Future<void> clearPersistence() async {
    if (refused) throw _error('failed-precondition');
  }
}

void main() {
  late SharedPreferences prefs;
  late FakeFirebaseFirestore db;
  late Outbox box;
  late PendingWrites pending;
  late CheckedOperations ops;
  late PaymentRepository repo;
  late DateTime now;

  Future<void> build(FakeFirebaseFirestore base) async {
    db = base;
    for (final b in [_b1, _b2]) {
      await db
          .doc('$_root/books/${b.id}')
          .set(b.toCreateMap(lastAuditId: 'a0'));
    }
    await db.doc('$_root/documents/d1').set(_invoice().toMap());
    box = Outbox(prefs);
    pending = PendingWrites();
    final audit = AuditLog(db);
    ops = CheckedOperations(db, audit, pending: pending, outbox: box);
    repo = PaymentRepository(
      db,
      pending,
      operations: ops,
      verifications: VerificationRepository(db, audit, pending),
      now: () => now,
    );
  }

  setUp(() async {
    now = DateTime.utc(2026, 12, 1, 12);
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    await build(FakeFirebaseFirestore());
  });

  Future<Map<String, dynamic>> raw(String path) async =>
      (await db.doc('$_root/$path').get()).data()!;

  Future<Payment> stored(String id) async =>
      Payment.fromMap(id, await raw('payments/$id'));

  /// Reçu émis pour le paiement [id], avec sa fiche et son lien ; annulé seul
  /// par le Directeur si [cancelled].
  Future<Payment> withReceipt(String id, {bool cancelled = false}) async {
    final r = receipt(id: '$id-1', sourceId: id, cancelled: cancelled);
    await db.doc('$_root/receipts/${r.id}').set(r.toMap());
    await db.doc('verifications/${r.id}').set({
      ...receiptVerification(_ws, r.toMap(), signer: ''),
      'replacedBy': null,
      'withdrawn': false,
      'withdrawAuditId': null,
    });
    await db.doc('$_payments/$id').update({'receiptId': r.id});
    return stored(id);
  }

  /// Soldes [USD, CDF] de b1.
  Future<List<int>> balances() async {
    final b = await raw('books/b1');
    return [b['balanceUsdCents'] as int, b['balanceCdfCents'] as int];
  }

  Future<int> count(String path) async =>
      (await db.collection('$_root/$path').get()).size;

  Future<String> record({
    Member? by,
    Document? invoice,
    Book? book,
    Currency currency = Currency.usd,
    int amountCents = 18000,
    int? creditCents,
    int rateX100 = 284550,
    DateTime? date,
    String payer = 'Jean',
    String note = 'Solde',
    void Function()? onSent,
    void Function(Payment)? onRecorded,
    PaymentRepository? through,
  }) => (through ?? repo).record(
    _ws,
    by ?? _cai,
    invoice: invoice ?? _invoice(),
    book: book ?? _b1,
    method: PaymentMethod.cash,
    currency: currency,
    amountCents: amountCents,
    creditCents: creditCents ?? amountCents,
    rateX100: rateX100,
    date: date ?? DateTime(2026, 12, 1, 15, 30),
    payer: payer,
    note: note,
    onSent: onSent,
    onRecorded: onRecorded,
  );

  Future<void> cancel(
    Payment p, {
    Member? by,
    Book? book,
    String reason = 'Erreur de saisie',
    void Function()? onSent,
  }) => repo.cancel(
    _ws,
    by ?? _cai,
    p,
    book: book ?? _b1,
    reason: reason,
    onSent: onSent,
  );

  /// Rien n'est parti : ni paiement, ni opération, ni solde, ni file.
  Future<void> expectUntouched({int payments = 0}) async {
    expect(await count('payments'), payments);
    expect(await count('books/b1/operations'), payments);
    expect(await balances(), [10000 + payments * 18000, 20000]);
    expect(box.pending, isEmpty);
    expect(box.refused, isEmpty);
    expect(pending.current, 0);
  }

  group('encaisser', () {
    test('un lot de trois écritures : paiement, opération, solde', () async {
      final recording = RecordingFirestore();
      await build(recording);
      var sent = 0;
      Payment? recorded;
      final id = await record(
        onSent: () => sent++,
        onRecorded: (p) => recorded = p,
      );
      expect(sent, 1);
      expect(recorded?.id, id);
      expect([for (final b in recording.batches) b.length], [3]);
      final p = await raw('payments/$id');
      final opId = p['opId'] as String;
      expect(p, {
        'docId': 'd1',
        'docNumber': _number,
        'clientId': 'client1',
        'payer': 'Jean',
        'bookId': 'b1',
        'method': 'cash',
        'currency': 'USD',
        'amountCents': 18000,
        'creditCurrency': 'USD',
        'creditCents': 18000,
        'rateX100': 284550,
        'dateMs': day(2026, 12, 1),
        'note': 'Solde',
        'opId': opId,
        'createdByUid': 'cai',
        'createdByName': 'Nom',
        'createdAsInterim': false,
        'createdAt': now.millisecondsSinceEpoch,
        'status': 'active',
        for (final k in [
          'cancelOpId',
          'cancelReason',
          'cancelledByUid',
          'cancelledByName',
          'cancelledAtMs',
          'cancelledAsInterim',
          'cancelStampedAt',
          'excessAcceptedCents',
          'excessAcceptedByUid',
          'excessAcceptedByName',
          'excessAcceptedAtMs',
          'receiptId',
        ])
          k: null,
      });
      expect(await raw('books/b1/operations/$opId'), {
        'kind': 'in',
        'title': 'Paiement facture $_number',
        'currency': 'USD',
        'amountCents': 18000,
        'rateX100': 284550,
        'date': day(2026, 12, 1),
        'categoryId': 'ventesRecettes',
        'note': 'Solde',
        'status': 'active',
        'createdByUid': 'cai',
        'createdByName': 'Nom',
        'createdAt': now.millisecondsSinceEpoch,
        'createdAsInterim': false,
        'updatedAt': null,
        'lastAuditId': null,
        'hasAttachment': false,
        'rev': 1,
        'transferId': null,
        'paymentId': id,
        'toCurrency': null,
        'toAmountCents': null,
      });
      expect(await balances(), [28000, 20000]);
      expect((await raw('books/b1'))['lastOpId'], opId);
      expect(await count('audit'), 0);
      expect(await raw('documents/d1'), _invoice().toMap());
      expect(box.pending, isEmpty);
    });

    test('100 000 FC sur une facture en dollars : seul le solde en francs '
        'bouge', () async {
      final credit = creditFor(
        10000000,
        paid: Currency.cdf,
        invoice: Currency.usd,
        rateX100: 284550,
        remainingCents: 18000,
      );
      final id = await record(
        currency: Currency.cdf,
        amountCents: 10000000,
        creditCents: credit,
      );
      expect(await balances(), [10000, 10020000]);
      final p = await stored(id);
      expect((p.creditCents, p.creditCurrency), (3514, Currency.usd));
    });

    test('Directeur sans livre attribué, intérimaire en période', () async {
      await record(by: _dir);
      final p = await stored(await record(by: _int));
      expect(p.createdAsInterim, isTrue);
      final op = await raw('books/b1/operations/${p.opId}');
      expect(op['createdAsInterim'], isTrue);
    });

    test('payeur et note sans espaces autour', () async {
      final p = await stored(await record(payer: ' Jean ', note: ' Solde '));
      expect((p.payer, p.note), ('Jean', 'Solde'));
    });

    test('deux appareils encaissent la même facture : les deux paiements '
        'restent, l\'excédent est exact', () async {
      final other = CashServices.fromFirestore(db).payments;
      await record();
      await record(by: _fin, through: other);
      final all = (await repo.watchForDocs(_ws, ['d1']).first).value;
      expect(all, hasLength(2));
      expect(await balances(), [46000, 20000]);
      final s = settlementOf(_invoice(), all);
      expect((s.overpaidCents, s.excessToReview), (18000, true));
    });

    final refusals = <String, (Future<void> Function(), String)>{
      'facture annulée': (
        () => record(invoice: _invoice(status: DocStatus.cancelled)),
        'est annulée',
      ),
      'pro forma': (
        () => record(invoice: doc(type: DocType.proforma)),
        'Seule une facture',
      ),
      'devis': (
        () => record(invoice: doc(type: DocType.quote)),
        'Seule une facture',
      ),
      'livre fermé': (
        () => record(by: _m('cai', Role.caissier, books: ['b2'])),
        'accès au livre « Caisse »',
      ),
      'livre archivé': (() => record(by: _dir, book: _old), 'est archivé'),
      'révoqué': (
        () =>
            record(by: _m('cai', Role.caissier, status: MemberStatus.revoked)),
        'pas le droit',
      ),
      'montant à 0': (
        () => record(amountCents: 0, creditCents: 100),
        'supérieur à zéro',
      ),
      'imputation à 0': (
        () => record(currency: Currency.cdf, amountCents: 1, creditCents: 0),
        'trop petit',
      ),
      'imputation au-dessus du plafond': (
        () => record(
          currency: Currency.cdf,
          amountCents: 1,
          creditCents: maxAmountCents + 1,
        ),
        'maximum',
      ),
      'même devise, montants différents': (
        () => record(creditCents: 17999),
        'égal',
      ),
      'aucun taux': (() => record(rateX100: 0), 'taux'),
      'payeur trop long': (() => record(payer: 'x' * 121), 'payeur'),
      'note trop longue': (() => record(note: 'x' * 501), 'note'),
    };
    for (final MapEntry(key: name, value: (run, text)) in refusals.entries) {
      test('refusé avant tout envoi : $name', () async {
        await expectLater(run(), _refused(text));
        await expectUntouched();
      });
    }

    test('intérim fini : refusé, même pendant le délai d\'envoi', () async {
      now = DateTime.utc(2026, 12, 21);
      await expectLater(record(by: _int), _refused('période d\'intérim'));
      await expectUntouched();
    });

    test(
      'facture annulée ou modifiée d\'après le cache : rien ne part',
      () async {
        final ref = db.doc('$_root/documents/d1');
        for (final (change, text) in [
          ({'number': '146/DR/2026'}, 'modifiée'),
          ({'number': _number, 'clientId': 'c2'}, 'modifiée'),
          ({'clientId': 'client1', 'currency': 'CDF'}, 'modifiée'),
          ({'currency': 'USD', 'status': 'cancelled'}, 'est annulée'),
        ]) {
          await ref.update(change);
          var sent = 0;
          await expectLater(record(onSent: () => sent++), _refused(text));
          expect(sent, 0);
        }
        await expectUntouched();
      },
    );

    test('facture absente du cache : les règles décident', () async {
      await db.doc('$_root/documents/d1').delete();
      await record();
      expect(await count('payments'), 1);
    });
  });

  group('annuler', () {
    test(
      'par un Caissier : trois écritures, solde revenu, deux lignes',
      () async {
        final recording = RecordingFirestore();
        await build(recording);
        final p = await stored(
          await record(by: _fin, date: DateTime(2026, 11, 30)),
        );
        now = DateTime.utc(2026, 12, 3, 12);
        var sent = 0;
        await cancel(p, reason: ' Double saisie\u00a0', onSent: () => sent++);
        expect(sent, 1);
        expect([for (final b in recording.batches) b.length], [3, 3]);
        expect(await balances(), [10000, 20000]);
        final c = await stored(p.id);
        final before = p.toMap(), after = c.toMap();
        final back = await raw('books/b1/operations/${c.cancelOpId}');
        expect(
          {
            for (final k in after.keys)
              if (after[k] != before[k]) k: after[k],
          }..remove('cancelStampedAt'),
          {
            'status': 'cancelled',
            'cancelOpId': c.cancelOpId,
            'cancelReason': 'Double saisie',
            'cancelledByUid': 'cai',
            'cancelledByName': 'Nom',
            'cancelledAtMs': back['createdAt'],
            'cancelledAsInterim': false,
          },
        );
        expect(c.cancelStampedAt, isNotNull);
        expect(
          recording.batches.last.first['data'],
          containsPair('cancelStampedAt', FieldValue.serverTimestamp()),
        );
        expect(back['createdAt'], now.millisecondsSinceEpoch);
        expect(back['date'], day(2026, 12, 3));
        expect(
          [
            for (final k in ['kind', 'title', 'amountCents', 'currency'])
              back[k],
            for (final k in ['rateX100', 'note', 'paymentId', 'status'])
              back[k],
          ],
          [
            'out',
            'Annulation du paiement facture $_number',
            18000,
            'USD',
            284550,
            'Solde',
            p.id,
            'active',
          ],
        );
        expect(
          (await raw('books/b1/operations/${p.opId}'))['status'],
          'active',
        );
        expect(await count('books/b1/operations'), 2);
        expect(await count('audit'), 0);
      },
    );

    test('par un intérimaire : écrit sur le paiement', () async {
      final p = await stored(await record());
      await cancel(p, by: _int);
      expect((await stored(p.id)).cancelledAsInterim, isTrue);
    });

    test('un paiement en francs rend des francs', () async {
      final p = await stored(
        await record(
          currency: Currency.cdf,
          amountCents: 10000000,
          creditCents: 3514,
        ),
      );
      await cancel(p);
      expect(await balances(), [10000, 20000]);
    });

    final refusals = <String, (Future<void> Function(Payment), String)>{
      for (final (name, blank) in [
        ('vide', ''),
        ('d\'espaces', '  '),
        ('d\'espaces insécables', '\u00a0\u00a0'),
      ])
        'motif $name': ((p) => cancel(p, reason: blank), 'motif'),
      'motif trop long': ((p) => cancel(p, reason: 'x' * 201), 'motif'),
      'autre livre': ((p) => cancel(p, book: _b2), 'livre où'),
      'livre non ouvert': (
        (p) => cancel(p, by: _m('fin', Role.chargeFinances, books: ['b2'])),
        'accès au livre « Caisse »',
      ),
      'livre archivé': (
        (p) => cancel(p, by: _dir, book: _old),
        'Le livre « Caisse » est archivé : le Directeur doit le désarchiver '
            'avant d\'annuler ce paiement.',
      ),
      'révoqué': (
        (p) => cancel(
          p,
          by: _m('cai', Role.caissier, status: MemberStatus.revoked),
        ),
        'pas le droit',
      ),
    };
    for (final MapEntry(key: name, value: (run, text)) in refusals.entries) {
      test('refusé avant tout envoi : $name', () async {
        final p = await stored(await record());
        await expectLater(run(p), _refused(text));
        await expectUntouched(payments: 1);
      });
    }

    test('intérim fini : refusé', () async {
      final p = await stored(await record());
      now = DateTime.utc(2026, 12, 21);
      await expectLater(cancel(p, by: _int), _refused('période d\'intérim'));
      await expectUntouched(payments: 1);
    });

    test('déjà annulé, à l\'écran ou d\'après le cache', () async {
      final p = await stored(await record());
      await cancel(p);
      await expectLater(cancel(p), _refused('déjà annulé'));
      await expectLater(cancel(await stored(p.id)), _refused('déjà annulé'));
      expect(await count('books/b1/operations'), 2);
      expect(box.pending, isEmpty);
      expect(box.refused, isEmpty);
    });
  });

  group('annuler un paiement qui a un reçu', () {
    test('cinq écritures : le reçu et sa fiche, avec la même trace', () async {
      final recording = RecordingFirestore();
      await build(recording);
      final p = await withReceipt(await record());
      await cancel(p, by: _int, reason: ' Double saisie ');
      final lot = recording.batches.last;
      expect(lot, hasLength(5));
      Map<String, Object?> data(String path) =>
          lot.singleWhere((w) => w['path'] == path)['data']!
              as Map<String, Object?>;
      final trace = data('$_payments/${p.id}');
      // `increment(1)` des deux révisions : comparé par les lots JSON, plus bas.
      expect({...data('$_root/receipts/${p.id}-1')}..remove('rev'), {
        for (final k in [
          'status',
          'cancelReason',
          'cancelledByUid',
          'cancelledByName',
          'cancelledAtMs',
          'cancelledAsInterim',
          'cancelStampedAt',
        ])
          k: trace[k],
      });
      final fiche = data('verifications/${p.id}-1');
      expect(fiche.keys, unorderedEquals(['status', 'rev']));
      expect(fiche['status'], 'cancelled');

      final r = Receipt.fromMap('${p.id}-1', await raw('receipts/${p.id}-1'));
      expect((r.isActive, r.rev, r.lastAuditId), (false, 2, null));
      expect((r.cancelReason, r.cancelledAsInterim), ('Double saisie', true));
      expect((await stored(p.id)).receiptId, r.id);
      expect(await balances(), [10000, 20000]);
    });

    test('reçu déjà annulé seul : il n\'est pas annulé deux fois', () async {
      final recording = RecordingFirestore();
      await build(recording);
      final p = await withReceipt(await record(), cancelled: true);
      final before = await raw('receipts/${p.id}-1');
      await cancel(p);
      expect(recording.batches.last, hasLength(3));
      expect(await raw('receipts/${p.id}-1'), before);
      expect((await stored(p.id)).isActive, isFalse);
    });

    test(
      'reçu introuvable, ou serveur muet : il part avec le paiement',
      () async {
        for (final hangs in [false, true]) {
          final scripted = ScriptedFirestore()..getHangs = hangs;
          unawaited(
            CashServices.fromFirestore(scripted).payments.cancel(
              _ws,
              _dir,
              pay(receiptId: 'p1-1'),
              book: _b1,
              reason: 'Erreur',
            ),
          );
          // Serveur muet : cache, serveur, puis contrôle local, trois secondes.
          await Future<void>.delayed(Duration(milliseconds: hangs ? 3500 : 50));
          expect(
            scripted.commits.single,
            containsAll([
              '$_payments/p1',
              '$_root/receipts/p1-1',
              'verifications/p1-1',
            ]),
          );
        }
      },
    );

    test('un second appel pendant la lecture du reçu est refusé', () async {
      final p = await withReceipt(await record());
      final first = cancel(p);
      await expectLater(cancel(p), _refused('déjà en cours'));
      await first;
      expect(await count('books/b1/operations'), 2);
    });

    test('refus : le message et la file parlent du reçu', () async {
      final gated = GatedFirestore();
      await build(gated);
      final p = await stored(await record());
      const hint =
          'Un reçu a peut-être été émis entre-temps : rouvrez la facture et '
          'annulez de nouveau.';
      gated.gate = Completer<void>();
      final check = expectLater(cancel(p), _refused(hint));
      await pumpEventQueue();
      gated.gate!.completeError(_error('permission-denied'));
      await check;
      expect(box.refused.single.details, 'Motif : Erreur de saisie\n$hint');
    });
  });

  group('accepter l\'excédent', () {
    Future<void> accept(Payment p, int cents, {Member? by}) =>
        repo.acceptExcess(_ws, by ?? _fin, p, excessCents: cents);

    test('une seule écriture, quatre champs, hors de la file', () async {
      final recording = RecordingFirestore();
      await build(recording);
      final p = await stored(await record(amountCents: 20000));
      var sent = 0;
      await repo.acceptExcess(
        _ws,
        _fin,
        p,
        excessCents: 2000,
        onSent: () {
          sent++;
          expect(box.pending, isEmpty);
        },
      );
      expect(sent, 1);
      expect(recording.batches.last, [
        {
          'op': 'update',
          'path': '$_payments/${p.id}',
          'data': {
            'excessAcceptedCents': 2000,
            'excessAcceptedByUid': 'fin',
            'excessAcceptedByName': 'Nom',
            'excessAcceptedAtMs': now.millisecondsSinceEpoch,
          },
        },
      ]);
      final after = await stored(p.id);
      expect(settlementOf(_invoice(), [after]).excessToReview, isFalse);
      expect(await balances(), [30000, 20000]);
      // Relevé, par le Directeur, sans accès au livre.
      await accept(after, 2001, by: _dir);
      expect((await stored(p.id)).excessAcceptedByUid, 'dir');
    });

    test('refusé : Caissier, intérimaire, 0, déjà accepté, annulé', () async {
      final p = await stored(await record(amountCents: 20000));
      await expectLater(accept(p, 2000, by: _cai), _refused('Seuls'));
      await expectLater(accept(p, 2000, by: _int), _refused('Seuls'));
      await expectLater(accept(p, 0), _refused('aucun excédent'));
      await expectLater(accept(p, 1000000000000001), _refused('trop élevé'));
      expect((await stored(p.id)).excessAcceptedCents, isNull);
      await accept(p, 2000);
      final now = await stored(p.id);
      for (final seen in [p, now]) {
        await expectLater(accept(seen, 2000), _refused('déjà été accepté'));
        await expectLater(accept(seen, 1999), _refused('déjà été accepté'));
      }
      await cancel(now);
      await expectLater(accept(now, 3000), _refused('déjà annulé'));
      await expectLater(
        accept(await stored(p.id), 3000),
        _refused('déjà annulé'),
      );
      expect((await stored(p.id)).excessAcceptedCents, 2000);
    });

    test('refusé sur un paiement imputé dans une autre devise que la '
        'facture', () async {
      final p = await stored(await record());
      await db.doc('$_root/documents/d1').update({'currency': 'CDF'});
      await expectLater(accept(p, 2000), _refused('autre devise'));
      expect((await stored(p.id)).excessAcceptedCents, isNull);
    });

    test('posé sur le paiement actif le plus récent de la facture', () async {
      Future<void> put(Payment p) =>
          db.doc('$_payments/${p.id}').set(p.toMap());
      final old = pay(id: 'old', dateMs: day(2026, 12, 1), createdAt: 5);
      final same = pay(id: 'same', dateMs: day(2026, 12, 1), createdAt: 6);
      final last = pay(id: 'last', dateMs: day(2026, 12, 2), createdAt: 1);
      for (final p in [
        old,
        same,
        last,
        // Plus récents, mais aucun ne peut porter l'accord.
        pay(id: 'x', dateMs: day(2026, 12, 9), cancelled: true),
        pay(id: 'y', dateMs: day(2026, 12, 9), creditCurrency: Currency.cdf),
        pay(id: 'z', docId: 'd2', dateMs: day(2026, 12, 9)),
      ]) {
        await put(p);
      }
      for (final p in [old, same]) {
        await expectLater(accept(p, 2000), _refused('plus récent'));
        expect((await stored(p.id)).excessAcceptedCents, isNull);
      }
      await accept(last, 2000);
      expect((await stored('last')).excessAcceptedCents, 2000);
    });

    test('paiements absents du cache : l\'accord part, les règles '
        'décident', () async {
      final scripted = ScriptedFirestore()..cacheDocs = {};
      repo = CashServices.fromFirestore(scripted).payments;
      unawaited(accept(pay(), 2000));
      await pumpEventQueue();
      expect(scripted.commits, [
        ['$_payments/p1'],
      ]);
    });

    test('refus du serveur : expliqué, rien en file', () async {
      final gated = GatedFirestore();
      await build(gated);
      final p = await stored(await record(amountCents: 20000));
      gated.gate = Completer<void>();
      final check = expectLater(
        accept(p, 2000),
        throwsA(
          isA<OperationException>().having(
            (e) => e.messageFr,
            'messageFr',
            allOf(
              contains('un autre responsable a peut-être déjà accepté'),
              contains('la date et l\'heure de cet appareil'),
              isNot(contains('facture a peut-être été annulée')),
              isNot(contains('ce livre')),
            ),
          ),
        ),
      );
      await pumpEventQueue();
      expect(pending.current, 1);
      gated.gate!.completeError(_error('permission-denied'));
      await check;
      expect(box.refused, isEmpty);
      expect(pending.current, 0);
    });
  });

  group('file durable', () {
    late GatedFirestore gated;
    setUp(() async {
      gated = GatedFirestore();
      await build(gated);
    });

    test('hors ligne : en file, décrit, remis une fois', () async {
      gated.gate = Completer<void>();
      var sent = 0;
      final done = record(onSent: () => sent++);
      await pumpEventQueue();
      expect((sent, pending.current), (1, 1));
      final e = Outbox(prefs).pending.single;
      expect(_plain(e.label), 'Paiement de 180,00 \$ sur la facture $_number');
      expect((e.docId, e.bookId, e.bookName), ('d1', 'b1', 'Caisse'));
      expect((e.dateLabel, e.byUid), ('01/12/2026', 'cai'));
      gated.gate!.complete();
      final p = await stored(await done);
      expect(p.opId, e.opId);
      expect(box.pending, isEmpty);
    });

    test(
      'refus du serveur : dans les refus, ni paiement ni opération',
      () async {
        gated.gate = Completer<void>();
        final check = expectLater(
          record(),
          _refused(
            'Action refusée : la facture a peut-être été annulée, le paiement '
            'déjà annulé, ou vos droits sur ce livre ont changé.',
          ),
        );
        await pumpEventQueue();
        gated.gate!.completeError(_error('permission-denied'));
        await check;
        final e = box.refused.single;
        expect(e.docId, 'd1');
        expect(
          _plain(e.label),
          'Paiement de 180,00 \$ sur la facture $_number',
        );
        expect(e.details, 'Mode : Espèces\nPayeur : Jean\nNote : Solde');
        expect(await count('payments'), 0);
        expect(await count('books/b1/operations'), 0);
        expect(await balances(), [10000, 20000]);
      },
    );

    test('en file : montant retiré si la devise change ; ni payeur ni note '
        'vides', () async {
      gated.gate = Completer<void>();
      final done = record(
        currency: Currency.cdf,
        amountCents: 10000000,
        creditCents: 3514,
        payer: '',
        note: ' ',
      );
      await pumpEventQueue();
      expect(
        _plain(Outbox(prefs).pending.single.details!),
        'Retiré de la facture : 35,14 \$\nMode : Espèces',
      );
      gated.gate!.complete();
      await done;
    });

    test('annulation refusée : le paiement reste actif', () async {
      final p = await stored(await record());
      gated.gate = Completer<void>();
      final check = expectLater(cancel(p), _refused('Action refusée'));
      await pumpEventQueue();
      gated.gate!.completeError(_error('permission-denied'));
      await check;
      final e = box.refused.single;
      expect(e.docId, 'd1');
      expect(
        _plain(e.label),
        'Annulation du paiement de 180,00 \$ sur la facture $_number',
      );
      expect((await stored(p.id)).isActive, isTrue);
      expect(await balances(), [28000, 20000]);
    });

    test('deux annulations presque ensemble : une seule part', () async {
      final p = await stored(await record());
      gated.gate = Completer<void>();
      final first = cancel(p);
      await expectLater(cancel(p), _refused('déjà en cours'));
      await pumpEventQueue();
      await expectLater(cancel(p), _refused('déjà en cours'));
      expect((box.pending.length, pending.current), (1, 1));
      // Un échec libère le paiement : on peut recommencer.
      final failed = expectLater(first, _refused('Action refusée'));
      gated.gate!.completeError(_error('permission-denied'));
      await failed;
      gated.gate = null;
      await cancel(p);
      expect((await stored(p.id)).isActive, isFalse);
      expect(await balances(), [10000, 20000]);
      expect(await count('books/b1/operations'), 2);
      // Une réussite aussi : le refus vient alors du paiement lui-même.
      await expectLater(cancel(p), _refused('déjà annulé'));
    });

    test('données locales effacées à la déconnexion : l\'annulation perdue se '
        'refait', () async {
      final p = await stored(await record());
      final lost = gated.gate = Completer<void>();
      final first = cancel(p);
      await pumpEventQueue();
      final wipe = _Wipeable();
      final local = FirestoreLocalWipe(wipe, onWiped: repo.forgetCancellations);
      // Effacement refusé : l'écriture peut encore partir, elle reste suivie.
      wipe.refused = true;
      await expectLater(local.wipe(), throwsA(isA<FirebaseException>()));
      await expectLater(cancel(p), _refused('déjà en cours'));

      wipe.refused = false;
      await local.wipe();
      final again = gated.gate = Completer<void>();
      final second = cancel(p);
      await pumpEventQueue();
      // La réponse tardive de l'ancienne ne libère pas la nouvelle.
      final failed = expectLater(first, _refused('Action refusée'));
      lost.completeError(_error('permission-denied'));
      await failed;
      await expectLater(cancel(p), _refused('déjà en cours'));
      again.complete();
      await second;
      expect((await stored(p.id)).isActive, isFalse);
      expect(await balances(), [10000, 20000]);
    });

    test('réponse perdue, opération présente : rien n\'est refusé', () async {
      ops.check = (_, _) async => true;
      gated.gate = Completer<void>();
      final done = record();
      await pumpEventQueue();
      gated.gate!.completeError(_error('permission-denied'));
      await done;
      expect(box.pending, isEmpty);
      expect(box.refused, isEmpty);
    });

    test('issue inconnue : reste en file', () async {
      gated.gate = Completer<void>();
      final check = expectLater(
        record(),
        throwsA(isA<OperationUnconfirmedException>()),
      );
      await pumpEventQueue();
      gated.gate!.completeError(_error('unavailable'));
      await check;
      expect(box.pending.single.docId, 'd1');
    });
  });

  group('watchCancelled', () {
    final since = DateTime.utc(2026, 12, 10);
    Stream<Loaded<List<Payment>>> watch({int limit = cancelledLimit}) =>
        repo.watchCancelled(
          _ws,
          sinceMs: since.millisecondsSinceEpoch,
          limit: limit,
        );
    Future<void> put(Payment p) => db.doc('$_payments/${p.id}').set(p.toMap());
    List<String> ids(Loaded<List<Payment>> l) => [
      for (final p in l.value) p.id,
    ];
    Payment gone(
      String id,
      DateTime stamp, {
      String bookId = 'b1',
      int? cancelledAtMs,
    }) => pay(
      id: id,
      bookId: bookId,
      cancelled: true,
      cancelStampedAt: stamp,
      cancelledAtMs: cancelledAtMs,
    );

    test(
      'tout livre, du plus récent au plus ancien ; ni actif, ni ancien',
      () async {
        await put(pay(id: 'actif'));
        await put(gone('vieux', since.subtract(const Duration(seconds: 1))));
        await put(gone('limite', since));
        await put(gone('b', DateTime.utc(2026, 12, 12), bookId: 'fermé'));
        await put(gone('c', DateTime.utc(2026, 12, 14)));
        await expectLater(watch().map(ids), emitsThrough(['c', 'b', 'limite']));
        await expectLater(watch(limit: 2).map(ids), emitsThrough(['c', 'b']));
      },
    );

    test(
      '301 annulations : les 300 plus récentes, sans donner de limite',
      () async {
        final first = DateTime.utc(2026, 12, 11);
        for (var i = 0; i < 301; i++) {
          await put(gone('c$i', first.add(Duration(minutes: i))));
        }
        final l = await repo
            .watchCancelled(_ws, sinceMs: since.millisecondsSinceEpoch)
            .first;
        expect(ids(l), [for (var i = 300; i > 0; i--) 'c$i']);
      },
    );

    test('l\'heure de l\'appareil ne compte pas', () async {
      await put(gone('antidaté', DateTime.utc(2026, 12, 12), cancelledAtMs: 1));
      await put(
        gone(
          'postdaté',
          DateTime.utc(2026, 11, 1),
          cancelledAtMs: day(2099, 1, 1),
        ),
      );
      await expectLater(watch().map(ids), emitsThrough(['antidaté']));
    });

    test('une annulation illisible est comptée', () async {
      await put(gone('a', DateTime.utc(2026, 12, 12)));
      await db.doc('$_payments/a').update({'method': 'troc'});
      final l = await watch().first;
      expect(ids(l), isEmpty);
      expect(l.skipped, 1);
    });

    group('annulation pas encore envoyée', () {
      late ScriptedFirestore scripted;
      late List<Loaded<List<Payment>>> seen;
      final cache = cacheOnly(_payments);
      final sent = gone('sent', DateTime.utc(2026, 12, 12)).toMap();
      final waiting = {...sent, 'cancelStampedAt': null, 'cancelledAtMs': 1};

      setUp(() {
        scripted = ScriptedFirestore();
        repo = CashServices.fromFirestore(scripted).payments;
        seen = [];
        addTearDown(watch().listen(seen.add).cancel);
      });

      test('en tête, sans heure du serveur, puis à sa place', () async {
        scripted.emitQuery(cache, {'w': waiting, 'sent': sent}, cache: true);
        await pumpEventQueue();
        expect(seen, isEmpty, reason: 'la liste principale manque encore');
        scripted.emitQuery(_payments, {'sent': sent});
        await pumpEventQueue();
        expect(ids(seen.last), ['w', 'sent']);
        expect(seen.last.value.first.cancelStampedAt, isNull);
        expect(seen.last.fromCache, isFalse);
        // Envoyée : la requête principale la trouve, sans doublon.
        scripted.emitQuery(_payments, {'w': sent, 'sent': sent});
        await pumpEventQueue();
        expect(ids(seen.last), ['w', 'sent']);
        expect(seen.last.value.first.cancelStampedAt, isNotNull);
        scripted.emitQuery(cache, {'w': sent, 'sent': sent}, cache: true);
        await pumpEventQueue();
        expect(ids(seen.last), ['w', 'sent']);
      });

      test('une écriture en attente ici ne met pas en doute la liste des '
          'annulations reçues', () async {
        scripted.emitQuery(_payments, {'sent': sent}, pending: true);
        await pumpEventQueue();
        expect(ids(seen.single), ['sent']);
        expect(seen.single.fromCache, isFalse);
      });

      test('cache en erreur : la liste principale suffit', () async {
        scripted.emitDocError(cache, StateError('cache'));
        scripted.emitQuery(_payments, {'sent': sent}, cache: true);
        await pumpEventQueue();
        expect(ids(seen.single), ['sent']);
        expect(seen.single.fromCache, isTrue);
      });
    });

    group('appareil qui ne sait pas suivre le cache seul (Windows)', () {
      late ScriptedFirestore scripted;
      late PendingWrites writes;
      late List<Loaded<List<Payment>>> seen;
      late Future<void> Function() stop;
      final sent = gone('sent', DateTime.utc(2026, 12, 12)).toMap();
      final stampedW = gone('w', DateTime.utc(2026, 12, 14)).toMap();
      final waiting = {...stampedW, 'cancelStampedAt': null};

      /// Suit les annulations ; la liste principale a déjà répondu.
      Future<void> start({Map<String, JsonMap> cached = const {}}) async {
        scripted = ScriptedFirestore()
          ..cacheListenUnsupported = true
          ..cacheDocs = cached;
        final cash = CashServices.fromFirestore(scripted);
        writes = cash.pendingWrites;
        repo = cash.payments;
        seen = [];
        stop = watch().listen(seen.add).cancel;
        addTearDown(stop);
        scripted.emitQuery(_payments, {'sent': sent});
        await pumpEventQueue();
      }

      test('restée d\'une session précédente : montrée une fois, puis '
          'remplacée par l\'annulation horodatée', () async {
        await start(cached: {'w': waiting, 'sent': sent});
        expect(ids(seen.last), ['w', 'sent']);
        expect(seen.last.value.first.cancelStampedAt, isNull);
        expect(scripted.gets.map((g) => g.$2).toSet(), {Source.cache});
        scripted
          ..cacheDocs = {'w': stampedW, 'sent': sent}
          ..emitQuery(_payments, {'w': stampedW, 'sent': sent});
        await pumpEventQueue();
        expect(ids(seen.last), ['w', 'sent']);
        expect(seen.last.value.first.cancelStampedAt, isNotNull);
        // Plus en attente : elle ne reste pas si la liste principale la perd.
        scripted.emitQuery(_payments, {'sent': sent});
        await pumpEventQueue();
        expect(ids(seen.last), ['sent']);
      });

      test('relue quand le nombre d\'écritures en attente change', () async {
        await start();
        expect(ids(seen.last), ['sent']);
        scripted.cacheDocs = {'w': waiting};
        final write = Completer<void>();
        final tracked = writes.track(write.future);
        await pumpEventQueue();
        expect(ids(seen.last), ['w', 'sent']);
        scripted.cacheDocs = {};
        write.complete();
        await tracked;
        await pumpEventQueue();
        expect(ids(seen.last), ['sent']);
      });

      test('relue après la remise du lot, pas seulement avant', () async {
        await start();
        // Le cache n'a l'annulation qu'une fois le lot remis, bien après la
        // hausse du compteur ; le serveur ne répond jamais.
        // Les lectures d'avant ne répondent pas : la vérification locale prend
        // ses 500 ms, et seule une lecture d'après la remise peut aboutir.
        scripted
          ..getHangs = true
          ..onCommit = () => scripted
            ..getHangs = false
            ..cacheDocs = {'w': waiting};
        var handed = 0;
        unawaited(
          cancel(
            pay(id: 'w', docId: 'd1'),
            onSent: () => handed++,
          ),
        );
        await pumpEventQueue();
        expect(handed, 0);
        expect(ids(seen.last), ['sent']);
        await Future<void>.delayed(const Duration(milliseconds: 700));
        expect((handed, writes.current), (1, 1));
        expect(ids(seen.last), ['w', 'sent']);
      });

      test('plus rien n\'est lu après l\'arrêt', () async {
        await start();
        final before = scripted.gets.length;
        await stop();
        await writes.track(Future<void>.value());
        await pumpEventQueue();
        expect(scripted.gets.length, before);
      });
    });
  });

  group('watchForDocs', () {
    test('1 à 30 factures', () async {
      for (final n in [0, 31]) {
        expect(
          () => repo.watchForDocs(_ws, [for (var i = 0; i < n; i++) 'd$i']),
          throwsArgumentError,
        );
      }
      final l = await repo.watchForDocs(_ws, [
        for (var i = 0; i < 30; i++) 'd$i',
      ]).first;
      expect(l.value, isEmpty);
    });

    test('par jour puis heure de saisie, annulés compris ; illisible '
        'compté', () async {
      for (final p in [
        pay(id: 'c', dateMs: day(2026, 12, 2), createdAt: 1),
        pay(id: 'b', dateMs: day(2026, 12, 1), createdAt: 9, cancelled: true),
        pay(id: 'a', docId: 'd2', dateMs: day(2026, 12, 1), createdAt: 8),
        pay(id: 'x', docId: 'd3'),
        pay(id: 'z'),
      ]) {
        await db.doc('$_payments/${p.id}').set(p.toMap());
      }
      await db.doc('$_payments/z').update({'amountCents': 'dix'});
      final l = await repo.watchForDocs(_ws, ['d1', 'd2']).first;
      expect([for (final p in l.value) p.id], ['a', 'b', 'c']);
      expect(l.skipped, 1);
    });

    test('un paiement ou une annulation que le serveur n\'a pas accepté n\'est '
        'pas confirmé', () async {
      final scripted = ScriptedFirestore();
      final seen = <Loaded<List<Payment>>>[];
      addTearDown(
        CashServices.fromFirestore(scripted).payments
            .watchForDocs(_ws, ['d1'])
            .listen(seen.add)
            .cancel,
      );
      for (final (p, pending) in [
        (pay(), true),
        (pay(), false),
        (pay(cancelled: true), true),
        (pay(cancelled: true), false),
      ]) {
        scripted.emitQuery(_payments, {'p1': p.toMap()}, pending: pending);
        await pumpEventQueue();
        expect(seen.last.fromCache, pending);
        expect(seen.last.value.single.isActive, p.isActive);
      }
    });
  });

  // Les lots exacts, rejoués sur les vraies règles par payments.test.js.
  test('lots conformes à test/rules/payment_batches.json', () async {
    final recording = RecordingFirestore();
    await build(recording);
    final first = await record();
    now = now.add(const Duration(minutes: 1));
    final second = await record(
      currency: Currency.cdf,
      amountCents: 10000000,
      creditCents: 3514,
    );
    now = now.add(const Duration(minutes: 1));
    await cancel(await stored(first));
    now = now.add(const Duration(minutes: 1));
    await repo.acceptExcess(_ws, _fin, await stored(second), excessCents: 2000);
    now = now.add(const Duration(minutes: 1));
    final third = await record(by: _int, amountCents: 5000, note: '');
    now = now.add(const Duration(minutes: 1));
    await cancel(await withReceipt(third));

    // Identifiants tirés au hasard : renommés dans l'ordre d'apparition.
    var text = recording.batchesJson().replaceAll('$_root/', 'workspaces/wsA/');
    final names = <String, String>{};
    final seen = <String, int>{};
    for (final m in RegExp(
      '"workspaces/wsA/(?:books/b1/)?(payment|operation)s/([^"]+)"',
    ).allMatches(text)) {
      final kind = m.group(1)!;
      names.putIfAbsent(m.group(2)!, () {
        seen[kind] = (seen[kind] ?? 0) + 1;
        return '$kind${seen[kind]}';
      });
    }
    names.forEach((from, to) => text = text.replaceAll(from, to));
    expect(
      jsonDecode(text),
      jsonDecode(File('test/rules/payment_batches.json').readAsStringSync()),
      reason: text,
    );
  });
}
