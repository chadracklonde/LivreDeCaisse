import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';

void main() {
  testWidgets('affiche le contenu fourni en français', (tester) async {
    await tester.pumpWidget(const LivreDeCaisseApp(home: Text('ok')));

    expect(find.text('ok'), findsOneWidget);
    expect(
      Localizations.localeOf(tester.element(find.text('ok'))),
      const Locale('fr'),
    );
  });
}
