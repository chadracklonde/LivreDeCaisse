import 'dart:async';
import 'dart:typed_data';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf/pdf.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/directory_repository.dart';
import 'package:livre_de_caisse/data/document_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/directory_pages.dart';
import 'package:livre_de_caisse/ui/document_detail_page.dart';
import 'package:livre_de_caisse/ui/document_form.dart';
import 'package:livre_de_caisse/ui/documents_page.dart';
import 'package:livre_de_caisse/ui/doc_settings_sheet.dart';
import 'package:livre_de_caisse/ui/numbering_sheet.dart';
import 'package:livre_de_caisse/ui/offline_notice.dart';

import '../domain/doc_fixtures.dart';

const _ws = 'w1';

/// Midi, heure de l'appareil : le jour est le même dans tous les fuseaux.
final _noon = DateTime(2026, 12, 22, 12);

Member _m(String uid, Role role, {DateTime? from, DateTime? until}) => Member(
  uid: uid,
  displayName: 'Nom $uid',
  email: '$uid@radio.cd',
  role: role,
  interimFrom: from,
  interimUntil: until,
);

final _dir = _m('dir', Role.directeur);
final _fin = _m('fin', Role.chargeFinances);
final _cai = _m('cai', Role.caissier);

/// Un abonnement par appel, avec la limite demandée.
class _Docs extends DocumentRepository {
  _Docs(super.db, super.audit, super.directory, {super.now});

  final limits = <int>[];
  Stream<Loaded<List<Document>>> Function(int limit)? answer;

  /// La vraie lecture, pour les réponses qui n'en changent qu'une partie.
  Stream<Loaded<List<Document>>> superWatch(String ws, int limit) =>
      super.watch(ws, limit: limit);

  @override
  Stream<Loaded<List<Document>>> watch(String ws, {int limit = 150}) {
    limits.add(limit);
    return answer?.call(limit) ?? super.watch(ws, limit: limit);
  }
}

void main() {
  late FakeFirebaseFirestore db;
  late DirectoryRepository directory;
  late _Docs docs;
  late OrganizationRepository orgs;
  var created = 0;

  setUp(() {
    db = FakeFirebaseFirestore();
    directory = DirectoryRepository(db);
    docs = _Docs(db, AuditLog(db), directory, now: () => _noon);
    orgs = OrganizationRepository(db);
    created = 0;
  });

  Future<void> put(Document d) {
    // Des dates de création distinctes : l'ordre de la liste est stable.
    created++;
    return db
        .doc('workspaces/$_ws/documents/${d.id}')
        .set(
          d
              .copyWith(
                createdAt: DateTime.utc(
                  2026,
                  12,
                  1,
                ).add(Duration(minutes: created)),
              )
              .toMap(),
        );
  }

  Widget fakeView(
    BuildContext context,
    Future<Uint8List> Function(PdfPageFormat) build,
  ) => const Center(child: Text('APERCU'));

  Future<void> pump(
    WidgetTester tester, {
    Member? me,
    // Haut : tout ce qui est construit est aussi visible.
    Size size = const Size(400, 2400),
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
            child: Scaffold(
              body: DocumentsPage(
                me: me ?? _dir,
                workspaceId: _ws,
                documents: docs,
                directory: directory,
                organizations: orgs,
                previewBuilder: fakeView,
                now: () => _noon,
              ),
            ),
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

  Finder tile(String id) => find.byKey(Key('document-$id'));

  Future<void> scrollTo(WidgetTester tester, Finder f) async {
    await tester.scrollUntilVisible(
      f,
      600,
      maxScrolls: 300,
      scrollable: find
          .descendant(
            of: find.byKey(const Key('documents-list')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
  }

  String stat(WidgetTester tester, String key) =>
      (tester.widget<Text>(find.byKey(Key(key))).data!).replaceAll(
        RegExp('[\u00a0\u202f]'),
        ' ',
      );

  group('liste', () {
    testWidgets('montre numéro, client, date, total et statut', (tester) async {
      await put(
        doc(
          id: 'a',
          number: '145/DR-RTCMALI/2026',
          clientName: 'WCS/PNKB',
          dateMs: day(2026, 12, 15),
          lines: [line(300, 6000)],
        ),
      );
      await pump(tester);
      final t = tile('a');
      expect(t, findsOneWidget);
      expect(
        find.descendant(
          of: t,
          matching: find.text('Facture n° 145/DR-RTCMALI/2026'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: t, matching: find.text('WCS/PNKB')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: t, matching: find.text('15/12/2026')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: t, matching: find.text('En attente')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: t, matching: find.textContaining('180,00')),
        findsOneWidget,
      );
    });

    testWidgets('la recherche « ong » trouve par client, sans accents', (
      tester,
    ) async {
      await put(doc(id: 'a', number: '1/X', clientName: 'Étoile ONG'));
      await put(doc(id: 'b', number: '2/X', clientName: 'WCS/PNKB'));
      await pump(tester);
      await tester.enterText(find.byKey(const Key('doc-search')), 'ong');
      await tester.pumpAndSettle();
      expect(tile('a'), findsOneWidget);
      expect(tile('b'), findsNothing);
      await tester.enterText(find.byKey(const Key('doc-search')), 'ETOILE');
      await tester.pumpAndSettle();
      expect(tile('a'), findsOneWidget);
    });

    testWidgets('la recherche trouve par numéro et par titre ou objet', (
      tester,
    ) async {
      await put(doc(id: 'a', number: '145/DR/2026', clientName: 'A'));
      await put(
        doc(
          id: 'b',
          type: DocType.quote,
          number: 'D-9',
          clientName: 'B',
          subject: 'Équipement du studio',
          sections: [
            QuoteSection(name: 'Matériel', items: [line(100, 100)]),
          ],
        ),
      );
      await pump(tester);
      await tester.enterText(find.byKey(const Key('doc-search')), '145');
      await tester.pumpAndSettle();
      expect(tile('a'), findsOneWidget);
      expect(tile('b'), findsNothing);
      await tester.enterText(find.byKey(const Key('doc-search')), 'equipement');
      await tester.pumpAndSettle();
      expect(tile('b'), findsOneWidget);
      expect(tile('a'), findsNothing);
      await tester.enterText(find.byKey(const Key('doc-search')), 'zzz');
      await tester.pumpAndSettle();
      expect(
        find.text('Aucun document ne correspond à cette recherche.'),
        findsOneWidget,
      );
    });

    testWidgets('le filtre « Facture pro forma » masque les factures', (
      tester,
    ) async {
      await put(doc(id: 'a', number: '1/X'));
      await put(doc(id: 'b', type: DocType.proforma, number: '2/X'));
      await put(
        doc(
          id: 'c',
          type: DocType.quote,
          number: '3/X',
          sections: [
            QuoteSection(name: 'S', items: [line(100, 100)]),
          ],
        ),
      );
      await pump(tester);
      await tester.tap(find.byKey(const Key('filter-type')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Facture pro forma').last);
      await tester.pumpAndSettle();
      expect(tile('b'), findsOneWidget);
      expect(tile('a'), findsNothing);
      expect(tile('c'), findsNothing);
    });

    testWidgets('le filtre de statut et le filtre de mois', (tester) async {
      await put(doc(id: 'a', number: '1/X', status: DocStatus.paid));
      await put(doc(id: 'b', number: '2/X'));
      await put(
        doc(
          id: 'c',
          number: '3/X',
          dateMs: day(2026, 11, 3),
          status: DocStatus.paid,
        ),
      );
      await pump(tester);
      await tester.tap(find.byKey(const Key('filter-status')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Payée').last);
      await tester.pumpAndSettle();
      expect(tile('a'), findsOneWidget);
      expect(tile('c'), findsOneWidget);
      expect(tile('b'), findsNothing);
      await tester.tap(find.byKey(const Key('filter-month')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('novembre 2026').last);
      await tester.pumpAndSettle();
      expect(tile('c'), findsOneWidget);
      expect(tile('a'), findsNothing);
    });

    testWidgets('les annulés sont cachés, puis barrés avec la bascule', (
      tester,
    ) async {
      await put(doc(id: 'a', number: '1/X'));
      await put(doc(id: 'b', number: '2/X', status: DocStatus.cancelled));
      await pump(tester);
      expect(tile('a'), findsOneWidget);
      expect(tile('b'), findsNothing);
      await tester.tap(find.byKey(const Key('show-cancelled')));
      await tester.pumpAndSettle();
      expect(tile('b'), findsOneWidget);
      final title = tester.widget<Text>(
        find.descendant(of: tile('b'), matching: find.text('Facture n° 2/X')),
      );
      expect(title.style?.decoration, TextDecoration.lineThrough);
      expect(
        find.descendant(of: tile('b'), matching: find.text('Annulée')),
        findsOneWidget,
      );
      // Le numéro reste visible, l'autre n'est pas barré.
      final other = tester.widget<Text>(
        find.descendant(of: tile('a'), matching: find.text('Facture n° 1/X')),
      );
      expect(other.style?.decoration, isNot(TextDecoration.lineThrough));
    });

    testWidgets('choisir le statut Annulé montre les annulés', (tester) async {
      await put(doc(id: 'a', number: '1/X'));
      await put(doc(id: 'b', number: '2/X', status: DocStatus.cancelled));
      await pump(tester);
      await tester.tap(find.byKey(const Key('filter-status')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Annulé(e)').last);
      await tester.pumpAndSettle();
      expect(tile('b'), findsOneWidget);
      expect(tile('a'), findsNothing);
    });

    testWidgets('deux documents au même numéro portent « Doublon »', (
      tester,
    ) async {
      await put(doc(id: 'a', number: '7/X/2026'));
      await put(doc(id: 'b', number: ' 7/x/2026 '));
      await put(doc(id: 'c', number: '8/X/2026'));
      await put(doc(id: 'd', type: DocType.proforma, number: '7/X/2026'));
      await pump(tester);
      expect(
        find.descendant(of: tile('a'), matching: find.text('Doublon')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: tile('b'), matching: find.text('Doublon')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: tile('c'), matching: find.text('Doublon')),
        findsNothing,
      );
      expect(
        find.descendant(of: tile('d'), matching: find.text('Doublon')),
        findsNothing,
      );
    });

    testWidgets('un devis dont la validité est dépassée porte « Expiré »', (
      tester,
    ) async {
      final sections = [
        QuoteSection(name: 'S', items: [line(100, 100)]),
      ];
      await put(
        doc(
          id: 'q1',
          type: DocType.quote,
          number: '1/D',
          sections: sections,
          validUntilMs: day(2026, 12, 1),
        ),
      );
      await put(
        doc(
          id: 'q2',
          type: DocType.quote,
          number: '2/D',
          sections: sections,
          validUntilMs: day(2026, 12, 22),
        ),
      );
      await pump(tester);
      expect(
        find.descendant(of: tile('q1'), matching: find.text('Expiré')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: tile('q2'), matching: find.text('Expiré')),
        findsNothing,
      );
    });

    testWidgets('un appui ouvre le détail du document', (tester) async {
      await put(doc(id: 'a', number: '1/X'));
      await pump(tester);
      await tester.tap(tile('a'));
      await tester.pumpAndSettle();
      expect(find.byType(DocumentDetailPage), findsOneWidget);
    });
  });

  group('cartes', () {
    testWidgets('encaissé, à encaisser et chiffre du mois par devise', (
      tester,
    ) async {
      // Tâche 2 : 180 encaissés, 70 à encaisser (100 moins 30 d'acompte).
      await put(
        doc(
          id: 'a',
          number: '1/X',
          lines: [line(300, 6000)],
          status: DocStatus.paid,
        ),
      );
      await put(
        doc(
          id: 'b',
          number: '2/X',
          lines: [line(100, 10000)],
          depositCents: 3000,
        ),
      );
      await put(
        doc(
          id: 'c',
          number: '3/X',
          currency: Currency.cdf,
          lines: [line(100, 500000)],
          dateMs: day(2026, 11, 2),
        ),
      );
      await put(
        doc(
          id: 'd',
          number: '4/X',
          lines: [line(100, 999900)],
          status: DocStatus.cancelled,
        ),
      );
      await pump(tester);
      expect(stat(tester, 'stat-collected-USD'), '180,00 \$');
      expect(stat(tester, 'stat-tocollect-USD'), '70,00 \$');
      expect(stat(tester, 'stat-turnover-USD'), '280,00 \$');
      expect(stat(tester, 'stat-tocollect-CDF'), '5 000 FC');
      expect(stat(tester, 'stat-turnover-CDF'), '0 FC');
    });

    testWidgets('sans facture, aucune carte', (tester) async {
      await put(doc(id: 'a', type: DocType.proforma, number: '1/X'));
      await pump(tester);
      expect(find.byKey(const Key('stat-collected-USD')), findsNothing);
    });
  });

  group('limite de 150 documents', () {
    Future<void> putMany(int n) async {
      for (var i = 0; i < n; i++) {
        await db
            .doc('workspaces/$_ws/documents/m$i')
            .set(
              doc(
                    id: 'm$i',
                    number: '${i + 1}/X',
                    clientName: 'Client $i',
                    dateMs: day(2026, 1, 1) + i * 86400000,
                  )
                  .copyWith(
                    createdAt: DateTime.utc(
                      2026,
                      1,
                      1,
                    ).add(Duration(minutes: i)),
                  )
                  .toMap(),
            );
      }
    }

    testWidgets(
      '150 documents lus : le dit, « Voir plus » en demande 150 de plus',
      (tester) async {
        await putMany(160);
        await pump(tester);
        expect(docs.limits, [150]);
        await scrollTo(tester, find.byKey(const Key('load-more')));
        expect(
          find.text('Les 150 documents les plus récents sont affichés.'),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('load-more')));
        await tester.pumpAndSettle();
        expect(docs.limits, [150, 300]);
        // 160 documents lus sur 300 demandés : la liste est complète.
        expect(find.byKey(const Key('limit-note')), findsNothing);
        expect(find.byKey(const Key('load-more')), findsNothing);
      },
    );

    testWidgets(
      '« Voir plus » : la mention des 150 reste tant que la suite n\'est pas là',
      (tester) async {
        await putMany(160);
        final pending = StreamController<Loaded<List<Document>>>();
        addTearDown(pending.close);
        docs.answer = (limit) =>
            limit == 150 ? docs.superWatch(_ws, 150) : pending.stream;
        await pump(tester);
        await scrollTo(tester, find.byKey(const Key('load-more')));
        await tester.tap(find.byKey(const Key('load-more')));
        await tester.pump();
        await tester.pump();
        // La lecture de 300 n'a pas répondu : les 150 lignes et leur mention
        // restent, avec la limite qui les a produites.
        expect(docs.limits, [150, 300]);
        expect(find.byKey(const Key('limit-note')), findsOneWidget);
        expect(
          find.text('Les 150 documents les plus récents sont affichés.'),
          findsOneWidget,
        );
        expect(find.byKey(const Key('documents-not-loaded')), findsNothing);
      },
    );

    testWidgets('« Voir plus » refusé : les lignes déjà lues restent', (
      tester,
    ) async {
      await putMany(160);
      docs.answer = (limit) => limit == 150
          ? docs.superWatch(_ws, 150)
          : Stream<Loaded<List<Document>>>.error(StateError('refusé'));
      await pump(tester);
      await scrollTo(tester, find.byKey(const Key('load-more')));
      await tester.tap(find.byKey(const Key('load-more')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('documents-not-loaded')), findsNothing);
      expect(find.byKey(const Key('limit-note')), findsOneWidget);
      await tester.fling(
        find.byKey(const Key('documents-list')),
        const Offset(0, 30000),
        20000,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('documents-stale')), findsOneWidget);
      expect(find.textContaining('Facture n°'), findsWidgets);
    });

    testWidgets('moins de 150 documents : aucune mention', (tester) async {
      await putMany(5);
      await pump(tester);
      expect(find.byKey(const Key('limit-note')), findsNothing);
      expect(find.byKey(const Key('load-more')), findsNothing);
    });

    testWidgets('les cartes disent qu\'elles portent sur les documents lus', (
      tester,
    ) async {
      await putMany(150);
      await pump(tester);
      expect(find.byKey(const Key('stats-partial')), findsOneWidget);
    });
  });

  group('états de lecture : jamais une liste vide trompeuse', () {
    testWidgets('en attente de la première lecture', (tester) async {
      final never = StreamController<Loaded<List<Document>>>();
      addTearDown(never.close);
      docs.answer = (_) => never.stream;
      await pump(tester, settle: false);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byKey(const Key('documents-empty')), findsNothing);
    });

    testWidgets('lecture en erreur : non chargés, pas « aucun document »', (
      tester,
    ) async {
      docs.answer = (_) => Stream.error(StateError('refusé'));
      await pump(tester);
      expect(find.byKey(const Key('documents-not-loaded')), findsOneWidget);
      expect(find.byKey(const Key('documents-empty')), findsNothing);
    });

    for (final (label, answer)
        in <(String, Stream<Loaded<List<Document>>> Function(int))>[
          ('lecture en erreur', (_) => Stream.error(StateError('refusé'))),
          (
            'liste vide du cache',
            (_) =>
                Stream.value(const Loaded<List<Document>>([], fromCache: true)),
          ),
          (
            'illisibles',
            (_) => Stream.value(const Loaded<List<Document>>([], skipped: 2)),
          ),
        ]) {
      testWidgets('$label : le gérant garde « Nouveau document »', (
        tester,
      ) async {
        docs.answer = answer;
        await pump(tester);
        expect(find.byKey(const Key('new-document')), findsOneWidget);
        expect(find.byKey(const Key('documents-more')), findsOneWidget);
      });

      testWidgets('$label : le caissier n\'a aucun menu d\'écriture', (
        tester,
      ) async {
        docs.answer = answer;
        await pump(tester, me: _cai);
        expect(find.byKey(const Key('new-document')), findsNothing);
        expect(find.byKey(const Key('documents-more')), findsNothing);
      });
    }

    testWidgets('en attente de la première lecture : le menu est là', (
      tester,
    ) async {
      final never = StreamController<Loaded<List<Document>>>();
      addTearDown(never.close);
      docs.answer = (_) => never.stream;
      await pump(tester, settle: false);
      expect(find.byKey(const Key('new-document')), findsOneWidget);
    });

    testWidgets('liste vide du cache : pas encore reçue', (tester) async {
      docs.answer = (_) =>
          Stream.value(const Loaded<List<Document>>([], fromCache: true));
      await pump(tester);
      expect(find.text(msgNotReceived), findsOneWidget);
      expect(find.byKey(const Key('documents-empty')), findsNothing);
    });

    testWidgets('liste vide mais documents illisibles : non chargés', (
      tester,
    ) async {
      docs.answer = (_) =>
          Stream.value(const Loaded<List<Document>>([], skipped: 3));
      await pump(tester);
      expect(find.byKey(const Key('documents-not-loaded')), findsOneWidget);
      expect(find.byKey(const Key('documents-empty')), findsNothing);
    });

    testWidgets('liste vide incomplète : non chargés', (tester) async {
      docs.answer = (_) =>
          Stream.value(const Loaded<List<Document>>([], incomplete: true));
      await pump(tester);
      expect(find.byKey(const Key('documents-not-loaded')), findsOneWidget);
    });

    testWidgets('liste vide du serveur : « aucun document »', (tester) async {
      await pump(tester);
      expect(find.byKey(const Key('documents-empty')), findsOneWidget);
      expect(find.textContaining('Nouveau document'), findsWidgets);
    });

    testWidgets('liste vide : le caissier n\'est pas invité à créer', (
      tester,
    ) async {
      await pump(tester, me: _cai);
      expect(find.byKey(const Key('documents-empty')), findsOneWidget);
      expect(find.textContaining('Nouveau document'), findsNothing);
    });

    testWidgets('documents du cache : avis hors ligne', (tester) async {
      docs.answer = (_) =>
          Stream.value(Loaded<List<Document>>([doc(id: 'a')], fromCache: true));
      await pump(tester);
      expect(find.byType(OfflineNotice), findsOneWidget);
      expect(tile('a'), findsOneWidget);
    });

    testWidgets('documents illisibles ignorés : la liste se dit incomplète', (
      tester,
    ) async {
      docs.answer = (_) =>
          Stream.value(Loaded<List<Document>>([doc(id: 'a')], skipped: 2));
      await pump(tester);
      expect(find.byKey(const Key('documents-skipped')), findsOneWidget);
      expect(find.byKey(const Key('stats-partial')), findsOneWidget);
    });
  });

  group('droits', () {
    testWidgets('Directeur et Chargé voient les entrées d\'écriture', (
      tester,
    ) async {
      for (final me in [_dir, _fin]) {
        await put(doc(id: 'a'));
        await pump(tester, me: me);
        expect(find.byKey(const Key('new-document')), findsOneWidget);
        expect(find.byKey(const Key('documents-more')), findsOneWidget);
      }
    });

    for (final (label, me) in [
      ('Caissier', _cai),
      (
        'Intérim hors période',
        _m(
          'i',
          Role.caissierInterim,
          from: DateTime.utc(2026, 11, 1),
          until: DateTime.utc(2026, 11, 30),
        ),
      ),
      (
        'Intérim en période',
        _m(
          'i',
          Role.caissierInterim,
          from: DateTime.utc(2026, 12, 1),
          until: DateTime.utc(2027, 1, 30),
        ),
      ),
    ]) {
      testWidgets('$label : la liste, aucune entrée d\'écriture', (
        tester,
      ) async {
        await put(doc(id: 'a'));
        await pump(tester, me: me);
        expect(tile('a'), findsOneWidget);
        expect(find.byKey(const Key('new-document')), findsNothing);
        expect(find.byKey(const Key('documents-more')), findsNothing);
        expect(find.byType(PopupMenuButton<DocType>), findsNothing);
      });
    }

    testWidgets('« Nouveau document » ouvre le formulaire du type choisi', (
      tester,
    ) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('new-document')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('new-quote')));
      await tester.pumpAndSettle();
      final form = tester.widget<DocumentFormPage>(
        find.byType(DocumentFormPage),
      );
      expect(form.type, DocType.quote);
      expect(form.editing, isNull);
    });

    testWidgets(
      'le menu ouvre le répertoire, la numérotation et les réglages',
      (tester) async {
        await pump(tester);
        Future<void> choose(String key) async {
          await tester.tap(find.byKey(const Key('documents-more')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(Key(key)));
          await tester.pumpAndSettle();
        }

        await choose('menu-directory');
        expect(find.byType(DirectoryPage), findsOneWidget);
        expect(find.text('Clients et articles'), findsWidgets);
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        await choose('menu-numbering');
        expect(find.byType(NumberingSheet), findsOneWidget);
        await tester.tap(find.text('Fermer'));
        await tester.pumpAndSettle();
        await choose('menu-settings');
        expect(find.byType(DocSettingsSheet), findsOneWidget);
      },
    );
  });

  group('mise en page', () {
    for (final size in [const Size(400, 800), const Size(1000, 800)]) {
      for (final scale in [1.0, 1.6]) {
        testWidgets('150 documents, noms très longs : $size, échelle $scale', (
          tester,
        ) async {
          for (var i = 0; i < 150; i++) {
            await db
                .doc('workspaces/$_ws/documents/m$i')
                .set(
                  doc(
                        id: 'm$i',
                        type: DocType.values[i % 3],
                        number: i % 2 == 0
                            ? '${i ~/ 2}/DR-RTCMALI/2026'
                            : '${i}0001/DIRECTION/RTC-MALI/2026',
                        clientName:
                            'Organisation non gouvernementale de très longue dénomination $i ' *
                            2,
                        dateMs: day(2026, 1, 1) + i * 86400000,
                        currency: i % 4 == 0 ? Currency.cdf : Currency.usd,
                        lines: [line(100, 99999999999)],
                        sections: i % 3 == 2
                            ? [
                                QuoteSection(
                                  name: 'S',
                                  items: [line(100, 100)],
                                ),
                              ]
                            : const [],
                        validUntilMs: i % 3 == 2 ? day(2026, 2, 1) : null,
                        status: i % 7 == 0 ? DocStatus.cancelled : null,
                      )
                      .copyWith(
                        createdAt: DateTime.utc(
                          2026,
                          1,
                          1,
                        ).add(Duration(minutes: i)),
                        lines: i % 3 == 2 ? const [] : null,
                      )
                      .toMap(),
                );
          }
          await pump(tester, size: size, scale: scale);
          expect(tester.takeException(), isNull);
          await scrollTo(tester, find.byKey(const Key('show-cancelled')));
          await tester.tap(find.byKey(const Key('show-cancelled')));
          await tester.pumpAndSettle();
          await tester.drag(
            find.byKey(const Key('documents-list')),
            const Offset(0, -3000),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('cibles tactiles d\'au moins 48 px', (tester) async {
      await put(doc(id: 'a'));
      await pump(tester);
      for (final k in ['new-document', 'documents-more', 'show-cancelled']) {
        expect(
          tester.getSize(find.byKey(Key(k))).height,
          greaterThanOrEqualTo(48),
          reason: k,
        );
      }
      expect(tester.getSize(tile('a')).height, greaterThanOrEqualTo(48));
    });
  });
}
