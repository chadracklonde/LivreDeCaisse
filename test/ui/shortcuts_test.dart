import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/app_lock.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/directory_repository.dart';
import 'package:livre_de_caisse/data/document_repository.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/team_repository.dart';
import 'package:livre_de_caisse/data/workspace_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/client.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/link_state.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/book_page.dart';
import 'package:livre_de_caisse/ui/document_form.dart';
import 'package:livre_de_caisse/ui/home_shell.dart';
import 'package:livre_de_caisse/ui/lock_gate.dart';
import 'package:livre_de_caisse/ui/operation_form.dart';
import 'package:livre_de_caisse/ui/shortcuts.dart';

import '../helpers/fake_biometrics.dart';
import '../helpers/fake_reminders.dart';
import '../helpers/flaky_prefs.dart';

const _pin = '482913';

final _computers = TargetPlatformVariant({
  TargetPlatform.windows,
  TargetPlatform.macOS,
});
final _phone = TargetPlatformVariant.only(TargetPlatform.android);

/// Un intérimaire l'est les 27 et 28 décembre 2026.
Member _member(Role role) => Member(
  uid: 'awa',
  displayName: 'Awa',
  email: 'awa@radio.cd',
  role: role,
  interimFrom: role == Role.caissierInterim ? DateTime(2026, 12, 27) : null,
  interimUntil: role == Role.caissierInterim ? DateTime(2026, 12, 29) : null,
  bookIds: const ['b1'],
);

Book _book() => Book(
  id: 'b1',
  name: 'Caisse b1',
  type: BookType.caisseBanque,
  color: 0xFF1565C0,
  archived: false,
  openingUsdCents: 0,
  openingCdfCents: 0,
  balanceUsdCents: 0,
  balanceCdfCents: 0,
  createdAt: DateTime.utc(2026, 1, 1),
);

class _Ops extends OperationRepository {
  _Ops(super.db, super.audit);

  final records = <OpKind>[];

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
    records.add(kind);
    return 'x';
  }
}

class _Docs extends DocumentRepository {
  _Docs(super.db, super.audit, super.directory);

  int creates = 0;

  @override
  Future<String> create(
    String ws,
    Member by,
    Document draft, {
    void Function()? onSent,
    void Function(String id)? onCreated,
  }) {
    creates++;
    return Completer<String>().future;
  }
}

/// `Ctrl` + [key], ou `⌘` + [key] sur un Mac. Vrai si l'application l'a pris :
/// le navigateur, sinon, ferait ce que lui-même en fait.
Future<bool> _press(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool settle = true,
}) async {
  final modifier = defaultTargetPlatform == TargetPlatform.macOS
      ? LogicalKeyboardKey.metaLeft
      : LogicalKeyboardKey.controlLeft;
  await tester.sendKeyDownEvent(modifier);
  final taken = await tester.sendKeyDownEvent(key);
  await tester.sendKeyUpEvent(key);
  await tester.sendKeyUpEvent(modifier);
  if (settle) await tester.pumpAndSettle();
  return taken;
}

Future<void> _escape(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await tester.pumpAndSettle();
}

const _n = LogicalKeyboardKey.keyN, _s = LogicalKeyboardKey.keyS;

Finder k(String key) => find.byKey(Key(key));

Finder _field(String key) =>
    find.descendant(of: k(key), matching: find.byType(EditableText));

void main() {
  /// Assez large pour la barre latérale, pas pour l'aperçu PDF à côté.
  void screen(WidgetTester tester) {
    tester.view.physicalSize = const Size(850, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  group('« N » dans la coquille', () {
    late FakeFirebaseFirestore db;
    late CashServices cash;
    late AppLock lock;
    late DateTime now;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      db = FakeFirebaseFirestore();
      cash = CashServices.fromFirestore(db);
      now = DateTime(2026, 12, 28, 10);
      final prefs = FlakyPrefs();
      lock = AppLock(
        prefs: () async => prefs,
        now: () => now,
        rounds: 2,
        compute: <M, R>(FutureOr<R> Function(M) work, M message) async =>
            await work(message),
      );
      await db.doc('workspaces/w1/rates/r').set({
        'at': DateTime.utc(2026, 12, 20),
        'rateX100': 280000,
        'setByUid': 'dir',
        'setByName': 'Dir',
        'note': '',
        'lastAuditId': 'a',
      });
    });

    Future<void> pumpShell(
      WidgetTester tester, {
      Role role = Role.directeur,
    }) async {
      screen(tester);
      await db
          .doc('workspaces/w1/books/b1')
          .set(_book().toCreateMap(lastAuditId: 'a'));
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      await tester.pumpWidget(
        LivreDeCaisseApp(
          guard: (child) => LockGate(
            uid: 'awa',
            justSignedIn: true,
            lock: lock,
            biometrics: FakeBiometrics()..isAvailable = false,
            onForgotten: (_) async {},
            now: () => now,
            child: child,
          ),
          home: HomeShell(
            me: _member(role),
            workspaceId: 'w1',
            onSignOut: () {},
            organizations: OrganizationRepository(db),
            team: TeamRepository(db),
            cash: cash,
            workspaces: WorkspaceRepository(db),
            lock: lock,
            reminders: noReminders(cash),
            link: () => Stream.value(LinkState.online),
            pendingWrites: () => Stream.value(0),
            waitForPendingWrites: () async {},
            now: () => now,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> go(WidgetTester tester, String label) async {
      await tester.tap(
        find.descendant(
          of: find.byType(NavigationRail),
          matching: find.text(label),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> openBook(WidgetTester tester) async {
      await tester.dragUntilVisible(
        k('book-b1'),
        find.byType(ListView).first,
        const Offset(0, -100),
      );
      await tester.pumpAndSettle();
      await tester.tapAt(
        tester.getTopLeft(k('book-b1')) + const Offset(80, 40),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BookPage), findsOneWidget);
    }

    testWidgets('Documents : une facture neuve, une seule', (tester) async {
      await pumpShell(tester);
      await go(tester, 'Documents');
      await _press(tester, _n, settle: false);
      await _press(tester, _n);
      expect(find.byType(DocumentFormPage), findsOneWidget);
      expect(find.text('Nouvelle facture'), findsOneWidget);
    }, variant: _computers);

    testWidgets('marche encore après une page fermée et un champ quitté', (
      tester,
    ) async {
      await pumpShell(tester);
      await go(tester, 'Documents');
      await _press(tester, _n);
      await _escape(tester);
      expect(find.byType(DocumentFormPage), findsNothing);
      await _press(tester, _n);
      expect(find.byType(DocumentFormPage), findsOneWidget);
      await _escape(tester);
      await go(tester, 'Accueil');
      await openBook(tester);
      await tester.tap(k('op-search'));
      await tester.pumpAndSettle();
      final field = tester.widget<EditableText>(_field('op-search')).focusNode;
      expect(field.hasPrimaryFocus, isTrue);
      field.unfocus();
      await tester.pumpAndSettle();
      expect(field.hasFocus, isFalse);
      await _press(tester, _n);
      expect(find.text('Nouvelle entrée'), findsOneWidget);
    }, variant: _computers);

    testWidgets('ailleurs : rien', (tester) async {
      await pumpShell(tester);
      await _press(tester, _n);
      for (final tab in ['Équipe', 'Journal', 'Documents', 'Accueil']) {
        await go(tester, tab);
        if (tab != 'Documents') await _press(tester, _n);
        expect(find.byType(DocumentFormPage), findsNothing, reason: tab);
        expect(k('op-save'), findsNothing, reason: tab);
      }
    }, variant: _computers);

    testWidgets('dans un livre : une entrée neuve, une seule', (tester) async {
      await pumpShell(tester);
      await openBook(tester);
      await _press(tester, _n, settle: false);
      await _press(tester, _n);
      expect(find.text('Nouvelle entrée'), findsOneWidget);
      // Le formulaire est ouvert par-dessus : pas de second.
      await _press(tester, _n);
      expect(find.text('Nouvelle entrée'), findsOneWidget);
    }, variant: _computers);

    testWidgets('pendant une recherche dans le livre aussi', (tester) async {
      await pumpShell(tester);
      await openBook(tester);
      await tester.tap(k('op-search'));
      await tester.pumpAndSettle();
      await _press(tester, _n);
      expect(find.text('Nouvelle entrée'), findsOneWidget);
    }, variant: _computers);

    testWidgets('fenêtre par-dessus : rien', (tester) async {
      await pumpShell(tester);
      await go(tester, 'Documents');
      await tester.tap(k('new-document'));
      await tester.pumpAndSettle();
      expect(k('new-invoice'), findsOneWidget);
      await _press(tester, _n);
      expect(find.byType(DocumentFormPage), findsNothing);
    }, variant: _computers);

    testWidgets('livre fermé : rien', (tester) async {
      await pumpShell(tester);
      await openBook(tester);
      await db.doc('workspaces/w1/books/b1').update({'archived': true});
      await tester.pumpAndSettle();
      expect(k('add-in'), findsNothing);
      await _press(tester, _n);
      expect(find.text('Nouvelle entrée'), findsNothing);
    }, variant: _computers);

    testWidgets('sans taux, le bouton manque : rien', (tester) async {
      await db.doc('workspaces/w1/rates/r').delete();
      await pumpShell(tester);
      await openBook(tester);
      expect(k('add-in'), findsNothing);
      await _press(tester, _n);
      expect(find.text('Nouvelle entrée'), findsNothing);
    }, variant: _computers);

    testWidgets("intérim fini pendant l'affichage : rien", (tester) async {
      await pumpShell(tester, role: Role.caissierInterim);
      await openBook(tester);
      await _press(tester, _n);
      expect(find.text('Nouvelle entrée'), findsOneWidget);
      await _escape(tester);
      expect(find.text('Nouvelle entrée'), findsNothing);
      expect(find.byType(BookPage), findsOneWidget);
      now = DateTime(2026, 12, 30);
      await _press(tester, _n);
      expect(find.text('Nouvelle entrée'), findsNothing);
      expect(k('add-in'), findsNothing);
    }, variant: _computers);

    testWidgets('verrou tombé : rien ; ouvert : de nouveau', (tester) async {
      await lock.enable('awa', _pin);
      await pumpShell(tester);
      await openBook(tester);
      // Même quand le focus était dans un champ.
      await tester.tap(k('op-search'));
      await tester.pumpAndSettle();
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      await tester.pump();
      now = now.add(const Duration(minutes: 5));
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      await tester.pumpAndSettle();
      expect(k('lock-screen'), findsOneWidget);
      await _press(tester, _n);
      expect(find.text('Nouvelle entrée', skipOffstage: false), findsNothing);
      await tester.enterText(k('lock-pin'), _pin);
      await tester.tap(k('lock-open'));
      await tester.pumpAndSettle();
      expect(k('lock-screen'), findsNothing);
      await _press(tester, _n);
      expect(find.text('Nouvelle entrée'), findsOneWidget);
    }, variant: _computers);

    testWidgets('info-bulle des boutons', (tester) async {
      final hint = defaultTargetPlatform == TargetPlatform.macOS
          ? '⌘N'
          : 'Ctrl N';
      await pumpShell(tester);
      await go(tester, 'Documents');
      expect(find.byTooltip('Nouveau document (facture : $hint)'), findsOne);
      await go(tester, 'Accueil');
      await openBook(tester);
      expect(
        find.descendant(of: find.byTooltip(hint), matching: k('add-in')),
        findsOneWidget,
      );
    }, variant: _computers);

    testWidgets('téléphone : rien ne change', (tester) async {
      await pumpShell(tester);
      await go(tester, 'Documents');
      expect(find.byTooltip('Nouveau document'), findsOneWidget);
      await _press(tester, _n);
      expect(find.byType(DocumentFormPage), findsNothing);
      expect(find.byType(CallbackShortcuts), findsNothing);
    }, variant: _phone);
  });

  group("formulaire d'opération", () {
    late _Ops ops;
    Completer<Uint8List?>? photo;

    Future<void> open(WidgetTester tester) async {
      screen(tester);
      final db = FakeFirebaseFirestore();
      ops = _Ops(db, AuditLog(db));
      photo = null;
      await tester.pumpWidget(
        LivreDeCaisseApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showOperationForm(
                  context,
                  kind: OpKind.entree,
                  book: _book(),
                  me: _member(Role.directeur),
                  workspaceId: 'w1',
                  operations: ops,
                  rateX100: 280000,
                  pickImage: () => (photo = Completer<Uint8List?>()).future,
                ),
                child: const Text('ouvrir'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('ouvrir'));
      await tester.pumpAndSettle();
      expect(k('op-save'), findsOneWidget);
    }

    Future<void> fill(WidgetTester tester) async {
      await tester.enterText(k('op-title'), 'Vente de spots');
      await tester.enterText(k('op-amount'), '10');
      await tester.tap(k('op-category'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ventes & Recettes').last);
      await tester.pumpAndSettle();
    }

    testWidgets('« S » enregistre, une seule fois', (tester) async {
      await open(tester);
      await fill(tester);
      await _press(tester, _s, settle: false);
      await _press(tester, _s);
      expect(ops.records, [OpKind.entree]);
      expect(k('op-save'), findsNothing);
      expect(find.text('ouvrir'), findsOneWidget);
    }, variant: _computers);

    testWidgets(
      '« S » gardé enfoncé après la fermeture : jamais au navigateur',
      (tester) async {
        await open(tester);
        await fill(tester);
        final modifier = defaultTargetPlatform == TargetPlatform.macOS
            ? LogicalKeyboardKey.metaLeft
            : LogicalKeyboardKey.controlLeft;
        await tester.sendKeyDownEvent(modifier);
        expect(await tester.sendKeyDownEvent(_s), isTrue);
        expect(await tester.sendKeyRepeatEvent(_s), isTrue);
        await tester.pumpAndSettle();
        expect(k('op-save'), findsNothing);
        expect(await tester.sendKeyRepeatEvent(_s), isTrue);
        expect(ops.records, hasLength(1));
        await tester.sendKeyUpEvent(_s);
        // Un nouvel appui sur la page n'est plus à l'application.
        expect(await tester.sendKeyDownEvent(_s), isFalse);
        expect(await tester.sendKeyRepeatEvent(_s), isFalse);
        await tester.sendKeyUpEvent(_s);
        await tester.sendKeyUpEvent(modifier);
      },
      variant: _computers,
    );

    testWidgets('« S » montre ce qui manque, comme le bouton', (tester) async {
      await open(tester);
      expect(await _press(tester, _s), isTrue);
      expect(find.text('Saisissez le titre.'), findsOneWidget);
      expect(ops.records, isEmpty);
    }, variant: _computers);

    testWidgets('bouton inactif : « S » ne fait rien', (tester) async {
      await open(tester);
      await fill(tester);
      await tester.ensureVisible(k('op-photo'));
      await tester.tap(k('op-photo'));
      await tester.pump();
      expect(tester.widget<FilledButton>(k('op-save')).onPressed, isNull);
      expect(await _press(tester, _s, settle: false), isTrue);
      await tester.pump(const Duration(seconds: 1));
      expect(ops.records, isEmpty);
      expect(k('op-save'), findsOneWidget);
      photo!.complete(null);
      await tester.pumpAndSettle();
    }, variant: _computers);

    testWidgets('Échap : ferme sans question si rien n\'a changé', (
      tester,
    ) async {
      await open(tester);
      await _escape(tester);
      expect(k('op-save'), findsNothing);
      expect(k('discard-confirm'), findsNothing);
    }, variant: _computers);

    testWidgets('Échap et Retour : la même question après une saisie', (
      tester,
    ) async {
      await open(tester);
      await tester.enterText(k('op-title'), 'Vente');
      await tester.pump();
      for (final leave in [
        () => _escape(tester),
        () async {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        },
      ]) {
        await leave();
        expect(k('discard-confirm'), findsOneWidget);
        // « S » ne passe pas sous la question.
        await _press(tester, _s);
        expect(find.text('Saisissez le montant.'), findsNothing);
        await tester.tap(k('discard-keep'));
        await tester.pumpAndSettle();
        expect(find.text('Vente'), findsOneWidget);
      }
      await _escape(tester);
      await tester.tap(k('discard-confirm'));
      await tester.pumpAndSettle();
      expect(k('op-save'), findsNothing);
      expect(ops.records, isEmpty);
    }, variant: _computers);

    testWidgets('téléphone : Retour demande avant d\'effacer la saisie', (
      tester,
    ) async {
      await open(tester);
      await tester.enterText(k('op-title'), 'Vente');
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(k('discard-confirm'));
      await tester.pumpAndSettle();
      expect(k('op-save'), findsNothing);
    }, variant: _phone);
  });

  group('formulaire de document', () {
    late _Docs docs;

    Future<void> open(WidgetTester tester, {String? client}) async {
      screen(tester);
      final db = FakeFirebaseFirestore();
      if (client != null) {
        await DirectoryRepository(db)
            .saveClient('w1', Client(id: '', name: client));
      }
      final directory = DirectoryRepository(db);
      docs = _Docs(db, AuditLog(db), directory);
      await tester.pumpWidget(
        LivreDeCaisseApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDocumentForm(
                context,
                type: DocType.invoice,
                me: _member(Role.directeur),
                workspaceId: 'w1',
                documents: docs,
                directory: directory,
                organizations: OrganizationRepository(db),
                previewBuilder: (_, _) => const Text('APERCU'),
                now: () => DateTime(2026, 12, 28, 12),
              ),
              child: const Text('ouvrir'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('ouvrir'));
      await tester.pumpAndSettle();
      expect(k('doc-save'), findsOneWidget);
    }

    testWidgets('« S » : rien tant que le bouton est inactif, puis un seul '
        'enregistrement', (tester) async {
      await open(tester);
      expect(tester.widget<FilledButton>(k('doc-save')).onPressed, isNull);
      expect(await _press(tester, _s), isTrue);
      expect(docs.creates, 0);
      await tester.enterText(_field('doc-client'), 'Étoile ONG');
      await tester.enterText(_field('doc-number'), '0001/DR-RTC-MALI/2026');
      await tester.enterText(_field('line-qty-0'), '2');
      await tester.enterText(_field('line-designation-0'), 'Câble');
      await tester.enterText(_field('line-price-0'), '10');
      await tester.pump();
      expect(tester.widget<FilledButton>(k('doc-save')).onPressed, isNotNull);
      await _press(tester, _s, settle: false);
      await _press(tester, _s, settle: false);
      await tester.pump();
      expect(docs.creates, 1);
      // Pendant l'envoi, Échap ne ferme pas.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(DocumentFormPage), findsOneWidget);
    }, variant: _computers);

    testWidgets("Échap : la liste des clients d'abord, la question ensuite", (
      tester,
    ) async {
      await open(tester, client: 'Étoile ONG');
      await tester.tap(_field('doc-client'));
      await tester.enterText(_field('doc-client'), 'Étoi');
      await tester.pumpAndSettle();
      expect(k('typeahead-option-0'), findsOneWidget);
      await _escape(tester);
      expect(k('typeahead-option-0'), findsNothing);
      expect(k('discard-confirm'), findsNothing);
      expect(find.text('Étoi'), findsWidgets);
      await _escape(tester);
      expect(k('discard-confirm'), findsOneWidget);
    }, variant: _computers);

    testWidgets('Échap : la question de Retour si la saisie a changé', (
      tester,
    ) async {
      await open(tester);
      await tester.enterText(_field('doc-client'), 'Étoile');
      await tester.pump();
      await _escape(tester);
      expect(k('discard-confirm'), findsOneWidget);
      await tester.tap(k('discard-keep'));
      await tester.pumpAndSettle();
      expect(find.byType(DocumentFormPage), findsOneWidget);
      await _escape(tester);
      await tester.tap(k('discard-confirm'));
      await tester.pumpAndSettle();
      expect(find.byType(DocumentFormPage), findsNothing);
    }, variant: _computers);
  });

  group('AppShortcuts', () {
    Future<(List<String>, bool, bool)> pressBoth(
      WidgetTester tester, {
      required bool isWeb,
    }) async {
      final done = <String>[];
      await tester.pumpWidget(
        LivreDeCaisseApp(
          home: AppShortcuts(
            isWeb: isWeb,
            onNew: () => done.add('N'),
            onSave: () => done.add('S'),
            child: const SizedBox(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final n = await _press(tester, _n), s = await _press(tester, _s);
      return (done, n, s);
    }

    testWidgets('sur le web, « N » reste au navigateur, pas « S »', (
      tester,
    ) async {
      final (done, n, s) = await pressBoth(tester, isWeb: true);
      expect(done, ['S']);
      expect((n, s), (false, true));
    }, variant: _computers);

    testWidgets('application installée : les deux', (tester) async {
      final (done, n, s) = await pressBoth(tester, isWeb: false);
      expect(done, ['N', 'S']);
      expect((n, s), (true, true));
    }, variant: _computers);

    testWidgets('« N » gardé enfoncé : une seule fois', (tester) async {
      final done = <String>[];
      await tester.pumpWidget(
        LivreDeCaisseApp(
          home: AppShortcuts(
            onNew: () => done.add('N'),
            child: const SizedBox(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final modifier = defaultTargetPlatform == TargetPlatform.macOS
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.controlLeft;
      await tester.sendKeyDownEvent(modifier);
      await tester.sendKeyDownEvent(_n);
      await tester.sendKeyRepeatEvent(_n);
      await tester.sendKeyRepeatEvent(_n);
      await tester.sendKeyUpEvent(_n);
      await tester.sendKeyUpEvent(modifier);
      expect(done, ['N']);
    }, variant: _computers);

    testWidgets(
      'libellés',
      (tester) async {
        final mac = defaultTargetPlatform == TargetPlatform.macOS;
        final phone = defaultTargetPlatform == TargetPlatform.android;
        expect(shortcutHint('N'), phone ? null : (mac ? '⌘N' : 'Ctrl N'));
        expect(shortcutHint('S'), phone ? null : (mac ? '⌘S' : 'Ctrl S'));
        expect(shortcutHint('N', isWeb: true), isNull);
        expect(
          shortcutHint('S', isWeb: true),
          phone ? null : (mac ? '⌘S' : 'Ctrl S'),
        );
      },
      variant: TargetPlatformVariant({
        TargetPlatform.windows,
        TargetPlatform.macOS,
        TargetPlatform.android,
      }),
    );
  });
}
