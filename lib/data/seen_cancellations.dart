import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/payment.dart';
import 'loaded.dart';

/// Jours pendant lesquels une annulation de paiement est signalée.
const cancelledWindowDays = 30;

/// Annulations lues au plus.
const cancelledLimit = 300;

/// La liste est pleine : il peut y avoir d'autres annulations. Une illisible y
/// occupe aussi une place.
bool cancellationsCapped(Loaded<List<Payment>>? list) =>
    list != null && list.value.length + list.skipped >= cancelledLimit;

/// Annulations de paiements déjà vues par une personne sur cet appareil.
///
/// La liste retient des identifiants, pas une date « vu jusqu'au » : une
/// annulation faite hors ligne avant cette date et reçue après ne serait jamais
/// signalée. Sans mémoire lisible, tout est à voir.
class SeenCancellations extends ChangeNotifier {
  SeenCancellations({
    required this.uid,
    required this.workspaceId,
    this._prefs = SharedPreferences.getInstance,
  });

  final String uid, workspaceId;
  final Future<SharedPreferences> Function() _prefs;

  Set<String> _ids = {};
  bool _loaded = false, _disposed = false;
  Future<void>? _loading;

  String get _key => 'vu_annulations_${workspaceId}_$uid';

  /// Faux tant que la mémoire de l'appareil n'a pas répondu.
  bool get loaded => _loaded;

  Iterable<String> get ids => _ids;

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final text = (await _prefs()).getString(_key);
      if (text != null) _ids = {...(jsonDecode(text) as List).cast<String>()};
    } catch (_) {
      debugPrint('Annulations vues : mémoire illisible');
    }
    _loaded = true;
    _changed();
  }

  bool isSeen(String paymentId) => _ids.contains(paymentId);

  /// Annulations de [list] à voir : ni les siennes, ni celles que le serveur
  /// date d'avant la fenêtre. Une annulation pas encore envoyée n'a pas d'heure
  /// du serveur : elle compte. 0 avant la fin de [load].
  int unseenCount(Iterable<Payment> list, DateTime now) {
    if (!_loaded) return 0;
    final since = now.subtract(const Duration(days: cancelledWindowDays));
    return list
        .where(
          (p) =>
              p.cancelledByUid != uid &&
              !isSeen(p.id) &&
              !(p.cancelStampedAt?.isBefore(since) ?? false),
        )
        .length;
  }

  /// Marque [ids] vus. [keep] : identifiants encore dans la fenêtre ; les autres
  /// sont oubliés, pour que la liste ne grandisse pas sans fin.
  Future<void> markSeen(
    Iterable<String> ids, {
    required Iterable<String> keep,
  }) async {
    final add = {...ids}, inWindow = {...keep};
    await load();
    final next = {..._ids, ...add}..retainAll(inWindow);
    if (setEquals(next, _ids)) return;
    _ids = next;
    _changed();
    try {
      await (await _prefs()).setString(_key, jsonEncode([...next]));
    } catch (_) {
      // Vu pour cette ouverture seulement : l'alerte reviendra.
      debugPrint('Annulations vues : écriture impossible');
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
