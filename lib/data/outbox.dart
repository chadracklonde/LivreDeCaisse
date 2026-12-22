import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Une création d'opération envoyée depuis cet appareil, décrite en clair :
/// si elle est refusée, le document n'existe plus nulle part.
class OutboxEntry {
  const OutboxEntry({
    required this.opId,
    required this.bookId,
    required this.bookName,
    required this.label,
    required this.dateLabel,
    required this.firedAtMs,
    required this.byUid,
  });

  factory OutboxEntry._fromMap(Map<String, Object?> m) => OutboxEntry(
    opId: m['opId']! as String,
    bookId: m['bookId']! as String,
    bookName: m['bookName']! as String,
    label: m['label']! as String,
    dateLabel: m['dateLabel']! as String,
    firedAtMs: m['firedAtMs']! as int,
    byUid: m['byUid']! as String,
  );

  final String opId, bookId, bookName;

  /// `Entrée « Loyer » de 120,00 $`.
  final String label;

  /// Jour de l'opération, `21/12/2026`.
  final String dateLabel;

  /// Moment de l'envoi, en millisecondes.
  final int firedAtMs;

  /// Auteur : un appareil partagé ne montre à chacun que ses saisies.
  final String byUid;

  Map<String, Object?> _toMap() => {
    'opId': opId,
    'bookId': bookId,
    'bookName': bookName,
    'label': label,
    'dateLabel': dateLabel,
    'firedAtMs': firedAtMs,
    'byUid': byUid,
  };
}

/// File durable des créations d'opérations. Une saisie y entre avant l'envoi
/// et en sort quand le serveur la confirme ; refusée, elle y reste jusqu'à ce
/// que l'utilisateur la ferme, même après un redémarrage de l'application.
///
/// Une clé par saisie : deux onglets ouverts n'écrasent pas leurs listes.
class Outbox {
  Outbox(this._prefs) {
    for (final key in _prefs.getKeys()) {
      if (key.startsWith(_prefix)) _read(key);
    }
  }

  static const _prefix = 'outbox.';

  final SharedPreferences _prefs;
  final _pending = <String, OutboxEntry>{};
  final _refused = <String, OutboxEntry>{};

  /// Saisies lancées par cette instance : leur propre envoi donnera la
  /// réponse, [reconcile] ne les juge jamais.
  final _live = <String>{};
  final _changes = StreamController<List<OutboxEntry>>.broadcast();

  /// Saisies sans réponse connue, de la plus ancienne à la plus récente.
  List<OutboxEntry> get pending => _sorted(_pending);

  /// Saisies refusées, pas encore fermées par l'utilisateur.
  List<OutboxEntry> get refused => _sorted(_refused);

  /// Liste actuelle des refus, puis chaque changement. Chaque lecture donne un
  /// flux neuf.
  Stream<List<OutboxEntry>> get refusedChanges => Stream.multi((listener) {
    listener.add(refused);
    final sub = _changes.stream.listen(listener.add);
    listener.onCancel = sub.cancel;
  });

  /// À appeler avant l'envoi de la saisie.
  Future<void> add(OutboxEntry e) {
    _live.add(e.opId);
    _pending[e.opId] = e;
    return _write(e, refused: false);
  }

  /// Le serveur a la saisie : elle sort de la file.
  Future<void> acknowledge(String opId) async {
    _live.remove(opId);
    if (_pending.remove(opId) != null) await _remove(opId);
  }

  /// Le serveur a refusé la saisie. Faux si elle n'était pas en attente.
  Future<bool> refuse(String opId) async {
    _live.remove(opId);
    final e = _pending.remove(opId);
    if (e == null) return false;
    _refused[opId] = e;
    _changes.add(refused);
    await _write(e, refused: true);
    return true;
  }

  /// Juge les saisies laissées par une exécution précédente (celles de
  /// [byUid] seulement, s'il est donné) et renvoie le nombre de refus trouvés.
  ///
  /// [waitForPendingWrites] se termine quand tout est envoyé. Tant qu'il ne
  /// répond pas, ou si une lecture échoue, rien n'est déclaré refusé : la
  /// saisie reste en attente pour un prochain appel.
  Future<int> reconcile({
    required Future<void> Function() waitForPendingWrites,
    required Future<bool> Function(String bookId, String opId) existsOnServer,
    String? byUid,
  }) async {
    final left = [
      for (final e in pending)
        if (!_live.contains(e.opId) && (byUid == null || e.byUid == byUid)) e,
    ];
    if (left.isEmpty) return 0;
    try {
      await waitForPendingWrites();
    } catch (_) {
      return 0;
    }
    var moved = 0;
    for (final e in left) {
      final bool exists;
      try {
        exists = await existsOnServer(e.bookId, e.opId);
      } catch (_) {
        continue;
      }
      if (exists) {
        await acknowledge(e.opId);
      } else if (await refuse(e.opId)) {
        moved++;
      }
    }
    return moved;
  }

  /// L'utilisateur a lu le refus.
  Future<void> dismiss(String opId) async {
    if (_refused.remove(opId) == null) return;
    _changes.add(refused);
    await _remove(opId);
  }

  /// Oublie tout (accès retiré : rien ne doit rester sur l'appareil).
  Future<void> clear() async {
    _live.clear();
    _pending.clear();
    _refused.clear();
    _changes.add(const []);
    for (final key in _prefs.getKeys().toList()) {
      if (key.startsWith(_prefix)) await _remove(key.substring(_prefix.length));
    }
  }

  static List<OutboxEntry> _sorted(Map<String, OutboxEntry> entries) =>
      entries.values.toList()
        ..sort((a, b) => a.firedAtMs.compareTo(b.firedAtMs));

  void _read(String key) {
    try {
      final map = jsonDecode(_prefs.getString(key)!) as Map<String, Object?>;
      final e = OutboxEntry._fromMap(map);
      (map['refused'] == true ? _refused : _pending)[e.opId] = e;
    } catch (_) {
      debugPrint('Saisie en file illisible ignorée : $key');
    }
  }

  // Un appareil qui ne peut plus mémoriser ne doit pas bloquer la caisse : la
  // file reste alors valable jusqu'à la fermeture de l'application.

  Future<void> _write(OutboxEntry e, {required bool refused}) async {
    try {
      await _prefs.setString(
        '$_prefix${e.opId}',
        jsonEncode({...e._toMap(), 'refused': refused}),
      );
    } catch (_) {
      debugPrint('File des saisies : écriture impossible');
    }
  }

  Future<void> _remove(String opId) async {
    try {
      await _prefs.remove('$_prefix$opId');
    } catch (_) {
      debugPrint('File des saisies : effacement impossible');
    }
  }
}
