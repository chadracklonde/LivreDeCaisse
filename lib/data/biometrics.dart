import 'package:flutter/foundation.dart';
import 'package:local_auth/local_auth.dart';
import 'package:local_auth_android/local_auth_android.dart';
import 'package:local_auth_darwin/local_auth_darwin.dart';

/// Empreinte, visage ou Touch ID. Aucune erreur n'en sort : c'est « non », et
/// il reste le code.
abstract class Biometrics {
  /// Vrai si l'appareil a un lecteur et au moins une empreinte enregistrée.
  Future<bool> available();

  /// Ouvre la fenêtre du système. Vrai seulement si la personne est reconnue.
  Future<bool> ask();
}

class LocalAuthBiometrics implements Biometrics {
  const LocalAuthBiometrics();

  /// Windows ne sait pas se limiter à l'empreinte : son code ouvrirait aussi.
  static bool get _supported =>
      !kIsWeb &&
      switch (defaultTargetPlatform) {
        TargetPlatform.android ||
        TargetPlatform.iOS ||
        TargetPlatform.macOS => true,
        _ => false,
      };

  @override
  Future<bool> available() async {
    if (!_supported) return false;
    try {
      final auth = LocalAuthentication();
      return await auth.canCheckBiometrics &&
          (await auth.getAvailableBiometrics()).isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> ask() async {
    if (!_supported) return false;
    try {
      return await LocalAuthentication().authenticate(
        localizedReason: 'Ouvrir Livre de Caisse',
        biometricOnly: true,
        authMessages: const [
          AndroidAuthMessages(
            signInTitle: 'Livre de Caisse',
            signInHint: "Confirmez que c'est vous",
            cancelButton: 'Saisir le code',
          ),
          MacOSAuthMessages(localizedFallbackTitle: 'Saisir le code'),
        ],
      );
    } catch (_) {
      // Annulée, capteur bloqué, fenêtre impossible à montrer…
      return false;
    }
  }
}
