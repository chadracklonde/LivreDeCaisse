import 'package:material_ui/material_ui.dart';

/// Accueil d'un membre à qui aucun livre n'est attribué : ni livre, ni facture,
/// ni reçu, ni montant ne lui est ouvert.
class NoBookNotice extends StatelessWidget {
  const NoBookNotice({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      key: const Key('no-book-notice'),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.menu_book_outlined,
              size: 48,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 16),
            Text(
              'Aucun livre ne vous est attribué.',
              style: theme.textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            const Text(
              'Demandez au Directeur de vous en attribuer un : les livres, les '
              "factures et les reçus s'afficheront ici.",
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
