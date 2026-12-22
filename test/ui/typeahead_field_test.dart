import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/ui/typeahead_field.dart';

const _names = ['WCS / PNKB', 'Étoile ONG', 'Wapi Kindu'];

void main() {
  late TextEditingController controller;
  late List<String> picked;

  setUp(() {
    controller = TextEditingController();
    picked = [];
  });

  Future<void> pump(
    WidgetTester tester, {
    List<String> options = _names,
  }) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                TypeaheadField<String>(
                  key: const Key('field'),
                  controller: controller,
                  options: options,
                  labelOf: (s) => s,
                  onPicked: picked.add,
                  decoration: const InputDecoration(labelText: 'Client'),
                ),
                const TextField(key: Key('other')),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> type(WidgetTester tester, String text) async {
    await tester.tap(find.byType(TextFormField));
    await tester.pump();
    await tester.enterText(find.byType(TextFormField), text);
    await tester.pumpAndSettle();
  }

  testWidgets('« wc » propose « WCS / PNKB »', (tester) async {
    await pump(tester);
    await type(tester, 'wc');

    expect(find.text('WCS / PNKB'), findsOneWidget);
    expect(find.text('Étoile ONG'), findsNothing);
  });

  testWidgets('la recherche ignore casse et accents', (tester) async {
    await pump(tester);
    await type(tester, 'ETOILE');

    expect(find.byKey(const Key('typeahead-option-0')), findsOneWidget);
    expect(find.text('Étoile ONG'), findsOneWidget);
  });

  testWidgets('choisir une proposition remplit le champ, onPicked une fois', (
    tester,
  ) async {
    await pump(tester);
    await type(tester, 'wc');
    await tester.tap(find.text('WCS / PNKB'));
    await tester.pumpAndSettle();

    expect(controller.text, 'WCS / PNKB');
    expect(picked, ['WCS / PNKB']);
    expect(find.byKey(const Key('typeahead-option-0')), findsNothing);
  });

  testWidgets('le texte libre reste tel quel à la perte du focus', (
    tester,
  ) async {
    await pump(tester);
    await type(tester, 'Nouveau client SARL');
    await tester.tap(find.byKey(const Key('other')));
    await tester.pumpAndSettle();

    expect(controller.text, 'Nouveau client SARL');
    expect(picked, isEmpty);
  });

  testWidgets('aucune proposition : rien ne s\'affiche', (tester) async {
    await pump(tester);
    await type(tester, 'zzz');

    expect(find.byKey(const Key('typeahead-option-0')), findsNothing);
  });

  testWidgets('flèche bas puis Entrée choisissent la deuxième proposition', (
    tester,
  ) async {
    await pump(tester);
    await type(tester, 'w'); // « WCS / PNKB » et « Wapi Kindu »
    expect(find.byKey(const Key('typeahead-option-1')), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(picked, ['Wapi Kindu']);
    expect(controller.text, 'Wapi Kindu');
  });

  testWidgets('Entrée seule choisit la première proposition', (tester) async {
    await pump(tester);
    await type(tester, 'wc');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(picked, ['WCS / PNKB']);
  });
}
