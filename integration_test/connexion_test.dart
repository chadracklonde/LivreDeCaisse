import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

/// La connexion doit pouvoir s'enregistrer sur l'appareil. Se lance avec le
/// serveur d'essai Firebase Auth : aucun compte réel n'est touché.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('créer un compte, se déconnecter, se reconnecter', (_) async {
    await Firebase.initializeApp(
      options: const FirebaseOptions(
        apiKey: 'demo',
        appId: '1:1:ios:1',
        messagingSenderId: '1',
        projectId: 'demo-livre-de-caisse',
      ),
    );
    final auth = FirebaseAuth.instance;
    await auth.useAuthEmulator('127.0.0.1', 9099);
    final email = 'essai${DateTime.now().microsecondsSinceEpoch}@example.com';

    // Les lignes « CONNEXION » sont lues par la construction Mac.
    try {
      await auth.createUserWithEmailAndPassword(
        email: email,
        password: 'essai-1234',
      );
      await auth.signOut();
      final credential = await auth.signInWithEmailAndPassword(
        email: email,
        password: 'essai-1234',
      );
      expect(credential.user?.email, email);
      await auth.signOut();
      // ignore: avoid_print
      print('CONNEXION REUSSIE');
    } on FirebaseAuthException catch (e) {
      // ignore: avoid_print
      print('CONNEXION ECHOUEE ${e.code} : ${e.message}');
      rethrow;
    }
  });
}
