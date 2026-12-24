import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/money.dart';

import 'doc_fixtures.dart';

Map<String, Object?> invoiceMap() => {
  'type': 'invoice',
  'number': '145/DR-RTCMALI/2026',
  'dateMs': 1797897600000,
  'currency': 'USD',
  'clientId': 'c1',
  'clientName': 'Fondation X',
  'lines': [
    {
      'qtyHundredths': 6000,
      'unit': '',
      'designation': 'Spot publicitaire',
      'unitPriceCents': 300,
    },
  ],
  'sections': <Object?>[],
  'title': '',
  'subject': '',
  'intro': '',
  'validUntilMs': null,
  'dueMs': 1799971200000,
  'discountCents': 0,
  'showWords': true,
  'footnote': '',
  'deposit': '50 %',
  'delay': '10 jours',
  'warranty': '1 an',
  'sourceDocId': null,
  'status': 'pending',
  'totalCents': 18000,
  'createdByUid': 'u1',
  'createdByName': 'Chargé',
  'createdAsInterim': false,
  'createdAt': 1797897600000,
  'updatedAt': null,
  'lastAuditId': null,
  'rev': 1,
};

void main() {
  group('DocType et DocStatus', () {
    test('codes et libellés', () {
      expect(DocType.fromCode('proforma'), DocType.proforma);
      expect(DocType.invoice.label, 'Facture');
      expect(DocType.proforma.label, 'Facture pro forma');
      expect(DocType.quote.label, 'Devis');
      expect(() => DocType.fromCode('x'), throwsArgumentError);
      expect(DocStatus.fromCode('pending'), DocStatus.pending);
      expect(() => DocStatus.fromCode('x'), throwsArgumentError);
    });
    test('statuts par type', () {
      expect(DocType.invoice.statuses, [
        DocStatus.pending,
        DocStatus.cancelled,
      ]);
      expect(DocType.quote.statuses, [
        DocStatus.sent,
        DocStatus.accepted,
        DocStatus.cancelled,
      ]);
    });
    test('accord des libellés', () {
      expect(DocStatus.pending.labelFor(DocType.invoice), 'En attente');
      expect(DocStatus.pending.labelFor(DocType.proforma), 'En attente');
      expect(DocStatus.sent.labelFor(DocType.proforma), 'Envoyée');
      expect(DocStatus.accepted.labelFor(DocType.proforma), 'Acceptée');
      expect(DocStatus.cancelled.labelFor(DocType.invoice), 'Annulée');
      expect(DocStatus.sent.labelFor(DocType.quote), 'Envoyé');
      expect(DocStatus.accepted.labelFor(DocType.quote), 'Accepté');
      expect(DocStatus.cancelled.labelFor(DocType.quote), 'Annulé');
    });
    test('bascule', () {
      expect(DocStatus.sent.toggled, DocStatus.accepted);
      expect(DocStatus.accepted.toggled, DocStatus.sent);
      expect(DocStatus.cancelled.toggled, isNull);
    });
    test('une facture ne se bascule plus à la main', () {
      expect(DocStatus.pending.toggled, isNull);
      expect(DocStatus.sent.toggled, DocStatus.accepted);
      expect(() => DocStatus.fromCode('paid'), throwsArgumentError);
    });
  });

  group('DocLine et QuoteSection', () {
    test('aller-retour', () {
      final l = DocLine.fromMap({
        'qtyHundredths': 250,
        'unit': 'm',
        'designation': 'Tissu',
        'unitPriceCents': 333,
      });
      expect(l.totalCents, 833);
      expect(DocLine.fromMap(l.toMap()).toMap(), l.toMap());
      final s = QuoteSection.fromMap({
        'name': 'A',
        'items': [l.toMap()],
      });
      expect(s.subtotalCents, 833);
      expect(QuoteSection.fromMap(s.toMap()).toMap(), s.toMap());
    });
    test('rejette montant décimal, clé inconnue, clé manquante', () {
      final ok = {
        'qtyHundredths': 100,
        'unit': '',
        'designation': 'x',
        'unitPriceCents': 100,
      };
      expect(
        () => DocLine.fromMap({...ok, 'unitPriceCents': 9500.0}),
        throwsArgumentError,
      );
      expect(() => DocLine.fromMap({...ok, 'extra': 1}), throwsArgumentError);
      expect(
        () => DocLine.fromMap({'qtyHundredths': 100}),
        throwsArgumentError,
      );
    });
  });

  group('Document.fromMap / toMap', () {
    test('aller-retour, clés exactes, sans id', () {
      final d = Document.fromMap('d1', invoiceMap());
      expect(d.id, 'd1');
      expect(d.type, DocType.invoice);
      expect(d.currency, Currency.usd);
      expect(d.createdAt, DateTime.utc(2026, 12, 22));
      final map = d.toMap();
      expect(map.keys.toSet(), invoiceMap().keys.toSet());
      expect(map, invoiceMap());
      expect(map.containsKey('id'), isFalse);
    });
    test('copyWith peut remettre un champ facultatif à null', () {
      final d = Document.fromMap('d1', invoiceMap());
      expect(d.copyWith(clientId: null).clientId, isNull);
      expect(d.copyWith(rev: 2).clientId, 'c1');
      expect(d.copyWith(rev: 2).dueMs, day(2027, 1, 15));
      expect(d.copyWith(dueMs: null).dueMs, isNull);
      expect(d.copyWith(dueMs: 5).dueMs, 5);
    });
    test('acompte, délai et garantie : gardés, changés, vides par défaut', () {
      final d = Document.fromMap('d1', invoiceMap()).copyWith(rev: 2);
      expect((d.deposit, d.delay, d.warranty), ('50 %', '10 jours', '1 an'));
      final e = d.copyWith(deposit: '', delay: '3 j', warranty: '2 ans');
      expect((e.deposit, e.delay, e.warranty), ('', '3 j', '2 ans'));
      final blank = doc();
      expect((blank.deposit, blank.delay, blank.warranty), ('', '', ''));
    });
    test(
      'écrit avant les conditions : les trois clés absentes valent vide',
      () {
        final old = invoiceMap()
          ..remove('deposit')
          ..remove('delay')
          ..remove('warranty');
        final d = Document.fromMap('d1', old);
        expect((d.deposit, d.delay, d.warranty), ('', '', ''));
        expect(d.toMap(), containsPair('deposit', ''));
        final partial = Document.fromMap('d1', {...old, 'delay': '3 j'});
        expect((partial.deposit, partial.delay), ('', '3 j'));
      },
    );

    test('rejette les données inconnues ou mal typées', () {
      void bad(String key, Object? value) => expect(
        () => Document.fromMap('d1', {...invoiceMap(), key: value}),
        throwsArgumentError,
        reason: '$key = $value',
      );
      bad('type', 'receipt');
      bad('status', 'archived');
      bad('currency', 'EUR');
      bad('lines', 'pas une liste');
      bad('lines', [1]);
      bad('sections', {'a': 1});
      bad('totalCents', 18000.0);
      bad('discountCents', 9500.0);
      bad('rev', '1');
      bad('showWords', 1);
      bad('number', null);
      bad('dateMs', 1.5);
      bad('dueMs', 1.5);
      bad('dueMs', '2027');
      bad('depositCents', 0);
      bad('deposit', 50);
      bad('delay', null);
      bad('warranty', ['1 an']);
      bad('status', 'paid');
      expect(
        () => Document.fromMap('d1', {...invoiceMap(), 'inconnu': 1}),
        throwsArgumentError,
      );
      expect(
        () => Document.fromMap('d1', {...invoiceMap()}..remove('rev')),
        throwsArgumentError,
      );
    });
  });
}
