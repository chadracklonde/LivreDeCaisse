import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/organization.dart';
import 'package:livre_de_caisse/domain/verification.dart';

import 'doc_fixtures.dart';
import 'receipt_fixtures.dart';

const projectionKeys = [
  'ws',
  'kind',
  'number',
  'dateMs',
  'currency',
  'amountCents',
  'client',
  'subject',
  'validUntilMs',
  'lines',
  'sections',
  'discountCents',
  'deposit',
  'delay',
  'warranty',
  'docNumber',
  'signer',
  'status',
  'rev',
];

/// Clés que la projection ne donne pas, à leur valeur de départ.
const Map<String, Object?> ownKeys = {
  'replacedBy': null,
  'withdrawn': false,
  'withdrawAuditId': null,
};

Organization orgWith(List<Signatory> signatories) => Organization(
  legalName: 'Radio',
  country: 'RDC',
  province: 'Maniema',
  city: 'Kindu',
  frequency: '105.1 MHz',
  signatories: signatories,
);

void main() {
  const s = 'Chadrack Tambwe Londe, Directeur de la Radio';

  test('verificationUrl', () {
    expect(
      verificationUrl('abc-1'),
      'https://livredecaissertcmali.web.app/v/abc-1',
    );
  });

  group('receiptVerification', () {
    test('copie le reçu, sans rien de plus', () {
      final r = receipt();
      final f = receiptVerification('w', r.toMap(), signer: s);
      expect(f.keys, unorderedEquals(projectionKeys));
      expect(f, {
        'ws': 'w',
        'kind': 'receipt',
        'number': r.number,
        'dateMs': r.dateMs,
        'currency': 'USD',
        'amountCents': r.amountCents,
        'client': r.payer,
        'subject': r.purpose,
        'validUntilMs': null,
        'lines': isEmpty,
        'sections': isEmpty,
        'discountCents': 0,
        'deposit': '',
        'delay': '',
        'warranty': '',
        'docNumber': r.docNumber,
        'signer': s,
        'status': 'valid',
        'rev': 1,
      });
    });

    test('reçu annulé ; reçu d\'une entrée sans facture', () {
      final cancelled = receiptVerification(
        'w',
        receipt(cancelled: true).toMap(),
        signer: s,
      );
      expect((cancelled['status'], cancelled['rev']), ('cancelled', 2));
      final entry = receiptVerification(
        'w',
        receipt(entry: true).toMap(),
        signer: s,
      );
      expect(entry['docNumber'], isNull);
    });
  });

  group('documentVerification', () {
    final quote = doc(
      type: DocType.quote,
      sections: [
        QuoteSection(name: 'Studio', items: [line(200, 1500)]),
      ],
      subject: 'Campagne',
      intro: 'Privé',
      footnote: 'Privé',
      validUntilMs: day(2027, 1, 15),
    );

    test('copie le document, sans les champs privés', () {
      final f = documentVerification('w', quote.toMap(), signer: s);
      expect(f, {
        'ws': 'w',
        'kind': 'quote',
        'number': quote.number,
        'dateMs': quote.dateMs,
        'currency': 'USD',
        'amountCents': 3000,
        'client': quote.clientName,
        'subject': 'Campagne',
        'validUntilMs': day(2027, 1, 15),
        'lines': isEmpty,
        'sections': [
          {
            'name': 'Studio',
            'items': [line(200, 1500).toMap()],
          },
        ],
        'discountCents': 0,
        'deposit': '',
        'delay': '',
        'warranty': '',
        'docNumber': null,
        'signer': s,
        'status': 'valid',
        'rev': 1,
      });
    });

    test('lignes, remise et conditions', () {
      final f = documentVerification('w', {
        ...doc(discountCents: 500).toMap(),
        'deposit': '50 %',
        'delay': '10 jours',
        'warranty': '1 an',
      }, signer: s);
      expect(f['lines'], [line(100, 10000).toMap()]);
      expect((f['discountCents'], f['amountCents']), (500, 9500));
      expect(
        (f['deposit'], f['delay'], f['warranty']),
        ('50 %', '10 jours', '1 an'),
      );
    });

    test('valide sauf si le document est annulé', () {
      for (final (type, status, wanted) in [
        (DocType.quote, DocStatus.sent, 'valid'),
        (DocType.proforma, DocStatus.accepted, 'valid'),
        (DocType.invoice, DocStatus.pending, 'valid'),
        (DocType.invoice, DocStatus.cancelled, 'cancelled'),
      ]) {
        final f = documentVerification(
          'w',
          doc(type: type, status: status).toMap(),
          signer: s,
        );
        expect((f['kind'], f['status']), (type.code, wanted));
      }
    });
  });

  test('état manquant ou inconnu : jamais « valide » par défaut', () {
    final invoice = doc().toMap(), paid = receipt().toMap();
    for (final status in [null, '', 'archived', 'paid', 'valid', 'active', 1]) {
      expect(
        () => documentVerification('w', {
          ...invoice,
          'status': status,
        }, signer: s),
        throwsArgumentError,
        reason: 'document : $status',
      );
    }
    for (final status in [null, '', 'pending', 'valid', 'replaced', 1]) {
      expect(
        () => receiptVerification('w', {...paid, 'status': status}, signer: s),
        throwsArgumentError,
        reason: 'reçu : $status',
      );
    }
    // État d'un autre type de document.
    expect(
      () => documentVerification('w', {
        ...invoice,
        'status': 'accepted',
      }, signer: s),
      throwsArgumentError,
    );
    expect(
      () => documentVerification('w', invoice..remove('status'), signer: s),
      throwsArgumentError,
    );
    expect(
      () => receiptVerification('w', paid..remove('status'), signer: s),
      throwsArgumentError,
    );
  });

  group('Verification', () {
    Map<String, Object?> full() => {
      ...documentVerification(
        'w',
        doc(
          type: DocType.quote,
          sections: [
            QuoteSection(name: 'Studio', items: [line(200, 1500)]),
          ],
          validUntilMs: day(2027, 1, 15),
        ).toMap(),
        signer: s,
      ),
      ...ownKeys,
    };

    test('aller-retour des 22 clés', () {
      expect(full(), hasLength(22));
      final v = Verification.fromMap(full());
      expect(v.kind, VerificationKind.quote);
      expect(v.status, VerificationStatus.valid);
      expect(v.sections.single.items.single.designation, 'Article');
      expect((v.currency, v.withdrawn), (Currency.usd, false));
      expect(v.toMap(), full());

      final replaced = {
        ...receiptVerification('w', receipt().toMap(), signer: s),
        'status': 'replaced',
        'replacedBy': 'p1-2',
        'withdrawn': true,
        'withdrawAuditId': 'a1',
      };
      final r = Verification.fromMap(replaced);
      expect(r.kind, VerificationKind.receipt);
      expect(r.status, VerificationStatus.replaced);
      expect((r.replacedBy, r.withdrawn), ('p1-2', true));
      expect(r.toMap(), replaced);
    });

    test('lecture stricte', () {
      for (final key in full().keys) {
        expect(
          () => Verification.fromMap(full()..remove(key)),
          throwsArgumentError,
          reason: key,
        );
      }
      const wrong = <String, Object?>{
        'intro': 'x',
        'status': 'active',
        'kind': 'debt',
        'amountCents': '5',
        'lines': null,
        'sections': ['x'],
        'withdrawn': null,
      };
      for (final status in [null, '', 'Valid', 'pending', 'paid', true]) {
        expect(
          () => Verification.fromMap({...full(), 'status': status}),
          throwsArgumentError,
          reason: 'état lu : $status',
        );
      }
      for (final e in wrong.entries) {
        expect(
          () => Verification.fromMap({...full(), e.key: e.value}),
          throwsArgumentError,
          reason: e.key,
        );
      }
    });
  });

  group('signerLine', () {
    const financier = Signatory(
      name: 'Symphorien Bakari',
      title: 'Assistant Financier',
    );
    const director = Signatory(
      name: 'Chadrack Tambwe Londe',
      title: 'Directeur de la Radio',
    );
    final org = orgWith(const [financier, director]);

    test('le dernier pour un reçu, tous pour un document', () {
      expect(signerLine(org, receipt: true), s);
      expect(
        signerLine(org, receipt: false),
        'Symphorien Bakari, Assistant Financier ; $s',
      );
      final alone = orgWith(const [director]);
      expect(signerLine(alone, receipt: true), s);
      expect(signerLine(alone, receipt: false), s);
    });

    test('sans profil ou sans signataire : vide', () {
      for (final receipt in [true, false]) {
        expect(signerLine(null, receipt: receipt), '');
        expect(signerLine(orgWith(const []), receipt: receipt), '');
      }
    });

    test('nom ou fonction manquants : pas de virgule seule', () {
      final partial = orgWith(const [
        Signatory(name: 'Awa', title: ' '),
        Signatory(name: '', title: 'Directeur'),
      ]);
      expect(signerLine(partial, receipt: false), 'Awa ; Directeur');
      final blankLast = orgWith(const [
        financier,
        Signatory(name: '', title: ''),
      ]);
      // Jamais la signature d'un autre à la place du dernier.
      expect(signerLine(blankLast, receipt: true), '');
      expect(
        signerLine(blankLast, receipt: false),
        'Symphorien Bakari, Assistant Financier',
      );
    });

    test('250 caractères au plus', () {
      final long = orgWith([
        Signatory(name: 'n' * 200, title: 't' * 200),
        director,
      ]);
      expect(signerLine(long, receipt: false), hasLength(250));
    });
  });
}
