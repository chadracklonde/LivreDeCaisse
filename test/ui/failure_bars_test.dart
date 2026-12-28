import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/ui/operation_form.dart';

void main() {
  late ScaffoldMessengerState messenger;

  Future<void> pumpHost(WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: SizedBox.expand())),
    );
    messenger = ScaffoldMessenger.of(tester.element(find.byType(Scaffold)));
  }

  Future<void> fail(WidgetTester tester, String label) async {
    reportOperationFailure(
      Future<void>.error(const OperationException('Motif.')),
      messenger,
      label: label,
      done: 'enregistrée',
    );
    await tester.pumpAndSettle();
  }

  Finder failure(String label) => find.textContaining('$label : motif');

  testWidgets('deux confirmations rapides : l\'échec revient après les deux', (
    tester,
  ) async {
    await pumpHost(tester);
    await fail(tester, 'A');
    expect(failure('A'), findsOneWidget);
    showOperationConfirmation(messenger, 'C1');
    showOperationConfirmation(messenger, 'C2');
    await tester.pumpAndSettle();
    expect(find.text('C1'), findsOneWidget);
    expect(failure('A'), findsNothing);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.text('C2'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(failure('A'), findsOneWidget);
    await tester.tap(find.text('Fermer'));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('échec derrière une confirmation qui part : jamais perdu', (
    tester,
  ) async {
    await pumpHost(tester);
    showOperationConfirmation(messenger, 'C1');
    await tester.pump();
    // L'échec arrive pendant que C1 se retire, puis une autre confirmation.
    reportOperationFailure(
      Future<void>.error(const OperationException('Motif.')),
      messenger,
      label: 'A',
      done: 'enregistrée',
    );
    await tester.pump();
    showOperationConfirmation(messenger, 'C2');
    await tester.pumpAndSettle();
    expect(find.text('C2'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(failure('A'), findsOneWidget);
    // Un échec ultérieur s'affiche encore, une fois le premier fermé.
    await fail(tester, 'B');
    expect(failure('B'), findsNothing);
    await tester.tap(find.text('Fermer'));
    await tester.pumpAndSettle();
    expect(failure('B'), findsOneWidget);
  });

  testWidgets('un message d\'un autre écran en file n\'est pas supprimé', (
    tester,
  ) async {
    await pumpHost(tester);
    messenger.showSnackBar(const SnackBar(content: Text('Autre écran 1')));
    messenger.showSnackBar(const SnackBar(content: Text('Autre écran 2')));
    await tester.pump();
    showOperationConfirmation(messenger, 'C1');
    await tester.pumpAndSettle();
    final seen = <String>{};
    for (var i = 0; i < 6; i++) {
      for (final t in ['Autre écran 1', 'Autre écran 2', 'C1']) {
        if (find.text(t).evaluate().isNotEmpty) seen.add(t);
      }
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    }
    expect(seen, {'Autre écran 1', 'Autre écran 2', 'C1'});
  });

  testWidgets('discardOperationBars : rien ne ressort ensuite', (tester) async {
    await pumpHost(tester);
    await fail(tester, 'A');
    showOperationConfirmation(messenger, 'C1');
    await tester.pump();
    discardOperationBars(messenger);
    messenger
      ..clearSnackBars()
      ..removeCurrentSnackBar();
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    // La session suivante repart de zéro.
    await fail(tester, 'N');
    expect(failure('N'), findsOneWidget);
  });
}
