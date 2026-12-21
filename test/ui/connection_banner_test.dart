import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/domain/link_state.dart';
import 'package:livre_de_caisse/ui/connection_banner.dart';

void main() {
  Future<void> show(
    WidgetTester tester, {
    required LinkState link,
    required int pending,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConnectionBanner(
            link: Stream.value(link),
            pendingWrites: Stream.value(pending),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('hors ligne avec 3 opérations en attente', (tester) async {
    await show(tester, link: LinkState.offline, pending: 3);
    expect(
      find.text(
        'Hors ligne — vos saisies seront synchronisées dès le retour du réseau. '
        '3 opérations en attente.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('hors ligne avec 1 opération : singulier', (tester) async {
    await show(tester, link: LinkState.offline, pending: 1);
    expect(
      find.text(
        'Hors ligne — vos saisies seront synchronisées dès le retour du réseau. '
        '1 opération en attente.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('hors ligne sans attente : pas de compteur', (tester) async {
    await show(tester, link: LinkState.offline, pending: 0);
    expect(
      find.text(
        'Hors ligne — vos saisies seront synchronisées dès le retour du réseau.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('en attente'), findsNothing);
  });

  testWidgets('en ligne sans attente : rien', (tester) async {
    await show(tester, link: LinkState.online, pending: 0);
    expect(find.byType(Text), findsNothing);
  });

  testWidgets('en ligne avec 2 en attente : synchronisation', (tester) async {
    await show(tester, link: LinkState.online, pending: 2);
    expect(
      find.text('Synchronisation en cours… 2 opérations en attente.'),
      findsOneWidget,
    );
  });

  testWidgets('en ligne avec 1 en attente : singulier', (tester) async {
    await show(tester, link: LinkState.online, pending: 1);
    expect(
      find.text('Synchronisation en cours… 1 opération en attente.'),
      findsOneWidget,
    );
  });

  testWidgets('avant le premier événement : traité comme en ligne, 0', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConnectionBanner(
            link: StreamController<LinkState>().stream,
            pendingWrites: StreamController<int>().stream,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(Text), findsNothing);
  });
}
