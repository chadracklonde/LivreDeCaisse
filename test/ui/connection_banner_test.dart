import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/domain/link_state.dart';
import 'package:livre_de_caisse/ui/connection_banner.dart';

const offlineDelay = Duration(milliseconds: 1500);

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
    // La mention « Hors ligne » n'apparaît qu'après une perte continue.
    await tester.pump(offlineDelay);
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

  group('mention hors ligne différée', () {
    late StreamController<LinkState> link;
    const offlineText =
        'Hors ligne — vos saisies seront synchronisées dès le retour du réseau.';

    setUp(() => link = StreamController<LinkState>());
    tearDown(() => link.close());

    Future<void> pumpBanner(WidgetTester tester, {int pending = 0}) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConnectionBanner(
              link: link.stream,
              pendingWrites: Stream.value(pending),
            ),
          ),
        ),
      );
    }

    testWidgets('pas avant 1,5 s de perte continue', (tester) async {
      await pumpBanner(tester);
      link.add(LinkState.offline);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1499));
      expect(find.text(offlineText), findsNothing);
      await tester.pump(const Duration(milliseconds: 1));
      expect(find.text(offlineText), findsOneWidget);
    });

    testWidgets('retour du réseau avant 1,5 s : rien ne s\'affiche', (
      tester,
    ) async {
      await pumpBanner(tester);
      link.add(LinkState.offline);
      await tester.pump(const Duration(milliseconds: 1000));
      link.add(LinkState.online);
      await tester.pump(const Duration(seconds: 5));
      expect(find.byType(Text), findsNothing);
    });

    testWidgets('une nouvelle perte repart de zéro', (tester) async {
      await pumpBanner(tester);
      link.add(LinkState.offline);
      await tester.pump(const Duration(milliseconds: 1000));
      link.add(LinkState.online);
      await tester.pump(const Duration(milliseconds: 100));
      link.add(LinkState.offline);
      await tester.pump(const Duration(milliseconds: 1000));
      expect(find.text(offlineText), findsNothing);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text(offlineText), findsOneWidget);
    });

    testWidgets('la mention disparaît au retour du réseau', (tester) async {
      await pumpBanner(tester);
      link.add(LinkState.offline);
      await tester.pump(const Duration(milliseconds: 1500));
      expect(find.text(offlineText), findsOneWidget);
      link.add(LinkState.online);
      await tester.pump();
      await tester.pump();
      expect(find.byType(Text), findsNothing);
    });

    testWidgets('en attendant, les opérations en attente restent visibles', (
      tester,
    ) async {
      await pumpBanner(tester, pending: 2);
      link.add(LinkState.offline);
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        find.text('Synchronisation en cours… 2 opérations en attente.'),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 1));
      expect(
        find.text('$offlineText 2 opérations en attente.'),
        findsOneWidget,
      );
    });

    testWidgets('retiré de l\'écran : aucun minuteur ne reste', (tester) async {
      await pumpBanner(tester);
      link.add(LinkState.offline);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpWidget(const SizedBox());
      // Le test échoue en fin de course si un minuteur reste en attente.
    });
  });
}
