import 'dart:async';
import 'dart:typed_data';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf/pdf.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/directory_repository.dart';
import 'package:livre_de_caisse/data/document_outbox.dart';
import 'package:livre_de_caisse/data/document_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/domain/article.dart';
import 'package:livre_de_caisse/domain/client.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/document_ops.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/organization.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/document_form.dart';
import 'package:livre_de_caisse/ui/team_page.dart' show PickDate;

import '../helpers/flaky_prefs.dart';
import '../domain/doc_fixtures.dart';
import '../helpers/whole_text.dart';

const _ws = 'w1';
const _docs = 'workspaces/$_ws/documents';

const _model =
    'Le numéro doit suivre le modèle 0146/DR-RTC-MALI/2026 : quatre chiffres, '
    '/DR-RTC-MALI/, puis l\'année.';

/// Midi, heure de l'appareil : le jour est le même dans tous les fuseaux.
final _noon = DateTime(2026, 12, 22, 12);

Member _m(String uid, Role role) => Member(
  uid: uid,
  displayName: 'Nom $uid',
  email: '$uid@radio.cd',
  role: role,
);

final _dir = _m('dir', Role.directeur);

Finder field(String key) => find.descendant(
  of: find.byKey(Key(key)),
  matching: find.byType(EditableText),
);

String fieldText(WidgetTester t, String key) =>
    t.widget<EditableText>(field(key)).controller.text;

String textOf(WidgetTester t, String key) =>
    (t.widget(find.byKey(Key(key))) as Text).data!;

class _LateOrgs extends OrganizationRepository {
  _LateOrgs(super.db);

  Stream<Loaded<Organization?>> Function()? org;

  @override
  Stream<Loaded<Organization?>> watchLoaded(String ws) =>
      org?.call() ?? super.watchLoaded(ws);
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

class _CountingDirectory extends DirectoryRepository {
  _CountingDirectory(super.db);

  int reads = 0;

  @override
  Stream<Loaded<List<Client>>> watchClients(String ws) {
    reads++;
    return super.watchClients(ws);
  }

  @override
  Stream<Loaded<List<Article>>> watchArticles(String ws) {
    reads++;
    return super.watchArticles(ws);
  }
}

class _StubDocs extends DocumentRepository {
  _StubDocs(super.db, super.audit, super.directory, {super.now});

  int creates = 0, updates = 0, suggests = 0;
  Document? lastDraft;
  void Function()? sent;
  void Function(String)? createdCb;
  Completer<String> created = Completer<String>();

  @override
  Future<String?> suggestNumber(String ws, DocType t, int dateMs) {
    suggests++;
    return super.suggestNumber(ws, t, dateMs);
  }

  @override
  Future<String> create(
    String ws,
    Member by,
    Document draft, {
    void Function()? onSent,
    void Function(String id)? onCreated,
  }) {
    creates++;
    lastDraft = draft;
    sent = onSent;
    createdCb = onCreated;
    return created.future;
  }
}

/// Les propositions de numéro attendent la main du test.
class _GatedDocs extends DocumentRepository {
  _GatedDocs(super.db, super.audit, super.directory, {super.now});

  final asked = <int>[];
  final gates = <Completer<String?>>[];

  @override
  Future<String?> suggestNumber(String ws, DocType t, int dateMs) {
    asked.add(dateMs);
    final c = Completer<String?>();
    gates.add(c);
    return c.future;
  }
}

void main() {
  late FakeFirebaseFirestore db;
  late _CountingDirectory directory;
  late DocumentRepository docs;
  late OrganizationRepository orgs;
  late List<Future<Uint8List> Function(PdfPageFormat)> builds;
  String? result;
  var closed = false;

  setUp(() {
    db = FakeFirebaseFirestore();
    directory = _CountingDirectory(db);
    docs = DocumentRepository(
      db,
      AuditLog(db),
      directory,
      now: () => _noon,
      outbox: DocumentOutbox(FlakyPrefs()),
    );
    orgs = OrganizationRepository(db);
    builds = [];
    result = null;
    closed = false;
  });

  Widget fakeView(
    BuildContext context,
    Future<Uint8List> Function(PdfPageFormat) build,
  ) {
    builds.add(build);
    return const Center(child: Text('APERCU'));
  }

  Future<void> open(
    WidgetTester tester, {
    DocType type = DocType.invoice,
    Document? editing,
    Document? template,
    Member? me,
    DocumentRepository? repo,
    Size size = const Size(400, 800),
    double scale = 1,
    PickDate? pickDate,
    void Function(Future<String>)? onWritten,
    bool currencyLocked = false,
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
              body: Center(
                child: ElevatedButton(
                  key: const Key('open'),
                  onPressed: () async {
                    result = await showDocumentForm(
                      context,
                      type: type,
                      editing: editing,
                      template: template,
                      me: me ?? _dir,
                      workspaceId: _ws,
                      documents: repo ?? docs,
                      directory: directory,
                      organizations: orgs,
                      pickDate: pickDate,
                      onWritten: onWritten,
                      currencyLocked: currencyLocked,
                      previewBuilder: fakeView,
                      now: () => _noon,
                    );
                    closed = true;
                  },
                  child: const Text('Ouvrir'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open')));
    await tester.pumpAndSettle();
  }

  Future<void> fillLine(
    WidgetTester tester,
    int i,
    String qty,
    String name,
    String price,
  ) async {
    await tester.enterText(field('line-qty-$i'), qty);
    await tester.enterText(field('line-designation-$i'), name);
    await tester.enterText(field('line-price-$i'), price);
    await tester.pump();
  }

  Future<void> setClient(WidgetTester tester, String name) async {
    await tester.enterText(field('doc-client'), name);
    await tester.pump();
  }

  /// Fait défiler jusqu'au bouton du corps du formulaire (la barre du bas en
  /// cache une partie) puis l'appuie.
  Future<void> tapVisible(WidgetTester tester, String key) async {
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(Key(key)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  /// Laisse passer le temps sans attendre la fin du cercle d'attente.
  Future<void> settleSoft(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  bool canSave(WidgetTester tester) =>
      tester
          .widget<FilledButton>(find.byKey(const Key('doc-save')))
          .onPressed !=
      null;

  Future<void> save(WidgetTester tester) async {
    await tester.pump();
    await tester.tap(find.byKey(const Key('doc-save')));
    await tester.pumpAndSettle();
  }

  Future<List<Document>> stored() async {
    final snap = await db.collection(_docs).get();
    return [
      for (final d in snap.docs)
        Document.fromMap(d.id, Map<String, Object?>.from(d.data())),
    ];
  }

  Future<void> seed(Document d) => db.doc('$_docs/${d.id}').set(d.toMap());

  Future<void> seedClient(
    String id,
    String name, [
    ClientKind kind = ClientKind.customer,
  ]) => db.doc('workspaces/$_ws/clients/$id').set({
    'name': name,
    'address': '',
    'phone': '',
    'kind': kind.name,
  });

  Future<void> fillValidInvoice(WidgetTester tester) async {
    await setClient(tester, 'Étoile ONG');
    await fillLine(tester, 0, '2', 'Câble', '10');
  }

  group('numéro, date et enregistrement', () {
    testWidgets('la date vaut aujourd\'hui et s\'écrit à minuit UTC', (
      tester,
    ) async {
      await open(tester);
      expect(find.text('Date : 22/12/2026'), findsOneWidget);
      await fillValidInvoice(tester);
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await tester.pump();
      await save(tester);
      final saved = (await stored()).single;
      expect(saved.dateMs, day(2026, 12, 22));
      expect(saved.dateMs % 86400000, 0);
    });

    testWidgets('le numéro est proposé après le dernier, et modifiable', (
      tester,
    ) async {
      await seed(doc(id: 'p1', number: '145/DR/2026'));
      await open(tester);
      expect(fieldText(tester, 'doc-number'), '0146/DR-RTC-MALI/2026');
      await tester.enterText(field('doc-number'), '0200/DR-RTC-MALI/2026');
      await tester.pump();
      await fillValidInvoice(tester);
      await save(tester);
      final all = await stored();
      expect(
        all.map((d) => d.number),
        containsAll(['145/DR/2026', '0200/DR-RTC-MALI/2026']),
      );
    });

    testWidgets(
      'sans numéro précédent ni départ : champ vide, « Saisissez le premier '
      'numéro » et Enregistrer inactif',
      (tester) async {
        await open(tester);
        expect(fieldText(tester, 'doc-number'), '');
        expect(find.text('Saisissez le premier numéro.'), findsOneWidget);
        await fillValidInvoice(tester);
        expect(canSave(tester), isFalse);
        expect(find.byKey(const Key('form-problem')), findsOneWidget);
        await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
        await tester.pump();
        expect(canSave(tester), isTrue);
        await tester.pumpAndSettle();
        expect(find.text('Saisissez le premier numéro.'), findsNothing);
      },
    );

    testWidgets('jamais « 1 » par défaut quand la proposition est inconnue', (
      tester,
    ) async {
      await open(tester);
      expect(fieldText(tester, 'doc-number'), isNot('1'));
      expect(fieldText(tester, 'doc-number'), '');
    });

    testWidgets(
      'un numéro déjà pris : message clair, rien d\'écrit, formulaire '
      'gardé',
      (tester) async {
        const taken = '0145/DR-RTC-MALI/2026';
        await seed(doc(id: 'p1', number: taken));
        await open(tester);
        await fillValidInvoice(tester);
        await tester.enterText(field('doc-number'), taken);
        await tester.pump();
        await save(tester);
        expect(
          find.text('Ce numéro est déjà utilisé pour une facture.'),
          findsOneWidget,
        );
        expect(find.byKey(const Key('doc-number')), findsOneWidget);
        expect((await stored()), hasLength(1));
        expect(closed, isFalse);
        // corriger le numéro rend l'enregistrement possible
        await tester.enterText(field('doc-number'), '0146/DR-RTC-MALI/2026');
        await tester.pump();
        expect(canSave(tester), isTrue);
        await save(tester);
        expect(await stored(), hasLength(2));
      },
    );

    testWidgets('facture : le modèle est montré, un autre format est refusé '
        'sous le champ', (tester) async {
      await open(tester);
      TextField number() => tester.widget<TextField>(
        find.descendant(
          of: find.byKey(const Key('doc-number')),
          matching: find.byType(TextField),
        ),
      );
      expect(number().decoration!.hintText, '0146/DR-RTC-MALI/2026');
      await fillValidInvoice(tester);
      await tester.enterText(field('doc-number'), '146/DR-RTCMALI/2026');
      await tester.pump();
      expect(number().decoration!.errorText, _model);
      expect(canSave(tester), isFalse);
      await tester.enterText(field('doc-number'), ' 0146/DR-RTC-MALI/2026 ');
      await tester.pump();
      expect(number().decoration!.errorText, isNull);
      await save(tester);
      expect((await stored()).single.number, '0146/DR-RTC-MALI/2026');
    });

    for (final type in [DocType.proforma, DocType.quote]) {
      testWidgets('${type.code} : aucun modèle imposé', (tester) async {
        await open(tester, type: type);
        await tester.enterText(field('doc-number'), '12/X');
        await tester.pump();
        expect(find.text(_model), findsNothing);
        expect(find.text('0146/DR-RTC-MALI/2026'), findsNothing);
      });
    }

    testWidgets('un numéro de plus de 60 caractères est refusé', (
      tester,
    ) async {
      await open(tester);
      await fillValidInvoice(tester);
      await tester.enterText(field('doc-number'), 'x' * 61);
      await tester.pump();
      expect(canSave(tester), isFalse);
      expect(find.textContaining('dépasser 60'), findsWidgets);
    });

    testWidgets('le sélecteur rend un jour local : on garde année, mois et '
        'jour à minuit UTC', (tester) async {
      await seed(doc(id: 'p1', number: '145/DR/2026'));
      await open(
        tester,
        pickDate: (context, {required initial, required help}) async =>
            DateTime(2026, 12, 31, 23, 30),
      );
      await tapVisible(tester, 'doc-date');
      expect(find.text('Date : 31/12/2026'), findsOneWidget);
      await fillValidInvoice(tester);
      await save(tester);
      final saved = (await stored()).firstWhere((d) => d.id != 'p1');
      expect(saved.dateMs, day(2026, 12, 31));
    });

    testWidgets('changer d\'année repropose un numéro tant qu\'il n\'est pas '
        'modifié', (tester) async {
      await seed(doc(id: 'p1', number: '145/DR/2026'));
      await open(
        tester,
        pickDate: (context, {required initial, required help}) async =>
            DateTime(2027, 1, 2),
      );
      expect(fieldText(tester, 'doc-number'), '0146/DR-RTC-MALI/2026');
      await tapVisible(tester, 'doc-date');
      expect(fieldText(tester, 'doc-number'), '0001/DR-RTC-MALI/2027');
    });

    testWidgets('un numéro saisi n\'est jamais remplacé par une proposition', (
      tester,
    ) async {
      await seed(doc(id: 'p1', number: '145/DR/2026'));
      await open(
        tester,
        pickDate: (context, {required initial, required help}) async =>
            DateTime(2027, 1, 2),
      );
      await tester.enterText(field('doc-number'), 'MON-NUMERO');
      await tester.pump();
      await tapVisible(tester, 'doc-date');
      expect(fieldText(tester, 'doc-number'), 'MON-NUMERO');
    });
  });

  group('proposition de numéro en cours', () {
    testWidgets('enregistrer est bloqué tant que la nouvelle année se '
        'cherche', (tester) async {
      final gated = _GatedDocs(db, AuditLog(db), directory, now: () => _noon);
      await open(
        tester,
        repo: gated,
        pickDate: (context, {required initial, required help}) async =>
            DateTime(2027, 1, 2),
      );
      gated.gates[0].complete('0146/DR-RTC-MALI/2026');
      await tester.pumpAndSettle();
      expect(fieldText(tester, 'doc-number'), '0146/DR-RTC-MALI/2026');
      await fillValidInvoice(tester);
      expect(canSave(tester), isTrue);
      await tapVisible(tester, 'doc-date');
      expect(gated.asked, hasLength(2));
      expect(canSave(tester), isFalse);
      expect(find.byKey(const Key('form-problem')), findsOneWidget);
      gated.gates[1].complete('0001/DR-RTC-MALI/2027');
      await tester.pumpAndSettle();
      expect(fieldText(tester, 'doc-number'), '0001/DR-RTC-MALI/2027');
      expect(canSave(tester), isTrue);
    });

    testWidgets('une date changée pendant la première proposition en '
        'redemande une, et la réponse périmée est ignorée', (tester) async {
      final gated = _GatedDocs(db, AuditLog(db), directory, now: () => _noon);
      await open(
        tester,
        repo: gated,
        pickDate: (context, {required initial, required help}) async =>
            DateTime(2027, 1, 2),
      );
      expect(gated.asked, hasLength(1));
      await fillValidInvoice(tester);
      await tapVisible(tester, 'doc-date');
      expect(gated.asked, hasLength(2));
      expect(gated.asked[1], day(2027, 1, 2));
      gated.gates[0].complete('0146/DR-RTC-MALI/2026');
      await tester.pumpAndSettle();
      expect(fieldText(tester, 'doc-number'), '', reason: 'réponse périmée');
      expect(canSave(tester), isFalse);
      gated.gates[1].complete('0001/DR-RTC-MALI/2027');
      await tester.pumpAndSettle();
      expect(fieldText(tester, 'doc-number'), '0001/DR-RTC-MALI/2027');
      expect(canSave(tester), isTrue);
    });

    testWidgets('un numéro saisi pendant la proposition n\'est pas écrasé', (
      tester,
    ) async {
      final gated = _GatedDocs(db, AuditLog(db), directory, now: () => _noon);
      await open(tester, repo: gated);
      await tester.enterText(field('doc-number'), 'MIEN');
      await tester.pump();
      gated.gates[0].complete('0146/DR-RTC-MALI/2026');
      await tester.pumpAndSettle();
      expect(fieldText(tester, 'doc-number'), 'MIEN');
    });
  });

  group('client', () {
    testWidgets('un client du répertoire remplit le nom et garde son '
        'identifiant', (tester) async {
      await seedClient('c1', 'Étoile ONG');
      await open(tester);
      await tester.enterText(field('doc-client'), 'etoile');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('typeahead-option-0')));
      await tester.pumpAndSettle();
      expect(fieldText(tester, 'doc-client'), 'Étoile ONG');
      await fillLine(tester, 0, '1', 'Câble', '10');
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await tester.pump();
      await save(tester);
      final saved = (await stored()).single;
      expect(saved.clientId, 'c1');
      expect(saved.clientName, 'Étoile ONG');
    });

    testWidgets('les fournisseurs seuls ne sont pas proposés', (tester) async {
      await seedClient('c1', 'Kindu Radio');
      await seedClient('c2', 'Kindu Papeterie', ClientKind.supplier);
      await seedClient('c3', 'Kindu Services', ClientKind.both);
      await open(tester);
      await tester.enterText(field('doc-client'), 'kindu');
      await tester.pumpAndSettle();
      expect(find.text('Kindu Radio'), findsOneWidget);
      expect(find.text('Kindu Services'), findsOneWidget);
      expect(find.text('Kindu Papeterie'), findsNothing);
    });

    testWidgets('modifier le nom après un choix oublie l\'identifiant', (
      tester,
    ) async {
      await seedClient('c1', 'Étoile ONG');
      await open(tester);
      await tester.enterText(field('doc-client'), 'etoile');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('typeahead-option-0')));
      await tester.pumpAndSettle();
      await tester.enterText(field('doc-client'), 'Étoile ONG Sud');
      await tester.pump();
      await fillLine(tester, 0, '1', 'Câble', '10');
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await tester.pump();
      await save(tester);
      final saved = (await stored()).single;
      expect(saved.clientName, 'Étoile ONG Sud');
      expect(saved.clientId, isNot('c1'));
      final clients = await db.collection('workspaces/$_ws/clients').get();
      expect(
        clients.docs.map((d) => d.data()['name']),
        containsAll(['Étoile ONG', 'Étoile ONG Sud']),
      );
    });

    testWidgets('un nom nouveau est accepté', (tester) async {
      await open(tester);
      await fillValidInvoice(tester);
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await tester.pump();
      expect(canSave(tester), isTrue);
      await save(tester);
      expect((await stored()).single.clientName, 'Étoile ONG');
    });

    testWidgets('facture sans client refusée, devis sans client accepté', (
      tester,
    ) async {
      await open(tester);
      await fillLine(tester, 0, '1', 'Câble', '10');
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await tester.pump();
      expect(canSave(tester), isFalse);
      expect(find.textContaining('Indiquez le client.'), findsWidgets);
    });

    testWidgets('nom de client de plus de 120 caractères refusé', (
      tester,
    ) async {
      await open(tester);
      await fillLine(tester, 0, '1', 'Câble', '10');
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await setClient(tester, 'x' * 121);
      expect(canSave(tester), isFalse);
      expect(find.textContaining('120'), findsWidgets);
    });
  });

  group('lignes et totaux', () {
    testWidgets('le P.T de la ligne et le total suivent la frappe', (
      tester,
    ) async {
      await open(tester);
      await fillLine(tester, 0, '2,5 m', 'Câble', '10,10');
      expect(textOf(tester, 'line-total-0'), formatMoney(2525, Currency.cdf));
      expect(textOf(tester, 'total-total'), formatMoney(2525, Currency.cdf));
      expect(
        textOf(tester, 'bar-total'),
        'Total : ${formatMoney(2525, Currency.cdf)}',
      );
      await tapVisible(tester, 'line-add');
      await fillLine(tester, 1, '1', 'Prise', '3,33');
      expect(textOf(tester, 'total-subtotal'), formatMoney(2858, Currency.cdf));
    });

    testWidgets(
      'remise masquée tant qu\'elle n\'est pas activée, sans acompte',
      (tester) async {
        await open(tester);
        expect(find.byKey(const Key('doc-discount')), findsNothing);
        await tapVisible(tester, 'doc-discount-switch');
        expect(find.byKey(const Key('doc-discount')), findsOneWidget);
        expect(find.byKey(const Key('doc-deposit-switch')), findsNothing);
        expect(find.textContaining('compte versé'), findsNothing);
      },
    );

    testWidgets('remise et total en centimes exacts', (tester) async {
      await open(tester);
      await fillValidInvoice(tester);
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await tapVisible(tester, 'doc-discount-switch');
      await tester.enterText(field('doc-discount'), '2,50');
      await tester.pump();
      expect(textOf(tester, 'total-subtotal'), formatMoney(2000, Currency.cdf));
      expect(textOf(tester, 'total-discount'), formatMoney(-250, Currency.cdf));
      expect(textOf(tester, 'total-total'), formatMoney(1750, Currency.cdf));
      await save(tester);
      final saved = (await stored()).single;
      expect(saved.discountCents, 250);
      expect(saved.totalCents, 1750);
    });

    testWidgets('une remise désactivée n\'est pas enregistrée', (tester) async {
      await open(tester);
      await fillValidInvoice(tester);
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await tapVisible(tester, 'doc-discount-switch');
      await tester.enterText(field('doc-discount'), '5');
      await tapVisible(tester, 'doc-discount-switch');
      await save(tester);
      final saved = (await stored()).single;
      expect(saved.discountCents, 0);
      expect(saved.totalCents, 2000);
    });

    testWidgets('le montant en lettres suit les réglages et se désactive', (
      tester,
    ) async {
      await db.doc('workspaces/$_ws/docSettings/main').set({
        'showWordsDefault': false,
        'strikeEmptyRows': true,
        'signOffLabel': 'POUR LA RADIO MALI',
      });
      await open(tester);
      var sw = tester.widget<SwitchListTile>(
        find.byKey(const Key('doc-words')),
      );
      expect(sw.value, isFalse);
      await tapVisible(tester, 'doc-words');
      sw = tester.widget<SwitchListTile>(find.byKey(const Key('doc-words')));
      expect(sw.value, isTrue);
      await tapVisible(tester, 'doc-words');
      await fillValidInvoice(tester);
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await save(tester);
      expect((await stored()).single.showWords, isFalse);
    });

    testWidgets('montant en lettres coché par défaut sans réglage', (
      tester,
    ) async {
      await open(tester);
      expect(
        tester.widget<SwitchListTile>(find.byKey(const Key('doc-words'))).value,
        isTrue,
      );
    });

    testWidgets('Enregistrer reste inactif sans ligne', (tester) async {
      await open(tester);
      await setClient(tester, 'Étoile ONG');
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await tester.pump();
      expect(canSave(tester), isFalse);
      expect(
        find.textContaining('Ajoutez au moins une ligne.'),
        findsOneWidget,
      );
    });

    testWidgets('quantité nulle ou prix nul : inactif, message sur le champ', (
      tester,
    ) async {
      await open(tester);
      await setClient(tester, 'Étoile ONG');
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await fillLine(tester, 0, '0', 'Câble', '10');
      expect(canSave(tester), isFalse);
      expect(
        find.text('La quantité doit être supérieure à zéro.'),
        findsWidgets,
      );
      await fillLine(tester, 0, '1', 'Câble', '0');
      expect(canSave(tester), isFalse);
      expect(
        find.text('Le prix unitaire doit être supérieur à zéro.'),
        findsWidgets,
      );
      await fillLine(tester, 0, '1', 'Câble', '1');
      expect(canSave(tester), isTrue);
    });

    testWidgets('remise plus grande que le sous-total', (tester) async {
      await open(tester);
      await fillValidInvoice(tester);
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await tapVisible(tester, 'doc-discount-switch');
      await tester.enterText(field('doc-discount'), '20,01');
      await tester.pump();
      expect(canSave(tester), isFalse);
      expect(
        find.textContaining('La remise dépasse le sous-total'),
        findsWidgets,
      );
      // la remise égale au sous-total est permise
      await tester.enterText(field('doc-discount'), '20');
      await tester.pump();
      expect(canSave(tester), isTrue);
    });

    testWidgets('total au-dessus du maximum, chaque ligne étant permise', (
      tester,
    ) async {
      await open(tester);
      await setClient(tester, 'Étoile ONG');
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await fillLine(tester, 0, '1', 'A', '600000000');
      await tapVisible(tester, 'line-add');
      await fillLine(tester, 1, '1', 'B', '600000000');
      expect(canSave(tester), isFalse);
      expect(find.byKey(const Key('total-error')), findsOneWidget);
      expect(find.textContaining('Le total dépasse le maximum'), findsWidgets);
    });

    testWidgets('mention libre de plus de 500 caractères refusée', (
      tester,
    ) async {
      await open(tester);
      await fillValidInvoice(tester);
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await tester.ensureVisible(find.byKey(const Key('doc-footnote')));
      await tester.pumpAndSettle();
      await tester.enterText(field('doc-footnote'), 'x' * 501);
      await tester.pump();
      expect(canSave(tester), isFalse);
      await tester.enterText(field('doc-footnote'), 'x' * 500);
      await tester.pump();
      expect(canSave(tester), isTrue);
    });

    testWidgets(
      'désignations, client et mention sont rognés à l\'enregistrement',
      (tester) async {
        await open(tester);
        await setClient(tester, '  Étoile ONG  ');
        await tester.enterText(field('doc-number'), ' 0001/DR-RTC-MALI/2026 ');
        await fillLine(tester, 0, '1', '  Câble  ', '10');
        await save(tester);
        final saved = (await stored()).single;
        expect(saved.clientName, 'Étoile ONG');
        expect(saved.number, '0001/DR-RTC-MALI/2026');
        expect(saved.lines.single.designation, 'Câble');
      },
    );

    testWidgets('devise par défaut : le franc congolais, à l\'écran et '
        'enregistré', (tester) async {
      await open(tester);
      await setClient(tester, 'Étoile ONG');
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await fillLine(tester, 0, '1', 'Spot', '280000');
      expect(find.text('Prix unitaire (CDF)'), findsOneWidget);
      await save(tester);
      final saved = (await stored()).single;
      expect(saved.currency, Currency.cdf);
      expect(saved.totalCents, 28000000);
    });

    testWidgets('devise : le prix et le total suivent le choix', (
      tester,
    ) async {
      await open(tester);
      await fillValidInvoice(tester);
      await tester.ensureVisible(find.text('USD'));
      await tester.tap(find.text('USD'));
      await tester.pumpAndSettle();
      expect(textOf(tester, 'total-total'), formatMoney(2000, Currency.usd));
      expect(find.text('Prix unitaire (USD)'), findsOneWidget);
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await save(tester);
      expect((await stored()).single.currency, Currency.usd);
    });

    testWidgets('changer de devise prévient que les prix ne sont pas '
        'convertis', (tester) async {
      final notice = find.byKey(const Key('doc-currency-notice'));
      Future<void> pick(String code) async {
        await tester.ensureVisible(find.text(code));
        await tester.tap(find.text(code));
        await tester.pumpAndSettle();
      }

      await open(tester, scale: 1.6);
      // Aucun prix saisi : rien à dire.
      await pick('USD');
      expect(notice, findsNothing);
      await pick('CDF');
      await fillLine(tester, 0, '1', 'Spot', '95');
      expect(notice, findsNothing);
      await pick('USD');
      expect(
        tester.widget<Text>(notice).data,
        'Les prix saisis ne sont pas convertis : ils sont maintenant en USD.',
      );
      expect(fieldText(tester, 'line-price-0'), '95');
      await pick('CDF');
      expect(tester.widget<Text>(notice).data, contains('maintenant en CDF'));
      expect(tester.takeException(), isNull);
      // Plus de prix : l'avis n'a plus d'objet.
      await tester.enterText(field('line-price-0'), '');
      await tester.pumpAndSettle();
      expect(notice, findsNothing);
    });

    testWidgets('facture déjà payée : la devise est bloquée, et dit pourquoi', (
      tester,
    ) async {
      SegmentedButton<Currency> button() =>
          tester.widget(find.byKey(const Key('doc-currency')));
      const why =
          'La devise ne change plus : cette facture a déjà un paiement.';
      await open(tester, editing: doc(), currencyLocked: true, scale: 1.6);
      expect(button().onSelectionChanged, isNull);
      expect(button().selected, {Currency.usd});
      expect(find.text(why), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await open(tester, editing: doc());
      expect(button().onSelectionChanged, isNotNull);
      expect(find.text(why), findsNothing);
    });

    testWidgets('changer de devise prévient aussi dans un devis', (
      tester,
    ) async {
      await open(tester, type: DocType.quote);
      await tester.enterText(field('s0-line-price-0'), '50');
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('USD'));
      await tester.tap(find.text('USD'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('doc-currency-notice')), findsOneWidget);
    });
  });

  group('succès seulement après l\'envoi', () {
    testWidgets('rien n\'est annoncé ni fermé avant onSent ; erreur tardive '
        'affichée ensuite', (tester) async {
      final stub = _StubDocs(db, AuditLog(db), directory, now: () => _noon);
      await open(tester, repo: stub);
      await fillValidInvoice(tester);
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await tester.pump();
      await tester.tap(find.byKey(const Key('doc-save')));
      await settleSoft(tester);
      expect(stub.creates, 1);
      expect(find.byKey(const Key('doc-number')), findsOneWidget);
      expect(find.textContaining('enregistrée'), findsNothing);
      expect(closed, isFalse);
      // pendant l'enregistrement, le bouton est inactif
      expect(canSave(tester), isFalse);

      stub.sent!();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('doc-number')), findsNothing);
      expect(closed, isTrue);
      expect(
        find.text('Facture n° 0001/DR-RTC-MALI/2026 enregistrée.'),
        findsOneWidget,
      );

      stub.created.completeError(const DocumentException('Le serveur refuse.'));
      await tester.pumpAndSettle();
      expect(find.textContaining('le serveur refuse.'), findsOneWidget);
    });

    testWidgets('double appui : une seule écriture', (tester) async {
      final stub = _StubDocs(db, AuditLog(db), directory, now: () => _noon);
      await open(tester, repo: stub);
      await fillValidInvoice(tester);
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await tester.pump();
      await tester.tap(find.byKey(const Key('doc-save')));
      await tester.tap(find.byKey(const Key('doc-save')));
      await settleSoft(tester);
      expect(stub.creates, 1);
    });

    testWidgets('l\'identifiant créé est rendu', (tester) async {
      await open(tester);
      await fillValidInvoice(tester);
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await save(tester);
      expect(closed, isTrue);
      expect(result, (await stored()).single.id);
    });

    testWidgets(
      'l\'identifiant est rendu à la remise du lot, sans réponse du serveur ; '
      'onWritten suit la fin de l\'écriture',
      (tester) async {
        final stub = _StubDocs(db, AuditLog(db), directory, now: () => _noon);
        Future<String>? written;
        await open(tester, repo: stub, onWritten: (f) => written = f);
        await fillValidInvoice(tester);
        await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
        await tester.pump();
        await tester.tap(find.byKey(const Key('doc-save')));
        await settleSoft(tester);
        expect(closed, isFalse);
        stub.createdCb!('nouveau-id');
        stub.sent!();
        await tester.pumpAndSettle();
        expect(closed, isTrue);
        expect(result, 'nouveau-id', reason: 'le serveur n\'a pas répondu');
        expect(written, isNotNull, reason: 'onWritten est appelé');
        var done = false;
        unawaited(written!.then((_) => done = true));
        await tester.pump();
        expect(done, isFalse);
        stub.created.complete('nouveau-id');
        await tester.pump();
        await tester.pump();
        expect(done, isTrue);
        expect(await written, 'nouveau-id');
      },
    );

    testWidgets('Aperçu est inactif pendant l\'enregistrement', (tester) async {
      final stub = _StubDocs(db, AuditLog(db), directory, now: () => _noon);
      await open(tester, repo: stub);
      await fillValidInvoice(tester);
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await tester.pump();
      expect(
        tester
            .widget<OutlinedButton>(find.byKey(const Key('doc-preview')))
            .onPressed,
        isNotNull,
      );
      await tester.tap(find.byKey(const Key('doc-save')));
      await settleSoft(tester);
      expect(
        tester
            .widget<OutlinedButton>(find.byKey(const Key('doc-preview')))
            .onPressed,
        isNull,
      );
    });

    testWidgets('onSent ferme le formulaire, pas la page posée par-dessus', (
      tester,
    ) async {
      final stub = _StubDocs(db, AuditLog(db), directory, now: () => _noon);
      await open(tester, repo: stub);
      await fillValidInvoice(tester);
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await tester.pump();
      await tester.tap(find.byKey(const Key('doc-save')));
      await settleSoft(tester);
      final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
      unawaited(
        nav.push<void>(
          MaterialPageRoute(
            builder: (_) => const Scaffold(body: Text('PAGE PAR-DESSUS')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      stub.createdCb!('x1');
      stub.sent!();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('doc-number')), findsNothing);
      expect(find.text('PAGE PAR-DESSUS'), findsOneWidget);
      expect(result, 'x1');
    });

    testWidgets('un refus avant l\'envoi garde le formulaire et le message', (
      tester,
    ) async {
      final stub = _StubDocs(db, AuditLog(db), directory, now: () => _noon);
      await open(tester, repo: stub);
      await fillValidInvoice(tester);
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await tester.pump();
      await tester.tap(find.byKey(const Key('doc-save')));
      await settleSoft(tester);
      stub.created.completeError(const DocumentException('Refusé net.'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('doc-number')), findsOneWidget);
      expect(find.text('Refusé net.'), findsOneWidget);
      expect(canSave(tester), isTrue);
    });
  });

  group('devis', () {
    testWidgets('titre par défaut, client facultatif, rubriques et total', (
      tester,
    ) async {
      await open(tester, type: DocType.quote);
      expect(fieldText(tester, 'doc-title'), 'ÉTAT DE BESOIN');
      await tester.enterText(field('doc-number'), '5/DR/2026');
      await tester.enterText(field('doc-subject'), 'Matériel de studio');
      await tester.enterText(field('doc-intro'), 'Veuillez trouver…');
      await tester.enterText(field('section-name-0'), 'Studio');
      await tester.pump();
      await tester.enterText(field('s0-line-qty-0'), '2');
      await tester.enterText(field('s0-line-designation-0'), 'Micro');
      await tester.enterText(field('s0-line-price-0'), '50');
      await tester.pump();
      expect(canSave(tester), isTrue);
      expect(
        textOf(tester, 'quote-grand-total'),
        formatMoney(10000, Currency.cdf),
      );
      await save(tester);
      final saved = (await stored()).single;
      expect(saved.type, DocType.quote);
      expect(saved.status, DocStatus.sent);
      expect(saved.clientName, '');
      expect(saved.title, 'ÉTAT DE BESOIN');
      expect(saved.subject, 'Matériel de studio');
      expect(saved.intro, 'Veuillez trouver…');
      expect(saved.lines, isEmpty);
      expect(saved.sections.single.name, 'Studio');
      expect(saved.sections.single.items.single.designation, 'Micro');
      expect(saved.totalCents, 10000);
    });

    testWidgets('rubrique sans nom refusée', (tester) async {
      await open(tester, type: DocType.quote);
      await tester.enterText(field('doc-number'), '5/DR/2026');
      await tester.enterText(field('s0-line-qty-0'), '2');
      await tester.enterText(field('s0-line-designation-0'), 'Micro');
      await tester.enterText(field('s0-line-price-0'), '50');
      await tester.pump();
      expect(canSave(tester), isFalse);
      expect(find.text('Donnez un nom à la rubrique A.'), findsWidgets);
      await tester.enterText(field('section-name-0'), '   ');
      await tester.pump();
      expect(canSave(tester), isFalse);
    });

    testWidgets('rubrique vide refusée', (tester) async {
      await open(tester, type: DocType.quote);
      await tester.enterText(field('doc-number'), '5/DR/2026');
      await tester.enterText(field('section-name-0'), 'Studio');
      await tester.pump();
      expect(canSave(tester), isFalse);
      expect(find.textContaining('La rubrique A est vide'), findsWidgets);
    });

    testWidgets('date de validité facultative, rendue à minuit UTC', (
      tester,
    ) async {
      await open(
        tester,
        type: DocType.quote,
        pickDate: (context, {required initial, required help}) async =>
            DateTime(2027, 1, 15, 18),
      );
      await tester.enterText(field('doc-number'), '5/DR/2026');
      await tester.enterText(field('section-name-0'), 'Studio');
      await tester.enterText(field('s0-line-qty-0'), '1');
      await tester.enterText(field('s0-line-designation-0'), 'Micro');
      await tester.enterText(field('s0-line-price-0'), '5');
      await tapVisible(tester, 'doc-valid-until');
      expect(find.text('Valable jusqu’au 15/01/2027'), findsOneWidget);
      await save(tester);
      expect((await stored()).single.validUntilMs, day(2027, 1, 15));
    });

    testWidgets('retirer la date de validité', (tester) async {
      await open(
        tester,
        type: DocType.quote,
        pickDate: (context, {required initial, required help}) async =>
            DateTime(2027, 1, 15),
      );
      await tapVisible(tester, 'doc-valid-until');
      await tapVisible(tester, 'doc-valid-until-clear');
      expect(find.text('Date de validité (facultatif)'), findsOneWidget);
    });

    testWidgets('titre, objet et introduction trop longs refusés', (
      tester,
    ) async {
      await open(tester, type: DocType.quote);
      await tester.enterText(field('doc-number'), '5/DR/2026');
      await tester.enterText(field('section-name-0'), 'Studio');
      await tester.enterText(field('s0-line-qty-0'), '1');
      await tester.enterText(field('s0-line-designation-0'), 'Micro');
      await tester.enterText(field('s0-line-price-0'), '5');
      await tester.pump();
      expect(canSave(tester), isTrue);
      for (final (key, n) in [('doc-title', 121), ('doc-subject', 301)]) {
        await tester.enterText(field(key), 'x' * n);
        await tester.pump();
        expect(canSave(tester), isFalse, reason: key);
        await tester.enterText(field(key), 'x');
        await tester.pump();
      }
      await tester.enterText(field('doc-intro'), 'x' * 501);
      await tester.pump();
      expect(canSave(tester), isFalse);
    });
  });

  group('échéance', () {
    const empty = 'Échéance (facultative) : sinon 30 jours';
    const tooEarly =
        'L\'échéance ne peut pas être avant la date de la facture.';

    /// Sélecteur qui rend les jours donnés, dans l'ordre, et note ce qu'on
    /// lui demande.
    PickDate picks(List<DateTime?> days, [List<(DateTime, String)>? asked]) {
      final left = [...days];
      return (context, {required initial, required help}) async {
        asked?.add((initial, help));
        return left.removeAt(0);
      };
    }

    Future<void> fill(WidgetTester tester) async {
      await fillValidInvoice(tester);
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await tester.pump();
    }

    testWidgets('n\'existe que pour une facture', (tester) async {
      await open(tester);
      expect(find.byKey(const Key('doc-due')), findsOneWidget);
      expect(find.text(empty), findsOneWidget);
      expect(find.byKey(const Key('doc-due-clear')), findsNothing);
    });

    for (final type in [DocType.proforma, DocType.quote]) {
      testWidgets('absente : ${type.name}', (tester) async {
        await open(tester, type: type);
        expect(find.byKey(const Key('doc-due')), findsNothing);
        expect(find.textContaining('Échéance'), findsNothing);
      });
    }

    testWidgets('facultative : sans choix, rien n\'est enregistré', (
      tester,
    ) async {
      await open(tester);
      await fill(tester);
      await save(tester);
      expect((await stored()).single.dueMs, isNull);
    });

    testWidgets('la date choisie s\'affiche et s\'écrit à minuit UTC', (
      tester,
    ) async {
      final asked = <(DateTime, String)>[];
      await open(
        tester,
        pickDate: picks([DateTime(2027, 1, 15, 18), null], asked),
      );
      await fill(tester);
      await tapVisible(tester, 'doc-due');
      expect(asked.single, (DateTime(2026, 12, 22), 'Échéance de la facture'));
      expect(find.text('Échéance : 15/01/2027'), findsOneWidget);
      // Fermer le sélecteur sans choisir ne change rien.
      await tapVisible(tester, 'doc-due');
      expect(asked.last.$1, DateTime(2027, 1, 15));
      expect(find.text('Échéance : 15/01/2027'), findsOneWidget);
      await save(tester);
      expect((await stored()).single.dueMs, day(2027, 1, 15));
    });

    testWidgets('retirer l\'échéance', (tester) async {
      await open(tester, pickDate: picks([DateTime(2027, 1, 15)]));
      await fill(tester);
      await tapVisible(tester, 'doc-due');
      expect(
        tester.getSize(find.byKey(const Key('doc-due-clear'))).shortestSide,
        greaterThanOrEqualTo(48),
      );
      expect(find.byTooltip('Retirer l\'échéance'), findsOneWidget);
      await tapVisible(tester, 'doc-due-clear');
      expect(find.text(empty), findsOneWidget);
      await save(tester);
      expect((await stored()).single.dueMs, isNull);
    });

    testWidgets('avant la date de la facture : refusée ; le jour même : '
        'acceptée', (tester) async {
      await open(
        tester,
        pickDate: picks([DateTime(2026, 12, 21), DateTime(2026, 12, 22)]),
      );
      await fill(tester);
      expect(canSave(tester), isTrue);
      await tapVisible(tester, 'doc-due');
      expect(find.text(tooEarly), findsOneWidget);
      expect(find.text('Pour enregistrer : $tooEarly'), findsOneWidget);
      expect(canSave(tester), isFalse);
      await save(tester);
      expect(await stored(), isEmpty);

      await tapVisible(tester, 'doc-due');
      expect(find.text(tooEarly), findsNothing);
      expect(canSave(tester), isTrue);
      await save(tester);
      expect((await stored()).single.dueMs, day(2026, 12, 22));
    });

    testWidgets('date de la facture avancée après l\'échéance : refusée', (
      tester,
    ) async {
      await open(
        tester,
        pickDate: picks([DateTime(2026, 12, 24), DateTime(2026, 12, 28)]),
      );
      await fill(tester);
      await tapVisible(tester, 'doc-due');
      expect(canSave(tester), isTrue);
      await tapVisible(tester, 'doc-date');
      expect(find.text(tooEarly), findsOneWidget);
      expect(canSave(tester), isFalse);
      await save(tester);
      expect(await stored(), isEmpty);
    });

    testWidgets('modifier reprend l\'échéance, et peut la retirer', (
      tester,
    ) async {
      final d = doc(
        id: 'e1',
        number: '145/DR/2026',
        clientName: 'Étoile ONG',
        dueMs: day(2026, 12, 31),
      );
      await seed(d);
      await open(tester, editing: d);
      expect(find.text('Échéance : 31/12/2026'), findsOneWidget);
      await tapVisible(tester, 'doc-due-clear');
      await save(tester);
      final saved = (await stored()).single;
      expect(saved.dueMs, isNull);
      expect(saved.rev, 2);
    });

    testWidgets('modifier un autre champ garde l\'échéance', (tester) async {
      final d = doc(
        id: 'e1',
        number: '145/DR/2026',
        clientName: 'Étoile ONG',
        dueMs: day(2026, 12, 31),
      );
      await seed(d);
      await open(tester, editing: d);
      await setClient(tester, 'WCS/PNKB');
      await save(tester);
      final saved = (await stored()).single;
      expect(saved.clientName, 'WCS/PNKB');
      expect(saved.dueMs, day(2026, 12, 31));
      expect(saved.rev, 2);
    });

    for (final type in [DocType.proforma, DocType.quote]) {
      testWidgets('${type.name} : l\'échéance du modèle n\'est pas '
          'enregistrée', (tester) async {
        await open(
          tester,
          type: type,
          template: doc(
            id: '',
            type: type,
            number: '0001/DR-RTC-MALI/2026',
            clientName: 'Étoile ONG',
            sections: [
              if (type == DocType.quote)
                QuoteSection(name: 'Matériel', items: [line(100, 1000)]),
            ],
            dueMs: day(2026, 12, 31),
          ),
        );
        await save(tester);
        final saved = (await stored()).single;
        expect(saved.type, type);
        expect(saved.dueMs, isNull);
      });
    }

    testWidgets('dupliquer reprend l\'échéance, décalée avec la date', (
      tester,
    ) async {
      final copy = duplicateOf(
        doc(clientName: 'Étoile ONG', dueMs: day(2026, 12, 31)),
        number: '0146/DR-RTC-MALI/2026',
        dateMs: day(2026, 12, 22),
      );
      await open(tester, template: copy);
      expect(find.text('Échéance : 07/01/2027'), findsOneWidget);
      await save(tester);
      expect((await stored()).single.dueMs, day(2027, 1, 7));
    });

    testWidgets('choisir une échéance compte comme une saisie', (tester) async {
      await open(tester, pickDate: picks([DateTime(2027, 1, 15)]));
      await tapVisible(tester, 'doc-due');
      await tester.tap(find.byKey(const Key('doc-close')));
      await tester.pumpAndSettle();
      expect(find.text('Abandonner cette saisie ?'), findsOneWidget);
    });

    testWidgets('facture annulée : l\'échéance se lit sans se changer', (
      tester,
    ) async {
      final d = doc(
        id: 'e1',
        clientName: 'Étoile ONG',
        status: DocStatus.cancelled,
        dueMs: day(2026, 12, 31),
      );
      await seed(d);
      await open(tester, editing: d);
      expect(find.text('Échéance : 31/12/2026'), findsOneWidget);
      expect(find.byKey(const Key('doc-due-clear')), findsNothing);
      expect(
        tester
            .widget<OutlinedButton>(find.byKey(const Key('doc-due')))
            .onPressed,
        isNull,
      );
    });
  });

  group('modification', () {
    testWidgets('le formulaire s\'ouvre rempli et le type ne se change pas', (
      tester,
    ) async {
      final d = doc(
        id: 'e1',
        number: '145/DR/2026',
        clientName: 'Étoile ONG',
        lines: [line(250, 1010, 'Câble')],
        discountCents: 100,
      );
      await seed(d);
      await open(tester, editing: d);
      expect(find.text('Modifier la facture n° 145/DR/2026'), findsOneWidget);
      expect(fieldText(tester, 'doc-number'), '145/DR/2026');
      expect(fieldText(tester, 'doc-client'), 'Étoile ONG');
      expect(fieldText(tester, 'line-qty-0'), '2,5');
      expect(fieldText(tester, 'line-designation-0'), 'Câble');
      expect(fieldText(tester, 'line-price-0'), '10,10');
      expect(find.byKey(const Key('doc-discount')), findsOneWidget);
      expect(fieldText(tester, 'doc-discount'), '1');
      expect(find.text('Date : 15/12/2026'), findsOneWidget);
      // le numéro n'est pas reproposé
      expect(fieldText(tester, 'doc-number'), '145/DR/2026');
      expect(find.byKey(const Key('doc-type')), findsNothing);
    });

    testWidgets('enregistrer une modification met le document à jour', (
      tester,
    ) async {
      final d = doc(
        id: 'e1',
        number: '145/DR/2026',
        clientName: 'Étoile ONG',
        lines: [line(100, 1000, 'Câble')],
        dueMs: day(2026, 12, 31),
      );
      await seed(d);
      await open(tester, editing: d);
      await tester.enterText(field('line-qty-0'), '3');
      await tester.pump();
      await save(tester);
      final saved = (await stored()).single;
      expect(saved.lines.single.qtyHundredths, 300);
      expect(saved.totalCents, 3000);
      expect(saved.dueMs, d.dueMs, reason: 'l\'échéance est gardée');
      expect(saved.rev, 2);
      expect(saved.id, 'e1');
      expect(result, 'e1');
      expect(find.text('Facture n° 145/DR/2026 modifiée.'), findsOneWidget);
    });

    testWidgets('ancien numéro : gardé sans erreur, changé vers le modèle '
        'seulement', (tester) async {
      final d = doc(id: 'e1', number: '145/DR-RTCMALI/2026');
      await seed(d);
      await open(tester, editing: d);
      expect(find.text(_model), findsNothing);
      await tester.enterText(field('line-qty-0'), '3');
      await tester.pump();
      expect(canSave(tester), isTrue);
      await tester.enterText(field('doc-number'), '147/DR-RTCMALI/2026');
      await tester.pump();
      expect(find.text(_model), findsWidgets);
      expect(canSave(tester), isFalse);
      // Remis comme il était : de nouveau accepté.
      await tester.enterText(field('doc-number'), '145/DR-RTCMALI/2026');
      await tester.pump();
      await save(tester);
      final saved = (await stored()).single;
      expect((saved.number, saved.rev), ('145/DR-RTCMALI/2026', 2));
    });

    testWidgets('sans changement : rien n\'est écrit ni annoncé', (
      tester,
    ) async {
      final d = doc(id: 'e1', number: '145/DR/2026', clientName: 'Étoile ONG');
      await seed(d);
      await open(tester, editing: d);
      await save(tester);
      expect(closed, isTrue);
      expect((await stored()).single.rev, 1);
      expect(find.textContaining('modifiée'), findsNothing);
    });

    testWidgets('un document annulé ne s\'ouvre qu\'en lecture', (
      tester,
    ) async {
      final d = doc(
        id: 'e1',
        number: '145/DR/2026',
        clientName: 'Étoile ONG',
        status: DocStatus.cancelled,
      );
      await seed(d);
      await open(tester, editing: d);
      expect(find.byKey(const Key('document-cancelled')), findsOneWidget);
      expect(find.byKey(const Key('doc-save')), findsNothing);
      expect(
        tester
            .widget<TextFormField>(find.byKey(const Key('doc-number')))
            .enabled,
        isFalse,
      );
      expect(find.byKey(const Key('line-add')), findsNothing);
      expect(directory.reads, greaterThan(0));
      await tester.tap(find.byKey(const Key('doc-cancel')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('doc-number')), findsNothing);
      expect((await stored()).single.rev, 1);
    });

    testWidgets('modifier un devis', (tester) async {
      final d = doc(
        id: 'q1',
        type: DocType.quote,
        number: '5/DR/2026',
        clientName: '',
        sections: [
          QuoteSection(name: 'Studio', items: [line(100, 5000, 'Micro')]),
        ],
      );
      await seed(d);
      await open(tester, editing: d, type: DocType.quote);
      expect(find.text('Modifier le devis n° 5/DR/2026'), findsOneWidget);
      expect(fieldText(tester, 'section-name-0'), 'Studio');
      await tester.enterText(field('section-name-0'), 'Studio A');
      await tester.pump();
      await save(tester);
      expect((await stored()).single.sections.single.name, 'Studio A');
    });
  });

  group('transformation et copie', () {
    testWidgets('un modèle annulé ne s\'offre ni à la copie ni à la '
        'transformation', (tester) async {
      final t = doc(
        id: '',
        number: '0009/DR-RTC-MALI/2026',
        clientName: 'Étoile ONG',
        status: DocStatus.cancelled,
      );
      await open(tester, template: t);
      expect(find.byKey(const Key('document-cancelled')), findsOneWidget);
      expect(find.byKey(const Key('doc-save')), findsNothing);
    });

    testWidgets('un devis sans client devient une facture une fois le client '
        'donné', (tester) async {
      final t = doc(
        id: '',
        type: DocType.invoice,
        number: '0009/DR-RTC-MALI/2026',
        clientName: '',
        lines: [line(100, 5000, 'Micro')],
        sourceDocId: 'q1',
      );
      await open(tester, template: t);
      expect(fieldText(tester, 'doc-number'), '0009/DR-RTC-MALI/2026');
      expect(canSave(tester), isFalse);
      expect(find.textContaining('Indiquez le client.'), findsWidgets);
      await setClient(tester, 'Étoile ONG');
      expect(canSave(tester), isTrue);
      await save(tester);
      final saved = (await stored()).single;
      expect(saved.sourceDocId, 'q1');
      expect(saved.number, '0009/DR-RTC-MALI/2026');
      expect(saved.clientName, 'Étoile ONG');
    });

    testWidgets('une création refusée, rouverte à l\'ancien numéro : à '
        'corriger', (tester) async {
      await open(
        tester,
        template: doc(id: '', number: '146/DR-RTCMALI/2026'),
      );
      expect(find.text(_model), findsWidgets);
      expect(canSave(tester), isFalse);
      await tester.enterText(field('doc-number'), '0146/DR-RTC-MALI/2026');
      await tester.pump();
      expect(canSave(tester), isTrue);
    });

    testWidgets('un modèle garde sa date et son numéro, sans proposition', (
      tester,
    ) async {
      await seed(doc(id: 'p1', number: '145/DR/2026'));
      final t = doc(
        id: '',
        number: '0150/DR-RTC-MALI/2026',
        clientName: 'Étoile ONG',
        dateMs: day(2026, 11, 3),
      );
      await open(tester, template: t);
      expect(fieldText(tester, 'doc-number'), '0150/DR-RTC-MALI/2026');
      expect(find.text('Date : 03/11/2026'), findsOneWidget);
    });
  });

  group('droits', () {
    for (final role in [Role.caissier, Role.caissierInterim]) {
      testWidgets('$role : aucun formulaire et aucune lecture', (tester) async {
        final stub = _StubDocs(db, AuditLog(db), directory, now: () => _noon);
        await open(tester, me: _m('x', role), repo: stub);
        expect(find.byKey(const Key('document-no-access')), findsOneWidget);
        expect(find.byKey(const Key('doc-number')), findsNothing);
        expect(directory.reads, 0);
        expect(stub.suggests, 0);
        expect(stub.creates, 0);
      });
    }

    testWidgets('le Chargé des finances a le formulaire', (tester) async {
      await open(tester, me: _m('f', Role.chargeFinances));
      expect(find.byKey(const Key('doc-number')), findsOneWidget);
    });
  });

  group('fermeture', () {
    testWidgets('fermer un formulaire intact ne demande rien', (tester) async {
      await open(tester);
      await tester.tap(find.byKey(const Key('doc-cancel')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('doc-number')), findsNothing);
      expect(closed, isTrue);
      expect(result, isNull);
    });

    testWidgets('fermer une saisie demande confirmation', (tester) async {
      await open(tester);
      await setClient(tester, 'Étoile ONG');
      await tester.tap(find.byKey(const Key('doc-cancel')));
      await tester.pumpAndSettle();
      expect(find.text('Abandonner cette saisie ?'), findsOneWidget);
      await tester.tap(find.byKey(const Key('discard-keep')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('doc-number')), findsOneWidget);
      await tester.tap(find.byKey(const Key('doc-cancel')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('discard-confirm')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('doc-number')), findsNothing);
      expect(await stored(), isEmpty);
    });

    testWidgets('la proposition de numéro ne compte pas comme une saisie', (
      tester,
    ) async {
      await seed(doc(id: 'p1', number: '145/DR/2026'));
      await open(tester);
      await tester.tap(find.byKey(const Key('doc-cancel')));
      await tester.pumpAndSettle();
      expect(find.text('Abandonner cette saisie ?'), findsNothing);
    });
  });

  group('aperçu', () {
    testWidgets('à 1000 px, l\'aperçu est à droite du formulaire', (
      tester,
    ) async {
      await open(tester, size: const Size(1000, 800));
      expect(find.byKey(const Key('pdf-preview-pane')), findsOneWidget);
      expect(find.text('APERCU'), findsOneWidget);
      expect(find.byKey(const Key('doc-preview')), findsNothing);
      final pane = tester.getTopLeft(find.byKey(const Key('pdf-preview-pane')));
      final form = tester.getTopLeft(
        find.byKey(const Key('document-form-scroll')),
      );
      expect(pane.dx, greaterThan(form.dx));
    });

    testWidgets('brouillon : aucune case, ni cachet ni signatures lus', (
      tester,
    ) async {
      final spy = orgs = _SealSpy(db);
      await open(tester, size: const Size(1000, 800));
      expect(find.byType(CheckboxListTile), findsNothing);
      expect(spy.asked, [false]);
    });

    testWidgets('à 1000 px, l\'aperçu est refait quand le profil arrive', (
      tester,
    ) async {
      final c = StreamController<Loaded<Organization?>>();
      addTearDown(c.close);
      final late = _LateOrgs(db)..org = () => c.stream;
      orgs = late;
      await open(tester, size: const Size(1000, 800));
      // Le profil manque encore : l'aperçu est dit provisoire.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
      expect(find.byKey(const Key('preview-incomplete-note')), findsOneWidget);
      final before = builds.toSet().length;
      c.add(
        Loaded<Organization?>(Organization.fromMap({'legalName': 'Radio'})),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('preview-incomplete-note')), findsNothing);
      // Le volet n'affiche pas l'ancien PDF de remplacement : il est refait.
      expect(builds.toSet().length, greaterThan(before));
    });

    testWidgets('en dessous, un bouton « Aperçu » l\'ouvre en pleine page', (
      tester,
    ) async {
      await open(tester, size: const Size(999, 800));
      expect(find.byKey(const Key('pdf-preview-pane')), findsNothing);
      expect(builds, isEmpty);
      await fillValidInvoice(tester);
      await tester.tap(find.byKey(const Key('doc-preview')));
      await tester.pumpAndSettle();
      expect(find.text('APERCU'), findsOneWidget);
      expect(builds, isNotEmpty);
      // le PDF construit est bien un brouillon A4
      final bytes = await tester.runAsync(() => builds.last(PdfPageFormat.a4));
      expect(String.fromCharCodes(bytes!.take(4)), '%PDF');
    });

    testWidgets('l\'aperçu est reconstruit au plus une fois par 600 ms', (
      tester,
    ) async {
      await open(tester, size: const Size(1000, 800));
      final before = builds.toSet().length;
      for (var i = 0; i < 6; i++) {
        await tester.enterText(field('doc-client'), 'Client $i');
        await tester.pump(const Duration(milliseconds: 80));
      }
      // 480 ms de frappe : rien n'a encore été reconstruit
      expect(builds.toSet().length, before);
      await tester.pump(const Duration(milliseconds: 700));
      expect(builds.toSet().length, before + 1);
      // plus de changement : plus de reconstruction
      await tester.pump(const Duration(seconds: 3));
      expect(builds.toSet().length, before + 1);
    });
  });

  group('conditions', () {
    const fields = ['doc-deposit', 'doc-delay', 'doc-warranty'];

    for (final type in DocType.values) {
      testWidgets('${type.label} : bloc replié, rognées et enregistrées', (
        tester,
      ) async {
        await open(
          tester,
          type: type,
          template: doc(
            id: '',
            type: type,
            number: '0001/DR-RTC-MALI/2026',
            sections: type == DocType.quote
                ? [
                    QuoteSection(name: 'A', items: [line(100, 1000)]),
                  ]
                : const [],
          ),
          scale: 1.6,
        );
        expect(find.text('Conditions (facultatif)'), findsOneWidget);
        for (final f in fields) {
          expect(find.byKey(Key(f)).hitTestable(), findsNothing);
        }
        await tapVisible(tester, 'doc-conditions');
        for (final f in fields) {
          await tester.ensureVisible(find.byKey(Key(f)));
          await tester.pumpAndSettle();
          expect(
            tester.getSize(find.byKey(Key(f))).height,
            greaterThanOrEqualTo(48),
          );
        }
        await tester.enterText(field('doc-deposit'), '  50 % à la commande ');
        await tester.enterText(field('doc-delay'), 'Dix jours');
        await tester.pump();
        await save(tester);
        final d = (await stored()).single;
        expect(
          (d.deposit, d.delay, d.warranty),
          ('50 % à la commande', 'Dix jours', ''),
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('plus de 120 signes : refusé en français, champ par champ', (
      tester,
    ) async {
      await open(tester, scale: 1.6);
      await fillValidInvoice(tester);
      await tester.enterText(field('doc-number'), '0001/DR-RTC-MALI/2026');
      await tapVisible(tester, 'doc-conditions');
      expect(canSave(tester), isTrue);
      for (final (f, message) in [
        ('doc-deposit', "L'acompte ne peut pas dépasser 120 caractères."),
        (
          'doc-delay',
          "Le délai d'exécution ne peut pas dépasser 120 caractères.",
        ),
        ('doc-warranty', 'La garantie ne peut pas dépasser 120 caractères.'),
      ]) {
        await tester.enterText(field(f), 'x' * 121);
        await tester.pump();
        expect(find.text(message), findsWidgets);
        expect(canSave(tester), isFalse);
        // Les espaces autour ne comptent pas.
        await tester.enterText(field(f), ' ${'x' * 120} ');
        await tester.pump();
        expect(find.text(message), findsNothing);
        expect(canSave(tester), isTrue);
      }
      expect(tester.takeException(), isNull);
      await save(tester);
      expect((await stored()).single.warranty, 'x' * 120);
    });

    testWidgets('modifier : bloc ouvert et rempli s\'il y en a une', (
      tester,
    ) async {
      final d = doc(number: '1/X', warranty: 'Un an');
      await seed(d);
      await open(tester, editing: d);
      expect(fieldText(tester, 'doc-warranty'), 'Un an');
      expect(find.byKey(const Key('doc-delay')), findsOneWidget);
    });

    // S'ouvre seulement : le serveur en refuse la modification, c'est voulu (le
    // plan dit qu'aucun document de ce genre n'existe).
    testWidgets('un document écrit avant les conditions s\'ouvre', (
      tester,
    ) async {
      final map = doc(number: '1/X').toMap()
        ..remove('deposit')
        ..remove('delay')
        ..remove('warranty');
      await db.doc('$_docs/d1').set(map);
      final old = (await stored()).single;
      await open(tester, editing: old);
      await tapVisible(tester, 'doc-conditions');
      for (final f in fields) {
        expect(fieldText(tester, f), '');
      }
    });

    testWidgets('à la création : ce que le code rend public', (tester) async {
      const note =
          'Le code QR rend publics les lignes et les prix de ce document.';
      await open(tester, scale: 1.6);
      expect(find.text(note), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('à la modification : la note n\'y est plus', (tester) async {
      await open(tester, editing: doc(number: '1/X'));
      expect(find.byKey(const Key('doc-public-note')), findsNothing);
    });
  });

  group('mise en page', () {
    final long = 'Désignation très longue ' * 13;
    final longClient = 'Client à nom très long ' * 6; // 138 caractères

    Document many() => doc(
      id: '',
      number: '0001/DR-RTC-MALI/2026',
      clientName: longClient.substring(0, 120),
      lines: [
        for (var i = 0; i < 100; i++)
          DocLine(
            qtyHundredths: 100,
            unit: 'unité-très-longue',
            designation: long.substring(0, 300),
            unitPriceCents: 1,
          ),
      ],
    );

    for (final size in const [Size(400, 800), Size(1000, 800)]) {
      for (final scale in const [1.0, 1.6]) {
        final name = '${size.width.toInt()} px, échelle $scale';
        testWidgets('$name : facture de 100 lignes, textes longs', (
          tester,
        ) async {
          await open(tester, template: many(), size: size, scale: scale);
          expect(tester.takeException(), isNull);
          await tester.drag(
            find.byKey(const Key('document-form-scroll')),
            const Offset(0, -50000),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.byKey(const Key('doc-save')), findsOneWidget);
        });

        testWidgets('$name : devis long, erreurs et message affichés', (
          tester,
        ) async {
          final q = doc(
            id: '',
            type: DocType.quote,
            number: '0001/DR-RTC-MALI/2026',
            clientName: longClient.substring(0, 120),
            title: 'T' * 120,
            subject: 'S' * 300,
            intro: 'I' * 500,
            sections: [
              for (var s = 0; s < 3; s++)
                QuoteSection(
                  name: '',
                  items: [
                    for (var i = 0; i < 20; i++)
                      DocLine(
                        qtyHundredths: 100,
                        designation: long.substring(0, 300),
                        unitPriceCents: 1,
                      ),
                  ],
                ),
            ],
          );
          await open(
            tester,
            type: DocType.quote,
            template: q,
            size: size,
            scale: scale,
          );
          expect(tester.takeException(), isNull);
          expect(find.byKey(const Key('form-problem')), findsOneWidget);
        });

        testWidgets('$name : champs vides et erreurs', (tester) async {
          await open(tester, size: size, scale: scale);
          await tester.enterText(field('line-qty-0'), '0');
          await tester.enterText(field('line-price-0'), '-1');
          await tester.enterText(field('doc-number'), 'x' * 80);
          await tester.pump();
          expect(tester.takeException(), isNull);
        });

        testWidgets('$name : le message du modèle tient sous le champ', (
          tester,
        ) async {
          await open(tester, size: size, scale: scale);
          await tester.enterText(field('doc-number'), '145/DR-RTCMALI/2026');
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expectWhole(
            tester,
            find.descendant(
              of: find.byKey(const Key('doc-number')),
              matching: find.text(_model),
            ),
          );
        });

        testWidgets('$name : échéance refusée', (tester) async {
          await open(
            tester,
            template: doc(id: '', dueMs: day(2026, 12, 1)),
            size: size,
            scale: scale,
          );
          expect(find.byKey(const Key('doc-due-error')), findsOneWidget);
          expect(find.byKey(const Key('doc-due-clear')), findsOneWidget);
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('cibles tactiles d\'au moins 48 px', (tester) async {
      await open(tester);
      for (final k in [
        'doc-close',
        'doc-date',
        'doc-due',
        'doc-preview',
        'doc-cancel',
        'doc-save',
        'line-add',
        'line-remove-0',
      ]) {
        final s = tester.getSize(find.byKey(Key(k)));
        expect(s.width, greaterThanOrEqualTo(48), reason: k);
        expect(s.height, greaterThanOrEqualTo(48), reason: k);
      }
    });

    testWidgets('boutons-icônes étiquetés', (tester) async {
      await open(tester);
      expect(find.byTooltip('Fermer le formulaire'), findsOneWidget);
    });
  });
}
