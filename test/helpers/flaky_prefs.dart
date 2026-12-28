import 'package:shared_preferences/shared_preferences.dart';

/// Mémoire de l'appareil qui peut refuser d'écrire. Comme la vraie, elle garde
/// la valeur en mémoire même refusée : seul [device] survit au redémarrage.
class FlakyPrefs implements SharedPreferences {
  final Map<String, Object> device = {};
  late Map<String, Object> _cache = {...device};

  /// Vrai : l'écriture répond « non ».
  bool refuses = false;

  /// Place totale, en caractères ; au-delà, l'écriture répond « non ».
  int? capacity;

  /// Vrai : l'écriture lève une erreur (quota du navigateur).
  bool throws = false;

  /// Vrai : l'effacement répond « non », et la valeur revient à la relecture.
  bool keeps = false;

  @override
  Future<bool> setString(String key, String value) async {
    _cache[key] = value;
    if (throws) throw StateError('QuotaExceededError');
    if (refuses) return false;
    final used = {
      ...device,
      key: value,
    }.values.fold(0, (n, v) => n + (v as String).length);
    if (capacity case final max? when used > max) return false;
    device[key] = value;
    return true;
  }

  @override
  Future<bool> remove(String key) async {
    _cache.remove(key);
    if (keeps) return false;
    device.remove(key);
    return true;
  }

  @override
  Future<void> reload() async => _cache = {...device};

  @override
  Set<String> getKeys() => _cache.keys.toSet();

  @override
  String? getString(String key) => _cache[key] as String?;

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
