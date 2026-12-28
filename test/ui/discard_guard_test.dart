import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/directory_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/book_form.dart';
import 'package:livre_de_caisse/ui/directory_pages.dart';
import 'package:livre_de_caisse/ui/doc_settings_sheet.dart';
import 'package:livre_de_caisse/ui/numbering_sheet.dart';
import 'package:livre_de_caisse/ui/rate_sheet.dart';
import 'package:livre_de_caisse/ui/text_dialog.dart';
import 'package:livre_de_caisse/ui/transfer_form.dart';

const _me = Member(
  uid: 'dir',
  displayName: 'Awa',
  email: 'awa@radio.cd',
  role: Role.directeur,
);

final _book = Book(
  id: 'b1',
  name: 'Caisse b1',
  type: BookType.caisseBanque,
  color: bookColors.first,
  archived: false,
  openingUsdCents: 0,
  openingCdfCents: 0,
  balanceUsdCents: 0,
  balanceCdfCents: 0,
  createdAt: DateTime.utc(2026, 1, 1),
);

Finder k(String key) => find.byKey(Key(key));

/// Un formulaire : comment l'ouvrir, et un champ où taper.
class _Form {
  const _Form(this.field, this.open, {this.sheet = false, this.tap});
  final String field;
  final void Function(BuildContext context, FakeFirebaseFirestore db) open;

  /// Feuille du bas, qui se ferme aussi en glissant.
  final bool sheet;

  /// Bouton à toucher une fois la page ouverte.
  final String? tap;
}

void _directory(BuildContext context, FakeFirebaseFirestore db) =>
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          body: DirectoryPage(
            me: _me,
            workspaceId: 'w1',
            directory: DirectoryRepository(db),
          ),
        ),
      ),
    );

void _bookForm(BuildContext context, FakeFirebaseFirestore db, Book? book) {
  final cash = CashServices.fromFirestore(db);
  showBookForm(
    context,
    existing: book,
    books: cash.books,
    alertSettings: cash.alertSettings,
    workspaceId: 'w1',
    me: _me,
  );
}

final _forms = <String, _Form>{
  'taux': _Form(
    'rate-input',
    (context, db) => showRateSheet(
      context,
      rates: CashServices.fromFirestore(db).rates,
      workspaceId: 'w1',
      me: _me,
    ),
    sheet: true,
  ),
  'numérotation': _Form(
    'seed-invoice',
    (context, db) => showNumberingSheet(
      context,
      me: _me,
      workspaceId: 'w1',
      directory: DirectoryRepository(db),
    ),
    sheet: true,
  ),
  'réglages des documents': _Form(
    'settings-label',
    (context, db) => showDocSettingsSheet(
      context,
      me: _me,
      workspaceId: 'w1',
      directory: DirectoryRepository(db),
    ),
    sheet: true,
  ),
  'livre neuf': _Form(
    'book-name',
    (context, db) => _bookForm(context, db, null),
  ),
  'livre modifié': _Form(
    'book-name',
    (context, db) => _bookForm(context, db, _book),
  ),
  'tiers': const _Form('client-name', _directory, tap: 'add-clients'),
  'motif': _Form(
    'essai-reason',
    (context, db) => showDialog<String>(
      context: context,
      builder: (_) => const CancelReasonDialog(
        title: 'Annuler ?',
        text: 'Texte',
        keyPrefix: 'essai',
        keep: 'Garder',
        confirm: 'Annuler',
      ),
    ),
  ),
  'numéro': _Form(
    'champ',
    (context, db) => showDialog<String>(
      context: context,
      builder: (_) => const TextDialog(
        dialogKey: Key('fenetre'),
        fieldKey: Key('champ'),
        okKey: Key('ok'),
        cancelKey: Key('non'),
        title: 'Numéro',
        message: 'Texte',
        label: 'Numéro',
        maxLength: 60,
        required: 'Saisissez le numéro.',
        confirm: 'Créer',
        initial: '0145',
      ),
    ),
  ),
};

Future<void> _escape(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await tester.pumpAndSettle();
}

Future<void> _back(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

Future<void> _beside(WidgetTester tester) async {
  await tester.tapAt(const Offset(4, 4));
  await tester.pumpAndSettle();
}

void main() {
  late FakeFirebaseFirestore db;
  setUp(() => db = FakeFirebaseFirestore());

  Future<void> show(WidgetTester tester, _Form form) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: Scaffold(
          body: Center(
            child: Builder(
              builder: (context) => TextButton(
                onPressed: () => form.open(context, db),
                child: const Text('ouvrir'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('ouvrir'));
    await tester.pumpAndSettle();
    if (form.tap case final button?) {
      await tester.tap(k(button));
      await tester.pumpAndSettle();
    }
    expect(k(form.field), findsOneWidget);
  }

  for (final MapEntry(key: name, value: form) in _forms.entries) {
    group(name, () {
      testWidgets('rien de saisi : se ferme sans question', (tester) async {
        for (final leave in [_escape, _back, _beside]) {
          await tester.pumpWidget(const SizedBox());
          await show(tester, form);
          await leave(tester);
          expect(k('discard-confirm'), findsNothing);
          expect(k(form.field), findsNothing);
        }
      });

      testWidgets('une saisie : la question, quel que soit le geste', (
        tester,
      ) async {
        await show(tester, form);
        await tester.enterText(k(form.field), 'Nouveau 12');
        await tester.pump();
        for (final leave in [
          _escape,
          _back,
          _beside,
          if (form.sheet)
            (WidgetTester tester) async {
              await tester.fling(
                find.byType(BottomSheet),
                const Offset(0, 500),
                3000,
              );
              await tester.pumpAndSettle();
            },
        ]) {
          await leave(tester);
          expect(k('discard-confirm'), findsOneWidget);
          await tester.tap(k('discard-keep'));
          await tester.pumpAndSettle();
          expect(find.text('Nouveau 12'), findsOneWidget);
        }
        await _escape(tester);
        await tester.tap(k('discard-confirm'));
        await tester.pumpAndSettle();
        expect(k(form.field), findsNothing);
      });
    });
  }

  testWidgets('article : la question aussi', (tester) async {
    await show(tester, const _Form('add-clients', _directory));
    await tester.tap(find.text('Articles'));
    await tester.pumpAndSettle();
    await tester.tap(k('add-articles'));
    await tester.pumpAndSettle();
    await tester.enterText(k('article-price'), '13,75');
    await _escape(tester);
    expect(k('discard-confirm'), findsOneWidget);
    await tester.tap(k('discard-keep'));
    await tester.pumpAndSettle();
    expect(find.text('13,75'), findsOneWidget);
    // « Annuler » dit déjà ce qu'il fait.
    await tester.tap(find.text('Annuler'));
    await tester.pumpAndSettle();
    expect(k('discard-confirm'), findsNothing);
    expect(k('article-price'), findsNothing);
  });

  for (final (name, field) in [
    ('numérotation', 'seed-invoice'),
    ('réglages des documents', 'settings-label'),
  ]) {
    testWidgets('$name : « Fermer » pose la question', (tester) async {
      await show(tester, _forms[name]!);
      await tester.enterText(k(field), 'Nouveau 12');
      await tester.tap(find.text('Fermer'));
      await tester.pumpAndSettle();
      expect(k('discard-confirm'), findsOneWidget);
    });
  }

  testWidgets('enregistrer ferme sans question', (tester) async {
    await show(tester, _forms['numérotation']!);
    await tester.enterText(k('seed-invoice'), '0145/DR-RTC-MALI/2026');
    await tester.tap(k('numbering-save'));
    await tester.pumpAndSettle();
    expect(k('discard-confirm'), findsNothing);
    expect(k('seed-invoice'), findsNothing);
  });

  testWidgets("transfert : ni Échap ni un appui à côté ne le ferme", (
    tester,
  ) async {
    final cash = CashServices.fromFirestore(db);
    await show(
      tester,
      _Form(
        'tr-cancel',
        (context, db) => showTransferForm(
          context,
          from: _book,
          me: _me,
          workspaceId: 'w1',
          books: cash.books,
          transfers: cash.transfers,
          rateX100: 280000,
        ),
      ),
    );
    await _escape(tester);
    await _beside(tester);
    expect(k('tr-cancel'), findsOneWidget);
  });
}
