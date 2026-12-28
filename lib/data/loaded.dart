/// Résultat d'une lecture suivie, avec sa provenance.
///
/// Hors ligne, Firestore répond avec ce que cet appareil a déjà reçu : un
/// résultat du cache peut être incomplet, et un résultat vide du cache veut
/// dire « inconnu », pas « aucun ».
class Loaded<T> {
  const Loaded(
    this.value, {
    this.fromCache = false,
    this.pending = false,
    this.incomplete = false,
    this.skipped = 0,
    this.failed = const {},
  });

  final T value;

  /// Vrai tant que le serveur n'a pas confirmé [value].
  final bool fromCache;

  /// Vrai si une écriture de cet appareil, comprise dans [value], attend encore
  /// le serveur, là où la lecture la distingue de [fromCache]. Beaucoup de
  /// lectures la comptent dans [fromCache] et laissent ceci à faux.
  final bool pending;

  /// Vrai s'il manque à coup sûr un élément attendu, pas encore reçu.
  final bool incomplete;

  /// Nombre de documents illisibles ignorés : un total calculé sur [value]
  /// est alors partiel.
  final int skipped;

  /// Identifiants attendus dont la lecture a échoué, là où elle les distingue :
  /// ils manquent dans [value] jusqu'à une nouvelle écoute.
  final Set<String> failed;
}
