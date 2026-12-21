import 'package:material_ui/material_ui.dart';

/// Affiché tant qu'un résultat vient du cache de l'appareil.
const msgOfflineData =
    'Hors ligne : données de cet appareil, peut-être incomplètes';

/// À la place d'une liste vide venue du cache : on ne sait pas encore.
const msgNotReceived = 'Données pas encore reçues. En attente du réseau…';

/// À la place d'un taux absent du cache.
const msgRateNotReceived = 'Taux du jour pas encore reçu';

/// Petite mention « données de cet appareil ».
class OfflineNotice extends StatelessWidget {
  const OfflineNotice({this.maxLines, super.key});

  /// Limite de lignes là où la place manque ; le début suffit à comprendre.
  final int? maxLines;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Text(
      msgOfflineData,
      maxLines: maxLines,
      overflow: maxLines == null ? null : TextOverflow.ellipsis,
      semanticsLabel: msgOfflineData,
      style: Theme.of(context).textTheme.bodySmall,
    ),
  );
}
