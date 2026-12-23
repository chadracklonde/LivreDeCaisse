import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/invoice_review.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/payment.dart';

import 'doc_fixtures.dart';
import 'payment_fixtures.dart';

/// 1 000 FC reçus, [creditCents] retirés de la facture : loin du taux du jour.
Payment odd(String id, String docId, {int creditCents = 5000}) => pay(
  id: id,
  docId: docId,
  currency: Currency.cdf,
  amountCents: 100000,
  creditCents: creditCents,
);

Payment other(String id, String docId) =>
    pay(id: id, docId: docId, creditCurrency: Currency.cdf);

void main() {
  List<InvoiceReview> run(
    List<Document> docs,
    List<Payment> paid, {
    bool manager = true,
    Set<String> seen = const {},
  }) {
    final byDoc = <String, List<Payment>>{};
    for (final p in paid) {
      (byDoc[p.docId] ??= []).add(p);
    }
    return invoicesToReview(
      docs,
      byDoc,
      manager: manager,
      gapSeen: seen.contains,
    );
  }

  /// `facture : motif + motif` ; deux listes dans un tuple ne se comparent pas.
  List<String> brief(List<InvoiceReview> review) => [
    for (final r in review)
      '${r.invoice.id} : ${[for (final m in r.reasons) m.name].join(' + ')}',
  ];

  // Mêlées exprès : l'ordre rendu suit d'abord le premier motif.
  final docs = [
    doc(id: 'annulee', status: DocStatus.cancelled),
    doc(id: 'taux'),
    doc(id: 'saine'),
    doc(id: 'trop'),
    doc(id: 'devise'),
    doc(id: 'deux'),
    doc(id: 'devis', type: DocType.quote),
    doc(id: 'proforma', type: DocType.proforma),
  ];
  final paid = [
    pay(id: '1', docId: 'annulee', amountCents: 90000),
    odd('2', 'taux'),
    pay(id: '3', docId: 'saine'),
    pay(id: '4', docId: 'trop', amountCents: 12000),
    other('5', 'devise'),
    odd('6', 'deux', creditCents: 12000),
    pay(id: '7', docId: 'devis', amountCents: 90000),
    pay(id: '8', docId: 'proforma', amountCents: 90000),
  ];

  test('une entrée par facture, tous ses motifs, par premier motif puis dans '
      'l\'ordre reçu', () {
    final review = run(docs, paid);
    expect(brief(review), [
      'trop : overpaid',
      'deux : overpaid + rateGap',
      'devise : mismatched',
      'taux : rateGap',
      'annulee : cancelledPaid',
    ]);
    expect(review.first.settlement.overpaidCents, 2000);
  });

  test('sans le droit d\'examiner : la seule facture annulée', () {
    expect(brief(run(docs, paid, manager: false)), ['annulee : cancelledPaid']);
  });

  test('excédent : accepté, il se tait ; dépassé, il revient', () {
    final accepted = pay(
      id: '1',
      amountCents: 12000,
      excessAcceptedCents: 2000,
    );
    expect(run([doc()], [accepted]), isEmpty);
    expect(brief(run([doc()], [accepted, pay(id: '2', amountCents: 1)])), [
      'd1 : overpaid',
    ]);
  });

  test('excédent et autre devise : les deux motifs', () {
    expect(
      brief(run([doc()], [pay(id: '1', amountCents: 12000), other('2', 'd1')])),
      ['d1 : overpaid + mismatched'],
    );
  });

  test('écart vu : absent, sans effacer un autre motif', () {
    expect(run([doc()], [odd('1', 'd1')], seen: {'1'}), isEmpty);
    expect(
      brief(run([doc()], [odd('1', 'd1', creditCents: 12000)], seen: {'1'})),
      ['d1 : overpaid'],
    );
    final two = [odd('1', 'd1', creditCents: 10), odd('2', 'd1')];
    expect(brief(run([doc()], two, seen: {'1'})), ['d1 : rateGap']);
  });

  test('facture annulée : un seul motif, et seulement avec de l\'argent', () {
    final cancelled = doc(status: DocStatus.cancelled);
    expect(
      brief(
        run(
          [cancelled],
          [odd('1', 'd1', creditCents: 12000), other('2', 'd1')],
        ),
      ),
      ['d1 : cancelledPaid'],
    );
    expect(run([cancelled], [pay(cancelled: true)]), isEmpty);
    expect(run([cancelled], const []), isEmpty);
  });

  test('paiement annulé ou absent : rien à examiner', () {
    expect(run([doc()], [pay(amountCents: 90000, cancelled: true)]), isEmpty);
    expect(run([doc()], const []), isEmpty);
  });
}
