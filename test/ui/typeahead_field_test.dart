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
    ValueChanged<String>? onTextEdited,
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
                  onTextEdited: onTextEdited,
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

  testWidgets('flèche bas puis Entrée choisissent la première proposition', (
    tester,
  ) async {
    await pump(tester);
    await type(tester, 'w'); // « WCS / PNKB » et « Wapi Kindu »

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(picked, ['WCS / PNKB']);
    expect(controller.text, 'WCS / PNKB');
  });

  testWidgets('deux flèches bas puis Entrée choisissent la deuxième', (
    tester,
  ) async {
    await pump(tester);
    await type(tester, 'w');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(picked, ['Wapi Kindu']);
    expect(controller.text, 'Wapi Kindu');
  });

  testWidgets('Entrée sans flèche garde le texte tapé et ne choisit rien', (
    tester,
  ) async {
    await pump(tester);
    await type(tester, 'Étoile');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(controller.text, 'Étoile');
    expect(picked, isEmpty);

    await type(tester, 'wc');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(controller.text, 'wc');
    expect(picked, isEmpty);
  });

  testWidgets('modifier le texte après une flèche annule la navigation', (
    tester,
  ) async {
    await pump(tester);
    await type(tester, 'w');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.enterText(find.byType(TextFormField), 'wc');
    await tester.pumpAndSettle();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(picked, isEmpty);
    expect(controller.text, 'wc');
  });

  testWidgets('onTextEdited : la saisie, jamais le choix', (tester) async {
    final edited = <String>[];
    await pump(tester, onTextEdited: edited.add);
    await type(tester, 'wc');

    expect(edited, ['wc']);
    expect(picked, isEmpty);

    await tester.tap(find.text('WCS / PNKB'));
    await tester.pumpAndSettle();

    expect(picked, ['WCS / PNKB']);
    expect(edited, ['wc'], reason: 'le choix n\'est pas une saisie');

    await tester.enterText(find.byType(TextFormField), 'WCS / PNKB 2');
    await tester.pumpAndSettle();
    expect(edited, ['wc', 'WCS / PNKB 2']);
    expect(picked, ['WCS / PNKB']);
  });
}
