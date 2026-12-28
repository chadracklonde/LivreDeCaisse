import 'package:material_ui/material_ui.dart';

import '../domain/privacy_text.dart';

/// Ouvre la page une seule fois, même après un double appui.
void openPrivacyPage(BuildContext context) {
  if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
  Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => const PrivacyPage()));
}

/// « Confidentialité » : le texte du site, lisible sans connexion.
class PrivacyPage extends StatelessWidget {
  const PrivacyPage({super.key});

  @override
  Widget build(BuildContext context) {
    final titles = Theme.of(context).textTheme.titleMedium;
    return Scaffold(
      appBar: AppBar(title: const Text('Confidentialité')),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            // L'adresse à contacter se copie.
            child: SelectionArea(
              child: ListView.separated(
                padding: const EdgeInsets.all(16),
                itemCount: privacySections.length,
                separatorBuilder: (_, _) => const SizedBox(height: 24),
                itemBuilder: (_, i) => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(privacySections[i].title, style: titles),
                    ),
                    const SizedBox(height: 8),
                    Text(privacySections[i].body),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// « Confidentialité », dans les réglages.
class PrivacySection extends StatelessWidget {
  const PrivacySection({super.key});

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Semantics(
        header: true,
        child: Text(
          'Confidentialité',
          style: Theme.of(context).textTheme.titleMedium,
        ),
      ),
      const SizedBox(height: 8),
      const Text("Quelles données l'application garde, où, et qui les voit."),
      const SizedBox(height: 12),
      OutlinedButton(
        key: const Key('settings-privacy'),
        style: const ButtonStyle(
          minimumSize: WidgetStatePropertyAll(Size(64, 48)),
        ),
        onPressed: () => openPrivacyPage(context),
        child: const Text('Lire la page'),
      ),
    ],
  );
}
