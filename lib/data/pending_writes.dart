import 'dart:async';

/// Écritures de la caisse lancées depuis l'ouverture de l'application et pas
/// encore confirmées par le serveur. Hors ligne, le futur d'une écriture reste
/// en suspens jusqu'au retour du réseau : il compte pendant tout ce temps.
class PendingWrites {
  final _changes = StreamController<int>.broadcast();
  int _current = 0;

  int get current => _current;

  /// Nombre actuel, puis chaque changement. Chaque lecture donne un flux neuf.
  Stream<int> get count => Stream.multi((listener) {
    listener.add(_current);
    final sub = _changes.stream.listen(listener.add);
    listener.onCancel = sub.cancel;
  });

  /// Compte [write] jusqu'à sa fin, réussie ou non, et la renvoie.
  Future<T> track<T>(Future<T> write) {
    _move(1);
    return write.whenComplete(() => _move(-1));
  }

  void _move(int by) {
    _current += by;
    _changes.add(_current);
  }

  /// Vrai si des écritures peuvent encore n'exister que sur cet appareil.
  ///
  /// [waitForServer] se termine quand tout est envoyé, y compris ce qui
  /// attendait déjà avant un redémarrage de l'application, que ce compteur ne
  /// connaît pas. Sans réponse dans le délai, ou en cas d'erreur : dans le
  /// doute, vrai.
  Future<bool> mayRemain(
    Future<void> Function() waitForServer, {
    Duration timeout = const Duration(seconds: 2),
  }) async {
    if (_current > 0) return true;
    try {
      await waitForServer().timeout(timeout);
    } catch (_) {
      return true;
    }
    // Une saisie a pu partir pendant l'attente.
    return _current > 0;
  }
}
