import 'package:material_ui/material_ui.dart';

/// Racine de l'application : thème, langue française et écran d'accueil fourni.
class LivreDeCaisseApp extends StatelessWidget {
  const LivreDeCaisseApp({required this.home, super.key});

  final Widget home;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Livre de Caisse',
      locale: const Locale('fr'),
      supportedLocales: const [Locale('fr')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: home,
    );
  }
}
