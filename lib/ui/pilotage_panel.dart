import 'package:material_ui/material_ui.dart';

/// Entrée du pilotage sur l'accueil : une page, et ce qui y attend.
class PilotageEntry {
  const PilotageEntry({
    required this.keyName,
    required this.icon,
    required this.label,
    required this.onOpen,
    this.badge = 0,
  });

  final String keyName, label;
  final IconData icon;
  final VoidCallback onOpen;

  /// Nombre d'éléments à voir ; rien n'est montré à zéro.
  final int badge;
}

/// Pages de pilotage ouvertes à ce membre. Rien si [entries] est vide.
class PilotagePanel extends StatelessWidget {
  const PilotagePanel({required this.entries, super.key});

  final List<PilotageEntry> entries;

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 4),
          child: Text(
            'Pilotage',
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        for (final e in entries)
          Card(
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              key: Key(e.keyName),
              minTileHeight: 48,
              leading: Icon(e.icon),
              title: Text(e.label),
              trailing: e.badge > 0
                  ? Badge(label: Text('${e.badge}'))
                  : const Icon(Icons.chevron_right),
              onTap: e.onOpen,
            ),
          ),
      ],
    );
  }
}
