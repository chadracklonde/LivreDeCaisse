import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/document_math.dart';
import 'package:livre_de_caisse/domain/money.dart';

DocLine line({
  int qty = 100,
  int price = 100,
  String designation = 'Spot',
  String unit = '',
}) => DocLine(
  qtyHundredths: qty,
  unit: unit,
  designation: designation,
  unitPriceCents: price,
);

Document doc({
  DocType type = DocType.invoice,
  List<DocLine>? lines,
  List<QuoteSection>? sections,
  int discount = 0,
  int deposit = 0,
  int? total,
  String clientName = 'Client',
  String? clientId = 'c1',
  DocStatus? status,
  int? validUntilMs,
  String designation = 'Spot',
}) {
  final base = Document(
    id: 'd1',
    type: type,
    number: '145/DR/2026',
    dateMs: 1797897600000,
    currency: Currency.usd,
    clientId: clientId,
    clientName: clientName,
    lines:
        lines ??
        (type == DocType.quote
            ? const []
            : [line(qty: 6000, price: 300, designation: designation)]),
    sections:
        sections ??
        (type == DocType.quote
            ? [
                QuoteSection(
                  name: 'A',
                  items: [
                    line(qty: 6000, price: 300, designation: designation),
                  ],
                ),
              ]
            : const []),
    title: '',
    subject: '',
    intro: '',
    validUntilMs: validUntilMs,
    discountCents: discount,
    depositCents: deposit,
    showWords: true,
    footnote: '',
    sourceDocId: null,
    status: status ?? type.statuses.first,
    totalCents: 0,
    createdByUid: 'u1',
    createdByName: 'Chargé',
    createdAsInterim: false,
    createdAt: null,
    updatedAt: null,
    lastAuditId: null,
    rev: 1,
  );
  return base.copyWith(totalCents: total ?? computedTotalCents(base));
}

void main() {
  group('lineTotalCents', () {
    test('arrondit à la moitié supérieure', () {
      expect(lineTotalCents(250, 333), 833);
      expect(lineTotalCents(1, 1), 0);
      expect(lineTotalCents(50, 1), 1);
    });
    test('60 × 3 USD = 180 USD', () {
      expect(lineTotalCents(6000, 300), 18000);
    });
    test('ne déborde pas sur des valeurs énormes', () {
      expect(
        lineTotalCents(9000000000000000000, 9000000000000000000),
        greaterThan(maxAmountCents),
      );
    });
  });

  group('totaux', () {
    test('facture : remise et acompte', () {
      final d = doc(discount: 1000, deposit: 5000);
      expect(subtotalCents(d), 18000);
      expect(computedTotalCents(d), 17000);
      expect(remainingCents(d), 12000);
    });
    test('devis : somme des rubriques, remise et acompte ignorés', () {
      final q = doc(
        type: DocType.quote,
        lines: const [],
        sections: [
          QuoteSection(
            name: 'A',
            items: [line(qty: 200, price: 1000), line(qty: 100, price: 550)],
          ),
          QuoteSection(name: 'B', items: [line(qty: 300, price: 100)]),
        ],
      );
      expect(q.sections[0].subtotalCents, 2550);
      expect(q.sections[1].subtotalCents, 300);
      expect(subtotalCents(q), 2850);
      expect(computedTotalCents(q), 2850);
      expect(remainingCents(q), 2850);
    });
  });

  group('validate', () {
    test('document correct', () {
      expect(validate(doc()), isNull);
    });
    test('devis sans client valide', () {
      expect(
        validate(doc(type: DocType.quote, clientId: null, clientName: '')),
        isNull,
      );
    });
    test('aucune ligne', () {
      expect(validate(doc(lines: const [])), DocumentIssue.noLine);
    });
    test('101 lignes', () {
      expect(
        validate(doc(lines: List.generate(101, (_) => line()))),
        DocumentIssue.tooManyLines,
      );
      expect(validate(doc(lines: List.generate(100, (_) => line()))), isNull);
    });
    test('quantité nulle, prix nul', () {
      expect(validate(doc(lines: [line(qty: 0)])), DocumentIssue.badQuantity);
      expect(validate(doc(lines: [line(price: 0)])), DocumentIssue.badPrice);
    });
    test('ligne trop grosse', () {
      expect(
        validate(doc(lines: [line(qty: 100, price: 100000000001)])),
        DocumentIssue.lineTooBig,
      );
      expect(
        validate(doc(lines: [line(qty: 100, price: maxAmountCents)])),
        isNull,
      );
    });
    test('total trop grand', () {
      final lines = [
        line(qty: 100, price: maxAmountCents),
        line(qty: 100, price: 1),
      ];
      expect(validate(doc(lines: lines)), DocumentIssue.totalTooBig);
    });
    test('remise plus grande que le sous-total', () {
      expect(validate(doc(discount: 18001)), DocumentIssue.discountTooBig);
      expect(validate(doc(discount: -1)), DocumentIssue.discountTooBig);
      expect(validate(doc(discount: 18000)), isNull);
    });
    test('acompte plus grand que le total', () {
      expect(validate(doc(deposit: 18001)), DocumentIssue.depositTooBig);
      expect(validate(doc(deposit: 18000)), isNull);
    });
    test('un devis refuse remise et acompte', () {
      final q = doc(type: DocType.quote);
      expect(
        validate(q.copyWith(discountCents: 100)),
        DocumentIssue.discountTooBig,
      );
      expect(
        validate(q.copyWith(depositCents: 100)),
        DocumentIssue.depositTooBig,
      );
    });
    test('total stocké différent du total calculé', () {
      expect(validate(doc(total: 17999)), DocumentIssue.totalMismatch);
    });
    test('facture et pro forma sans client', () {
      expect(
        validate(doc(clientId: null, clientName: '')),
        DocumentIssue.noClient,
      );
      expect(
        validate(doc(type: DocType.proforma, clientName: '  ')),
        DocumentIssue.noClient,
      );
    });
    test('textes trop longs', () {
      expect(validate(doc(designation: 'a' * 301)), DocumentIssue.textTooLong);
      expect(validate(doc(designation: 'a' * 300)), isNull);
      expect(validate(doc(clientName: 'a' * 121)), DocumentIssue.textTooLong);
      expect(
        validate(doc(lines: [line(unit: 'u' * 21)])),
        DocumentIssue.textTooLong,
      );
      expect(
        validate(doc().copyWith(number: 'n' * 61)),
        DocumentIssue.textTooLong,
      );
      expect(
        validate(doc().copyWith(footnote: 'f' * 501)),
        DocumentIssue.textTooLong,
      );
    });
    test('statut incompatible avec le type', () {
      expect(
        validate(doc(type: DocType.quote, status: DocStatus.paid)),
        DocumentIssue.badStatus,
      );
      expect(validate(doc(status: DocStatus.sent)), DocumentIssue.badStatus);
      expect(validate(doc(status: DocStatus.cancelled)), isNull);
    });
    test(
      'un devis compte les lignes de ses rubriques, 26 rubriques au plus',
      () {
        final sections = List.generate(
          27,
          (i) => QuoteSection(name: 'R$i', items: [line()]),
        );
        expect(
          validate(doc(type: DocType.quote, sections: sections)),
          DocumentIssue.tooManyLines,
        );
        expect(
          validate(doc(type: DocType.quote, sections: const [])),
          DocumentIssue.noLine,
        );
      },
    );
  });

  group('isExpired', () {
    final q = doc(type: DocType.quote, validUntilMs: 1000);
    test('vrai le lendemain, faux le jour même', () {
      expect(isExpired(q, 1001), isTrue);
      expect(isExpired(q, 1000), isFalse);
    });
    test('faux si annulé, sans échéance ou hors devis', () {
      expect(isExpired(q.copyWith(status: DocStatus.cancelled), 5000), isFalse);
      expect(isExpired(doc(type: DocType.quote), 5000), isFalse);
      expect(isExpired(doc(validUntilMs: 1000), 5000), isFalse);
    });
  });
}
