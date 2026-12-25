import 'dart:async';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/widgets.dart';

/// Essai de connexion lancé par la construction Mac, avec le serveur d'essai
/// Firebase Auth : aucun compte réel n'est touché. L'application écrit une
/// ligne « CONNEXION » puis se ferme.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SizedBox.shrink());
  Timer(
    const Duration(seconds: 90),
    () => _finir('CONNEXION SANS REPONSE après 90 secondes', 2),
  );
  try {
    await Firebase.initializeApp(
      options: const FirebaseOptions(
        apiKey: 'AIzaSyD-essai-0000000000000000000000000',
        appId: '1:123456789012:ios:0123456789abcdef',
        messagingSenderId: '123456789012',
        projectId: 'demo-livre-de-caisse',
      ),
    );
    final auth = FirebaseAuth.instance;
    await auth.useAuthEmulator('127.0.0.1', 9099);
    final email = 'essai${DateTime.now().microsecondsSinceEpoch}@example.com';
    await auth.createUserWithEmailAndPassword(
      email: email,
      password: 'essai-1234',
    );
    await auth.signOut();
    await auth.signInWithEmailAndPassword(email: email, password: 'essai-1234');
    await auth.signOut();
    _finir('CONNEXION REUSSIE', 0);
  } on FirebaseAuthException catch (e) {
    _finir('CONNEXION ECHOUEE ${e.code} : ${e.message}', 1);
  } catch (e) {
    _finir('CONNEXION ECHOUEE $e', 1);
  }
}

Never _finir(String ligne, int code) {
  stdout.writeln(ligne);
  File('connexion.log').writeAsStringSync('$ligne\n');
  exit(code);
}
