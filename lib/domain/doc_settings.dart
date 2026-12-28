/// Réglages des documents (`workspaces/{ws}/docSettings/main`).
class DocSettings {
  const DocSettings({
    required this.showWordsDefault,
    required this.strikeEmptyRows,
    required this.signOffLabel,
  });

  /// Valeurs tant que rien n'est enregistré.
  static const defaults = DocSettings(
    showWordsDefault: true,
    strikeEmptyRows: true,
    signOffLabel: 'POUR LA RADIO MALI',
  );

  /// Montant en lettres coché par défaut sur un nouveau document.
  final bool showWordsDefault;

  /// Lignes vides du tableau barrées d'un trait.
  final bool strikeEmptyRows;

  /// Mention au-dessus de la signature.
  final String signOffLabel;

  Map<String, Object?> toMap() => {
    'showWordsDefault': showWordsDefault,
    'strikeEmptyRows': strikeEmptyRows,
    'signOffLabel': signOffLabel,
  };

  /// Lecture stricte : tout écart lève un [ArgumentError].
  factory DocSettings.fromMap(Map<String, Object?> map) {
    const keys = {'showWordsDefault', 'strikeEmptyRows', 'signOffLabel'};
    for (final k in map.keys) {
      if (!keys.contains(k)) {
        throw ArgumentError.value(map[k], k, 'réglages : clé inconnue');
      }
    }
    final words = map['showWordsDefault'], strike = map['strikeEmptyRows'];
    final label = map['signOffLabel'];
    if (words is! bool) {
      throw ArgumentError.value(words, 'showWordsDefault', 'booléen attendu');
    }
    if (strike is! bool) {
      throw ArgumentError.value(strike, 'strikeEmptyRows', 'booléen attendu');
    }
    if (label is! String) {
      throw ArgumentError.value(label, 'signOffLabel', 'texte attendu');
    }
    return DocSettings(
      showWordsDefault: words,
      strikeEmptyRows: strike,
      signOffLabel: label,
    );
  }
}
