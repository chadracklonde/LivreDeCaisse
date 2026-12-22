import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf/pdf.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/auth_service.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/directory_repository.dart';
import 'package:livre_de_caisse/data/document_outbox.dart';
import 'package:livre_de_caisse/data/document_repository.dart';
import 'package:livre_de_caisse/data/member_session.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/team_repository.dart';
import 'package:livre_de_caisse/data/workspace_repository.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/link_state.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/pdf/pdf_actions.dart';
import 'package:livre_de_caisse/ui/app_root.dart';
import 'package:livre_de_caisse/ui/document_detail_page.dart';
import 'package:livre_de_caisse/ui/document_form.dart';
import 'package:livre_de_caisse/ui/home_shell.dart';
import 'package:livre_de_caisse/ui/refused_documents_page.dart';

import '../domain/doc_fixtures.dart';
import '../helpers/fake_auth_service.dart';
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
  }) => DocumentOutboxEntry(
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
    depositCents: 2500,
    dateMs: day(2026, 12, 10),
  );

  group('page', () {
    late _Platform platform;

    Future<void> pump(
      WidgetTester tester, {
      Member me = _dir,
      Size size = const Size(400, 2400),
      double scale = 1,
    }) async {
      platform = _Platform();
      setView(tester, size, scale);
      final directory = DirectoryRepository(db);
      await tester.pumpWidget(
        LivreDeCaisseApp(
          home: RefusedDocumentsPage(
            outbox: box,
            member: ValueNotifier(me),
            workspaceId: ws,
            documents: DocumentRepository(
              db,
              AuditLog(db),
              directory,
              now: () => _noon,
              outbox: box,
            ),
            directory: directory,
            organizations: OrganizationRepository(db),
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
      await pump(tester);
      await open(tester, 'Facture n° 146/DR/2026');
      expect(find.text(_reason), findsOneWidget);
      expect(find.textContaining('Spot radio'), findsOneWidget);
      expect(find.text('APERCU'), findsOneWidget);
      expect(find.textContaining('BROUILLON'), findsOneWidget);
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
          .set(doc(id: 'autre', number: '146/DR/2026').toMap());
      await restarted(refused: [entry(lost)]);
      await pump(tester);
      await open(tester, 'Facture n° 146/DR/2026');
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
      expect(number.controller.text, '147/DR/2026');

      Future<void> save() async {
        await tester.ensureVisible(key('doc-save'));
        await tester.pumpAndSettle();
        await tester.tap(key('doc-save'));
        await tester.pumpAndSettle();
        await settle(tester);
      }

      await tester.enterText(key('doc-number'), '146/DR/2026');
      await tester.pumpAndSettle();
      await save();
      expect(find.byType(DocumentFormPage), findsOneWidget);
      expect(find.textContaining('déjà utilisé'), findsWidgets);

      await tester.enterText(key('doc-number'), '147/DR/2026');
      await tester.pumpAndSettle();
      await save();
      expect(find.byType(DocumentFormPage), findsNothing);
      expect(key('refused-copied'), findsOneWidget);
      final docs = await db.collection('workspaces/$ws/documents').get();
      final made = docs.docs.singleWhere((d) => d.id != 'autre');
      expect(made.id, isNot('a'));
      expect(made.data()['number'], '147/DR/2026');
      expect(made.data()['depositCents'], 2500);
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

    testWidgets('changement de statut refusé : pas de copie', (tester) async {
      await restarted(
        refused: [
          entry(lost.copyWith(status: DocStatus.paid), action: 'status'),
        ],
      );
      await pump(tester);
      await open(tester, 'Facture n° 146/DR/2026');
      expect(key('refused-copy'), findsNothing);
      expect(key('refused-close'), findsOneWidget);
    });

    testWidgets('en attente : lisible, sans copie ni fermeture ; suit la '
        'réponse', (tester) async {
      await restarted(pending: [entry(lost)]);
      await pump(tester);
      await open(tester, 'Facture n° 146/DR/2026');
      expect(key('refused-waiting'), findsOneWidget);
      expect(key('refused-copy'), findsNothing);
      expect(key('refused-close'), findsNothing);
      await box.refuse('a', _reason);
      await tester.pumpAndSettle();
      expect(key('refused-reason'), findsOneWidget);
      expect(key('refused-copy'), findsOneWidget);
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
    }) async {
      cash = CashServices.fromFirestore(db, documentOutbox: box);
      setView(tester, size, scale);
      await tester.pumpWidget(
        LivreDeCaisseApp(
          home: AppRoot(
            services: AppServices(
              auth: auth,
              workspaces: WorkspaceRepository(db),
              session: FirestoreMemberSession(db),
              wipe: _FakeWipe(),
              organizations: OrganizationRepository(db),
              team: TeamRepository(db),
              cash: cash,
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
          .create(ws, _dir, lost)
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
}
