/// Lecture stricte d'un document Firestore : clé manquante ou inconnue, type
/// inattendu lèvent un [ArgumentError].
class StrictReader {
  StrictReader(this._map, this._what);

  final Map<String, Object?> _map;

  /// Nom de ce qui est lu, pour le message d'erreur.
  final String _what;
  final _seen = <String>{};

  T read<T>(String key) {
    _seen.add(key);
    final v = _map[key];
    if (!_map.containsKey(key)) {
      throw ArgumentError.value(v, key, '$_what : clé manquante');
    }
    return v is T
        ? v
        : throw ArgumentError.value(v, key, '$_what : $T attendu');
  }

  /// Liste d'objets.
  List<Map<String, Object?>> readMaps(String key) => [
    for (final e in read<List<Object?>>(key))
      e is Map
          ? Map<String, Object?>.from(e)
          : throw ArgumentError.value(e, key, '$_what : objet attendu'),
  ];

  /// À appeler après la dernière lecture : refuse les clés jamais lues.
  void done() {
    for (final key in _map.keys) {
      if (!_seen.contains(key)) {
        throw ArgumentError.value(_map[key], key, '$_what : clé inconnue');
      }
    }
  }
}
