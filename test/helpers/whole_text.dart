import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show RichText;

/// Vérifie que le texte de [finder] s'affiche en entier, sans être coupé par
/// un nombre de lignes maximal.
void expectWhole(WidgetTester tester, Finder finder) {
  expect(finder, findsOneWidget);
  final text = tester.renderObject<RenderParagraph>(
    find.descendant(of: finder, matching: find.byType(RichText)),
  );
  expect(text.didExceedMaxLines, isFalse, reason: 'texte coupé');
}
