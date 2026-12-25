import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/amount_words.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/receipt.dart';

import 'doc_fixtures.dart';
import 'payment_fixtures.dart';
import 'receipt_fixtures.dart';

/// Les 30 clés remplies, avec des valeurs toutes différentes.
Map<String, Object?> receiptMap() => {
  'number': '0151/DR/RTC-MALI/2026',
  'dateMs': 1797984000000,
  'sourceKind': 'payment',
  'sourceId': 'p1',
  'issue': 3,
  'bookId': 'b1',
  'docId': 'd1',
  'docNumber': '145/DR-RTCMALI/2026',
  'sourceDateMs': 1797897600000,
  'method': 'mobileMoney',
  'payer': 'Fondation X',
  'purpose': 'Diffusion de spots',
  'currency': 'CDF',
  'amountCents': 1400000,
  'amountWords': 'Quatorze mille francs congolais.',
  'collectedByName': 'Caissier',
  'collectedAsInterim': true,
  'createdByUid': 'u1',
  'createdByName': 'Chargé',
  'createdAsInterim': false,
  'createdAt': 1797897600001,
  'status': 'cancelled',
  'cancelReason': 'Double saisie',
  'cancelledByUid': 'u2',
  'cancelledByName': 'Directeur',
  'cancelledAtMs': 1797897600002,
  'cancelledAsInterim': false,
  'cancelStampedAt': Timestamp.fromMillisecondsSinceEpoch(1797897600004),
  'lastAuditId': 'a1',
  'rev': 2,
};

const nullableKeys = {
  'cancelReason',
  'cancelledByUid',
  'cancelledByName',
  'cancelledAtMs',
  'cancelledAsInterim',
  'cancelStampedAt',
  'lastAuditId',
};

Operation entry({
  String id = 'o1',
  String bookId = 'b1',
  OpKind kind = OpKind.entree,
  String title = 'Loyer du studio',
  Currency currency = Currency.usd,
  int amountCents = 5000,
  DateTime? date,
  OpStatus status = OpStatus.active,
}) => Operation(
  id: id,
  bookId: bookId,
  kind: kind,
  title: title,
  currency: currency,
  amountCents: amountCents,
  rateX100: 284550,
  date: date ?? DateTime.utc(2026, 12, 15),
  categoryId: 'ventesRecettes',
  note: '',
  status: status,
  createdByUid: 'u1',
  createdByName: 'Caissier',
  createdAt: DateTime.utc(2026, 12, 15, 8),
  createdAsInterim: false,
  updatedAt: null,
  lastAuditId: null,
  hasAttachment: false,
  rev: 1,
  transferId: null,
  toCurrency: null,
  toAmountCents: null,
);

void main() {
  const n = '0151/DR-RTC-MALI/2026';
  final t = day(2026, 12, 20);

  group('Receipt', () {
    test('aller-retour exact, 30 clés remplies', () {
      expect(receiptMap(), hasLength(30));
      final r = Receipt.fromMap('p1-3', receiptMap());
      expect((r.id, r.issue, r.rev), ('p1-3', 3, 2));
      expect(r.sourceKind, ReceiptSource.payment);
      expect((r.dateMs, r.sourceDateMs), (1797984000000, 1797897600000));
      expect(r.method, PaymentMethod.mobileMoney);
      expect((r.status, r.isActive), (ReceiptStatus.cancelled, false));
      expect(
        r.cancelStampedAt,
        DateTime.fromMillisecondsSinceEpoch(1797897600004, isUtc: true),
      );
      expect(r.toMap(), receiptMap());
    });

    test('un reçu actif écrit aussi ses clés vides', () {
      Set<String> empty(Map<String, Object?> map) => {
        for (final e in map.entries)
          if (e.value == null) e.key,
      };
      final paid = receipt().toMap();
      expect(paid.keys.toSet(), receiptMap().keys.toSet());
      expect(empty(paid), nullableKeys);
      expect(Receipt.fromMap('p1-1', paid).toMap(), paid);
      expect(Receipt.fromMap('p1-1', paid).isActive, isTrue);

      final cash = receipt(entry: true).toMap();
      expect(cash['sourceKind'], 'entry');
      expect(empty(cash), {...nullableKeys, 'docId', 'docNumber', 'method'});
      expect(Receipt.fromMap('o1-1', cash).toMap(), cash);
    });

    test('annulation pas encore synchronisée : lue quand même', () {
      final r = Receipt.fromMap('p1-1', {
        ...receiptMap(),
        'cancelStampedAt': null,
      });
      expect((r.isActive, r.cancelStampedAt), (false, null));
    });

    test('clé inconnue ou manquante refusée', () {
      for (final key in ['id', 'autre']) {
        expect(
          () => Receipt.fromMap('p1-1', {...receiptMap(), key: 'x'}),
          throwsArgumentError,
          reason: key,
        );
      }
      for (final key in receiptMap().keys) {
        expect(
          () => Receipt.fromMap('p1-1', receiptMap()..remove(key)),
          throwsArgumentError,
          reason: key,
        );
      }
    });

    test('type ou valeur inattendus refusés', () {
      const wrong = <String, Object?>{
        'amountCents': '5000',
        'dateMs': 1.5,
        'number': null,
        'sourceKind': 'debt',
        'status': 'replaced',
        'method': 'carte',
        'currency': 'EUR',
        'cancelStampedAt': 1797897600004,
      };
      for (final e in wrong.entries) {
        expect(
          () => Receipt.fromMap('p1-1', {...receiptMap(), e.key: e.value}),
          throwsArgumentError,
          reason: e.key,
        );
      }
    });
  });

  test('receiptId : la source puis le rang', () {
    expect(receiptId('pay1', 1), 'pay1-1');
    expect(receiptId('pay1', 2), 'pay1-2');
  });

  group('draftForPayment', () {
    final p = pay(payer: 'Payeur');
    final f = doc(clientName: 'Client de la facture', subject: 'Spots radio');

    test('valeurs proposées', () {
      final d = draftForPayment(p, invoice: f, number: n, todayMs: t);
      expect((d.number, d.dateMs), (n, t));
      expect((d.payer, d.purpose), (p.payer, f.subject));
      expect(d.amountWords, amountWordsLine(p.amountCents, p.currency));
      expect(receiptProblem(d, sourceDateMs: p.dateMs), isNull);
    });

    test('sans payeur, le client de la facture', () {
      for (final payer in ['', '  ']) {
        final d = draftForPayment(
          pay(payer: payer),
          invoice: f,
          number: n,
          todayMs: t,
        );
        expect(d.payer, f.clientName);
      }
      expect(
        draftForPayment(
          pay(payer: ''),
          number: n,
          todayMs: t,
        ).payer,
        isEmpty,
      );
    });

    test('sans facture ou sans objet, le numéro de la facture', () {
      final wanted = 'Paiement de la facture n° ${p.docNumber}';
      expect(draftForPayment(p, number: n, todayMs: t).purpose, wanted);
      for (final subject in ['', '  ']) {
        expect(
          draftForPayment(
            p,
            invoice: doc(subject: subject),
            number: n,
            todayMs: t,
          ).purpose,
          wanted,
        );
      }
    });

    test('un objet trop long est coupé', () {
      final d = draftForPayment(
        p,
        invoice: doc(subject: 'o' * 300),
        number: n,
        todayMs: t,
      );
      expect(d.purpose, 'o' * maxPurposeLength);
      expect(receiptProblem(d, sourceDateMs: p.dateMs), isNull);
    });

    test('jamais daté avant le paiement (horloge en retard)', () {
      final d = draftForPayment(
        p,
        number: n,
        todayMs: p.dateMs - Duration.millisecondsPerDay,
      );
      expect(d.dateMs, p.dateMs);
    });
  });

  test('draftForEntry : le titre pour motif, le payeur à saisir', () {
    final op = entry();
    final d = draftForEntry(op, number: n, todayMs: t);
    expect((d.number, d.dateMs), (n, t));
    expect((d.purpose, d.payer), (op.title, ''));
    expect(d.amountWords, 'Cinquante dollars américains.');
    expect(
      draftForEntry(op, number: n, todayMs: day(2026, 12, 14)).dateMs,
      day(2026, 12, 15),
    );
  });

  test('la plus longue somme en lettres tient dans la limite', () {
    for (final c in Currency.values) {
      expect(
        amountWordsLine(99797797797, c).length,
        lessThanOrEqualTo(maxAmountWordsLength),
      );
    }
  });

  group('receiptProblem', () {
    ReceiptDraft draft({
      String number = n,
      int? dateMs,
      String payer = 'Payeur',
      String purpose = 'Motif',
      String amountWords = 'Dix dollars américains.',
    }) => ReceiptDraft(
      number: number,
      dateMs: dateMs ?? t,
      payer: payer,
      purpose: purpose,
      amountWords: amountWords,
    );
    String? problem(ReceiptDraft d) => receiptProblem(d, sourceDateMs: t);

    test('accepte les longueurs maximales et le jour de la source', () {
      expect((maxPurposeLength, maxAmountWordsLength), (200, 300));
      expect(
        problem(
          draft(
            number: '${'1' * 43}/DR-RTC-MALI/2026',
            payer: 'p' * 120,
            purpose: 'm' * 200,
            amountWords: 's' * 300,
          ),
        ),
        isNull,
      );
    });

    test('refuse un numéro hors du modèle, avant les autres champs', () {
      for (final bad in ['0151/DR/RTC-MALI/2026', '151']) {
        expect(
          problem(draft(number: bad, payer: '')),
          contains('suivre le modèle 0146/DR-RTC-MALI/2026'),
          reason: bad,
        );
      }
      expect(problem(draft(number: '')), 'Saisissez le numéro du reçu.');
    });

    test('refuse un champ vide', () {
      for (final blank in ['', '  ']) {
        expect(problem(draft(number: blank)), 'Saisissez le numéro du reçu.');
        expect(problem(draft(payer: blank)), 'Saisissez le nom du payeur.');
        expect(problem(draft(purpose: blank)), 'Saisissez le motif du reçu.');
        expect(
          problem(draft(amountWords: blank)),
          'Saisissez la somme en toutes lettres.',
        );
      }
    });

    test('refuse un champ trop long', () {
      expect(problem(draft(number: 'n' * 61)), contains('60 caractères'));
      expect(problem(draft(payer: 'p' * 121)), contains('120 caractères'));
      expect(problem(draft(purpose: 'm' * 201)), contains('200 caractères'));
      expect(
        problem(draft(amountWords: 's' * 301)),
        contains('300 caractères'),
      );
    });

    test('refuse une date avant la source', () {
      expect(problem(draft(dateMs: day(2026, 12, 19))), contains('20/12/2026'));
    });
  });

  group('receiptMatchesEntry', () {
    final r = receipt(entry: true);

    test('vrai tant que l\'argent n\'a pas changé', () {
      expect(receiptMatchesEntry(r, entry()), isTrue);
      expect(receiptMatchesEntry(r, entry(title: 'Autre titre')), isTrue);
    });

    test('faux si montant, devise, date, sens ou état a changé', () {
      final changed = {
        'montant': entry(amountCents: 5001),
        'devise': entry(currency: Currency.cdf),
        'date': entry(date: DateTime.utc(2026, 12, 14)),
        'sens': entry(kind: OpKind.sortie),
        'état': entry(status: OpStatus.deleted),
      };
      changed.forEach(
        (what, op) => expect(receiptMatchesEntry(r, op), isFalse, reason: what),
      );
    });

    test('faux pour une autre entrée, ou le reçu d\'un paiement', () {
      expect(receiptMatchesEntry(r, entry(id: 'o2')), isFalse);
      expect(receiptMatchesEntry(r, entry(bookId: 'b2')), isFalse);
      expect(receiptMatchesEntry(receipt(sourceId: 'o1'), entry()), isFalse);
    });
  });
}
