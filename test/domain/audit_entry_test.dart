import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/audit_entry.dart';
import 'package:livre_de_caisse/domain/exchange_rate.dart';
import 'package:livre_de_caisse/domain/role.dart';

void main() {
  Map<String, Object?> base(Object? at) => {
    'at': at,
    'uid': 'u1',
    'name': 'Awa',
    'role': 'chargeFinances',
    'asInterim': false,
    'action': 'rateSet',
    'bookId': null,
    'targetId': 'r1',
    'detail': 'Taux fixé',
  };

  test('AuditEntry.fromMap lit role, action et at (Timestamp)', () {
    final e = AuditEntry.fromMap(
      'a1',
      base(Timestamp.fromMillisecondsSinceEpoch(5000)),
    );
    expect(e.role, Role.chargeFinances);
    expect(e.action, AuditAction.rateSet);
    expect(e.at, DateTime.fromMillisecondsSinceEpoch(5000, isUtc: true));
    expect(e.bookId, isNull);
    expect(e.targetId, 'r1');
    expect(e.asInterim, isFalse);
    expect(e.detail, 'Taux fixé');
  });

  test('AuditEntry.fromMap : at entier ou absent', () {
    expect(
      AuditEntry.fromMap('a', base(7000)).at,
      DateTime.fromMillisecondsSinceEpoch(7000, isUtc: true),
    );
    expect(AuditEntry.fromMap('a', base(null)).at, isNull);
  });

  test('toutes les actions sont lisibles', () {
    expect(AuditAction.values.map((a) => a.name), [
      'bookCreated',
      'bookUpdated',
      'bookAccessChanged',
      'rateSet',
      'operationEdited',
      'operationDeleted',
      'transferCancelled',
      'closureValidated',
      'closureDeleted',
      'documentCreated',
      'documentEdited',
      'documentCancelled',
      'verificationWithdrawn',
      'verificationRestored',
      'receiptCancelled',
      'receiptRenumbered',
      'operationsImported',
      'debtEdited',
      'debtCancelled',
    ]);
  });

  test('ExchangeRate.fromMap', () {
    final r = ExchangeRate.fromMap('r1', {
      'at': Timestamp.fromMillisecondsSinceEpoch(9000),
      'rateX100': 284550,
      'setByUid': 'u1',
      'setByName': 'Awa',
      'note': 'Banque',
      'lastAuditId': 'a1',
    });
    expect(r.rateX100, 284550);
    expect(r.at, DateTime.fromMillisecondsSinceEpoch(9000, isUtc: true));
    expect(r.setByName, 'Awa');
    expect(r.note, 'Banque');
    final pending = ExchangeRate.fromMap('r2', {
      'at': null,
      'rateX100': 1,
      'setByName': 'B',
      'note': '',
    });
    expect(pending.at, isNull);
  });
}
