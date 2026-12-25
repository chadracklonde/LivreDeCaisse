import 'dart:async';
import 'dart:io';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/directory_repository.dart';
import 'package:livre_de_caisse/data/document_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/domain/doc_settings.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/doc_settings_sheet.dart';
import 'package:livre_de_caisse/ui/numbering_sheet.dart';

import '../helpers/whole_text.dart';

const _ws = 'w1';

Member _m(String uid, Role role, {MemberStatus? status}) => Member(
  uid: uid,
  displayName: 'Nom $uid',
  email: '$uid@radio.cd',
  role: role,
  status: status ?? MemberStatus.active,
);

final _noon = DateTime(2026, 12, 22, 12);

/// Flux de numéros imposés par le test.
class _Dir extends DirectoryRepository {
  _Dir(super.db);

  int seedReads = 0, settingsReads = 0;
  final Map<DocType, Stream<Loaded<String?>>> seeds = {};
  Stream<Loaded<DocSettings?>>? settings;
  Future<void> Function()? failSave;

  @override
  Stream<Loaded<String?>> watchSeedLoaded(String ws, DocType t) {
    seedReads++;
    return seeds[t] ?? super.watchSeedLoaded(ws, t);
  }

  @override
  Stream<Loaded<String?>> watchReceiptSeedLoaded(String ws) {
    seedReads++;
    return super.watchReceiptSeedLoaded(ws);
  }

  @override
  Stream<Loaded<DocSettings?>> watchSettingsLoaded(String ws) {
    settingsReads++;
    return settings ?? super.watchSettingsLoaded(ws);
  }

  @override
  Future<void> saveSettings(String ws, DocSettings s) =>
      failSave != null ? failSave!() : super.saveSettings(ws, s);

  @override
  Future<void> setSeed(String ws, DocType t, String n, Member by) =>
      failSave != null ? failSave!() : super.setSeed(ws, t, n, by);
}

void main() {
  late FakeFirebaseFirestore db;
  late _Dir dir;

  setUp(() {
    db = FakeFirebaseFirestore();
    dir = _Dir(db);
  });

  Future<void> pumpApp(
    WidgetTester tester,
    Widget Function(BuildContext) sheet, {
    Size size = const Size(400, 800),
    double scale = 1,
    bool settle = true,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: Scaffold(body: sheet(context)),
          ),
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump();
    }
  }

  Widget numbering(Member me) => NumberingSheet(
    me: me,
    workspaceId: _ws,
    directory: dir,
    now: () => _noon,
  );

  String status(WidgetTester t, DocType type) =>
      (t.widget(find.byKey(Key('seed-status-${type.code}'))) as Text).data!;

  group('NumberingSheet', () {
    testWidgets('affiche le numéro de départ de chaque type', (tester) async {
      await db.doc('workspaces/$_ws/numbering/invoice').set({
        'lastNumber': '145/DR-RTCMALI/2026',
        'setByUid': 'dir',
        'setAt': 1,
      });
      await pumpApp(tester, (_) => numbering(_m('dir', Role.directeur)));
      expect(
        status(tester, DocType.invoice),
        'Numéro de départ actuel : 145/DR-RTCMALI/2026',
      );
      expect(
        status(tester, DocType.proforma),
        'Aucun numéro de départ enregistré.',
      );
      expect(find.text('Factures pro forma'), findsOneWidget);
      expect(find.text('Devis'), findsOneWidget);
    });

    testWidgets('pro forma et devis : exemple au format de la radio', (
      tester,
    ) async {
      await pumpApp(tester, (_) => numbering(_m('dir', Role.directeur)));
      for (final series in ['proforma', 'quote']) {
        final field = tester.widget<TextField>(find.byKey(Key('seed-$series')));
        expect(field.decoration!.hintText, '0145/DR-RTC-MALI/2026');
      }
      await tester.enterText(find.byKey(const Key('seed-proforma')), 'sans');
      await tester.ensureVisible(find.byKey(const Key('numbering-save')));
      await tester.tap(find.byKey(const Key('numbering-save')));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('par exemple 0145/DR-RTC-MALI/2026.'),
        findsOneWidget,
      );
    });

    test('l\'ancien format n\'est plus écrit nulle part dans lib/', () {
      final old = [
        for (final f in Directory('lib').listSync(recursive: true))
          if (f is File &&
              f.path.endsWith('.dart') &&
              f.readAsStringSync().contains('RTCMALI'))
            f.path,
      ];
      expect(old, isEmpty);
    });

    testWidgets('en cours de lecture : ni « aucun » ni numéro', (tester) async {
      final never = StreamController<Loaded<String?>>();
      addTearDown(never.close);
      dir.seeds[DocType.invoice] = never.stream;
      await pumpApp(tester, (_) => numbering(_m('dir', Role.directeur)));
      expect(status(tester, DocType.invoice), 'Lecture en cours…');
      expect(find.text('Aucun numéro de départ enregistré.'), findsNWidgets(3));
    });

    testWidgets('absent du cache : « pas encore reçu », jamais « aucun »', (
      tester,
    ) async {
      dir.seeds[DocType.quote] = Stream.value(
        const Loaded<String?>(null, fromCache: true),
      );
      await pumpApp(tester, (_) => numbering(_m('dir', Role.directeur)));
      expect(
        status(tester, DocType.quote),
        'Pas encore reçu. En attente du réseau…',
      );
    });

    testWidgets('lecture refusée ou illisible : jamais « aucun »', (
      tester,
    ) async {
      dir.seeds[DocType.invoice] = Stream.value(
        const Loaded<String?>(null, incomplete: true),
      );
      dir.seeds[DocType.quote] = Stream<Loaded<String?>>.error(StateError('x'));
      await pumpApp(tester, (_) => numbering(_m('dir', Role.directeur)));
      expect(
        status(tester, DocType.invoice),
        'Numéro de départ illisible pour le moment.',
      );
      expect(
        status(tester, DocType.quote),
        'Numéro de départ illisible pour le moment.',
      );
    });

    testWidgets('numéro du cache : valeur et avis hors ligne', (tester) async {
      dir.seeds[DocType.invoice] = Stream.value(
        const Loaded<String?>('12/X/2026', fromCache: true),
      );
      await pumpApp(tester, (_) => numbering(_m('dir', Role.directeur)));
      expect(status(tester, DocType.invoice), contains('12/X/2026'));
      expect(find.textContaining('Hors ligne'), findsOneWidget);
    });

    testWidgets('0145/DR-RTC-MALI/2026 fait proposer 0146/DR-RTC-MALI/2026', (
      tester,
    ) async {
      final docs = DocumentRepository(db, AuditLog(db), dir, now: () => _noon);
      await pumpApp(
        tester,
        (context) => ElevatedButton(
          key: const Key('open'),
          onPressed: () => showNumberingSheet(
            context,
            me: _m('dir', Role.directeur),
            workspaceId: _ws,
            directory: dir,
            now: () => _noon,
          ),
          child: const Text('Ouvrir'),
        ),
      );
      await tester.tap(find.byKey(const Key('open')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('seed-invoice')),
        '  0145/DR-RTC-MALI/2026 ',
      );
      await tester.ensureVisible(find.byKey(const Key('numbering-save')));
      await tester.tap(find.byKey(const Key('numbering-save')));
      await tester.pumpAndSettle();
      // La feuille est fermée dès la validation.
      expect(find.byType(NumberingSheet), findsNothing);
      final raw = (await db.doc('workspaces/$_ws/numbering/invoice').get())
          .data()!;
      expect(raw['lastNumber'], '0145/DR-RTC-MALI/2026');
      // Les deux autres types n'ont rien reçu.
      expect(
        (await db.doc('workspaces/$_ws/numbering/quote').get()).exists,
        isFalse,
      );
      final next = await tester.runAsync(
        () => docs.suggestNumber(
          _ws,
          DocType.invoice,
          _noon.millisecondsSinceEpoch,
        ),
      );
      expect(next, '0146/DR-RTC-MALI/2026');
    });

    testWidgets('reçus : champ vide, aide, aperçu en direct, enregistré', (
      tester,
    ) async {
      final field = find.byKey(const Key('seed-receipt'));
      final next = find.byKey(const Key('seed-next-receipt'));
      await pumpApp(
        tester,
        (_) => numbering(_m('dir', Role.directeur)),
        scale: 1.6,
      );
      expect(find.text('Reçus'), findsOneWidget);
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      expect(find.text('Dernier numéro de reçu utilisé'), findsOneWidget);
      expect(
        find.text('Le prochain reçu prendra le numéro suivant.'),
        findsOneWidget,
      );
      expect(next, findsNothing);
      Future<void> type(String text) async {
        await tester.enterText(field, text);
        await tester.pump();
        expect(tester.takeException(), isNull);
      }

      await type(' 0150/DR-RTC-MALI/2026');
      expect(
        tester.widget<Text>(next).data,
        'Prochain : 0151/DR-RTC-MALI/2026',
      );
      await type('0150/DR-RTC-MALI/2025');
      expect(
        tester.widget<Text>(next).data,
        'Prochain : 0001/DR-RTC-MALI/2026',
      );
      // Hors du modèle, il sera refusé : pas d'aperçu.
      await type('0150/DR/RTC-MALI/2026');
      expect(next, findsNothing);
      // Sans chiffre, ou suite démesurée : pas d'aperçu, pas de plantage.
      await type('DR');
      expect(next, findsNothing);
      await type('1/${'9' * 40}');
      await type(' 0150/DR-RTC-MALI/2026');
      await tester.ensureVisible(find.byKey(const Key('numbering-save')));
      await tester.tap(find.byKey(const Key('numbering-save')));
      await tester.pumpAndSettle();
      final all = await db.collection('workspaces/$_ws/numbering').get();
      expect(all.docs.single.id, 'receipt');
      expect(all.docs.single.data()['lastNumber'], '0150/DR-RTC-MALI/2026');
    });

    testWidgets('un numéro sans chiffre ou trop long est refusé sur place', (
      tester,
    ) async {
      await pumpApp(tester, (_) => numbering(_m('dir', Role.directeur)));
      await tester.enterText(find.byKey(const Key('seed-proforma')), 'DEVIS');
      await tester.enterText(
        find.byKey(const Key('seed-quote')),
        '1${'x' * 60}',
      );
      await tester.ensureVisible(find.byKey(const Key('numbering-save')));
      await tester.tap(find.byKey(const Key('numbering-save')));
      await tester.pumpAndSettle();
      expect(find.textContaining('au moins un chiffre'), findsOneWidget);
      expect(find.textContaining('60 caractères'), findsOneWidget);
      expect(find.byType(NumberingSheet), findsOneWidget);
      expect((await db.collection('workspaces/$_ws/numbering').get()).size, 0);
    });

    testWidgets('factures et reçus au modèle, pro forma et devis libres', (
      tester,
    ) async {
      const model =
          'Le numéro doit suivre le modèle 0146/DR-RTC-MALI/2026 : quatre '
          'chiffres, /DR-RTC-MALI/, puis l\'année.';
      await pumpApp(
        tester,
        (_) => numbering(_m('dir', Role.directeur)),
        scale: 1.6,
      );
      Finder seed(String series) => find.byKey(Key('seed-$series'));
      Finder message(String series) =>
          find.descendant(of: seed(series), matching: find.text(model));
      String? hint(String series) =>
          tester.widget<TextField>(seed(series)).decoration!.hintText;
      expect(hint('invoice'), '0146/DR-RTC-MALI/2026');
      expect(hint('receipt'), '0146/DR-RTC-MALI/2026');
      Future<void> save() async {
        await tester.ensureVisible(find.byKey(const Key('numbering-save')));
        await tester.tap(find.byKey(const Key('numbering-save')));
        await tester.pumpAndSettle();
      }

      for (final series in ['invoice', 'proforma', 'quote', 'receipt']) {
        await tester.enterText(seed(series), '145/DR-RTCMALI/2026');
      }
      await save();
      expect(tester.takeException(), isNull);
      expectWhole(tester, message('invoice'));
      expectWhole(tester, message('receipt'));
      expect(message('proforma'), findsNothing);
      expect(message('quote'), findsNothing);
      expect((await db.collection('workspaces/$_ws/numbering').get()).size, 0);

      for (final series in ['invoice', 'receipt']) {
        await tester.enterText(seed(series), '0145/DR-RTC-MALI/2026');
      }
      await save();
      final all = await db.collection('workspaces/$_ws/numbering').get();
      expect(
        {for (final d in all.docs) d.id: d.data()['lastNumber']},
        {
          'invoice': '0145/DR-RTC-MALI/2026',
          'proforma': '145/DR-RTCMALI/2026',
          'quote': '145/DR-RTCMALI/2026',
          'receipt': '0145/DR-RTC-MALI/2026',
        },
      );
    });

    testWidgets('rien à enregistrer : message, la feuille reste', (
      tester,
    ) async {
      await pumpApp(tester, (_) => numbering(_m('dir', Role.directeur)));
      await tester.ensureVisible(find.byKey(const Key('numbering-save')));
      await tester.tap(find.byKey(const Key('numbering-save')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('numbering-form-error')), findsOneWidget);
      expect(find.byType(NumberingSheet), findsOneWidget);
    });

    testWidgets('un numéro inchangé n\'est pas réécrit', (tester) async {
      await db.doc('workspaces/$_ws/numbering/invoice').set({
        'lastNumber': '5',
        'setByUid': 'x',
        'setAt': 1,
      });
      await pumpApp(tester, (_) => numbering(_m('dir', Role.directeur)));
      await tester.enterText(find.byKey(const Key('seed-invoice')), '5');
      await tester.ensureVisible(find.byKey(const Key('numbering-save')));
      await tester.tap(find.byKey(const Key('numbering-save')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('numbering-form-error')), findsOneWidget);
      expect(
        (await db.doc('workspaces/$_ws/numbering/invoice').get())
            .data()!['setByUid'],
        'x',
      );
    });

    testWidgets('un refus tardif du serveur s\'affiche en message', (
      tester,
    ) async {
      final gate = Completer<void>();
      dir.failSave = () => gate.future;
      await pumpApp(
        tester,
        (context) => ElevatedButton(
          key: const Key('open'),
          onPressed: () => showNumberingSheet(
            context,
            me: _m('dir', Role.directeur),
            workspaceId: _ws,
            directory: dir,
            now: () => _noon,
          ),
          child: const Text('Ouvrir'),
        ),
      );
      await tester.tap(find.byKey(const Key('open')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('seed-quote')), '7/D/2026');
      await tester.ensureVisible(find.byKey(const Key('numbering-save')));
      await tester.tap(find.byKey(const Key('numbering-save')));
      await tester.pumpAndSettle();
      // Hors ligne, l'écriture est en attente : la feuille est déjà fermée.
      expect(find.byType(NumberingSheet), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      gate.completeError(ArgumentError('Le numéro dépasse 60 caractères.'));
      await tester.pumpAndSettle();
      expect(find.text('Le numéro dépasse 60 caractères.'), findsOneWidget);
    });

    for (final (label, me) in [
      ('Caissier', _m('c', Role.caissier)),
      ('Intérim hors période', _m('i', Role.caissierInterim)),
      ('révoqué', _m('r', Role.chargeFinances, status: MemberStatus.revoked)),
    ]) {
      testWidgets('$label : message, aucune lecture, aucun champ', (
        tester,
      ) async {
        await pumpApp(tester, (_) => numbering(me));
        expect(find.byKey(const Key('numbering-no-access')), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
        expect(find.byKey(const Key('numbering-save')), findsNothing);
        expect(dir.seedReads, 0);
      });
    }

    for (final size in [const Size(400, 800), const Size(1000, 800)]) {
      for (final scale in [1.0, 1.6]) {
        testWidgets('mise en page $size, échelle $scale', (tester) async {
          dir.seeds[DocType.invoice] = Stream.value(
            Loaded<String?>('${'9' * 59}/', fromCache: true),
          );
          await pumpApp(
            tester,
            (_) => numbering(_m('dir', Role.chargeFinances)),
            size: size,
            scale: scale,
          );
          await tester.enterText(
            find.byKey(const Key('seed-invoice')),
            '${'8' * 59}/',
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final save = tester.getSize(find.byKey(const Key('numbering-save')));
          expect(save.height, greaterThanOrEqualTo(48));
        });
      }
    }
  });

  group('DocSettingsSheet', () {
    Widget sheet(Member me) => DocSettingsSheet(
      me: me,
      workspaceId: _ws,
      directory: dir,
      now: () => _noon,
    );

    testWidgets('montre les valeurs par défaut puis enregistre les trois', (
      tester,
    ) async {
      await pumpApp(
        tester,
        (context) => ElevatedButton(
          key: const Key('open'),
          onPressed: () => showDocSettingsSheet(
            context,
            me: _m('dir', Role.directeur),
            workspaceId: _ws,
            directory: dir,
            now: () => _noon,
          ),
          child: const Text('Ouvrir'),
        ),
      );
      await tester.tap(find.byKey(const Key('open')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<SwitchListTile>(find.byKey(const Key('settings-words')))
            .value,
        isTrue,
      );
      expect(find.text('POUR LA RADIO MALI'), findsOneWidget);
      await tester.tap(find.byKey(const Key('settings-words')));
      await tester.enterText(
        find.byKey(const Key('settings-label')),
        '  POUR LA RADIO  ',
      );
      await tester.ensureVisible(find.byKey(const Key('settings-save')));
      await tester.tap(find.byKey(const Key('settings-save')));
      await tester.pumpAndSettle();
      expect(find.byType(DocSettingsSheet), findsNothing);
      final raw = (await db.doc('workspaces/$_ws/docSettings/main').get())
          .data()!;
      expect(raw, {
        'showWordsDefault': false,
        'strikeEmptyRows': true,
        'signOffLabel': 'POUR LA RADIO',
      });
    });

    testWidgets('reprend les réglages enregistrés', (tester) async {
      await db.doc('workspaces/$_ws/docSettings/main').set({
        'showWordsDefault': false,
        'strikeEmptyRows': false,
        'signOffLabel': 'LE DIRECTEUR',
      });
      await pumpApp(tester, (_) => sheet(_m('f', Role.chargeFinances)));
      expect(
        tester
            .widget<SwitchListTile>(find.byKey(const Key('settings-words')))
            .value,
        isFalse,
      );
      expect(
        tester
            .widget<SwitchListTile>(find.byKey(const Key('settings-strike')))
            .value,
        isFalse,
      );
      expect(find.text('LE DIRECTEUR'), findsOneWidget);
    });

    testWidgets('mention de 61 caractères refusée, 60 acceptée', (
      tester,
    ) async {
      await pumpApp(tester, (_) => sheet(_m('dir', Role.directeur)));
      await tester.enterText(find.byKey(const Key('settings-label')), 'x' * 61);
      await tester.ensureVisible(find.byKey(const Key('settings-save')));
      await tester.tap(find.byKey(const Key('settings-save')));
      await tester.pumpAndSettle();
      expect(find.textContaining('60 caractères'), findsWidgets);
      expect(find.byType(DocSettingsSheet), findsOneWidget);
      expect(
        (await db.collection('workspaces/$_ws/docSettings').get()).size,
        0,
      );
    });

    testWidgets('pas de bouton Enregistrer avant la lecture', (tester) async {
      final never = StreamController<Loaded<DocSettings?>>();
      addTearDown(never.close);
      dir.settings = never.stream;
      await pumpApp(
        tester,
        (_) => sheet(_m('dir', Role.directeur)),
        settle: false,
      );
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byKey(const Key('settings-save')), findsNothing);
    });

    testWidgets('lecture en erreur : message, pas de formulaire', (
      tester,
    ) async {
      dir.settings = Stream<Loaded<DocSettings?>>.error(StateError('x'));
      await pumpApp(tester, (_) => sheet(_m('dir', Role.directeur)));
      expect(find.byKey(const Key('settings-not-loaded')), findsOneWidget);
      expect(find.byKey(const Key('settings-save')), findsNothing);
    });

    testWidgets('illisibles : ni valeurs d\'origine ni enregistrement', (
      tester,
    ) async {
      dir.settings = Stream.value(
        const Loaded<DocSettings?>(null, incomplete: true),
      );
      await pumpApp(tester, (_) => sheet(_m('dir', Role.directeur)));
      expect(find.byKey(const Key('settings-not-loaded')), findsOneWidget);
      expect(find.byKey(const Key('settings-words')), findsNothing);
      expect(find.byKey(const Key('settings-save')), findsNothing);
    });

    testWidgets('absents du cache, serveur muet : « pas encore reçus »', (
      tester,
    ) async {
      dir.settings = Stream.value(
        const Loaded<DocSettings?>(null, fromCache: true),
      );
      await pumpApp(tester, (_) => sheet(_m('dir', Role.directeur)));
      expect(find.byKey(const Key('settings-not-received')), findsOneWidget);
      expect(find.byKey(const Key('settings-words')), findsNothing);
      expect(find.byKey(const Key('settings-save')), findsNothing);
    });

    testWidgets('absents confirmés par le serveur : valeurs d\'origine', (
      tester,
    ) async {
      dir.settings = Stream.value(const Loaded<DocSettings?>(null));
      await pumpApp(tester, (_) => sheet(_m('dir', Role.directeur)));
      expect(find.text('POUR LA RADIO MALI'), findsOneWidget);
      expect(find.byKey(const Key('settings-save')), findsOneWidget);
    });

    testWidgets('valeur du cache, puis celle du serveur : elle la remplace', (
      tester,
    ) async {
      final c = StreamController<Loaded<DocSettings?>>();
      addTearDown(c.close);
      dir.settings = c.stream;
      await pumpApp(
        tester,
        (_) => sheet(_m('dir', Role.directeur)),
        settle: false,
      );
      c.add(
        const Loaded<DocSettings?>(
          DocSettings(
            showWordsDefault: true,
            strikeEmptyRows: true,
            signOffLabel: 'ANCIEN',
          ),
          fromCache: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('ANCIEN'), findsOneWidget);
      c.add(
        const Loaded<DocSettings?>(
          DocSettings(
            showWordsDefault: false,
            strikeEmptyRows: true,
            signOffLabel: 'RÉEL',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('RÉEL'), findsOneWidget);
      expect(find.text('ANCIEN'), findsNothing);
      expect(
        tester
            .widget<SwitchListTile>(find.byKey(const Key('settings-words')))
            .value,
        isFalse,
      );
    });

    testWidgets('une valeur plus récente n\'écrase pas la saisie', (
      tester,
    ) async {
      final c = StreamController<Loaded<DocSettings?>>();
      addTearDown(c.close);
      dir.settings = c.stream;
      await pumpApp(
        tester,
        (_) => sheet(_m('dir', Role.directeur)),
        settle: false,
      );
      c.add(const Loaded<DocSettings?>(DocSettings.defaults, fromCache: true));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('settings-label')),
        'MA SAISIE',
      );
      c.add(
        const Loaded<DocSettings?>(
          DocSettings(
            showWordsDefault: true,
            strikeEmptyRows: true,
            signOffLabel: 'SERVEUR',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('MA SAISIE'), findsOneWidget);
      expect(find.text('SERVEUR'), findsNothing);
    });

    for (final (label, me) in [
      ('Caissier', _m('c', Role.caissier)),
      ('révoqué', _m('r', Role.directeur, status: MemberStatus.revoked)),
    ]) {
      testWidgets('$label : aucun accès, aucune lecture', (tester) async {
        await pumpApp(tester, (_) => sheet(me));
        expect(find.byKey(const Key('settings-no-access')), findsOneWidget);
        expect(find.byKey(const Key('settings-save')), findsNothing);
        expect(dir.settingsReads, 0);
      });
    }

    for (final size in [const Size(400, 800), const Size(1000, 800)]) {
      for (final scale in [1.0, 1.6]) {
        testWidgets('mise en page $size, échelle $scale', (tester) async {
          await pumpApp(
            tester,
            (_) => sheet(_m('dir', Role.directeur)),
            size: size,
            scale: scale,
          );
          await tester.enterText(
            find.byKey(const Key('settings-label')),
            'POUR LA RADIO MALI ' * 3,
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(
            tester.getSize(find.byKey(const Key('settings-save'))).height,
            greaterThanOrEqualTo(48),
          );
        });
      }
    }
  });
}
