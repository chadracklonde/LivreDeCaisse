import 'money.dart';

/// État d'un transfert. Reçu ou annulé, il ne change plus.
enum TransferStatus { sent, received, cancelled }

/// Transfert d'argent entre deux livres, en deux étapes : l'envoi sort le
/// montant du livre source, la réception l'ajoute au livre destination. Entre
/// les deux, l'argent est « en transit », dans aucun livre.
///
/// Chaque étape porte l'opération (« jambe ») écrite dans le même lot.
class Transfer {
  const Transfer({
    required this.id,
    required this.fromBookId,
    required this.fromBookName,
    required this.toBookId,
    required this.toBookName,
    required this.currency,
    required this.amountCents,
    required this.note,
    required this.status,
    required this.sentByUid,
    required this.sentByName,
    required this.sentAtMs,
    required this.sendOpId,
    this.receiveOpId,
    this.receivedByUid,
    this.receivedByName,
    this.receivedAtMs,
    this.cancelOpId,
    this.cancelledByUid,
    this.cancelledByName,
    this.cancelledAtMs,
  });

  final String id, fromBookId, toBookId, note;

  /// Noms des livres à l'envoi : qui n'a accès qu'à l'un des deux ne peut pas
  /// lire le nom de l'autre.
  final String fromBookName, toBookName;
  final Currency currency;
  final int amountCents;
  final TransferStatus status;

  final String sentByUid, sentByName, sendOpId;
  final int sentAtMs;

  final String? receiveOpId, receivedByUid, receivedByName;
  final int? receivedAtMs;

  final String? cancelOpId, cancelledByUid, cancelledByName;
  final int? cancelledAtMs;

  /// Titres des trois jambes, exigés tels quels par les règles.
  String get sendTitle => 'Transfert vers $toBookName';
  String get receiveTitle => 'Transfert depuis $fromBookName';
  String get cancelTitle => 'Annulation du transfert vers $toBookName';

  /// Nomme chaque étape dans un message : `Transfert vers « Studio » de
  /// 10,00 $`.
  String get sendLabel => 'Transfert vers « $toBookName » de $_amount';
  String get receiveLabel => 'Transfert depuis « $fromBookName » de $_amount';
  String get cancelLabel =>
      'Annulation du transfert vers « $toBookName » de $_amount';

  String get _amount => formatMoney(amountCents, currency);

  /// Document Firestore (sans `id`, porté par le chemin).
  Map<String, Object?> toMap() => {
    'fromBookId': fromBookId,
    'fromBookName': fromBookName,
    'toBookId': toBookId,
    'toBookName': toBookName,
    'currency': currency.code,
    'amountCents': amountCents,
    'note': note,
    'status': status.name,
    'sentByUid': sentByUid,
    'sentByName': sentByName,
    'sentAtMs': sentAtMs,
    'sendOpId': sendOpId,
    'receiveOpId': receiveOpId,
    'receivedByUid': receivedByUid,
    'receivedByName': receivedByName,
    'receivedAtMs': receivedAtMs,
    'cancelOpId': cancelOpId,
    'cancelledByUid': cancelledByUid,
    'cancelledByName': cancelledByName,
    'cancelledAtMs': cancelledAtMs,
  };

  /// Lève une erreur si le document est illisible (statut inconnu compris).
  factory Transfer.fromMap(String id, Map<String, Object?> map) => Transfer(
    id: id,
    fromBookId: map['fromBookId'] as String,
    fromBookName: map['fromBookName'] as String,
    toBookId: map['toBookId'] as String,
    toBookName: map['toBookName'] as String,
    currency: Currency.fromCode(map['currency'] as String),
    amountCents: map['amountCents'] as int,
    note: map['note'] as String? ?? '',
    status: TransferStatus.values.byName(map['status'] as String),
    sentByUid: map['sentByUid'] as String,
    sentByName: map['sentByName'] as String,
    sentAtMs: map['sentAtMs'] as int,
    sendOpId: map['sendOpId'] as String,
    receiveOpId: map['receiveOpId'] as String?,
    receivedByUid: map['receivedByUid'] as String?,
    receivedByName: map['receivedByName'] as String?,
    receivedAtMs: map['receivedAtMs'] as int?,
    cancelOpId: map['cancelOpId'] as String?,
    cancelledByUid: map['cancelledByUid'] as String?,
    cancelledByName: map['cancelledByName'] as String?,
    cancelledAtMs: map['cancelledAtMs'] as int?,
  );
}

/// Argent en transit dans la devise [c] : somme des transferts envoyés, pas
/// encore reçus ni annulés.
int inTransitCents(Iterable<Transfer> transfers, Currency c) => transfers
    .where((t) => t.status == TransferStatus.sent && t.currency == c)
    .fold(0, (sum, t) => sum + t.amountCents);
