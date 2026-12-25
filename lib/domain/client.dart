/// Longueur maximale du téléphone d'un tiers (celle des règles).
const int maxClientPhoneLength = 32;

/// Sorte de tiers ; [name] est la valeur stockée dans Firestore.
enum ClientKind {
  customer('Client'),
  supplier('Fournisseur'),
  both('Client et fournisseur');

  const ClientKind(this.labelFr);

  final String labelFr;
}

/// Client ou fournisseur du répertoire (`workspaces/{ws}/clients/{id}`).
/// L'adresse et le téléphone sont toujours des textes, vides si inconnus
/// (jamais `null`).
class Client {
  const Client({
    required this.id,
    required this.name,
    this.address = '',
    this.phone = '',
    this.kind = ClientKind.customer,
  });

  final String id, name, address, phone;
  final ClientKind kind;

  /// Document Firestore (sans `id`, porté par le chemin).
  Map<String, Object?> toMap() => {
    'name': name,
    'address': address,
    'phone': phone,
    'kind': kind.name,
  };

  static const _keys = {'name', 'address', 'phone', 'kind'};

  /// Lecture stricte : tout écart lève un [ArgumentError].
  factory Client.fromMap(String id, Map<String, Object?> map) {
    for (final k in map.keys) {
      if (!_keys.contains(k)) {
        throw ArgumentError.value(map[k], k, 'client : clé inconnue');
      }
    }
    String text(String key) {
      final v = map[key];
      return v is String
          ? v
          : throw ArgumentError.value(v, key, 'texte attendu');
    }

    final kind = text('kind');
    return Client(
      id: id,
      name: text('name'),
      address: text('address'),
      phone: text('phone'),
      kind: ClientKind.values.firstWhere(
        (k) => k.name == kind,
        orElse: () => throw ArgumentError.value(kind, 'kind', 'Sorte inconnue'),
      ),
    );
  }
}
