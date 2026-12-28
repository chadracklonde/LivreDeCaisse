import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Vrai sur un ordinateur, navigateur compris. Sur un téléphone, rien ne change.
bool get hasShortcuts => switch (defaultTargetPlatform) {
  TargetPlatform.windows ||
  TargetPlatform.macOS ||
  TargetPlatform.linux => true,
  _ => false,
};

bool get _mac => defaultTargetPlatform == TargetPlatform.macOS;

/// « Ctrl N » ou « ⌘N » pour la touche [key] ; `null` sur téléphone et, pour N,
/// sur le web, où ce raccourci ouvre une fenêtre du navigateur.
String? shortcutHint(String key, {bool isWeb = kIsWeb}) {
  if (!hasShortcuts || (key == 'N' && isWeb)) return null;
  return _mac ? '⌘$key' : 'Ctrl $key';
}

/// [child], avec le raccourci de la touche [key] en info-bulle s'il existe.
Widget withShortcutHint(String key, Widget child) {
  final hint = shortcutHint(key);
  return hint == null ? child : Tooltip(message: hint, child: child);
}

/// Garde pour l'application les répétitions de « S » jusqu'à ce que la touche
/// soit relâchée. Le formulaire enregistré est déjà fermé, et la page d'en
/// dessous n'a pas ce raccourci : le navigateur ouvrirait sa fenêtre
/// d'enregistrement.
bool _keepHeldSave(KeyEvent event) {
  if (event.logicalKey != LogicalKeyboardKey.keyS) return false;
  if (event is KeyRepeatEvent) return true;
  HardwareKeyboard.instance.removeHandler(_keepHeldSave);
  return false;
}

/// Ce que « N » fait sur une page. La page qui a le bouton le renseigne ; la
/// coquille, qui entoure tout l'écran, l'appelle.
class NewAction {
  VoidCallback? run;
}

/// Raccourcis d'un écran entier, à placer autour de son `Scaffold` : `N` appelle
/// [onNew], `S` appelle [onSave]. Les deux doivent refuser d'elles-mêmes ce que
/// leur bouton refuse. Avec [onSave], Échap demande à fermer, comme Retour.
///
/// Rien ne se passe sous une fenêtre ni sous le verrou, qui prennent le focus.
class AppShortcuts extends StatelessWidget {
  const AppShortcuts({
    this.onNew,
    this.onSave,
    required this.child,
    this.isWeb = kIsWeb,
    super.key,
  });

  final VoidCallback? onNew, onSave;
  final Widget child;
  final bool isWeb;

  static SingleActivator _with(LogicalKeyboardKey key, {bool repeats = true}) =>
      SingleActivator(key, control: !_mac, meta: _mac, includeRepeats: repeats);

  @override
  Widget build(BuildContext context) {
    if (!hasShortcuts) return child;
    final route = ModalRoute.of(context);
    VoidCallback ifOnTop(VoidCallback action) => () {
      if (route?.isCurrent ?? true) action();
    };
    return CallbackShortcuts(
      bindings: {
        if (onNew case final onNew? when !isWeb)
          _with(LogicalKeyboardKey.keyN, repeats: false): ifOnTop(onNew),
        if (onSave case final onSave?) ...{
          // Répétitions comprises : laissées au navigateur, elles ouvriraient
          // sa fenêtre d'enregistrement.
          _with(LogicalKeyboardKey.keyS): ifOnTop(() {
            HardwareKeyboard.instance
              ..removeHandler(_keepHeldSave)
              ..addHandler(_keepHeldSave);
            onSave();
          }),
          const SingleActivator(
            LogicalKeyboardKey.escape,
            includeRepeats: false,
          ): ifOnTop(
            () => Navigator.maybePop(context),
          ),
        },
      },
      // Un champ quitté rend le focus à la zone la plus proche : sans celle-ci,
      // ce serait la page elle-même, au-dessus des raccourcis.
      child: FocusScope(autofocus: true, child: child),
    );
  }
}
