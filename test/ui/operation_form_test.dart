import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/receipt_photo.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/operation_form.dart';
import 'package:livre_de_caisse/ui/organization_page.dart' show PickImage;

const _ws = 'w1';

final _today = DateTime(2026, 12, 21, 14, 30);

const _me = Member(
  uid: 'cai',
  displayName: 'Awa',
  email: 'awa@radio.cd',
  role: Role.caissier,
  bookIds: ['b1'],
);

final _book = Book(
  id: 'b1',
  name: 'Caisse principale',
  type: BookType.caisseBanque,
  color: 0xFF1565C0,
  archived: false,
  openingUsdCents: 0,
  openingCdfCents: 0,
  balanceUsdCents: 0,
  balanceCdfCents: 0,
  createdAt: DateTime.utc(2026, 1, 1),
);

Operation _op({DateTime? date, bool photo = false, String? paymentId}) =>
    Operation(
      id: 'o1',
      bookId: 'b1',
      kind: OpKind.sortie,
      title: 'Carburant',
      currency: Currency.cdf,
      amountCents: 125050,
      rateX100: 270000,
      date: dayStart(date ?? DateTime(2026, 12, 3)),
      categoryId: 'transportLogistique',
      note: 'groupe électrogène',
      status: OpStatus.active,
      createdByUid: 'x',
      createdByName: 'Jean',
      createdAt: DateTime.utc(2026, 12, 3, 9),
      createdAsInterim: true,
      updatedAt: null,
      lastAuditId: null,
      hasAttachment: photo,
      rev: 4,
      transferId: null,
      paymentId: paymentId,
      toCurrency: null,
      toAmountCents: null,
    );

class _Record {
  _Record(this.op, this.photo);
  final Map<Symbol, Object?> op;
  final Uint8List? photo;
}

/// Dépôt qui enregistre les appels ; `result` simule la réponse du serveur.
class _RecordingOps extends OperationRepository {
  _RecordingOps(super.db, super.audit);

  final records = <_Record>[];

  /// La modification est remise à Firestore ; sinon elle attend une lecture.
  bool handsOver = true;
  final edits = <({Operation before, Operation after, Uint8List? photo})>[];
  Future<void> Function() result = () => Completer<void>().future;

  @override
  Future<String> record(
    String ws,
    Member by, {
    required String bookId,
    required String bookName,
    required OpKind kind,
    required String title,
    required Currency currency,
    required int amountCents,
    required int rateX100,
    required DateTime date,
    required String categoryId,
    String note = '',
    Uint8List? photo,
  }) async {
    records.add(
      _Record({
        #ws: ws,
        #by: by.uid,
        #bookId: bookId,
        #bookName: bookName,
        #kind: kind,
        #title: title,
        #currency: currency,
        #amount: amountCents,
        #rate: rateX100,
        #date: date,
        #category: categoryId,
        #note: note,
      }, photo),
    );
    await result();
    return 'new';
  }

  @override
  Future<void> edit(
    String ws,
    Member by, {
    required Operation before,
    required Operation after,
    Uint8List? newPhoto,
    void Function()? onSent,
  }) async {
    edits.add((before: before, after: after, photo: newPhoto));
    if (handsOver &&
        (newPhoto != null || !mapEquals(before.toMap(), after.toMap()))) {
      onSent?.call();
    }
    await result();
  }
}

void main() {
  late _RecordingOps ops;
  late List<DateTime?> nextDates;

  setUp(() {
    final db = FakeFirebaseFirestore();
    ops = _RecordingOps(db, AuditLog(db));
    nextDates = [];
  });

  Future<void> openForm(
    WidgetTester tester, {
    OpKind kind = OpKind.entree,
    Operation? existing,
    int rateX100 = 284550,
    PickImage? pickImage,
    CompressPhoto? compress,
    Size size = const Size(800, 1400),
    double scale = 1,
    double keyboard = 0,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    if (keyboard > 0) {
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
    }
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showOperationForm(
                context,
                kind: kind,
                existing: existing,
                book: _book,
                me: _me,
                workspaceId: _ws,
                operations: ops,
                rateX100: rateX100,
                pickImage: pickImage,
                pickDate: (context, {required initial, required help}) async =>
                    nextDates.removeAt(0),
                compress: compress,
                now: () => _today,
              ),
              child: const Text('ouvrir'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('ouvrir'));
    await tester.pumpAndSettle();
  }

  Finder k(String key) => find.byKey(Key(key));

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.ensureVisible(k(key));
    await tester.pumpAndSettle();
    await tester.tap(k(key));
    await tester.pumpAndSettle();
  }

  Future<void> chooseCategory(WidgetTester tester, String label) async {
    await tapKey(tester, 'op-category');
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  Future<void> fill(WidgetTester tester, {String amount = '10'}) async {
    await tester.enterText(k('op-title'), ' Vente de spots ');
    await tester.enterText(k('op-amount'), amount);
    await tapKey(tester, 'op-currency-usd');
    await chooseCategory(tester, 'Ventes & Recettes');
  }

  testWidgets('titre, montant et catégorie sont obligatoires', (tester) async {
    await openForm(tester);
    await tapKey(tester, 'op-save');
    expect(find.text('Saisissez le titre.'), findsOneWidget);
    expect(find.text('Saisissez le montant.'), findsOneWidget);
    expect(find.text('Choisissez une catégorie.'), findsOneWidget);
    expect(ops.records, isEmpty);
    expect(k('op-save'), findsOneWidget);
  });

  testWidgets('devise : le franc congolais est préchoisi', (tester) async {
    await openForm(tester);
    bool selected(String c) => tester
        .widget<ChoiceChip>(
          find.descendant(
            of: k('op-currency-$c'),
            matching: find.byType(ChoiceChip),
          ),
        )
        .selected;
    expect(selected('cdf'), isTrue);
    expect(selected('usd'), isFalse);
    await tester.enterText(k('op-title'), 'Vente');
    await tester.enterText(k('op-amount'), '10');
    await chooseCategory(tester, 'Ventes & Recettes');
    await tapKey(tester, 'op-save');
    expect(find.text('Choisissez la devise.'), findsNothing);
    expect(ops.records.single.op[#currency], Currency.cdf);
  });

  testWidgets('devise : toucher USD enregistre en dollars', (tester) async {
    await openForm(tester);
    await tester.enterText(k('op-title'), 'Vente');
    await tester.enterText(k('op-amount'), '10');
    await chooseCategory(tester, 'Ventes & Recettes');
    await tapKey(tester, 'op-currency-usd');
    await tapKey(tester, 'op-save');
    expect(ops.records.single.op[#currency], Currency.usd);
  });

  testWidgets(
    'on tape 50 000, on change de puce, le montant est enregistré dans la '
    'nouvelle devise',
    (tester) async {
      await openForm(tester);
      await tester.enterText(k('op-title'), 'Vente');
      await tester.enterText(k('op-amount'), '50 000');
      await chooseCategory(tester, 'Ventes & Recettes');
      await tapKey(tester, 'op-currency-usd');
      await tapKey(tester, 'op-save');
      final saved = ops.records.single.op;
      expect(saved[#currency], Currency.usd);
      expect(saved[#amount], 5000000);
    },
  );

  testWidgets('changer de puce efface l\'erreur du montant', (tester) async {
    await openForm(tester);
    await fill(tester, amount: 'abc');
    await tapKey(tester, 'op-currency-cdf');
    await tapKey(tester, 'op-save');
    expect(find.text('Montant invalide. Exemple : 1 250,50.'), findsOneWidget);
    await tapKey(tester, 'op-currency-usd');
    expect(find.text('Montant invalide. Exemple : 1 250,50.'), findsNothing);
    // Le texte tapé reste, et l'erreur revient à l'enregistrement.
    expect(
      tester
          .widget<TextFormField>(
            find.descendant(
              of: k('op-amount'),
              matching: find.byType(TextFormField),
            ),
          )
          .controller!
          .text,
      'abc',
    );
    await tapKey(tester, 'op-save');
    expect(find.text('Montant invalide. Exemple : 1 250,50.'), findsOneWidget);
    expect(ops.records, isEmpty);
  });

  testWidgets('modification : la devise est gardée', (tester) async {
    await openForm(tester, existing: _op());
    await tester.enterText(k('op-title'), 'Autre');
    await tapKey(tester, 'op-save');
    expect(ops.edits.single.after.currency, Currency.cdf);
  });

  testWidgets('entrée : tous les champs, taux figé, fermeture immédiate', (
    tester,
  ) async {
    await openForm(tester);
    expect(find.text('Nouvelle entrée'), findsOneWidget);
    expect(
      find.text('Taux du jour : 1 USD = 2\u202f845,50 FC'),
      findsOneWidget,
    );
    expect(find.text('21/12/2026'), findsOneWidget);
    await fill(tester, amount: '1 250,5');
    await tester.enterText(k('op-note'), ' facture 12 ');
    await tapKey(tester, 'op-save');

    // La réponse ne vient jamais (hors ligne) : le formulaire est fermé.
    expect(k('op-save'), findsNothing);
    final c = ops.records.single;
    expect(c.op, {
      #ws: 'w1',
      #by: 'cai',
      #bookId: 'b1',
      #bookName: _book.name,
      #kind: OpKind.entree,
      #title: 'Vente de spots',
      #currency: Currency.usd,
      #amount: 125050,
      #rate: 284550,
      #date: DateTime.utc(2026, 12, 21),
      #category: 'ventesRecettes',
      #note: 'facture 12',
    });
    expect(c.photo, isNull);
  });

  testWidgets('sortie en francs', (tester) async {
    await openForm(tester, kind: OpKind.sortie);
    expect(find.text('Nouvelle sortie'), findsOneWidget);
    await fill(tester, amount: '2 800');
    await tapKey(tester, 'op-currency-cdf');
    await tapKey(tester, 'op-save');
    final c = ops.records.single.op;
    expect(c[#kind], OpKind.sortie);
    expect(c[#currency], Currency.cdf);
    expect(c[#amount], 280000);
  });

  testWidgets('montants refusés, chacun avec son message', (tester) async {
    await openForm(tester);
    await fill(tester);
    const zero = 'Le montant doit être supérieur à zéro.';
    const cases = {
      '0': zero,
      '0,00': zero,
      '-3': zero,
      '1,234': 'Deux décimales au maximum.',
      'abc': 'Montant invalide. Exemple : 1 250,50.',
      '1000000000,01':
          'Le montant dépasse le maximum autorisé '
          '(1\u202f000\u202f000\u202f000,00 \$).',
    };
    for (final e in cases.entries) {
      await tester.enterText(k('op-amount'), e.key);
      await tapKey(tester, 'op-save');
      expect(find.text(e.value), findsOneWidget, reason: e.key);
      expect(ops.records, isEmpty, reason: e.key);
    }
    await tester.enterText(k('op-amount'), '1000000000');
    await tapKey(tester, 'op-save');
    expect(ops.records.single.op[#amount], 100000000000);
  });

  testWidgets('titre de 121 et note de 501 unités refusés', (tester) async {
    await openForm(tester);
    await fill(tester);
    // Un émoji compte pour deux unités : le compteur du champ le laisse passer.
    await tester.enterText(k('op-title'), '😀' * 61);
    await tester.enterText(k('op-note'), '😀' * 251);
    await tapKey(tester, 'op-save');
    expect(
      find.text('Le titre ne peut pas dépasser 120 caractères.'),
      findsOneWidget,
    );
    expect(
      find.text('La note ne peut pas dépasser 500 caractères.'),
      findsOneWidget,
    );
    expect(ops.records, isEmpty);
  });

  testWidgets('date : demain accepté, après-demain refusé', (tester) async {
    await openForm(tester);
    await fill(tester);
    nextDates = [DateTime(2026, 12, 23), null, DateTime(2026, 12, 22)];
    await tapKey(tester, 'op-date');
    const tooLate = 'La date ne peut pas dépasser demain.';
    expect(find.text(tooLate), findsOneWidget);
    await tapKey(tester, 'op-save');
    expect(ops.records, isEmpty);
    await tapKey(tester, 'op-date'); // annulé : rien ne change
    expect(find.text(tooLate), findsOneWidget);
    await tapKey(tester, 'op-date');
    expect(find.text(tooLate), findsNothing);
    expect(find.text('22/12/2026'), findsOneWidget);
    await tapKey(tester, 'op-save');
    expect(ops.records.single.op[#date], DateTime.utc(2026, 12, 22));
  });

  testWidgets('double appui sur Enregistrer : une seule opération', (
    tester,
  ) async {
    await openForm(tester);
    await fill(tester);
    // Appels directs : `tap` serait déjà arrêté par le navigateur, pas un
    // double appui venu du clavier ou d'un lecteur d'écran.
    final press = tester.widget<FilledButton>(k('op-save')).onPressed!;
    press();
    press();
    await tester.pump(const Duration(milliseconds: 20));
    await tester.tap(k('op-save'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(ops.records, hasLength(1));
    // La page d'origine est toujours là : rien n'a été fermé en trop.
    expect(find.text('ouvrir'), findsOneWidget);
  });

  testWidgets('Annuler n\'enregistre rien', (tester) async {
    await openForm(tester);
    await fill(tester);
    await tapKey(tester, 'op-cancel');
    expect(k('op-save'), findsNothing);
    expect(ops.records, isEmpty);
  });

  group('retour après « Enregistrer »', () {
    testWidgets('date d\'un autre mois : le message la nomme', (tester) async {
      await openForm(tester);
      await fill(tester);
      nextDates = [DateTime(2026, 11, 30)];
      await tapKey(tester, 'op-date');
      await tapKey(tester, 'op-save');
      // Le serveur n'a pas répondu : le message ne parle que du livre.
      expect(
        find.text(
          'Entrée « Vente de spots » de 10,00 \$ ajoutée au livre, datée du '
          '30/11/2026.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('sortie de demain', (tester) async {
      await openForm(tester, kind: OpKind.sortie);
      await fill(tester);
      nextDates = [DateTime(2026, 12, 22)];
      await tapKey(tester, 'op-date');
      await tapKey(tester, 'op-save');
      expect(
        find.text(
          'Sortie « Vente de spots » de 10,00 \$ ajoutée au livre, datée du '
          '22/12/2026.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('modification déplacée dans un autre mois', (tester) async {
      nextDates = [DateTime(2026, 11, 30)];
      await openForm(tester, existing: _op());
      await tapKey(tester, 'op-date');
      await tapKey(tester, 'op-save');
      expect(
        find.text(
          'Sortie « Carburant » de 1\u202f250,50 FC modifiée, datée du '
          '30/11/2026.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('modification pas encore remise : rien d\'annoncé', (
      tester,
    ) async {
      ops.handsOver = false;
      await openForm(tester, existing: _op());
      await tester.enterText(k('op-title'), 'Autre');
      await tapKey(tester, 'op-save');
      expect(ops.edits, hasLength(1));
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('modification sans changement : aucun message', (tester) async {
      await openForm(tester, existing: _op());
      await tapKey(tester, 'op-save');
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('annulation : aucun message', (tester) async {
      await openForm(tester);
      await tapKey(tester, 'op-cancel');
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  group('échec tardif', () {
    const added =
        'Entrée « Vente de spots » de 10,00 \$ ajoutée au livre, datée du '
        '21/12/2026.';
    const label = 'Entrée « Vente de spots » de 10,00 \$ : ';

    Future<void> failWith(WidgetTester tester, Object error) async {
      final answer = Completer<void>();
      ops.result = () => answer.future;
      await openForm(tester);
      await fill(tester);
      await tapKey(tester, 'op-save');
      expect(find.text(added), findsOneWidget);
      answer.completeError(error);
      await tester.pumpAndSettle();
    }

    FirebaseException fb(String code) =>
        FirebaseException(plugin: 'cloud_firestore', code: code);

    testWidgets('OperationException : son message', (tester) async {
      await failWith(tester, const OperationException('Motif précis.'));
      expect(
        find.text("${label}motif précis. L'opération n'a pas été enregistrée."),
        findsOneWidget,
      );
      // L'échec a remplacé la confirmation.
      expect(find.text(added), findsNothing);
    });

    testWidgets('droit refusé', (tester) async {
      await failWith(tester, fb('permission-denied'));
      expect(
        find.text(
          '${label}action refusée. Vérifiez vos droits sur ce livre. '
          "L'opération n'a pas été enregistrée.",
        ),
        findsOneWidget,
      );
    });

    for (final (name, error) in <(String, Object)>[
      (
        'refus non vérifié',
        OperationUnconfirmedException(fb('permission-denied')),
      ),
      ('réseau', OperationUnconfirmedException(fb('unavailable'))),
      ('réseau, erreur brute', fb('unavailable')),
    ]) {
      testWidgets('issue inconnue ($name) : ne dit pas de refaire', (
        tester,
      ) async {
        await failWith(tester, error);
        expect(
          find.text(
            "${label}l'enregistrement n'a pas pu être confirmé. Vérifiez dans "
            'le livre avant de refaire cette saisie.',
          ),
          findsOneWidget,
        );
        expect(find.textContaining("n'a pas été enregistrée"), findsNothing);
        expect(find.textContaining('Réessayez'), findsNothing);
      });
    }

    testWidgets('autre erreur : message général', (tester) async {
      await failWith(tester, StateError('boom'));
      expect(
        find.text("${label}l'opération n'a pas été enregistrée. Réessayez."),
        findsOneWidget,
      );
    });

    testWidgets('deux échecs ensemble : chacun est montré', (tester) async {
      final answers = [Completer<void>(), Completer<void>()];
      final pending = [...answers];
      ops.result = () => pending.removeAt(0).future;
      await openForm(tester);
      await fill(tester);
      await tapKey(tester, 'op-save');
      await tester.tap(find.text('ouvrir'));
      await tester.pumpAndSettle();
      await fill(tester, amount: '20');
      await tapKey(tester, 'op-save');
      // Les confirmations sont passées, le réseau revient plus tard.
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();
      }
      expect(find.byType(SnackBar), findsNothing);
      for (final a in answers) {
        a.completeError(fb('permission-denied'));
      }
      await tester.pumpAndSettle();
      expect(find.textContaining('de 10,00 \$ : action'), findsOneWidget);
      // Reste tant que l'utilisateur ne l'a pas fermé.
      await tester.pump(const Duration(hours: 1));
      await tester.pumpAndSettle();
      expect(find.textContaining('de 10,00 \$ : action'), findsOneWidget);
      await tester.tap(find.text('Fermer'));
      await tester.pumpAndSettle();
      expect(find.textContaining('de 10,00 \$ : action'), findsNothing);
      expect(find.textContaining('de 20,00 \$ : action'), findsOneWidget);
    });

    testWidgets(
      'un échec qui reste ne bloque pas les confirmations suivantes',
      (tester) async {
        final first = Completer<void>();
        ops.result = () => first.future;
        await openForm(tester);
        await fill(tester);
        await tapKey(tester, 'op-save');
        await tester.pump(const Duration(seconds: 4));
        first.completeError(fb('permission-denied'));
        await tester.pumpAndSettle();
        expect(find.textContaining('de 10,00 \$ : action'), findsOneWidget);

        // Nouvelle saisie : sa confirmation s'affiche tout de suite.
        ops.result = () => Completer<void>().future;
        await tester.tap(find.text('ouvrir'));
        await tester.pumpAndSettle();
        await fill(tester, amount: '20');
        await tapKey(tester, 'op-save');
        await tester.pumpAndSettle();
        expect(
          find.text(
            'Entrée « Vente de spots » de 20,00 \$ ajoutée au livre, datée du '
            '21/12/2026.',
          ),
          findsOneWidget,
        );
        expect(find.byType(SnackBar), findsOneWidget);

        // Une fois la confirmation passée, l'échec non lu revient.
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();
        expect(find.textContaining('de 20,00 \$ ajoutée'), findsNothing);
        expect(find.textContaining('de 10,00 \$ : action'), findsOneWidget);
        await tester.tap(find.text('Fermer'));
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsNothing);
      },
    );

    testWidgets('jamais deux barres d\'échec visibles à la fois', (
      tester,
    ) async {
      final answers = [Completer<void>(), Completer<void>()];
      final pending = [...answers];
      ops.result = () => pending.removeAt(0).future;
      await openForm(tester);
      await fill(tester);
      await tapKey(tester, 'op-save');
      await tester.tap(find.text('ouvrir'));
      await tester.pumpAndSettle();
      await fill(tester, amount: '20');
      await tapKey(tester, 'op-save');
      await tester.pump(const Duration(seconds: 4));
      for (final a in answers) {
        a.completeError(fb('permission-denied'));
      }
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.textContaining(' : action'), findsOneWidget);
    });

    testWidgets('modification : nomme l\'opération d\'avant', (tester) async {
      ops.result = () async => throw const OperationException(
        'Cette opération a été modifiée entre-temps. Rouvrez-la et '
        'recommencez.',
      );
      await openForm(tester, existing: _op());
      await tester.enterText(k('op-title'), 'Autre');
      await tapKey(tester, 'op-save');
      expect(
        find.text(
          'Sortie « Carburant » de 1\u202f250,50 FC : cette opération a été '
          'modifiée entre-temps. Rouvrez-la et recommencez.',
        ),
        findsOneWidget,
      );
    });
  });

  group('photo', () {
    final raw = Uint8List.fromList([1, 2, 3]);
    final small = Uint8List.fromList(
      img.encodeJpg(img.Image(width: 4, height: 4)),
    );

    testWidgets('réduite, avec attente visible, puis enregistrée', (
      tester,
    ) async {
      final done = Completer<Uint8List>();
      Uint8List? received;
      await openForm(
        tester,
        pickImage: () async => raw,
        compress: (b) {
          received = b;
          return done.future;
        },
      );
      await fill(tester);
      await tester.ensureVisible(k('op-photo'));
      await tester.tap(k('op-photo'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Réduction de la photo…'), findsOneWidget);
      // Enregistrer maintenant perdrait la photo : bouton inactif.
      expect(tester.widget<FilledButton>(k('op-save')).onPressed, isNull);
      done.complete(small);
      await tester.pumpAndSettle();
      expect(find.text('Réduction de la photo…'), findsNothing);
      expect(received, raw);
      await tapKey(tester, 'op-save');
      expect(ops.records.single.photo, small);
    });

    testWidgets('choix en cours : Enregistrer et photo inactifs', (
      tester,
    ) async {
      const wait = 'Réduction de la photo…';
      var pick = Completer<Uint8List?>();
      await openForm(
        tester,
        pickImage: () => pick.future,
        compress: (_) async => small,
      );
      await fill(tester);

      void expectBusy(bool busy) {
        expect(find.text(wait), busy ? findsOneWidget : findsNothing);
        for (final onPressed in [
          tester.widget<FilledButton>(k('op-save')).onPressed,
          tester.widget<OutlinedButton>(k('op-photo')).onPressed,
        ]) {
          expect(onPressed, busy ? isNull : isNotNull);
        }
        expect(tester.widget<TextButton>(k('op-cancel')).onPressed, isNotNull);
      }

      Future<void> start() async {
        pick = Completer<Uint8List?>();
        await tester.ensureVisible(k('op-photo'));
        await tester.pump();
        await tester.tap(k('op-photo'));
        await tester.pump();
        expectBusy(true);
        await tester.tap(k('op-save'), warnIfMissed: false);
        await tester.pump();
        expect(ops.records, isEmpty);
      }

      await start();
      pick.complete(null); // annulé
      await tester.pumpAndSettle();
      expectBusy(false);

      await start();
      pick.completeError(StateError('boom'));
      await tester.pumpAndSettle();
      expectBusy(false);
      expect(find.text("Impossible d'ouvrir cette image."), findsOneWidget);

      await start();
      pick.complete(raw);
      await tester.pumpAndSettle();
      expectBusy(false);
      await tapKey(tester, 'op-save');
      expect(ops.records.single.photo, small);
    });

    testWidgets('Annuler reste possible pendant le choix', (tester) async {
      final pick = Completer<Uint8List?>();
      await openForm(tester, pickImage: () => pick.future);
      await tester.ensureVisible(k('op-photo'));
      await tester.tap(k('op-photo'));
      await tester.pump();
      await tester.tap(k('op-cancel'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      pick.complete(raw);
      await tester.pumpAndSettle();
      expect(k('op-save'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('illisible : message, formulaire ouvert, rien d\'écrit', (
      tester,
    ) async {
      await openForm(
        tester,
        pickImage: () async => raw,
        compress: (_) async => throw const ReceiptPhotoException(),
      );
      await fill(tester);
      await tapKey(tester, 'op-photo');
      expect(find.text('Cette image est illisible.'), findsOneWidget);
      expect(k('op-save'), findsOneWidget);
      expect(ops.records, isEmpty);
    });

    testWidgets('réducteur réel : illisible refusée, image acceptée', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await expectLater(
          compressInBackground(raw),
          throwsA(isA<ReceiptPhotoException>()),
        );
        final png = Uint8List.fromList(
          img.encodePng(img.Image(width: 30, height: 20)),
        );
        final out = await compressInBackground(png);
        expect(img.decodeJpg(out)!.width, 30);
      });
    });

    testWidgets('choix annulé, sélecteur en erreur, photo retirée', (
      tester,
    ) async {
      final answers = <Future<Uint8List?> Function()>[
        () async => null,
        () async => throw StateError('boom'),
        () async => raw,
      ];
      await openForm(
        tester,
        pickImage: () => answers.removeAt(0)(),
        compress: (_) async => small,
      );
      await fill(tester);
      await tapKey(tester, 'op-photo');
      expect(k('op-photo-remove'), findsNothing);
      await tapKey(tester, 'op-photo');
      expect(find.text("Impossible d'ouvrir cette image."), findsOneWidget);
      await tapKey(tester, 'op-photo');
      expect(find.text("Impossible d'ouvrir cette image."), findsNothing);
      await tapKey(tester, 'op-photo-remove');
      await tapKey(tester, 'op-save');
      expect(ops.records.single.photo, isNull);
    });

    testWidgets('fermer pendant la réduction ne plante pas', (tester) async {
      final done = Completer<Uint8List>();
      await openForm(
        tester,
        pickImage: () async => raw,
        compress: (_) => done.future,
      );
      await tester.ensureVisible(k('op-photo'));
      await tester.tap(k('op-photo'));
      await tester.pump();
      await tester.pump();
      await tester.tap(k('op-cancel'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      done.complete(small);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(ops.records, isEmpty);
    });
  });

  group('modification', () {
    testWidgets('pré-remplie ; date, taux et auteur gardés', (tester) async {
      final before = _op(photo: true);
      await openForm(tester, existing: before, kind: OpKind.sortie);
      expect(find.text('Modifier la sortie'), findsOneWidget);
      String text(String key) => tester
          .widget<TextFormField>(
            find.descendant(
              of: k(key),
              matching: find.byType(TextFormField),
              matchRoot: true,
            ),
          )
          .controller!
          .text;
      expect(text('op-title'), 'Carburant');
      expect(text('op-amount'), '1250,50');
      expect(text('op-note'), 'groupe électrogène');
      expect(find.text('Transport & Logistique'), findsOneWidget);
      expect(find.text('03/12/2026'), findsOneWidget);
      expect(
        find.text("Taux de l'opération : 1 USD = 2\u202f700 FC"),
        findsOneWidget,
      );
      expect(find.text('Remplacer la photo'), findsOneWidget);

      await tester.enterText(k('op-amount'), '1300');
      await tapKey(tester, 'op-save');
      expect(ops.records, isEmpty);
      final e = ops.edits.single;
      expect(identical(e.before, before), isTrue);
      expect(e.after.toMap(), {...before.toMap(), 'amountCents': 130000});
      expect(e.after.id, 'o1');
      expect(e.after.bookId, 'b1');
      expect(e.photo, isNull);
    });

    testWidgets('le lien avec un paiement est gardé', (tester) async {
      await openForm(tester, existing: _op(paymentId: 'p1'));
      await tapKey(tester, 'op-save');
      expect(ops.edits.single.after.paymentId, 'p1');
    });

    testWidgets('même jour rechoisi : date inchangée ; autre jour pris', (
      tester,
    ) async {
      nextDates = [DateTime(2026, 12, 3), DateTime(2026, 12, 4)];
      await openForm(tester, existing: _op());
      await tapKey(tester, 'op-date');
      await tapKey(tester, 'op-save');
      expect(ops.edits.single.after.date, DateTime.utc(2026, 12, 3));

      await tester.tap(find.text('ouvrir'));
      await tester.pumpAndSettle();
      await tapKey(tester, 'op-date');
      await tapKey(tester, 'op-save');
      expect(ops.edits.last.after.date, DateTime.utc(2026, 12, 4));
    });
  });

  testWidgets('sélecteur par défaut : borné à demain', (tester) async {
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showOperationForm(
                context,
                kind: OpKind.entree,
                book: _book,
                me: _me,
                workspaceId: _ws,
                operations: ops,
                rateX100: 284550,
                now: () => _today,
              ),
              child: const Text('ouvrir'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('ouvrir'));
    await tester.pumpAndSettle();
    await tapKey(tester, 'op-date');
    final dialog = tester.widget<DatePickerDialog>(
      find.byType(DatePickerDialog),
    );
    expect(dialog.initialDate, DateTime(2026, 12, 21));
    expect(dialog.lastDate, DateTime(2026, 12, 22));
  });

  testWidgets('pas de débordement ; bouton visible clavier ouvert', (
    tester,
  ) async {
    for (final (size, keyboard) in const [
      (Size(360, 640), 0.0),
      (Size(360, 640), 280.0),
      (Size(1200, 800), 0.0),
    ]) {
      await openForm(tester, size: size, scale: 1.5, keyboard: keyboard);
      await tester.tap(k('op-save'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final r = tester.getRect(k('op-save'));
      expect(r.bottom, lessThanOrEqualTo(size.height - keyboard));
      expect(r.height, greaterThanOrEqualTo(48));
      // La première erreur est ramenée à l'écran.
      expect(find.text('Saisissez le titre.').hitTestable(), findsOneWidget);
      for (final key in ['op-currency-usd', 'op-date', 'op-photo']) {
        expect(tester.getSize(k(key)).height, greaterThanOrEqualTo(48));
      }
      await tester.tap(k('op-cancel'));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('saisie en cours : Retour demande avant de l\'effacer', (
    tester,
  ) async {
    await openForm(tester);
    await tester.enterText(find.byKey(const Key('op-title')), 'Loyer');
    await tester.pump();
    {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('discard-keep')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('op-title')), findsOneWidget);
    }
  });
}
