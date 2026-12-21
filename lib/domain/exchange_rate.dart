import 'audit_entry.dart';

/// Taux fixé : francs congolais pour 1 USD, multipliés par 100.
class ExchangeRate {
  const ExchangeRate({
    required this.id,
    required this.rateX100,
    required this.at,
    required this.setByName,
    required this.note,
  });

  final String id, setByName, note;
  final int rateX100;

  /// `null` tant que l'horodatage serveur n'est pas synchronisé.
  final DateTime? at;

  factory ExchangeRate.fromMap(String id, Map<String, Object?> map) =>
      ExchangeRate(
        id: id,
        rateX100: map['rateX100'] as int,
        at: serverTimeFrom(map['at']),
        setByName: map['setByName'] as String? ?? '',
        note: map['note'] as String? ?? '',
      );
}
