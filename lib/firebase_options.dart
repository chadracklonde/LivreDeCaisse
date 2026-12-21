// Configuration Firebase du projet « livredecaissertcmali » (offre Spark).
// Ces identifiants sont publics par conception : la sécurité repose sur
// firestore.rules, pas sur le secret de ces valeurs. Le compte de
// facturation ne doit JAMAIS être lié au projet.
import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;

class DefaultFirebaseOptions {
  const DefaultFirebaseOptions._();

  static FirebaseOptions get currentPlatform {
    if (kIsWeb) return web;
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return android;
      case TargetPlatform.macOS:
        return macos;
      case TargetPlatform.windows:
        return windows;
      default:
        throw UnsupportedError(
          'Plateforme non prise en charge : $defaultTargetPlatform',
        );
    }
  }

  static const FirebaseOptions web = FirebaseOptions(
    apiKey: 'AIzaSyAdLuxOw0f6FIfY1c5fDVVugzVCo30hkUg',
    appId: '1:218273280041:web:55b73c3980efa33dc66c38',
    messagingSenderId: '218273280041',
    projectId: 'livredecaissertcmali',
    authDomain: 'livredecaissertcmali.firebaseapp.com',
    storageBucket: 'livredecaissertcmali.firebasestorage.app',
    measurementId: 'G-M0TEZ085Y4',
  );

  // Windows utilise l'application web du projet (comme `flutterfire configure`).
  static const FirebaseOptions windows = web;

  static const FirebaseOptions android = FirebaseOptions(
    apiKey: 'AIzaSyAcHAcPmevPCiu6FT-gFGPqFSjYIoVAfC0',
    appId: '1:218273280041:android:4e38cc75ceec1737c66c38',
    messagingSenderId: '218273280041',
    projectId: 'livredecaissertcmali',
    storageBucket: 'livredecaissertcmali.firebasestorage.app',
  );

  static const FirebaseOptions macos = FirebaseOptions(
    apiKey: 'AIzaSyDsMiGICWcTw30hzhqUp8TSNAajnK7sXs8',
    appId: '1:218273280041:ios:3ae1f7b090c8c1adc66c38',
    messagingSenderId: '218273280041',
    projectId: 'livredecaissertcmali',
    storageBucket: 'livredecaissertcmali.firebasestorage.app',
    iosBundleId: 'cd.maniemalibertes.livredecaisse',
  );
}
