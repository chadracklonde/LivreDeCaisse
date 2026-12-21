import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/firebase_options.dart';
import 'package:livre_de_caisse/startup.dart';

const _real = FirebaseOptions(
  apiKey: 'AIzaSyExemple',
  appId: '1:123:android:abc',
  messagingSenderId: '123',
  projectId: 'livre-de-caisse-rml',
);

void main() {
  test('les options provisoires sont reconnues', () {
    // Les vraies options du projet ne doivent plus être prises pour un faux.
    expect(isPlaceholderOptions(DefaultFirebaseOptions.web), isFalse);
    expect(isPlaceholderOptions(DefaultFirebaseOptions.android), isFalse);
    expect(isPlaceholderOptions(DefaultFirebaseOptions.macos), isFalse);
    expect(isPlaceholderOptions(DefaultFirebaseOptions.windows), isFalse);
    expect(
      isPlaceholderOptions(
        const FirebaseOptions(
          apiKey: 'AIzaSyExemple',
          appId: '1:123:android:abc',
          messagingSenderId: '123',
          projectId: 'REPLACE_ME',
        ),
      ),
      isTrue,
    );
    expect(
      isPlaceholderOptions(
        const FirebaseOptions(
          apiKey: '',
          appId: '1:123:android:abc',
          messagingSenderId: '123',
          projectId: 'livre-de-caisse-rml',
        ),
      ),
      isTrue,
    );
  });

  test('des options réelles sont acceptées', () {
    expect(isPlaceholderOptions(_real), isFalse);
  });

  testWidgets("l'écran de démarrage impossible est en français, sans détail", (
    tester,
  ) async {
    await tester.pumpWidget(const StartupProblemApp(message: msgNotLinked));
    expect(
      find.text(
        "Application non configurée : le projet n'a pas encore été relié. "
        "Contactez l'administrateur.",
      ),
      findsOneWidget,
    );
    expect(find.text('Se connecter'), findsNothing);
  });
}
