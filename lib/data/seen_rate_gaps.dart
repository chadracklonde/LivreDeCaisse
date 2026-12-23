import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Écarts de taux retenus au plus ; au-delà, les plus anciens sortent.
const seenRateGapsLimit = 300;

/// Jours pendant lesquels une marque survit à son paiement.
const seenRateGapsDays = 30;

/// Paiements dont une personne a déjà vu l'écart de taux, sur cet appareil.
///
/// Chaque marque a une date, renouvelée par [keepAlive] tant que son paiement
/// est là : une simple purge à [seenRateGapsDays] jours ferait revenir chaque
/// mois un taux négocié. Sans mémoire lisible, rien n'est vu.
class SeenRateGaps extends ChangeNotifier {
  SeenRateGaps({
    required this.uid,
    required this.workspaceId,
    this._prefs = SharedPreferences.getInstance,
  });

  final String uid, workspaceId;
  final Future<SharedPreferences> Function() _prefs;

  /// Date de chaque marque, en millisecondes.
  Map<String, int> _seen = {};
  bool _loaded = false, _disposed = false;
  Future<void>? _loading;

  String get _key => 'vu_ecarts_taux_${workspaceId}_$uid';

  /// Faux tant que la mémoire de l'appareil n'a pas répondu.
  bool get loaded => _loaded;

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final text = (await _prefs()).getString(_key);
      if (text != null) _seen = {...(jsonDecode(text) as Map).cast()};
    } catch (_) {
      debugPrint('Écarts de taux vus : mémoire illisible');
    }
    _loaded = true;
    _changed();
  }

  bool isSeen(String paymentId) => _seen.containsKey(paymentId);

  /// Vrai si l'écart de ce paiement est à taire : déjà vu, ou peut-être, tant
  /// que la mémoire de l'appareil n'a pas répondu.
  bool hides(String paymentId) => !_loaded || isSeen(paymentId);

  Future<void> mark(String paymentId, DateTime now) async {
    await load();
    final others = _seen.entries.where((e) => e.key != paymentId).toList();
    // La marque qu'on pose ne sort jamais, même si l'horloge a reculé.
    if (others.length >= seenRateGapsLimit) {
      others
        ..sort((a, b) => b.value.compareTo(a.value))
        ..length = seenRateGapsLimit - 1;
    }
    await _save({
      ...Map.fromEntries(others),
      paymentId: now.millisecondsSinceEpoch,
    });
  }

  Future<void> unmark(String paymentId) async {
    await load();
    if (isSeen(paymentId)) await _save({..._seen}..remove(paymentId));
  }

  /// Renouvelle les marques de [present], puis oublie celles de plus de
  /// [seenRateGapsDays] jours. Une marque de moins d'un jour ne bouge pas : la
  /// plupart des appels n'écrivent rien.
  Future<void> keepAlive(Iterable<String> present, DateTime now) async {
    final here = {...present};
    await load();
    final today = now.millisecondsSinceEpoch;
    const day = Duration.millisecondsPerDay;
    final next = <String, int>{};
    for (final MapEntry(key: id, value: ms) in _seen.entries) {
      final age = today - ms;
      if (here.contains(id)) {
        next[id] = age.abs() < day ? ms : today;
      } else if (age <= seenRateGapsDays * day) {
        // Datée du futur par une horloge fausse, elle n'expirerait jamais.
        next[id] = age > -day ? ms : today;
      }
    }
    if (!mapEquals(next, _seen)) await _save(next);
  }

  Future<void> _save(Map<String, int> next) async {
    _seen = next;
    _changed();
    try {
      await (await _prefs()).setString(_key, jsonEncode(next));
    } catch (_) {
      // Vu pour cette ouverture seulement : l'alerte reviendra.
      debugPrint('Écarts de taux vus : écriture impossible');
    }
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
