/// Résultat d'une lecture suivie, avec sa provenance.
///
/// Hors ligne, Firestore répond avec ce que cet appareil a déjà reçu : un
/// résultat du cache peut être incomplet, et un résultat vide du cache veut
/// dire « inconnu », pas « aucun ».
class Loaded<T> {
  const Loaded(
    this.value, {
    this.fromCache = false,
    this.incomplete = false,
    this.skipped = 0,
  });

  final T value;

  /// Vrai tant que le serveur n'a pas confirmé [value].
  final bool fromCache;

  /// Vrai s'il manque à coup sûr un élément attendu, pas encore reçu.
  final bool incomplete;

  /// Nombre de documents illisibles ignorés : un total calculé sur [value]
  /// est alors partiel.
  final int skipped;
}
