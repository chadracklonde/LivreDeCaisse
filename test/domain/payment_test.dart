import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/payment.dart';

import 'payment_fixtures.dart';

/// Toutes les clés remplies, avec des valeurs toutes différentes.
Map<String, Object?> paymentMap() => {
  'docId': 'd1',
  'docNumber': '145/DR-RTCMALI/2026',
  'clientId': 'c1',
  'payer': 'Fondation X',
  'bookId': 'b1',
  'method': 'mobileMoney',
  'currency': 'CDF',
  'amountCents': 1400000,
  'creditCurrency': 'USD',
  'creditCents': 492,
  'rateX100': 284550,
  'dateMs': 1797897600000,
  'note': 'Acompte',
  'opId': 'o1',
  'createdByUid': 'u1',
  'createdByName': 'Caissier',
  'createdAsInterim': true,
  'createdAt': 1797897600001,
  'status': 'cancelled',
  'cancelOpId': 'o2',
  'cancelReason': 'Double saisie',
  'cancelledByUid': 'u2',
  'cancelledByName': 'Intérimaire',
  'cancelledAtMs': 1797897600002,
  'cancelledAsInterim': false,
  'cancelStampedAt': Timestamp.fromMillisecondsSinceEpoch(1797897600004),
  'excessAcceptedCents': 500,
  'excessAcceptedByUid': 'u3',
  'excessAcceptedByName': 'Directeur',
  'excessAcceptedAtMs': 1797897600003,
  'receiptId': 'p1-2',
};

const nullableKeys = {
  'clientId',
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
};

void main() {
  test('aller-retour exact, toutes clés remplies', () {
    final p = Payment.fromMap('p1', paymentMap());
    expect(p.id, 'p1');
    expect(p.method, PaymentMethod.mobileMoney);
    expect((p.currency, p.creditCurrency), (Currency.cdf, Currency.usd));
    expect((p.amountCents, p.creditCents), (1400000, 492));
    expect((p.status, p.isActive), (PaymentStatus.cancelled, false));
    expect((p.createdAt, p.cancelledAtMs), (1797897600001, 1797897600002));
    expect(p.excessAcceptedAtMs, 1797897600003);
    expect(
      p.cancelStampedAt,
      DateTime.fromMillisecondsSinceEpoch(1797897600004, isUtc: true),
    );
    expect(p.receiptId, 'p1-2');
    expect(p.toMap(), paymentMap());
    expect(p.toMap(), hasLength(31));
  });

  test('un paiement actif écrit aussi ses clés vides', () {
    final map = pay().toMap();
    expect(map.keys.toSet(), paymentMap().keys.toSet());
    expect({
      for (final e in map.entries)
        if (e.value == null) e.key,
    }, nullableKeys);
    final p = Payment.fromMap('p1', map);
    expect(p.isActive, isTrue);
    expect(p.toMap(), map);
  });

  test(
    'annulation pas encore synchronisée : horodatage vide, lue quand même',
    () {
      final p = Payment.fromMap('p1', {
        ...paymentMap(),
        'cancelStampedAt': null,
      });
      expect((p.isActive, p.cancelStampedAt), (false, null));
      expect(p.cancelledAtMs, 1797897600002);
    },
  );

  test('horodatage en millisecondes refusé', () {
    expect(
      () => Payment.fromMap('p1', {
        ...paymentMap(),
        'cancelStampedAt': 1797897600004,
      }),
      throwsArgumentError,
    );
  });

  test('clé inconnue refusée, id compris', () {
    for (final key in ['id', 'autre']) {
      expect(
        () => Payment.fromMap('p1', {...paymentMap(), key: 'x'}),
        throwsArgumentError,
        reason: key,
      );
    }
  });

  test('clé manquante refusée, même facultative', () {
    for (final key in paymentMap().keys) {
      expect(
        () => Payment.fromMap('p1', paymentMap()..remove(key)),
        throwsArgumentError,
        reason: key,
      );
    }
  });

  test('valeur nulle ou de mauvais type refusée', () {
    for (final key in paymentMap().keys) {
      expect(
        () => Payment.fromMap('p1', {...paymentMap(), key: 1.5}),
        throwsArgumentError,
        reason: key,
      );
      if (nullableKeys.contains(key)) continue;
      expect(
        () => Payment.fromMap('p1', {...paymentMap(), key: null}),
        throwsArgumentError,
        reason: key,
      );
    }
  });

  test('mode, devise ou statut inconnu refusé', () {
    for (final key in ['method', 'currency', 'creditCurrency', 'status']) {
      expect(
        () => Payment.fromMap('p1', {...paymentMap(), key: 'inconnu'}),
        throwsArgumentError,
        reason: key,
      );
    }
  });

  test('titres et libellés', () {
    final p = pay(docNumber: '145/DR-RTCMALI/2026');
    expect(p.title, 'Paiement facture 145/DR-RTCMALI/2026');
    expect(p.cancelTitle, 'Annulation du paiement facture 145/DR-RTCMALI/2026');
    expect(
      [for (final m in PaymentMethod.values) m.labelFr],
      ['Espèces', 'Virement', 'Mobile money', 'Chèque', 'Autre'],
    );
    expect(
      (maxPayerLength, maxPaymentNoteLength, maxCancelReasonLength),
      (120, 500, 200),
    );
  });
}
