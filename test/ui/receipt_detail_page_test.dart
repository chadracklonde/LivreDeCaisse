import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/receipt_repository.dart';
import 'package:livre_de_caisse/data/verification_repository.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/doc_settings.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/organization.dart';
import 'package:livre_de_caisse/domain/receipt.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/domain/verification.dart';
import 'package:livre_de_caisse/pdf/pdf_actions.dart';
import 'package:livre_de_caisse/pdf/qr_box.dart';
import 'package:livre_de_caisse/pdf/seal_choice.dart';
import 'package:livre_de_caisse/ui/receipt_detail_page.dart';

import '../domain/receipt_fixtures.dart';
import '../helpers/receipt_screens.dart';
import '../helpers/whole_text.dart';

/// Lectures dictées par le test : chaque abonnement en ouvre une neuve, qui
/// commence par [first].
class _Feed<T> {
  Loaded<T>? first;
  final ids = <String>[];
  final _live = <StreamController<Loaded<T>>>[];

  Stream<Loaded<T>> open(String id) {
    ids.add(id);
    late final StreamController<Loaded<T>> c;
    c = StreamController<Loaded<T>>(
      onListen: () {
        if (first case final l?) c.add(l);
      },
      onCancel: () => _live.remove(c),
    );
    _live.add(c);
    return c.stream;
  }

  void add(Loaded<T> l) {
    first = l;
    for (final c in _live) {
      c.add(l);
    }
  }
}

class _Receipts implements ReceiptRepository {
  final feed = _Feed<Receipt?>();
  final calls = <(String, String)>[];
  Completer<void>? answer;
  bool awaiting = false;

  @override
  Stream<Loaded<Receipt?>> watchOne(String ws, String id) => feed.open(id);

  @override
  bool isAwaiting(String id, String uid) => awaiting;

  @override
  Future<void> cancel(
    String ws,
    Member by,
    Receipt r, {
    required String reason,
  }) {
    calls.add(('cancel ${r.id}', reason));
    return (answer = Completer<void>()).future;
  }

  @override
  Future<void> renumber(String ws, Member by, Receipt r, String number) {
    calls.add(('renumber ${r.id}', number));
    return (answer = Completer<void>()).future;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Verifications implements VerificationRepository {
  final feed = _Feed<Verification?>();
  final calls = <(String, bool, String)>[];
  Completer<void>? answer;

  @override
  Stream<Loaded<Verification?>> watch(String id) => feed.open(id);

  @override
  Future<void> setWithdrawn(
    String ws,
    Member by,
    String id, {
    required bool withdrawn,
    required String label,
  }) {
    calls.add((id, withdrawn, label));
    return (answer = Completer<void>()).future;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// Images du profil dictées par le test.
class _Images extends OrganizationRepository {
  _Images(super.db, this.answer);

  final Stream<Loaded<Branding>> Function() answer;

  @override
  Stream<Loaded<Branding>> watchBrandingLoaded(
    String ws, {
    required bool includeSeals,
  }) => answer();
}

class _Platform implements PdfPlatform {
  final done = <String>[];

  @override
  Future<void> share(Uint8List bytes, String fileName) async =>
      done.add('share $fileName');

  @override
  Future<void> print(Uint8List bytes, String fileName) async =>
      done.add('print $fileName');

  @override
  Future<bool> save(Uint8List bytes, String fileName) async {
    done.add('save $fileName');
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

Verification _fiche(Receipt r, {bool withdrawn = false}) {
  final map = receiptVerification(ws, r.toMap(), signer: 'Awa');
  return Verification.fromMap({
    ...map,
    'replacedBy': null,
    'withdrawn': withdrawn,
    'withdrawAuditId': withdrawn ? 'a9' : null,
  });
}

Operation _op({int amountCents = 5000, OpStatus status = OpStatus.active}) =>
    Operation(
      id: 'o1',
      bookId: 'b1',
      kind: OpKind.entree,
      title: 'Don',
      currency: Currency.usd,
      amountCents: amountCents,
      rateX100: 284550,
      date: DateTime.utc(2026, 12, 15),
      categoryId: 'autre',
      note: '',
      status: status,
      createdByUid: 'u1',
      createdByName: 'Caissier',
      createdAt: DateTime.utc(2026, 12, 15, 9),
      createdAsInterim: false,
      updatedAt: null,
      lastAuditId: null,
      hasAttachment: false,
      rev: 1,
      transferId: null,
      paymentId: null,
      toCurrency: null,
      toAmountCents: null,
    );

void main() {
  late FakeFirebaseFirestore db;
  late ReceiptRepos repos;
  OrganizationRepository? images;
  late _Receipts receipts;
  late _Verifications fiches;
  late _Platform platform;
  late ValueNotifier<Member> me;
  late List<(Receipt, QrState, String)> built;
  late List<SealChoice> sealed;
  late List<String> opened;

  setUp(() async {
    db = FakeFirebaseFirestore();
    repos = ReceiptRepos(db);
    images = null;
    receipts = _Receipts();
    fiches = _Verifications();
    platform = _Platform();
    me = ValueNotifier(member(Role.directeur));
    built = [];
    sealed = [];
    opened = [];
    await db
        .doc('$root/books/b1')
        .set(book('b1', 'Caisse principale').toCreateMap(lastAuditId: 'a0'));
  });

  Future<void> profile() async {
    await repos.organizations.save(
      ws,
      Organization(
        legalName: 'Radio X',
        country: 'RDC',
        province: 'Maniema',
        city: 'Kindu',
        frequency: 'F',
      ),
    );
    await repos.directory.saveSettings(ws, DocSettings.defaults);
  }

  /// Reçu et fiche confirmés.
  void confirmed(Receipt r, {bool withdrawn = false}) {
    receipts.feed.add(Loaded(r));
    fiches.feed.add(Loaded(_fiche(r, withdrawn: withdrawn)));
  }

  Future<void> pump(
    WidgetTester tester, {
    Size size = tall,
    double scale = 1,
    String id = 'p1-1',
    bool isWeb = false,
  }) async {
    await pumpHome(
      tester,
      ReceiptDetailPage(
        receiptId: id,
        member: me,
        workspaceId: ws,
        receipts: receipts,
        verifications: fiches,
        organizations: images ?? repos.organizations,
        directory: repos.directory,
        books: repos.books,
        operations: repos.operations,
        onOpenInvoice: (d) => opened.add('facture $d'),
        onOpenBook: (Book b) => opened.add('livre ${b.id}'),
        platform: platform,
        buildPdf:
            ({
              required receipt,
              required org,
              required branding,
              required qr,
              required seals,
            }) async {
              built.add((receipt, qr, org.legalName));
              sealed.add(seals);
              return Uint8List(1);
            },
        now: () => receiptNow,
        isWeb: isWeb,
      ),
      size: size,
      scale: scale,
    );
    await settle(tester);
  }

  group('lecture', () {
    testWidgets('attente, pas reçu, illisible, absent : jamais confondus', (
      tester,
    ) async {
      await pump(tester);
      expect(k('receipt-loading'), findsOneWidget);

      receipts.feed.add(const Loaded(null, fromCache: true));
      await frames(tester);
      expect(saying('Pas encore reçu'), findsOneWidget);

      receipts.feed.add(const Loaded(null, incomplete: true));
      await frames(tester);
      expect(saying('illisible'), findsOneWidget);

      receipts.feed.add(const Loaded(null));
      await frames(tester);
      expect(saying('n\'existe pas sur le serveur'), findsOneWidget);
      for (final key in ['receipt-share', 'receipt-cancel']) {
        expect(k(key), findsNothing);
      }
    });

    testWidgets('confirmé : tous les champs', (tester) async {
      confirmed(receipt());
      await pump(tester);
      for (final text in [
        '50,00 \$',
        'Cinquante dollars américains.',
        'Fondation X',
        'Diffusion de spots',
        '15/12/2026',
        'Caissier',
        'Espèces',
      ]) {
        expect(saying(text), findsWidgets, reason: text);
      }
      expect(k('receipt-unconfirmed'), findsNothing);
      expect(saying('ANNULÉ'), findsNothing);
      await tapKey(tester, 'receipt-open-invoice');
      await tapKey(tester, 'receipt-open-book');
      expect(opened, ['facture d1', 'livre b1']);
    });

    testWidgets('non confirmé : dit, et dit ce que sera le PDF', (
      tester,
    ) async {
      receipts
        ..awaiting = true
        ..feed.add(Loaded(receipt(), fromCache: true));
      await pump(tester);
      expect(saying('En attente d\'envoi'), findsOneWidget);
      expect(k('receipt-unconfirmed'), findsOneWidget);
      // Dans l'encart, et sous les cases du cachet et des signatures.
      expect(saying('PROVISOIRE'), findsNWidgets(2));
    });

    testWidgets('annulé : motif, auteur, et un nouveau reçu possible', (
      tester,
    ) async {
      confirmed(receipt(cancelled: true));
      await pump(tester);
      expect(find.text('ANNULÉ'), findsOneWidget);
      expect(saying('Erreur de saisie'), findsOneWidget);
      expect(saying('Directeur'), findsOneWidget);
      expect(saying('peut être émis depuis le paiement'), findsOneWidget);
      expect(k('receipt-cancel'), findsNothing);
      expect(k('receipt-renumber'), findsNothing);
      expect(k('receipt-share'), findsOneWidget);
    });

    testWidgets('livre fermé : « Autre livre », sans lien', (tester) async {
      me.value = member(Role.caissier, books: const ['b9']);
      confirmed(receipt());
      await pump(tester);
      expect(find.text('Autre livre'), findsOneWidget);
      expect(k('receipt-open-book'), findsNothing);
    });

    testWidgets('entrée changée ou supprimée : « À vérifier »', (tester) async {
      Future<void> put(Operation op) =>
          db.doc('$root/books/b1/operations/o1').set(op.toMap());
      final r = receipt(id: 'o1-1', entry: true);
      confirmed(r);
      await put(_op());
      await pump(tester, id: 'o1-1');
      expect(k('receipt-mismatch'), findsNothing);
      expect(k('receipt-open-invoice'), findsNothing);

      for (final op in [
        _op(amountCents: 4000),
        _op(status: OpStatus.deleted),
      ]) {
        await put(op);
        await settle(tester);
        expect(
          find.text(
            'À vérifier : l\'entrée de caisse ne correspond plus à ce reçu.',
          ),
          findsOneWidget,
        );
      }
      // Annulé, il n'a plus rien à prouver.
      confirmed(receipt(id: 'o1-1', entry: true, cancelled: true));
      await settle(tester);
      expect(k('receipt-mismatch'), findsNothing);
    });
  });

  testWidgets('actions selon le rôle', (tester) async {
    confirmed(receipt());
    for (final (m, cancel, manage) in [
      (member(Role.directeur), true, true),
      (member(Role.chargeFinances), false, true),
      (member(Role.caissier), false, false),
      (member(Role.caissierInterim), false, false),
      (member(Role.caissierInterim, over: true), false, false),
    ]) {
      me.value = m;
      await pump(tester);
      expect(k('receipt-cancel'), cancel ? findsOneWidget : findsNothing);
      for (final key in ['receipt-renumber', 'receipt-withdraw']) {
        expect(k(key), manage ? findsOneWidget : findsNothing);
      }
      expect(k('receipt-share'), findsOneWidget);
    }
  });

  group('annuler', () {
    Future<void> ask(WidgetTester tester, String reason) async {
      await tapKey(tester, 'receipt-cancel');
      expect(saying('Le paiement reste enregistré.'), findsOneWidget);
      await tester.enterText(k('receipt-cancel-reason'), reason);
      await tapKey(tester, 'receipt-cancel-yes');
    }

    testWidgets('motif obligatoire ; renoncer n\'envoie rien', (tester) async {
      confirmed(receipt());
      await pump(tester);
      await ask(tester, '  ');
      expect(find.text('Indiquez le motif.'), findsOneWidget);
      await tapKey(tester, 'receipt-cancel-no');
      expect(receipts.calls, isEmpty);
    });

    testWidgets('hors ligne : demandée, jamais dite faite', (tester) async {
      confirmed(receipt());
      await pump(tester);
      await ask(tester, ' Doublon ');
      expect(receipts.calls, [('cancel p1-1', 'Doublon')]);
      // Ce que montre alors le cache : annulé, sans l'heure du serveur.
      final map = receipt(cancelled: true).toMap()..['cancelStampedAt'] = null;
      receipts.feed.add(Loaded(Receipt.fromMap('p1-1', map), fromCache: true));
      await tester.pump(const Duration(minutes: 10));
      expect(find.text('ANNULÉ'), findsNothing);
      expect(saying('Annulation en attente'), findsWidgets);
      expect(k('receipt-outcome'), findsOneWidget);
      expect(saying('pas encore confirmée par le serveur'), findsWidgets);
      expect(saying('un refus ne vous sera pas signalé'), findsOneWidget);
      expect(k('receipt-outcome-close'), findsNothing);

      receipts.answer!.complete();
      confirmed(receipt(cancelled: true));
      await frames(tester);
      expect(find.text('ANNULÉ'), findsOneWidget);
      expect(saying('Annulation confirmée par le serveur'), findsOneWidget);
      await tapKey(tester, 'receipt-outcome-close');
      expect(k('receipt-outcome'), findsNothing);
    });

    testWidgets('refus : reste affiché jusqu\'à sa fermeture', (tester) async {
      confirmed(receipt());
      await pump(tester);
      await ask(tester, 'Doublon');
      expect(enabled(tester, 'receipt-renumber'), isFalse);
      receipts.answer!.completeError(
        const OperationException('Annulation refusée : déjà corrigé.'),
      );
      await tester.pump(const Duration(minutes: 1));
      await frames(tester);
      expect(saying('Annulation refusée : déjà corrigé.'), findsOneWidget);
      expect(enabled(tester, 'receipt-renumber'), isTrue);
      await tapKey(tester, 'receipt-outcome-close');
      expect(k('receipt-outcome'), findsNothing);
    });
  });

  testWidgets('corriger le numéro : rogné, l\'ancien papier est rappelé', (
    tester,
  ) async {
    me.value = member(Role.chargeFinances);
    confirmed(receipt());
    await pump(tester);
    await tapKey(tester, 'receipt-renumber');
    expect(
      saying('Réimprimez le reçu : l\'ancien papier porte l\'ancien numéro.'),
      findsOneWidget,
    );
    expect(typed(tester, 'receipt-renumber-field'), '0151/DR/RTC-MALI/2026');
    await tester.enterText(k('receipt-renumber-field'), '');
    await tapKey(tester, 'receipt-renumber-yes');
    expect(find.text('Saisissez le numéro du reçu.'), findsOneWidget);
    await tester.enterText(
      k('receipt-renumber-field'),
      '0160/DR/RTC-MALI/2026',
    );
    await tapKey(tester, 'receipt-renumber-yes');
    expect(
      saying('doit suivre le modèle 0146/DR-RTC-MALI/2026'),
      findsOneWidget,
    );
    expect(receipts.calls, isEmpty);
    await tester.enterText(
      k('receipt-renumber-field'),
      ' 0160/DR-RTC-MALI/2026 ',
    );
    await tapKey(tester, 'receipt-renumber-yes');
    expect(receipts.calls, [('renumber p1-1', '0160/DR-RTC-MALI/2026')]);
    expect(saying('pas encore confirmée par le serveur'), findsOneWidget);
    receipts.answer!.complete();
    await frames(tester);
    expect(saying('Numéro corrigé'), findsOneWidget);
  });

  testWidgets('retirer de la vérification, puis rétablir', (tester) async {
    confirmed(receipt());
    await pump(tester);
    expect(find.text('Retirer de la vérification'), findsOneWidget);
    await tapKey(tester, 'receipt-withdraw');
    await tapKey(tester, 'receipt-withdraw-yes');
    fiches.answer!.complete();
    confirmed(receipt(), withdrawn: true);
    await frames(tester);
    expect(find.text('Rétablir'), findsOneWidget);
    await tapKey(tester, 'receipt-withdraw');
    await tapKey(tester, 'receipt-withdraw-yes');
    expect(fiches.calls, [
      ('p1-1', true, 'Reçu n° 0151/DR/RTC-MALI/2026'),
      ('p1-1', false, 'Reçu n° 0151/DR/RTC-MALI/2026'),
    ]);
  });

  testWidgets('fiche inconnue : ni retrait ni rétablissement', (tester) async {
    receipts.feed.add(Loaded(receipt()));
    await pump(tester);
    expect(k('receipt-withdraw'), findsNothing);
  });

  group('PDF', () {
    testWidgets('confirmé : le code, et le reçu de cette lecture', (
      tester,
    ) async {
      await profile();
      confirmed(receipt());
      await pump(tester);
      // Corrigé ailleurs : c'est la dernière lecture qui s'imprime.
      confirmed(receipt(number: '0170/DR/2026'));
      await settle(tester);
      await tapKey(tester, 'receipt-share');
      await tapKey(tester, 'receipt-print');
      await tapKey(tester, 'receipt-save');
      expect(built, hasLength(3));
      for (final (r, qr, org) in built) {
        expect((r.number, qr, org), ('0170/DR/2026', QrState.shown, 'Radio X'));
      }
      expect(platform.done, [
        'share Recu-0170-DR-2026.pdf',
        'print Recu-0170-DR-2026.pdf',
        'save Recu-0170-DR-2026.pdf',
      ]);
      expect({...receipts.feed.ids, ...fiches.feed.ids}, {'p1-1'});
    });

    testWidgets('retiré de la vérification : sans code', (tester) async {
      await profile();
      confirmed(receipt(), withdrawn: true);
      await pump(tester);
      await tapKey(tester, 'receipt-share');
      expect(built.single.$2, QrState.withdrawn);
    });

    testWidgets('non confirmé : demandé, provisoire, puis à refaire', (
      tester,
    ) async {
      await profile();
      receipts.feed.add(Loaded(receipt(), fromCache: true));
      await pump(tester);
      await tapKey(tester, 'receipt-share');
      await tester.pump(const Duration(seconds: 4));
      await frames(tester);
      expect(k('receipt-provisional-dialog'), findsOneWidget);
      expect(built, isEmpty);
      await tapKey(tester, 'receipt-provisional-export');
      expect(built.single.$2, QrState.unconfirmed);
      expect(k('receipt-redo-pdf'), findsNothing);

      confirmed(receipt());
      await frames(tester);
      expect(k('receipt-redo-pdf'), findsOneWidget);
      await tapKey(tester, 'receipt-share');
      expect(built.last.$2, QrState.shown);
      expect(k('receipt-redo-pdf'), findsNothing);
    });

    testWidgets('reçu du cache, fiche confirmée : provisoire, sans code', (
      tester,
    ) async {
      await profile();
      receipts.feed.add(Loaded(receipt(), fromCache: true));
      fiches.feed.add(Loaded(_fiche(receipt())));
      await pump(tester, size: const Size(400, 800), scale: 1.6);
      expect(k('receipt-unconfirmed'), findsOneWidget);
      await tapKey(tester, 'receipt-share');
      await tester.pump(const Duration(seconds: 10));
      await frames(tester);
      expect(k('receipt-provisional-dialog'), findsOneWidget);
      expect(built, isEmpty);
      await tapKey(tester, 'receipt-provisional-export');
      expect(built.single.$2, QrState.unconfirmed);
      expect(tester.takeException(), isNull);
    });

    testWidgets('annulé pendant « PDF incomplet » : l\'annulé sort', (
      tester,
    ) async {
      repos = ReceiptRepos(db, profileFromCache: true);
      confirmed(receipt());
      await pump(tester);
      await tapKey(tester, 'receipt-share');
      await tester.pump(const Duration(seconds: 10));
      await frames(tester);
      expect(k('pdf-incomplete-dialog'), findsOneWidget);
      confirmed(receipt(cancelled: true));
      await profile();
      repos.profileArrives();
      await settle(tester);
      await tapKey(tester, 'pdf-retry');
      await tester.pump(const Duration(seconds: 10));
      await frames(tester);
      final (r, qr, org) = built.single;
      expect((r.isActive, qr, org), (false, QrState.shown, 'Radio X'));
    });

    testWidgets('annulation non confirmée arrivée entre-temps : redemandé', (
      tester,
    ) async {
      repos = ReceiptRepos(db, profileFromCache: true);
      confirmed(receipt());
      await pump(tester);
      await tapKey(tester, 'receipt-share');
      await tester.pump(const Duration(seconds: 10));
      await frames(tester);
      receipts.feed.add(Loaded(receipt(cancelled: true), fromCache: true));
      await frames(tester);
      await tapKey(tester, 'pdf-anyway');
      await tester.pump(const Duration(seconds: 10));
      await frames(tester);
      expect(find.text('Annulation non confirmée'), findsOneWidget);
      expect(built, isEmpty);
      await tapKey(tester, 'receipt-provisional-export');
      expect(built.single.$1.isActive, isFalse);
      expect(built.single.$2, QrState.unconfirmed);
    });

    testWidgets('« Réessayer » relit le reçu et sa fiche ensemble', (
      tester,
    ) async {
      await profile();
      // Reçu confirmé, fiche seulement du cache.
      receipts.feed.add(Loaded(receipt()));
      fiches.feed.add(Loaded(_fiche(receipt()), fromCache: true));
      await pump(tester);
      await tapKey(tester, 'receipt-share');
      await tester.pump(const Duration(seconds: 4));
      await frames(tester);
      expect(k('receipt-provisional-dialog'), findsOneWidget);
      receipts.feed.first = Loaded(receipt(number: '0171/DR/2026'));
      fiches.feed.first = Loaded(_fiche(receipt()));
      await tapKey(tester, 'receipt-provisional-retry');
      expect((receipts.feed.ids.length, fiches.feed.ids.length), (2, 2));
      expect(
        (built.single.$1.number, built.single.$2),
        ('0171/DR/2026', QrState.shown),
      );
    });

    testWidgets('profil non lu : jamais de code sur un en-tête provisoire', (
      tester,
    ) async {
      repos = ReceiptRepos(db, profileFromCache: true);
      confirmed(receipt());
      await pump(tester);
      await tapKey(tester, 'receipt-share');
      await tester.pump(const Duration(seconds: 4));
      await frames(tester);
      expect(k('pdf-incomplete-dialog'), findsOneWidget);
      expect(saying('PROVISOIRE'), findsOneWidget);
      await tapKey(tester, 'pdf-anyway');
      expect(built.single.$2, QrState.unconfirmed);
    });
  });

  group('cases du cachet et des signatures', () {
    const all = SealChoice(stamp: true, signatures: true);
    CheckboxListTile box(WidgetTester tester, String key) =>
        tester.widget<CheckboxListTile>(k(key));

    for (final role in Role.values) {
      testWidgets('${role.name} : deux cases, cochées', (tester) async {
        me.value = member(role);
        await profile();
        confirmed(receipt());
        await pump(tester);
        expect(find.text('Mettre le cachet'), findsOneWidget);
        expect(find.text('Mettre les signatures'), findsOneWidget);
        await tapKey(tester, 'receipt-share');
        expect(sealed.last, all);
        await tapKey(tester, 'seal-signatures');
        for (final key in ['receipt-share', 'receipt-print', 'receipt-save']) {
          await tapKey(tester, key);
          expect(sealed.last, const SealChoice(stamp: true, signatures: false));
        }
      });
    }

    testWidgets('intérim terminé : aucune case', (tester) async {
      me.value = member(Role.caissierInterim, over: true);
      await profile();
      confirmed(receipt());
      await pump(tester);
      expect(k('seal-stamp'), findsNothing);
      await tapKey(tester, 'receipt-share');
      expect(sealed.single, SealChoice.none);
    });

    testWidgets('intérim terminé pendant l\'affichage : choix oublié', (
      tester,
    ) async {
      me.value = member(Role.caissierInterim);
      await profile();
      confirmed(receipt());
      await pump(tester);
      expect(k('seal-stamp'), findsOneWidget);
      me.value = member(Role.caissierInterim, over: true);
      await settle(tester);
      expect(k('seal-stamp'), findsNothing);
      await tapKey(tester, 'receipt-share');
      expect(sealed.single, SealChoice.none);
    });

    testWidgets('web : décochées', (tester) async {
      await profile();
      confirmed(receipt());
      await pump(tester, isWeb: true);
      expect(box(tester, 'seal-stamp').value, isFalse);
      expect(box(tester, 'seal-signatures').value, isFalse);
      await tapKey(tester, 'receipt-share');
      expect(sealed.single, SealChoice.none);
    });

    testWidgets('annulé : pas de case, une phrase', (tester) async {
      await profile();
      confirmed(receipt(cancelled: true));
      await pump(tester);
      expect(k('seal-stamp'), findsNothing);
      expect(
        find.text('Un document annulé sort sans cachet ni signatures.'),
        findsOneWidget,
      );
      await tapKey(tester, 'receipt-share');
      expect(sealed.single, SealChoice.none);
    });

    testWidgets('non confirmé : désactivées et dit ; confirmé : le choix '
        'revient', (tester) async {
      await profile();
      receipts.feed.add(Loaded(receipt(), fromCache: true));
      await pump(tester);
      const why = 'Le reçu sera « PROVISOIRE », sans cachet ni signature.';
      expect(find.text(why), findsOneWidget);
      for (final key in ['seal-stamp', 'seal-signatures']) {
        expect(box(tester, key).onChanged, isNull);
        expect(box(tester, key).value, isFalse);
      }
      confirmed(receipt());
      await settle(tester);
      expect(find.text(why), findsNothing);
      expect(box(tester, 'seal-stamp').onChanged, isNotNull);
      expect(box(tester, 'seal-stamp').value, isTrue);
    });

    testWidgets('confirmé pendant l\'export : ce qui était montré sort', (
      tester,
    ) async {
      await profile();
      receipts.feed.add(Loaded(receipt(), fromCache: true));
      await pump(tester);
      expect(box(tester, 'seal-stamp').value, isFalse);
      await tapKey(tester, 'receipt-share');
      expect(built, isEmpty);
      // Le serveur confirme pendant que l'export attend.
      confirmed(receipt());
      await frames(tester);
      await settle(tester);
      expect(built.single.$2, QrState.shown);
      expect(sealed.single, SealChoice.none);
      // Ensuite, les cases disent le choix, et le PDF suivant le suit.
      expect(box(tester, 'seal-stamp').value, isTrue);
      await tapKey(tester, 'receipt-share');
      expect(sealed.last, all);
    });

    testWidgets('confirmé pendant une question : les cases ne bougent pas', (
      tester,
    ) async {
      repos = ReceiptRepos(db, profileFromCache: true);
      receipts.feed.add(Loaded(receipt(), fromCache: true));
      await pump(tester);
      await tapKey(tester, 'receipt-share');
      await tester.pump(const Duration(seconds: 4));
      await frames(tester);
      expect(k('receipt-provisional-dialog'), findsOneWidget);
      confirmed(receipt());
      await frames(tester);
      expect(box(tester, 'seal-stamp').value, isFalse);
      expect(box(tester, 'seal-signatures').value, isFalse);
      await tapKey(tester, 'receipt-provisional-export');
      await tester.pump(const Duration(seconds: 4));
      await frames(tester);
      if (k('pdf-anyway').evaluate().isNotEmpty) {
        await tapKey(tester, 'pdf-anyway');
      }
      expect(sealed.single, SealChoice.none);
    });
  });

  group('images du PDF', () {
    const denied =
        'Vos droits ne permettent pas de lire le logo, le cachet et les '
        'signatures : ce PDF sort sans eux.';
    const missing =
        "Aucun logo n'est enregistré : celui de l'application sera imprimé.";

    testWidgets('lecture refusée : dit, sans bloquer', (tester) async {
      images = _Images(
        db,
        () => Stream.error(
          FirebaseException(plugin: 'x', code: 'permission-denied'),
        ),
      );
      me.value = member(Role.caissierInterim, over: true);
      await profile();
      confirmed(receipt());
      await pump(tester);
      expect(k('receipt-branding-denied'), findsOneWidget);
      expect(find.text(denied), findsOneWidget);
      expect(k('logo-missing'), findsNothing);
      await tapKey(tester, 'receipt-share');
      expect(built, hasLength(1));
    });

    testWidgets('aucun logo, une case cochée : dit ; sans case, rien', (
      tester,
    ) async {
      await profile();
      confirmed(receipt());
      await pump(tester);
      expect(k('receipt-branding-denied'), findsNothing);
      expect(k('logo-missing'), findsOneWidget);
      expect(find.text(missing), findsOneWidget);
      await tapKey(tester, 'seal-stamp');
      expect(k('logo-missing'), findsOneWidget);
      await tapKey(tester, 'seal-signatures');
      await settle(tester);
      expect(k('logo-missing'), findsNothing);
    });

    testWidgets('logo enregistré : rien', (tester) async {
      await profile();
      await repos.organizations.saveBranding(ws, Branding(logo: Uint8List(3)));
      confirmed(receipt());
      await pump(tester);
      expect(k('seal-stamp'), findsOneWidget);
      expect(k('logo-missing'), findsNothing);
    });

    testWidgets('profil ou images non confirmés : on ne sait pas', (
      tester,
    ) async {
      repos = ReceiptRepos(db, profileFromCache: true);
      confirmed(receipt());
      await pump(tester);
      expect(k('seal-stamp'), findsOneWidget);
      expect(k('logo-missing'), findsNothing);

      // Le cachet et les signatures sont dans le cache, le logo n'y est pas.
      repos = ReceiptRepos(db);
      await profile();
      images = _Images(
        db,
        () => Stream.value(
          Loaded(
            Branding(stamp: Uint8List(3), signatures: [Uint8List(3)]),
            fromCache: true,
          ),
        ),
      );
      await tester.pumpWidget(const SizedBox());
      await pump(tester);
      expect(k('seal-stamp'), findsOneWidget);
      expect(k('logo-missing'), findsNothing);
    });
  });

  testWidgets('400 px, texte à 1,6 : rien ne déborde, cibles de 48 px', (
    tester,
  ) async {
    receipts
      ..awaiting = true
      ..feed.add(Loaded(receipt(), fromCache: true));
    fiches.feed.add(Loaded(_fiche(receipt())));
    await pump(tester, size: const Size(400, 800), scale: 1.6);
    await expectUsable(tester, [
      'receipt-open-invoice',
      'receipt-open-book',
      'seal-stamp',
      'seal-signatures',
      'receipt-share',
      'receipt-print',
      'receipt-save',
      'receipt-renumber',
      'receipt-withdraw',
      'receipt-cancel',
    ]);
    await tapKey(tester, 'receipt-cancel');
    await tapKey(tester, 'receipt-cancel-yes');
    await expectUsable(tester, ['receipt-cancel-no', 'receipt-cancel-yes']);
    await tapKey(tester, 'receipt-cancel-no');
    await tapKey(tester, 'receipt-renumber');
    await expectUsable(tester, ['receipt-renumber-no', 'receipt-renumber-yes']);
    await tester.enterText(k('receipt-renumber-field'), '0160/X');
    await tapKey(tester, 'receipt-renumber-yes');
    expectWhole(tester, saying('doit suivre le modèle'));
    await tester.enterText(
      k('receipt-renumber-field'),
      '0160/DR-RTC-MALI/2026',
    );
    await tapKey(tester, 'receipt-renumber-yes');
    confirmed(receipt(cancelled: true));
    await frames(tester);
    expect(tester.takeException(), isNull);
  });
}
