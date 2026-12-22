/// Client du répertoire (`workspaces/{ws}/clients/{id}`). L'adresse est
/// toujours un texte, vide si inconnue (jamais `null`).
class Client {
  const Client({required this.id, required this.name, this.address = ''});

  final String id, name, address;

  /// Document Firestore (sans `id`, porté par le chemin).
  Map<String, Object?> toMap() => {'name': name, 'address': address};

  /// Lecture stricte : tout écart lève un [ArgumentError].
  factory Client.fromMap(String id, Map<String, Object?> map) {
    for (final k in map.keys) {
      if (k != 'name' && k != 'address') {
        throw ArgumentError.value(map[k], k, 'client : clé inconnue');
      }
    }
    final name = map['name'], address = map['address'];
    if (name is! String) {
      throw ArgumentError.value(name, 'name', 'texte attendu');
    }
    if (address is! String) {
      throw ArgumentError.value(address, 'address', 'texte attendu');
    }
    return Client(id: id, name: name, address: address);
  }
}
