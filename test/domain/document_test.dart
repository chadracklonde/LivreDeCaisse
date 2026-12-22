import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/money.dart';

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
  'discountCents': 0,
  'depositCents': 0,
  'showWords': true,
  'footnote': '',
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
      expect(DocStatus.fromCode('paid'), DocStatus.paid);
      expect(() => DocStatus.fromCode('x'), throwsArgumentError);
    });
    test('statuts par type', () {
      expect(DocType.invoice.statuses, [
        DocStatus.pending,
        DocStatus.paid,
        DocStatus.cancelled,
      ]);
      expect(DocType.quote.statuses, [
        DocStatus.sent,
        DocStatus.accepted,
        DocStatus.cancelled,
      ]);
    });
    test('accord des libellés', () {
      expect(DocStatus.paid.labelFor(DocType.invoice), 'Payée');
      expect(DocStatus.pending.labelFor(DocType.proforma), 'En attente');
      expect(DocStatus.sent.labelFor(DocType.proforma), 'Envoyée');
      expect(DocStatus.accepted.labelFor(DocType.proforma), 'Acceptée');
      expect(DocStatus.cancelled.labelFor(DocType.invoice), 'Annulée');
      expect(DocStatus.sent.labelFor(DocType.quote), 'Envoyé');
      expect(DocStatus.accepted.labelFor(DocType.quote), 'Accepté');
      expect(DocStatus.cancelled.labelFor(DocType.quote), 'Annulé');
    });
    test('bascule', () {
      expect(DocStatus.pending.toggled, DocStatus.paid);
      expect(DocStatus.paid.toggled, DocStatus.pending);
      expect(DocStatus.sent.toggled, DocStatus.accepted);
      expect(DocStatus.accepted.toggled, DocStatus.sent);
      expect(DocStatus.cancelled.toggled, isNull);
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
    });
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
