import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Vers `MainActivity`, qui porte le même nom de canal.
const appPreviewChannel = MethodChannel('livre_de_caisse/app_preview');

/// Demande à Android de ne montrer aucune image de l'application parmi les
/// applications ouvertes. Vrai si c'est fait, ou sans objet ici.
Future<bool> hideAppPreview(bool hidden) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return true;
  try {
    await appPreviewChannel.invokeMethod<void>('hide', hidden);
    return true;
  } catch (_) {
    // Le logo reste, posé dès que l'application n'est plus devant.
    return false;
  }
}
