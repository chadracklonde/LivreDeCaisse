import 'package:cloud_firestore/cloud_firestore.dart';

import 'member.dart';
import 'role.dart';

/// Actions tracées dans le journal d'audit.
enum AuditAction {
  bookCreated,
  bookUpdated,
  bookAccessChanged,
  rateSet,
  operationEdited,
  operationDeleted,
  transferCancelled,
  closureValidated,
  closureDeleted,
  documentCreated,
  documentEdited,
  documentCancelled,
  verificationWithdrawn,
  verificationRestored,
  receiptCancelled,
  receiptRenumbered,
  operationsImported,
  debtEdited,
  debtCancelled,
}

/// Lit un horodatage serveur : `Timestamp`, millisecondes entières, ou `null`
/// (écriture hors ligne pas encore synchronisée).
DateTime? serverTimeFrom(Object? v) {
  if (v == null) return null;
  if (v is Timestamp) {
    return DateTime.fromMillisecondsSinceEpoch(
      v.millisecondsSinceEpoch,
      isUtc: true,
    );
  }
  return dateFromMs(v);
}

class AuditEntry {
  const AuditEntry({
    required this.id,
    required this.at,
    required this.uid,
    required this.name,
    required this.role,
    required this.asInterim,
    required this.action,
    required this.bookId,
    required this.targetId,
    required this.detail,
  });

  final String id, uid, name, detail;
  final DateTime? at;
  final Role role;
  final bool asInterim;
  final AuditAction action;
  final String? bookId, targetId;

  factory AuditEntry.fromMap(String id, Map<String, Object?> map) => AuditEntry(
    id: id,
    at: serverTimeFrom(map['at']),
    uid: map['uid'] as String,
    name: map['name'] as String,
    role: Role.fromName(map['role'] as String),
    asInterim: map['asInterim'] as bool? ?? false,
    action: AuditAction.values.byName(map['action'] as String),
    bookId: map['bookId'] as String?,
    targetId: map['targetId'] as String?,
    detail: map['detail'] as String? ?? '',
  );
}
