import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf/pdf.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/app_lock.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/auth_service.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/directory_repository.dart';
import 'package:livre_de_caisse/data/document_outbox.dart';
import 'package:livre_de_caisse/data/document_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/member_session.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/team_repository.dart';
import 'package:livre_de_caisse/data/workspace_repository.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/link_state.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/organization.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/pdf/pdf_actions.dart';
import 'package:livre_de_caisse/ui/app_root.dart';
import 'package:livre_de_caisse/ui/document_detail_page.dart';
import 'package:livre_de_caisse/ui/document_form.dart';
import 'package:livre_de_caisse/ui/home_shell.dart';
import 'package:livre_de_caisse/ui/lock_gate.dart';
import 'package:livre_de_caisse/ui/refused_documents_page.dart';

import '../domain/doc_fixtures.dart';
import '../helpers/fake_auth_service.dart';
import '../helpers/fake_biometrics.dart';
import '../helpers/fake_reminders.dart';
import '../helpers/flaky_prefs.dart';
import '../helpers/gated_firestore.dart';

const _reason = "Action refusée : vous n'avez pas le droit.";
const _dir = Member(
  uid: 'dir',
  displayName: 'Awa',
  email: 'directeur@radio.cd',
  role: Role.directeur,
);
final _noon = DateTime(2026, 12, 22, 12);

class _Platform implements PdfPlatform {
  final out = <(String, Uint8List, String)>[];

  @override
  Future<void> share(Uint8List bytes, String fileName) async =>
      out.add(('share', bytes, fileName));

  @override
  Future<void> print(Uint8List bytes, String fileName) async =>
      out.add(('print', bytes, fileName));

  @override
  Future<bool> save(Uint8List bytes, String fileName) async {
    out.add(('save', bytes, fileName));
    return true;
  }
}

/// Profil de la radio illisible.
class _DownOrgs extends OrganizationRepository {
  _DownOrgs(super.db);

  @override
  Stream<Loaded<Organization?>> watchLoaded(String ws) => Stream.error(
    FirebaseException(plugin: 'cloud_firestore', code: 'unavailable'),
  );
}

/// Note si le cachet et les signatures ont été demandés.
class _SealSpy extends OrganizationRepository {
  _SealSpy(super.db);

  final asked = <bool>[];

  @override
  Stream<Loaded<Branding>> watchBrandingLoaded(
    String ws, {
    required bool includeSeals,
  }) {
    asked.add(includeSeals);
    return super.watchBrandingLoaded(ws, includeSeals: includeSeals);
  }
}

const _notKept = "n'est pas gardé sur l'appareil";

class _FakeWipe implements LocalWipe {
  @override
  Future<void> wipe() async {}
}

Widget _fakeView(
  BuildContext context,
  Future<Uint8List> Function(PdfPageFormat) build,
) => const Center(child: Text('APERCU'));

void main() {
  late SharedPreferences prefs;
  late GatedFirestore db;
  late DocumentOutbox box;
  late String ws;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    db = GatedFirestore();
    ws = await WorkspaceRepository(db).createWorkspace(
      director: const AuthUser(uid: 'dir', email: 'directeur@radio.cd'),
      name: 'Radio',
      displayName: 'Awa',
    );
  });

  DocumentOutboxEntry entry(
    Document d, {
    String by = 'dir',
    String action = 'create',
    int at = 1,
    bool toVerify = false,
  }) => DocumentOutboxEntry(
    toVerify: toVerify,
    workspaceId: ws,
    docId: d.id,
    byUid: by,
    byName: 'Awa',
    action: action,
    snapshot: d.copyWith(lastAuditId: 'aud-${d.id}-$at').toMap(),
    label: 'Facture ${d.number}',
    firedAtMs: DateTime(2026, 12, 20, 9, at).millisecondsSinceEpoch,
  );

  /// File relue après un redémarrage.
  Future<DocumentOutbox> restarted({
    List<DocumentOutboxEntry> refused = const [],
    List<DocumentOutboxEntry> pending = const [],
  }) async {
    final old = DocumentOutbox(prefs);
    for (final e in refused) {
      await old.add(e);
      await old.refuse(e.docId, _reason, auditId: e.auditId);
    }
    for (final e in pending) {
      await old.add(e);
    }
    return box = DocumentOutbox(prefs);
  }

  Finder key(String k) => find.byKey(Key(k));

  /// Deux copies abîmées sur l'appareil : JSON coupé, et champs manquants.
  Future<void> damage({String by = 'dir'}) async {
    await prefs.setString('docOutbox.$ws.$by.brise.a1', '{"docId":"bri');
    await prefs.setString('docOutbox.$ws.$by.vide.a2', '{"docId":"vide"}');
  }

  void setView(WidgetTester tester, Size size, double scale) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
  }

  final lost = doc(
    id: 'a',
    number: '146/DR/2026',
    clientName: 'Étoile ONG',
    lines: [line(300, 6000, 'Spot radio')],
    dateMs: day(2026, 12, 10),
    dueMs: day(2026, 12, 31),
  );

  group('page', () {
    late _Platform platform;
    late ValueNotifier<Member> member;

    Future<void> pump(
      WidgetTester tester, {
      Member me = _dir,
      Size size = const Size(400, 2400),
      double scale = 1,
      OrganizationRepository? orgs,
    }) async {
      platform = _Platform();
      setView(tester, size, scale);
      final directory = DirectoryRepository(db);
      await tester.pumpWidget(
        LivreDeCaisseApp(
          home: RefusedDocumentsPage(
            outbox: box,
            member: member = ValueNotifier(me),
            workspaceId: ws,
            documents: DocumentRepository(
              db,
              AuditLog(db),
              directory,
              now: () => _noon,
              outbox: box,
            ),
            directory: directory,
            organizations: orgs ?? OrganizationRepository(db),
            previewBuilder: _fakeView,
            platform: platform,
            now: () => _noon,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> open(WidgetTester tester, String title) async {
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
      await settle(tester);
      expect(find.byType(RefusedDocumentPage), findsOneWidget);
    }

    testWidgets('liste : numéro, type, client, total, date, raison ; pas ceux '
        "d'un autre", (tester) async {
      await restarted(
        refused: [
          entry(lost),
          entry(
            doc(id: 'x', number: '9/X'),
            by: 'fin',
          ),
        ],
        pending: [entry(doc(id: 'p', number: '7/P'), at: 3)],
      );
      await pump(tester);
      expect(find.text('Facture n° 146/DR/2026'), findsOneWidget);
      expect(find.text('Étoile ONG'), findsOneWidget);
      expect(find.textContaining('180,00'), findsOneWidget);
      expect(find.textContaining('10/12/2026'), findsOneWidget);
      expect(find.text(_reason), findsOneWidget);
      expect(find.textContaining('9/X'), findsNothing);
      expect(find.text('En attente de confirmation'), findsOneWidget);
      expect(find.text('Facture n° 7/P'), findsOneWidget);
    });

    testWidgets('vide', (tester) async {
      await restarted();
      await pump(tester);
      expect(find.text('Aucun document refusé'), findsOneWidget);
    });

    testWidgets('lecture seule, et le PDF sort en brouillon', (tester) async {
      await restarted(refused: [entry(lost)]);
      final orgs = _SealSpy(db);
      await pump(tester, orgs: orgs);
      await open(tester, 'Facture n° 146/DR/2026');
      expect(find.text(_reason), findsOneWidget);
      expect(find.textContaining('Spot radio'), findsOneWidget);
      expect(find.text('APERCU'), findsOneWidget);
      expect(find.textContaining('BROUILLON'), findsOneWidget);
      expect(find.byType(CheckboxListTile), findsNothing);
      expect(orgs.asked, [false]);
      for (final (k, kind) in [
        ('refused-share', 'share'),
        ('refused-print', 'print'),
        ('refused-save', 'save'),
      ]) {
        await tester.runAsync(() async {
          await tester.tap(key(k));
          await Future<void>.delayed(const Duration(milliseconds: 700));
        });
        await tester.pumpAndSettle();
        final (how, bytes, name) = platform.out.last;
        expect(how, kind);
        expect(String.fromCharCodes(bytes.take(4)), '%PDF');
        expect(name, 'Facture_Étoile_ONG_décembre_2026.pdf');
      }
      expect(box.refusedFor('dir', workspaceId: ws), hasLength(1));
    });

    testWidgets('« Fermer » demande, puis retire cette entrée seulement', (
      tester,
    ) async {
      await restarted(
        refused: [
          entry(lost),
          entry(lost.copyWith(number: '146 bis'), action: 'update', at: 2),
        ],
      );
      await pump(tester);
      await open(tester, 'Facture n° 146/DR/2026');
      await tester.tap(key('refused-close'));
      await tester.pumpAndSettle();
      await tester.tap(key('refused-close-no'));
      await tester.pumpAndSettle();
      expect(box.refusedFor('dir', workspaceId: ws), hasLength(2));
      await tester.tap(key('refused-close'));
      await tester.pumpAndSettle();
      await tester.tap(key('refused-close-yes'));
      await tester.pumpAndSettle();
      expect(find.byType(RefusedDocumentPage), findsNothing);
      expect(find.text('Facture n° 146 bis'), findsOneWidget);
      final kept = DocumentOutbox(prefs).refusedFor('dir', workspaceId: ws);
      expect(kept.single.action, 'update');
    });

    testWidgets('copier : nouveau numéro contrôlé, nouvel identifiant, le '
        'refus reste', (tester) async {
      // Le numéro refusé a été pris entre-temps par un collègue.
      await db
          .doc('workspaces/$ws/documents/autre')
          .set(doc(id: 'autre', number: '0146/DR-RTC-MALI/2026').toMap());
      await restarted(refused: [entry(lost)]);
      await pump(tester);
      await open(tester, 'Facture n° 146/DR/2026');
      expect(find.text('Échéance'), findsOneWidget);
      expect(find.text('31/12/2026'), findsOneWidget);
      await tester.tap(key('refused-copy'));
      await tester.pumpAndSettle();
      await settle(tester);
      expect(find.byType(DocumentFormPage), findsOneWidget);
      final number = tester.widget<EditableText>(
        find.descendant(
          of: key('doc-number'),
          matching: find.byType(EditableText),
        ),
      );
      expect(number.controller.text, '0147/DR-RTC-MALI/2026');

      Future<void> save() async {
        await tester.ensureVisible(key('doc-save'));
        await tester.pumpAndSettle();
        await tester.tap(key('doc-save'));
        await tester.pumpAndSettle();
        await settle(tester);
      }

      await tester.enterText(key('doc-number'), '0146/DR-RTC-MALI/2026');
      await tester.pumpAndSettle();
      await save();
      expect(find.byType(DocumentFormPage), findsOneWidget);
      expect(find.textContaining('déjà utilisé'), findsWidgets);

      await tester.enterText(key('doc-number'), '0147/DR-RTC-MALI/2026');
      await tester.pumpAndSettle();
      await save();
      expect(find.byType(DocumentFormPage), findsNothing);
      expect(key('refused-copied'), findsOneWidget);
      final docs = await db.collection('workspaces/$ws/documents').get();
      final made = docs.docs.singleWhere((d) => d.id != 'autre');
      expect(made.id, isNot('a'));
      expect(made.data()['number'], '0147/DR-RTC-MALI/2026');
      expect(made.data()['dueMs'], lost.dueMs);
      expect(made.data()['dateMs'], lost.dateMs);
      expect(made.data()['lines'], lost.toMap()['lines']);
      expect(
        box.refusedFor('dir', workspaceId: ws).single.docId,
        'a',
        reason: 'seul « Fermer » le retire',
      );
    });

    testWidgets('rôle retiré : lire, exporter et fermer, pas copier', (
      tester,
    ) async {
      await restarted(refused: [entry(lost)]);
      await pump(
        tester,
        me: const Member(
          uid: 'dir',
          displayName: 'Awa',
          email: 'a@radio.cd',
          role: Role.caissier,
        ),
      );
      await open(tester, 'Facture n° 146/DR/2026');
      expect(key('refused-copy'), findsNothing);
      expect(key('refused-no-right'), findsOneWidget);
      expect(key('refused-save'), findsOneWidget);
      expect(key('refused-close'), findsOneWidget);
    });

    testWidgets('Chargé : copier demande un livre', (tester) async {
      Member fin(List<String> bookIds) => Member(
        uid: 'dir',
        displayName: 'Awa',
        email: 'a@radio.cd',
        role: Role.chargeFinances,
        bookIds: bookIds,
      );
      await restarted(refused: [entry(lost)]);
      await pump(tester, me: fin(const []));
      await open(tester, 'Facture n° 146/DR/2026');
      expect(key('refused-copy'), findsNothing);
      expect(
        find.textContaining('Aucun livre ne vous est attribué'),
        findsOneWidget,
      );
      expect(find.textContaining('Spot radio'), findsOneWidget);
      expect(key('refused-save'), findsOneWidget);
      expect(key('refused-close'), findsOneWidget);
      member.value = fin(const ['b1']);
      await tester.pumpAndSettle();
      expect(key('refused-copy'), findsOneWidget);
      expect(key('refused-no-right'), findsNothing);
    });

    testWidgets('changement de statut refusé : pas de copie', (tester) async {
      await restarted(
        refused: [
          entry(
            doc(
              id: 'a',
              type: DocType.proforma,
              number: '146/DR/2026',
              status: DocStatus.accepted,
            ),
            action: 'status',
          ),
        ],
      );
      await pump(tester);
      await open(tester, 'Facture pro forma n° 146/DR/2026');
      expect(key('refused-copy'), findsNothing);
      expect(key('refused-close'), findsOneWidget);
    });

    testWidgets('copie abîmée : montrée « illisible », fermée à la main '
        'seulement', (tester) async {
      await damage();
      await damage(by: 'fin');
      await restarted();
      await box.reconcile(
        uid: 'dir',
        workspaceId: ws,
        waitForPendingWrites: () async {},
        stillSignedIn: () => true,
        readServer: (_) async => DocServerState.absent,
      );
      const raw = '{"docId":"bri';
      expect(prefs.getString('docOutbox.$ws.dir.brise.a1'), raw);
      await pump(tester);
      expect(find.text('Document illisible'), findsNWidgets(2));
      expect(find.text('Aucun document refusé'), findsNothing);

      await tester.tap(key('refused-document-brise-a1'));
      await tester.pumpAndSettle();
      expect(key('refused-unreadable'), findsOneWidget);
      expect(find.textContaining('brise'), findsOneWidget);
      expect(key('refused-copy'), findsNothing);
      expect(key('refused-save'), findsNothing);
      expect(find.textContaining('01/01/1970'), findsNothing);
      await tester.tap(key('refused-close'));
      await tester.pumpAndSettle();
      await tester.tap(key('refused-close-no'));
      await tester.pumpAndSettle();
      expect(prefs.getString('docOutbox.$ws.dir.brise.a1'), raw);
      await tester.tap(key('refused-close'));
      await tester.pumpAndSettle();
      await tester.tap(key('refused-close-yes'));
      await tester.pumpAndSettle();
      expect(find.text('Document illisible'), findsOneWidget);
      expect(prefs.containsKey('docOutbox.$ws.dir.brise.a1'), isFalse);
      expect(prefs.containsKey('docOutbox.$ws.dir.vide.a2'), isTrue);
      expect(prefs.containsKey('docOutbox.$ws.fin.brise.a1'), isTrue);
    });

    testWidgets('invérifiable : se ferme à la main', (tester) async {
      await restarted(pending: [entry(lost, action: 'update', toVerify: true)]);
      await pump(tester);
      await open(tester, 'Facture n° 146/DR/2026');
      expect(find.textContaining('rien ne dit si'), findsWidgets);
      expect(find.textContaining('que vous la fermiez'), findsOneWidget);
      await tester.tap(key('refused-close'));
      await tester.pumpAndSettle();
      await tester.tap(key('refused-close-yes'));
      await tester.pumpAndSettle();
      expect(find.byType(RefusedDocumentPage), findsNothing);
      expect(DocumentOutbox(prefs).pendingFor('dir', workspaceId: ws), isEmpty);
    });

    testWidgets('invérifiable, sans livre : exporter ou demander, pas comparer '
        'avec une liste fermée', (tester) async {
      await restarted(
        pending: [entry(lost, by: 'fin', action: 'update', toVerify: true)],
      );
      Member fin(List<String> bookIds) => Member(
        uid: 'fin',
        displayName: 'Bob',
        email: 'bob@radio.cd',
        role: Role.chargeFinances,
        bookIds: bookIds,
      );
      final compare = find.textContaining('Comparez avec le document');
      final ask = find.textContaining(
        'Exportez le PDF ou demandez au Directeur avant de fermer cette copie.',
      );
      await pump(tester, me: fin([]));
      expect(ask, findsOneWidget);
      expect(compare, findsNothing);
      await open(tester, 'Facture n° 146/DR/2026');
      expect(ask, findsOneWidget);
      expect(compare, findsNothing);
      expect(key('refused-share'), findsOneWidget);

      // Un livre est rendu, page ouverte : la liste redevient consultable.
      member.value = fin(['b1']);
      await tester.pumpAndSettle();
      expect(ask, findsNothing);
      expect(compare, findsOneWidget);
    });

    testWidgets('la note du PDF dit ce que l\'on sait', (tester) async {
      await restarted(
        refused: [entry(lost)],
        pending: [
          entry(doc(id: 'p', number: '7/P'), at: 3),
          entry(
            doc(id: 'v', number: '8/V'),
            at: 4,
            action: 'update',
            toVerify: true,
          ),
        ],
      );
      await pump(tester);
      for (final (title, words) in [
        ('Facture n° 146/DR/2026', "n'est pas enregistré"),
        ('Facture n° 7/P', "n'a pas encore confirmé"),
        ('Facture n° 8/V', 'on ne sait pas'),
      ]) {
        await open(tester, title);
        final note = tester.widget<Text>(key('refused-pdf-note')).data!;
        expect(note, contains('BROUILLON'));
        expect(note, contains(words));
        tester.state<NavigatorState>(find.byType(Navigator)).pop();
        await tester.pumpAndSettle();
      }
    });

    testWidgets('PDF incomplet : demandé aussi depuis un refus', (
      tester,
    ) async {
      await restarted(refused: [entry(lost)]);
      await pump(tester, orgs: _DownOrgs(db));
      await open(tester, 'Facture n° 146/DR/2026');
      Future<void> press(String k) async {
        await tester.runAsync(() async {
          await tester.tap(key(k));
          await Future<void>.delayed(const Duration(milliseconds: 900));
        });
        await tester.pumpAndSettle();
      }

      await press('refused-save');
      expect(key('pdf-incomplete-dialog'), findsOneWidget);
      await press('pdf-incomplete-cancel');
      expect(platform.out, isEmpty);
      await press('refused-save');
      await press('pdf-anyway');
      expect(platform.out.single.$1, 'save');
    });

    testWidgets('transformation refusée : le devis renvoie à sa facture', (
      tester,
    ) async {
      final quote = doc(
        id: 'q',
        type: DocType.quote,
        number: '9/Q/2026',
        sections: [
          QuoteSection(name: 'Studio', items: [line(100, 5000, 'Micro')]),
        ],
      );
      await db.doc('workspaces/$ws/documents/q').set(quote.toMap());
      await restarted();
      db.gate = Completer<void>()
        ..future.ignore()
        ..completeError(
          FirebaseException(plugin: 'firestore', code: 'permission-denied'),
        );
      await expectLater(
        DocumentRepository(
          db,
          AuditLog(db),
          DirectoryRepository(db),
          now: () => _noon,
          outbox: box,
        ).transform(
          ws,
          _dir,
          quote,
          DocType.invoice,
          number: '0004/DR-RTC-MALI/2026',
        ),
        throwsA(isA<FirebaseException>()),
      );
      box = DocumentOutbox(prefs);
      await pump(tester);
      expect(
        find.text('Refusé avec la facture n° 0004/DR-RTC-MALI/2026'),
        findsOneWidget,
      );
      await open(tester, 'Devis n° 9/Q/2026');
      expect(
        find.text('Refusé avec la facture n° 0004/DR-RTC-MALI/2026'),
        findsOneWidget,
      );
    });

    testWidgets('copie hors ligne : « en file d\'envoi », puis enregistrée ou '
        'refusée', (tester) async {
      await restarted(refused: [entry(lost)]);
      await pump(tester);
      await open(tester, 'Facture n° 146/DR/2026');
      Future<Completer<void>> copy() async {
        final gate = db.gate = Completer<void>();
        await tester.tap(key('refused-copy'));
        await tester.pumpAndSettle();
        await settle(tester);
        await tester.enterText(key('doc-number'), '0147/DR-RTC-MALI/2026');
        await tester.pumpAndSettle();
        await tester.ensureVisible(key('doc-save'));
        await tester.pumpAndSettle();
        await tester.tap(key('doc-save'));
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect(find.byType(DocumentFormPage), findsNothing);
        return gate;
      }

      String note() => tester.widget<Text>(key('refused-copied')).data!;
      final first = await copy();
      expect(note(), contains("file d'envoi"));
      expect(note(), isNot(contains('enregistrée sous')));
      first.completeError(
        FirebaseException(plugin: 'firestore', code: 'permission-denied'),
      );
      await tester.pumpAndSettle();
      expect(note(), contains('Action refusée'));

      // Issue inconnue : ne pas pousser à refaire la facture.
      (await copy()).completeError(
        FirebaseException(plugin: 'firestore', code: 'unavailable'),
      );
      await tester.pumpAndSettle();
      expect(note(), contains("n'a pas pu être confirmé"));
      expect(note(), isNot(contains('pas été enregistré')));

      (await copy()).completeError(
        FirebaseException(plugin: 'firestore', code: 'internal'),
      );
      await tester.pumpAndSettle();
      expect('pas été enregistré'.allMatches(note()), hasLength(1));

      final second = await copy();
      second.complete();
      await tester.pumpAndSettle();
      expect(note(), contains('a été enregistrée sous un nouveau numéro'));
    });

    for (final width in [400.0, 1000.0]) {
      for (final scale in [1.0, 1.6]) {
        testWidgets('longue liste, ${width.toInt()}×800, texte ×$scale', (
          tester,
        ) async {
          final name = 'Organisation des partenaires du Maniema ' * 4;
          await damage();
          await restarted(
            refused: [
              for (var i = 1; i <= 24; i++)
                entry(
                  doc(
                    id: 'd$i',
                    number: '$i/DR-RTCMALI/${'9' * 40}',
                    clientName: name,
                  ),
                  at: i,
                ),
            ],
            pending: [
              for (var i = 25; i <= 30; i++)
                entry(
                  doc(id: 'd$i', number: '$i/P', clientName: name),
                  at: i,
                ),
            ],
          );
          await pump(tester, size: Size(width, 800), scale: scale);
          await tester.scrollUntilVisible(
            key('refused-document-d30-aud-d30-30'),
            400,
            maxScrolls: 200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('en attente : lisible, sans copie ni fermeture ; suit la '
        'réponse', (tester) async {
      await restarted(pending: [entry(lost)]);
      await pump(tester);
      await open(tester, 'Facture n° 146/DR/2026');
      expect(key('refused-waiting'), findsOneWidget);
      final waiting = tester.widget<Text>(key('refused-waiting')).data!;
      expect(waiting, contains("jusqu'à la réponse du serveur"));
      expect(waiting, isNot(contains('fermiez')));
      expect(key('refused-copy'), findsNothing);
      expect(key('refused-close'), findsNothing);
      await box.refuse('a', _reason);
      await tester.pumpAndSettle();
      expect(key('refused-reason'), findsOneWidget);
      expect(key('refused-copy'), findsOneWidget);
      expect(
        tester.widget<Text>(key('refused-kept')).data,
        contains("jusqu'à ce que vous la fermiez"),
      );
    });

    testWidgets('copie illisible : signalée, jamais cachée', (tester) async {
      await restarted(
        refused: [
          DocumentOutboxEntry(
            workspaceId: ws,
            docId: 'z',
            byUid: 'dir',
            byName: 'Awa',
            action: 'create',
            snapshot: const {'type': 'futur'},
            label: 'Facture 5/Z',
            firedAtMs: 1,
          ),
        ],
      );
      await pump(tester);
      await open(tester, 'Facture 5/Z');
      expect(key('refused-unreadable'), findsOneWidget);
      expect(key('refused-close'), findsOneWidget);
      expect(key('refused-save'), findsNothing);
    });

    for (final width in [400.0, 1000.0]) {
      for (final scale in [1.0, 1.6]) {
        testWidgets('${width.toInt()}×800, texte ×$scale : rien ne déborde', (
          tester,
        ) async {
          final handle = tester.ensureSemantics();
          final long = lost.copyWith(
            number: '146/DR-RTCMALI/${'9' * 40}',
            clientName: 'Organisation des partenaires du Maniema ' * 3,
          );
          await restarted(
            refused: [
              entry(long),
              for (var i = 2; i < 6; i++)
                entry(
                  doc(id: 'd$i', number: '$i/X'),
                  at: i,
                ),
            ],
            pending: [entry(doc(id: 'p', number: '7/P'), at: 9)],
          );
          await pump(tester, size: Size(width, 800), scale: scale);
          expect(tester.takeException(), isNull);
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          await tester.tap(find.textContaining('146/DR-RTCMALI').first);
          await tester.pumpAndSettle();
          await settle(tester);
          expect(tester.takeException(), isNull);
          for (final k in [
            'refused-copy',
            'refused-close',
            'refused-share',
            'refused-print',
            'refused-save',
          ]) {
            await tester.scrollUntilVisible(
              key(k),
              150,
              scrollable: find.byType(Scrollable).last,
            );
            await tester.pumpAndSettle();
            expect(tester.getSize(key(k)).height, greaterThanOrEqualTo(48));
          }
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          await tester.scrollUntilVisible(
            key('refused-close'),
            -150,
            scrollable: find.byType(Scrollable).last,
          );
          await tester.tap(key('refused-close'));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          handle.dispose();
        });
      }
    }
  });

  group('coquille', () {
    late FakeAuthService auth;
    late CashServices cash;
    late StreamController<LinkState> links;
    late Future<void> Function() waitForServer;

    setUp(() {
      auth = FakeAuthService()
        ..signedInUser = const AuthUser(
          uid: 'dir',
          email: 'directeur@radio.cd',
        );
      waitForServer = () async {};
      links = StreamController<LinkState>.broadcast();
      addTearDown(links.close);
    });

    Future<void> pumpApp(
      WidgetTester tester, {
      LinkState link = LinkState.online,
      Size size = const Size(1000, 900),
      double scale = 1,
      bool memory = true,
      AppLock? lock,
      DateTime Function() now = DateTime.now,
    }) async {
      cash = CashServices.fromFirestore(
        db,
        documentOutbox: memory ? box : null,
      );
      setView(tester, size, scale);
      await tester.pumpWidget(
        LivreDeCaisseApp(
          guard: lock == null
              ? null
              : (child) => LockLayer(
                  auth: auth,
                  lock: lock,
                  biometrics: FakeBiometrics()..isAvailable = false,
                  now: now,
                  child: child,
                ),
          home: AppRoot(
            services: AppServices(
              auth: auth,
              workspaces: WorkspaceRepository(db),
              session: FirestoreMemberSession(db),
              wipe: _FakeWipe(),
              organizations: OrganizationRepository(db),
              team: TeamRepository(db),
              cash: cash,
              lock: lock ?? AppLock(),
              reminders: noReminders(cash),
              link: () => Stream.multi((l) {
                l.add(link);
                final sub = links.stream.listen(l.add);
                l.onCancel = sub.cancel;
              }),
              pendingWrites: () => cash.pendingWrites.count,
              waitForPendingWrites: () => waitForServer(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(HomeShell), findsOneWidget);
    }

    int badge(WidgetTester tester) {
      final b = tester.widget<Badge>(key('refused-documents-badge').first);
      return b.isLabelVisible ? int.parse((b.label! as Text).data!) : 0;
    }

    testWidgets('copies abîmées : bandeau et badge, pour leur auteur seul', (
      tester,
    ) async {
      await damage();
      await damage(by: 'fin');
      await restarted();
      await pumpApp(tester);
      expect(
        find.text("2 documents illisibles sur cet appareil"),
        findsOneWidget,
      );
      expect(badge(tester), 2);
      expect(prefs.containsKey('docOutbox.$ws.dir.brise.a1'), isTrue);

      await db
          .doc('workspaces/$ws/members/cai')
          .set(
            const Member(
              uid: 'cai',
              displayName: 'Bob',
              email: 'caissier@radio.cd',
              role: Role.caissier,
              bookIds: ['b1'],
            ).toMap(),
          );
      await tester.pumpWidget(const SizedBox.shrink());
      auth.signedInUser = const AuthUser(
        uid: 'cai',
        email: 'caissier@radio.cd',
      );
      await pumpApp(tester);
      expect(key('refused-documents-banner'), findsNothing);
      expect(badge(tester), 0);
    });

    testWidgets('le bandeau compte refus, illisibles et attentes', (
      tester,
    ) async {
      await prefs.setString('docOutbox.$ws.dir.brise.a1', '{');
      await restarted(
        refused: [entry(lost)],
        pending: [
          entry(doc(id: 'p'), at: 2),
          entry(doc(id: 'r'), at: 3),
        ],
      );
      await pumpApp(tester, link: LinkState.offline);
      expect(
        find.text(
          '1 document a été refusé, 1 illisible, 2 en attente de confirmation',
        ),
        findsOneWidget,
      );
      expect(badge(tester), 2);
    });

    group('appareil qui ne garde rien', () {
      /// Lance une création que le serveur ne confirme pas encore.
      Future<Completer<void>> send(WidgetTester tester, String id) async {
        final gate = db.gate = Completer<void>();
        unawaited(
          cash.documents
              .create(
                ws,
                _dir,
                lost.copyWith(number: '000$id/DR-RTC-MALI/2026'),
              )
              .then<void>((_) {}, onError: (Object _) {}),
        );
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        return gate;
      }

      for (final (name, set) in <(String, void Function(FlakyPrefs, bool))>[
        ('répond non', (p, v) => p.refuses = v),
        ('lève une erreur', (p, v) => p.throws = v),
      ]) {
        testWidgets('écriture qui $name : averti, puis rétabli', (
          tester,
        ) async {
          final flaky = FlakyPrefs();
          box = DocumentOutbox(flaky);
          await pumpApp(tester);
          final warning = key('volatile-documents-banner');
          expect(warning, findsNothing);
          set(flaky, true);
          await send(tester, '1');
          expect(flaky.device, isEmpty);
          expect(warning, findsOneWidget);
          expect(find.textContaining(_notKept), findsOneWidget);

          // L'espace revient : la prochaine écriture range aussi la première.
          set(flaky, false);
          await send(tester, '2');
          expect(warning, findsNothing);
          expect(flaky.device, hasLength(2));
          await flaky.reload();
          expect(
            DocumentOutbox(flaky).pendingFor('dir', workspaceId: ws),
            hasLength(2),
          );
        });
      }

      testWidgets('confirmé par le serveur : l\'avertissement part', (
        tester,
      ) async {
        box = DocumentOutbox(FlakyPrefs()..refuses = true);
        await pumpApp(tester);
        final gate = await send(tester, '1');
        expect(key('volatile-documents-banner'), findsOneWidget);
        gate.complete();
        await tester.pumpAndSettle();
        expect(key('volatile-documents-banner'), findsNothing);
      });

      testWidgets('sans mémoire du tout : averti, et le refus est montré', (
        tester,
      ) async {
        await pumpApp(tester, memory: false);
        final gate = await send(tester, '1');
        expect(find.textContaining(_notKept), findsOneWidget);
        gate.completeError(
          FirebaseException(plugin: 'firestore', code: 'permission-denied'),
        );
        await tester.pumpAndSettle();
        expect(find.text('1 document a été refusé'), findsOneWidget);
        expect(badge(tester), 1);
        // Plus rien à envoyer : seul le PDF peut le sauver.
        expect(
          find.textContaining("exportez son PDF avant de fermer l'application"),
          findsOneWidget,
        );
      });

      testWidgets('déconnexion : dit que le document sera perdu', (
        tester,
      ) async {
        box = DocumentOutbox(FlakyPrefs()..refuses = true);
        await pumpApp(tester);
        await send(tester, '1');
        await tester.tap(find.text('Se déconnecter'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(
          find.textContaining("1 document n'est pas gardé sur l'appareil"),
          findsOneWidget,
        );
      });
    });

    testWidgets('« Code oublié » : dit aussi que le document sera perdu', (
      tester,
    ) async {
      box = DocumentOutbox(FlakyPrefs()..refuses = true);
      final codes = FlakyPrefs();
      final lock = AppLock(
        prefs: () async => codes,
        rounds: 2,
        compute: <M, R>(work, message) async => work(message),
      );
      var now = DateTime(2026, 12, 27, 9);
      await pumpApp(tester, lock: lock, now: () => now);
      db.gate = Completer<void>();
      unawaited(
        cash.documents
            .create(ws, _dir, lost.copyWith(number: '0146/DR-RTC-MALI/2026'))
            .then<void>((_) {}, onError: (Object _) {}),
      );
      await tester.pump(const Duration(seconds: 2));
      await lock.enable('dir', '482915');
      await tester.pumpAndSettle();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      now = now.add(const Duration(minutes: 2));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      await tester.tap(key('lock-forgotten'));
      await tester.pumpAndSettle();
      await tester.tap(key('forgotten-yes'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining("1 document n'est pas gardé sur l'appareil"),
        findsOneWidget,
      );
      await tester.tap(find.text('Rester connecté'));
      await tester.pumpAndSettle();
      expect(key('lock-screen'), findsOneWidget);
      expect(auth.signOutCalls, 0);
    });

    testWidgets('déconnexion : la copie des documents reste', (tester) async {
      await restarted();
      await pumpApp(tester);
      db.gate = Completer<void>();
      unawaited(
        cash.documents
            .create(ws, _dir, lost.copyWith(number: '0146/DR-RTC-MALI/2026'))
            .then<void>((_) {}, onError: (Object _) {}),
      );
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Se déconnecter'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('les opérations non envoyées seront perdues'),
        findsOneWidget,
      );
      expect(
        find.textContaining('sa copie reste sur cet appareil'),
        findsOneWidget,
      );
    });

    for (final (count, words) in [
      (0, null),
      (1, '1 document reste sur cet appareil'),
      (3, '3 documents restent sur cet appareil'),
    ]) {
      testWidgets('accès retiré, $count document(s) gardé(s)', (tester) async {
        // Les restes d'un autre ne sont jamais comptés.
        await damage(by: 'fin');
        if (count == 3) {
          await prefs.setString('docOutbox.$ws.dir.brise.a1', '{');
        }
        await restarted(
          refused: [
            if (count > 0) entry(lost),
            entry(doc(id: 'x'), by: 'fin'),
          ],
          pending: [if (count == 3) entry(doc(id: 'p', number: '7/P'), at: 2)],
        );
        await pumpApp(tester, link: LinkState.offline);
        await db.doc('workspaces/$ws/members/dir').update({
          'status': 'revoked',
        });
        await tester.pumpAndSettle();
        expect(find.byType(HomeShell), findsNothing);
        expect(
          find.text(
            "Votre accès a été retiré. Fermez puis rouvrez l'application.",
          ),
          findsOneWidget,
        );
        expect(
          key('revoked-documents'),
          words == null ? findsNothing : findsOneWidget,
        );
        if (words != null) {
          expect(find.textContaining(words), findsOneWidget);
          expect(find.textContaining('si votre accès est rendu'), findsOne);
        }
        // Rien du contenu n'est montré.
        expect(find.textContaining('146/DR'), findsNothing);
        expect(find.byType(OutlinedButton), findsNothing);
      });
    }

    testWidgets('sans refus : ni bandeau ni badge', (tester) async {
      await restarted();
      await pumpApp(tester);
      expect(key('refused-documents-banner'), findsNothing);
      expect(badge(tester), 0);
    });

    testWidgets('après un redémarrage : le refusé est signalé et s\'ouvre, le '
        'présent retiré', (tester) async {
      final there = entry(doc(id: 'la', number: '1/L'));
      await db.doc('workspaces/$ws/documents/la').set({
        ...there.snapshot,
        'createdByUid': 'dir',
      });
      await restarted(
        pending: [
          there,
          entry(lost, at: 2),
          entry(doc(id: 'x'), by: 'fin'),
        ],
      );
      await pumpApp(tester);
      expect(find.text('1 document a été refusé'), findsOneWidget);
      expect(badge(tester), 1);
      expect(box.pendingFor('dir', workspaceId: ws), isEmpty);
      expect(box.pendingFor('fin', workspaceId: ws), hasLength(1));

      await tester.tap(key('refused-documents-banner'));
      await tester.pumpAndSettle();
      expect(find.byType(RefusedDocumentsPage), findsOneWidget);
      expect(find.text('Facture n° 146/DR/2026'), findsOneWidget);
    });

    testWidgets('hors ligne : en attente, sans badge ; jugé au retour du '
        'réseau', (tester) async {
      await restarted(pending: [entry(lost)]);
      await pumpApp(tester, link: LinkState.offline);
      expect(
        find.text('1 document en attente de confirmation'),
        findsOneWidget,
      );
      expect(badge(tester), 0);
      links.add(LinkState.online);
      await tester.pumpAndSettle();
      expect(find.text('1 document a été refusé'), findsOneWidget);
      expect(badge(tester), 1);
    });

    testWidgets('refus reçu en direct : badge et bandeau aussitôt', (
      tester,
    ) async {
      await restarted();
      await pumpApp(tester);
      final gate = db.gate = Completer<void>();
      final write = cash.documents
          .create(ws, _dir, lost.copyWith(number: '0146/DR-RTC-MALI/2026'))
          .then<void>((_) {}, onError: (Object _) {});
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(box.pendingFor('dir', workspaceId: ws), hasLength(1));
      expect(key('refused-documents-banner'), findsNothing);
      gate.completeError(
        FirebaseException(plugin: 'firestore', code: 'permission-denied'),
      );
      await write;
      await tester.pumpAndSettle();
      expect(find.text('1 document a été refusé'), findsOneWidget);
      expect(badge(tester), 1);
    });

    testWidgets('un autre compte ne voit rien ; la déconnexion garde tout', (
      tester,
    ) async {
      await db
          .doc('workspaces/$ws/members/cai')
          .set(
            const Member(
              uid: 'cai',
              displayName: 'Bob',
              email: 'caissier@radio.cd',
              role: Role.caissier,
              bookIds: ['b1'],
            ).toMap(),
          );
      await restarted(refused: [entry(lost)]);
      await pumpApp(tester);
      await tester.tap(find.text('Se déconnecter'));
      await tester.pumpAndSettle();
      expect(find.byType(HomeShell), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      auth.signedInUser = const AuthUser(
        uid: 'cai',
        email: 'caissier@radio.cd',
      );
      box = DocumentOutbox(prefs);
      await pumpApp(tester);
      expect(key('refused-documents-banner'), findsNothing);
      expect(badge(tester), 0);
      expect(box.refusedFor('dir', workspaceId: ws), hasLength(1));
    });

    // À 400×800 et ×1,6, le titre de la coquille déborde déjà sans documents
    // refusés : le bandeau y est vérifié seul, plus bas.
    for (final (width, scale) in [(400.0, 1.0), (1000.0, 1.0), (1000.0, 1.6)]) {
      testWidgets('bandeau et badge, ${width.toInt()}×800, texte ×$scale', (
        tester,
      ) async {
        await restarted(
          refused: [for (var i = 1; i <= 12; i++) entry(doc(id: 'd$i'), at: i)],
        );
        await pumpApp(tester, size: Size(width, 800), scale: scale);
        expect(tester.takeException(), isNull);
        expect(find.text('12 documents ont été refusés'), findsOneWidget);
        expect(badge(tester), 12);
        expect(
          tester.getSize(key('refused-documents-banner')).height,
          greaterThanOrEqualTo(48),
        );
      });
    }
  });

  testWidgets('bandeau seul, 400×800, texte ×1,6', (tester) async {
    await restarted(
      refused: [for (var i = 1; i <= 12; i++) entry(doc(id: 'd$i'), at: i)],
    );
    setView(tester, const Size(400, 800), 1.6);
    var opened = 0;
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: Scaffold(
          body: Column(
            children: [
              RefusedDocumentsBanner(
                outbox: box,
                uid: 'dir',
                workspaceId: ws,
                onOpen: () => opened++,
              ),
            ],
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    final banner = key('refused-documents-banner');
    expect(tester.getSize(banner).height, greaterThanOrEqualTo(48));
    await tester.tap(banner);
    expect(opened, 1);
  });

  testWidgets('détail ouvert pendant le refus : renvoie à la copie gardée', (
    tester,
  ) async {
    await restarted(pending: [entry(lost)]);
    setView(tester, const Size(400, 2400), 1);
    final directory = DirectoryRepository(db);
    await tester.pumpWidget(
      LivreDeCaisseApp(
        home: DocumentDetailPage(
          document: lost,
          member: ValueNotifier(_dir),
          workspaceId: ws,
          documents: DocumentRepository(
            db,
            AuditLog(db),
            directory,
            outbox: box,
          ),
          directory: directory,
          organizations: OrganizationRepository(db),
          payments: CashServices.fromFirestore(db).payments,
          books: CashServices.fromFirestore(db).books,
          rates: CashServices.fromFirestore(db).rates,
          receipts: CashServices.fromFirestore(db).receipts,
          verifications: CashServices.fromFirestore(db).verifications,
          previewBuilder: _fakeView,
          now: () => _noon,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await settle(tester);
    expect(find.text("Ce document n'existe plus."), findsOneWidget);
    await box.refuse('a', _reason);
    await tester.pumpAndSettle();
    expect(find.textContaining('« Documents refusés »'), findsOneWidget);
    expect(key('detail-edit'), findsNothing);
  });

  group('confirmation d\'enregistrement', () {
    Future<void> pumpDetail(
      WidgetTester tester,
      DocumentOutbox? outbox, {
      Document? document,
    }) async {
      final shown = document ?? lost;
      await db.doc('workspaces/$ws/documents/a').set(shown.toMap());
      setView(tester, const Size(400, 2400), 1);
      final directory = DirectoryRepository(db);
      await tester.pumpWidget(
        LivreDeCaisseApp(
          home: DocumentDetailPage(
            document: shown,
            member: ValueNotifier(_dir),
            workspaceId: ws,
            documents: DocumentRepository(
              db,
              AuditLog(db),
              directory,
              now: () => _noon,
              outbox: outbox,
            ),
            directory: directory,
            organizations: OrganizationRepository(db),
            payments: CashServices.fromFirestore(db).payments,
            books: CashServices.fromFirestore(db).books,
            rates: CashServices.fromFirestore(db).rates,
            receipts: CashServices.fromFirestore(db).receipts,
            verifications: CashServices.fromFirestore(db).verifications,
            previewBuilder: _fakeView,
            now: () => _noon,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await settle(tester);
      db.gate = Completer<void>();
    }

    Future<void> press(WidgetTester tester, String k) async {
      await tester.ensureVisible(key(k));
      await tester.pumpAndSettle();
      await tester.tap(key(k));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 500));
    }

    for (final (name, make, warned)
        in <(String, DocumentOutbox? Function(), bool)>[
          ('gardé', () => DocumentOutbox(FlakyPrefs()), false),
          ('refusé', () => DocumentOutbox(FlakyPrefs()..refuses = true), true),
          (
            'en erreur',
            () => DocumentOutbox(FlakyPrefs()..throws = true),
            true,
          ),
          ('sans mémoire', () => null, true),
        ]) {
      final matcher = warned ? findsOneWidget : findsNothing;
      Finder inBar(String text) => find.descendant(
        of: find.byType(SnackBar),
        matching: find.textContaining(text),
      );

      testWidgets('statut, $name', (tester) async {
        // Une pro forma : une facture ne se bascule pas.
        await pumpDetail(
          tester,
          make(),
          document: doc(id: 'a', type: DocType.proforma, number: '1/P'),
        );
        await press(tester, 'detail-toggle');
        expect(inBar('marquée'), findsOneWidget);
        expect(inBar(_notKept), matcher);
      });

      testWidgets('formulaire, $name', (tester) async {
        await pumpDetail(tester, make());
        await press(tester, 'detail-edit');
        await settle(tester);
        await tester.enterText(key('doc-number'), '0200/DR-RTC-MALI/2026');
        await tester.pumpAndSettle();
        await press(tester, 'doc-save');
        expect(find.byType(DocumentFormPage), findsNothing);
        expect(inBar('modifiée'), findsOneWidget);
        expect(inBar(_notKept), matcher);
      });
    }
  });
}
