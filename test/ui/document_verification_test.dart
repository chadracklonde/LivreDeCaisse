import 'dart:async';
import 'dart:typed_data';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/directory_repository.dart';
import 'package:livre_de_caisse/data/document_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/payment_repository.dart';
import 'package:livre_de_caisse/data/verification_repository.dart';
import 'package:livre_de_caisse/domain/doc_settings.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/organization.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/domain/verification.dart';
import 'package:livre_de_caisse/pdf/pdf_actions.dart';
import 'package:livre_de_caisse/pdf/qr_box.dart';
import 'package:livre_de_caisse/ui/document_detail_page.dart';

import '../domain/doc_fixtures.dart';
import '../domain/payment_fixtures.dart';
import '../helpers/receipt_screens.dart';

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

class _Docs extends DocumentRepository {
  _Docs(super.db, super.audit, super.directory);

  final feed = _Feed<Document?>();

  @override
  Stream<Loaded<Document?>> watchOne(String ws, String id) => feed.open(id);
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

/// Paiements connus de l'appareil seulement.
class _CachedPayments implements PaymentRepository {
  @override
  Stream<Loaded<List<Payment>>> watchForDocs(String ws, List<String> docIds) =>
      Stream.value(Loaded([pay()], fromCache: true));

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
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
}

Verification _fiche(Document d, {bool withdrawn = false}) =>
    Verification.fromMap({
      ...documentVerification(ws, d.toMap(), signer: 'Awa'),
      'replacedBy': null,
      'withdrawn': withdrawn,
      'withdrawAuditId': withdrawn ? 'a9' : null,
    });

const _unconfirmed =
    "Ce document n'a pas pu être confirmé par le serveur : le PDF sort sans "
    'code QR.';

void main() {
  late FakeFirebaseFirestore db;
  late ReceiptRepos repos;
  late CashServices cash;
  late _Docs docs;
  late _Verifications fiches;
  late _Platform platform;
  late ValueNotifier<Member> me;

  /// Document, code, nom de la radio de chaque PDF fait, aperçu compris.
  late List<(Document, QrState, String)> built;

  /// Le dernier PDF dit que les paiements n'y sont pas joints.
  bool? omitted;

  void start({bool profileFromCache = false}) {
    db = FakeFirebaseFirestore();
    repos = ReceiptRepos(db, profileFromCache: profileFromCache);
    cash = CashServices.fromFirestore(db);
    docs = _Docs(db, AuditLog(db), DirectoryRepository(db));
    fiches = _Verifications();
    platform = _Platform();
    me = ValueNotifier(member(Role.directeur));
    built = [];
    omitted = null;
  }

  setUp(start);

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

  /// Document et fiche confirmés.
  void confirmed(Document d, {bool withdrawn = false}) {
    docs.feed.add(Loaded(d));
    fiches.feed.add(Loaded(_fiche(d, withdrawn: withdrawn)));
  }

  Future<void> pump(
    WidgetTester tester, {
    Document? route,
    VerificationRepository? verifications,
    PaymentRepository? payments,
    Size size = tall,
    double scale = 1,
  }) async {
    await pumpHome(
      tester,
      DocumentDetailPage(
        document: route ?? doc(number: 'route'),
        member: me,
        workspaceId: ws,
        documents: docs,
        directory: repos.directory,
        organizations: repos.organizations,
        payments: payments ?? cash.payments,
        books: cash.books,
        rates: cash.rates,
        receipts: cash.receipts,
        verifications: verifications ?? fiches,
        previewBuilder: (_, _) => const Text('APERCU'),
        platform: platform,
        buildPdf:
            ({
              required doc,
              required org,
              required branding,
              required settings,
              required payments,
              required paymentsOmitted,
              required qr,
              required seals,
              required draft,
            }) async {
              built.add((doc, qr, org.legalName));
              omitted = paymentsOmitted;
              return Uint8List(1);
            },
        now: () => receiptNow,
      ),
      size: size,
      scale: scale,
    );
    await settle(tester);
  }

  group('code QR du PDF', () {
    testWidgets('confirmé : le code, avec le document de cette lecture', (
      tester,
    ) async {
      await profile();
      confirmed(doc(number: '7/X'));
      // La route portait un autre état : il ne s'imprime jamais.
      await pump(tester, route: doc(number: 'vieux'));
      confirmed(doc(number: '8/X'));
      await settle(tester);
      for (final b in ['share', 'print', 'save']) {
        await tapKey(tester, 'detail-$b');
      }
      expect(built, hasLength(3));
      for (final (d, qr, org) in built) {
        expect((d.number, qr, org), ('8/X', QrState.shown, 'Radio X'));
      }
      expect(platform.done, hasLength(3));
      expect({...docs.feed.ids, ...fiches.feed.ids}, {'d1'});
    });

    testWidgets('retiré de la vérification : sans code, sans question', (
      tester,
    ) async {
      await profile();
      confirmed(doc(), withdrawn: true);
      await pump(tester);
      await tapKey(tester, 'detail-share');
      expect(built.single.$2, QrState.withdrawn);
    });

    for (final (name, document, fiche) in [
      (
        'document créé ou modifié hors ligne',
        Loaded<Document?>(doc(), fromCache: true),
        Loaded<Verification?>(_fiche(doc())),
      ),
      (
        'fiche pas encore confirmée',
        Loaded<Document?>(doc()),
        Loaded<Verification?>(_fiche(doc()), fromCache: true),
      ),
      (
        'lecture refusée',
        const Loaded<Document?>(null, incomplete: true),
        Loaded<Verification?>(_fiche(doc())),
      ),
      (
        'document refusé par le serveur',
        const Loaded<Document?>(null),
        const Loaded<Verification?>(null),
      ),
    ]) {
      testWidgets('$name : dit, puis sans code si on insiste', (tester) async {
        await profile();
        docs.feed.add(document);
        fiches.feed.add(fiche);
        await pump(tester, route: doc(), scale: 1.6);
        await tapKey(tester, 'detail-share');
        await tester.pump(const Duration(seconds: 4));
        await frames(tester);
        expect(k('document-unconfirmed-dialog'), findsOneWidget);
        expect(find.text(_unconfirmed), findsOneWidget);
        expect(built, isEmpty);
        await expectUsable(tester, [
          for (final b in ['cancel', 'export', 'retry'])
            'document-unconfirmed-$b',
        ]);
        await tapKey(tester, 'document-unconfirmed-cancel');
        expect(platform.done, isEmpty);

        await tapKey(tester, 'detail-share');
        await tester.pump(const Duration(seconds: 4));
        await frames(tester);
        await tapKey(tester, 'document-unconfirmed-export');
        expect(built.single.$2, QrState.unconfirmed);
        expect(platform.done, hasLength(1));
      });
    }

    testWidgets('« Réessayer » relit les deux : confirmé, le code sort', (
      tester,
    ) async {
      await profile();
      docs.feed.add(Loaded(doc(), fromCache: true));
      fiches.feed.add(Loaded(_fiche(doc())));
      await pump(tester);
      expect(saying('Tant qu\'il ne l\'est pas, son PDF sort'), findsOneWidget);
      await tapKey(tester, 'detail-share');
      await tester.pump(const Duration(seconds: 4));
      await frames(tester);
      docs.feed.first = Loaded(doc(number: '9/X'));
      await tapKey(tester, 'document-unconfirmed-retry');
      await settle(tester);
      expect(built.single.$1.number, '9/X');
      expect(built.single.$2, QrState.shown);
      expect(k('detail-unconfirmed-note'), findsNothing);
    });

    testWidgets('annulation non confirmée : le dire ainsi', (tester) async {
      await profile();
      final d = doc(status: DocStatus.cancelled);
      docs.feed.add(Loaded(d, fromCache: true));
      fiches.feed.add(Loaded(_fiche(d), fromCache: true));
      await pump(tester);
      await tapKey(tester, 'detail-share');
      await tester.pump(const Duration(seconds: 4));
      await frames(tester);
      expect(find.text('Annulation non confirmée'), findsOneWidget);
      expect(
        saying(
          "L'annulation de ce document n'a pas pu être confirmée par le "
          'serveur',
        ),
        findsWidgets,
      );
    });

    testWidgets('profil incomplet : jamais de code sur un en-tête provisoire', (
      tester,
    ) async {
      start(profileFromCache: true);
      confirmed(doc());
      await pump(tester);
      await tapKey(tester, 'detail-share');
      await tester.pump(const Duration(seconds: 4));
      await frames(tester);
      expect(k('document-unconfirmed-dialog'), findsNothing);
      expect(k('pdf-incomplete-dialog'), findsOneWidget);
      expect(
        saying('Exporté tel quel, le document sortira sans code QR.'),
        findsOneWidget,
      );
      await tapKey(tester, 'pdf-anyway');
      expect(built.single.$2, QrState.unconfirmed);
    });

    testWidgets('paiements non confirmés : le code atteste le document, il '
        'reste', (tester) async {
      await profile();
      confirmed(doc());
      await pump(tester, payments: _CachedPayments());
      await tapKey(tester, 'detail-share');
      await tester.pump(const Duration(seconds: 4));
      await frames(tester);
      expect(k('document-unconfirmed-dialog'), findsNothing);
      final dialog = k('pdf-incomplete-dialog');
      expect(dialog, findsOneWidget);
      expect(
        find.descendant(
          of: dialog,
          matching: saying(
            'le PDF sort sans les paiements ni le reste à payer',
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dialog, matching: saying('sans code QR')),
        findsNothing,
      );
      await tapKey(tester, 'pdf-anyway');
      expect(built.single.$2, QrState.shown);
      expect(omitted, isTrue);
    });

    testWidgets('annulé pendant la question « incomplet » : c\'est l\'annulé '
        'qui sort', (tester) async {
      start(profileFromCache: true);
      confirmed(doc());
      await pump(tester);
      await tapKey(tester, 'detail-share');
      await tester.pump(const Duration(seconds: 4));
      await frames(tester);
      expect(k('pdf-incomplete-dialog'), findsOneWidget);
      confirmed(doc(status: DocStatus.cancelled, number: '12/X'));
      repos.profileArrives();
      await tapKey(tester, 'pdf-retry');
      await settle(tester);
      expect(built.single.$1.status, DocStatus.cancelled);
      expect(built.single.$1.number, '12/X');
      expect(built.single.$2, QrState.shown);
    });

    testWidgets('modifié ici pendant la question : plus confirmé, on '
        'redemande', (tester) async {
      start(profileFromCache: true);
      confirmed(doc());
      await pump(tester);
      await tapKey(tester, 'detail-share');
      await tester.pump(const Duration(seconds: 4));
      await frames(tester);
      docs.feed.add(Loaded(doc(number: '13/X'), fromCache: true));
      await frames(tester);
      await tapKey(tester, 'pdf-anyway');
      await tester.pump(const Duration(seconds: 4));
      await frames(tester);
      expect(built, isEmpty);
      expect(k('document-unconfirmed-dialog'), findsOneWidget);
      await tapKey(tester, 'document-unconfirmed-export');
      await tester.pump(const Duration(seconds: 4));
      await frames(tester);
      await tapKey(tester, 'pdf-anyway');
      expect(built.single.$1.number, '13/X');
      expect(built.single.$2, QrState.unconfirmed);
    });
  });

  group('vérification publique', () {
    for (final (role, allowed) in [
      (Role.directeur, true),
      (Role.chargeFinances, true),
      (Role.caissier, false),
      (Role.caissierInterim, false),
    ]) {
      testWidgets(
        '${role.name} : ${allowed ? 'bouton' : 'ni bouton ni note'}',
        (tester) async {
          me.value = member(role);
          for (final withdrawn in [false, true]) {
            confirmed(doc(), withdrawn: withdrawn);
            await pump(tester, scale: 1.6);
            expect(
              k('detail-withdraw'),
              allowed ? findsOneWidget : findsNothing,
            );
            expect(
              saying('Retiré de la vérification publique'),
              allowed && withdrawn ? findsOneWidget : findsNothing,
            );
            if (allowed) {
              expect(
                find.text(
                  withdrawn
                      ? 'Rétablir la vérification'
                      : 'Retirer de la vérification',
                ),
                findsOneWidget,
              );
              await expectUsable(tester, ['detail-withdraw']);
            } else {
              expect(find.text('Vérification publique'), findsNothing);
            }
          }
        },
      );
    }

    testWidgets('un rôle retiré pendant l\'affichage masque le bouton', (
      tester,
    ) async {
      confirmed(doc());
      await pump(tester);
      me.value = member(Role.caissier);
      await frames(tester);
      expect(k('detail-withdraw'), findsNothing);
    });

    testWidgets('retirer : la question dit ce que verra le public', (
      tester,
    ) async {
      confirmed(doc(number: '7/X'));
      await pump(tester, size: const Size(400, 800), scale: 1.6);
      await tester.dragUntilVisible(
        k('detail-withdraw'),
        find.byType(ListView),
        const Offset(0, -200),
      );
      await tapKey(tester, 'detail-withdraw');
      for (final text in [
        'Le code QR déjà imprimé ne confirmera plus ce document.',
        'La radio a retiré ce document',
      ]) {
        expect(saying(text), findsOneWidget);
      }
      await expectUsable(tester, ['detail-withdraw-no', 'detail-withdraw-yes']);
      await tapKey(tester, 'detail-withdraw-no');
      expect(fiches.calls, isEmpty);
      await tapKey(tester, 'detail-withdraw');
      await tapKey(tester, 'detail-withdraw-yes');
      expect(fiches.calls, [('d1', true, 'Facture n° 7/X')]);
    });

    testWidgets('hors ligne : demandé, jamais dit fait avant le serveur', (
      tester,
    ) async {
      confirmed(doc());
      await pump(tester, scale: 1.6);
      await tapKey(tester, 'detail-withdraw');
      await tapKey(tester, 'detail-withdraw-yes');
      // Le cache montre déjà la fiche retirée, écriture en attente.
      fiches.feed.add(Loaded(_fiche(doc(), withdrawn: true), fromCache: true));
      await tester.pump(const Duration(minutes: 10));
      expect(saying('Retiré de la vérification publique'), findsNothing);
      expect(saying('Document retiré'), findsNothing);
      expect(saying('pas encore confirmée par le serveur'), findsOneWidget);
      expect(saying('un refus ne vous sera pas signalé'), findsOneWidget);
      expect(k('detail-verification-unconfirmed'), findsOneWidget);
      expect(k('detail-outcome-close'), findsNothing);
      expect(enabled(tester, 'detail-withdraw'), isFalse);
      expect(tester.takeException(), isNull);

      fiches.answer!.complete();
      confirmed(doc(), withdrawn: true);
      await frames(tester);
      expect(saying('Retiré de la vérification publique'), findsOneWidget);
      expect(k('detail-verification-unconfirmed'), findsNothing);
      expect(saying('Document retiré de la vérification'), findsOneWidget);
      expect(find.text('Rétablir la vérification'), findsOneWidget);
      await tapKey(tester, 'detail-outcome-close');
      expect(k('detail-outcome'), findsNothing);
    });

    testWidgets('page rouverte avec un retrait en attente : non confirmé', (
      tester,
    ) async {
      docs.feed.add(Loaded(doc()));
      fiches.feed.add(Loaded(_fiche(doc(), withdrawn: true), fromCache: true));
      await pump(tester, scale: 1.6);
      expect(
        saying(
          'Retrait de la vérification publique non confirmé par le '
          'serveur',
        ),
        findsOneWidget,
      );
      expect(saying('Retiré de la vérification publique'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('refus : visible jusqu\'à sa fermeture', (tester) async {
      confirmed(doc());
      await pump(tester, scale: 1.6);
      await tapKey(tester, 'detail-withdraw');
      await tapKey(tester, 'detail-withdraw-yes');
      fiches.answer!.completeError(
        const OperationException('Retrait refusé : droits changés.'),
      );
      confirmed(doc());
      // Même si le rôle a changé entre-temps : la réponse reste due.
      me.value = member(Role.caissier);
      await tester.pump(const Duration(minutes: 5));
      await frames(tester);
      expect(saying('Retrait refusé : droits changés.'), findsOneWidget);
      expect(saying('Retiré de la vérification publique'), findsNothing);
      await tapKey(tester, 'detail-outcome-close');
      expect(saying('Retrait refusé'), findsNothing);
    });

    testWidgets('page quittée : le refus passe par les barres communes', (
      tester,
    ) async {
      confirmed(doc(number: '7/X'));
      await pumpOpener(
        tester,
        (context) => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => DocumentDetailPage(
              document: doc(),
              member: me,
              workspaceId: ws,
              documents: docs,
              directory: repos.directory,
              organizations: repos.organizations,
              payments: cash.payments,
              books: cash.books,
              rates: cash.rates,
              receipts: cash.receipts,
              verifications: fiches,
              previewBuilder: (_, _) => const Text('APERCU'),
              now: () => receiptNow,
            ),
          ),
        ),
      );
      await tapKey(tester, 'detail-withdraw');
      await tapKey(tester, 'detail-withdraw-yes');
      Navigator.of(tester.element(k('detail-withdraw'))).pop();
      await settle(tester);
      await tester.pump(const Duration(seconds: 1));
      fiches.answer!.completeError(const OperationException('Retrait refusé.'));
      await frames(tester);
      expect(saying('retrait refusé.'), findsOneWidget);
    });

    testWidgets('fiche inconnue ou absente : aucun bouton', (tester) async {
      docs.feed.add(Loaded(doc()));
      for (final l in [
        const Loaded<Verification?>(null, fromCache: true),
        const Loaded<Verification?>(null, incomplete: true),
        const Loaded<Verification?>(null),
      ]) {
        fiches.feed.add(l);
        await pump(tester);
        expect(k('detail-withdraw'), findsNothing);
        expect(k('detail-verification-unconfirmed'), findsOneWidget);
      }
    });

    testWidgets('un document annulé se retire aussi', (tester) async {
      confirmed(doc(status: DocStatus.cancelled));
      await pump(tester);
      expect(k('detail-withdraw'), findsOneWidget);
    });

    testWidgets('le vrai dépôt : fiche, journal, puis rétabli', (tester) async {
      final d = doc(number: '7/X');
      docs.feed.add(Loaded(d));
      await db.doc('verifications/d1').set({
        ...documentVerification(ws, d.toMap(), signer: ''),
        'replacedBy': null,
        'withdrawn': false,
        'withdrawAuditId': null,
      });
      await pump(tester, verifications: cash.verifications);
      for (final withdrawn in [true, false]) {
        await tapKey(tester, 'detail-withdraw');
        await tapKey(tester, 'detail-withdraw-yes');
        await settle(tester);
        final fiche = (await db.doc('verifications/d1').get()).data()!;
        expect(fiche['withdrawn'], withdrawn);
        final entry = await db
            .doc('$root/audit/${fiche['withdrawAuditId']}')
            .get();
        expect(
          entry.data()!['action'],
          withdrawn ? 'verificationWithdrawn' : 'verificationRestored',
        );
        expect(entry.data()!['detail'], 'Facture n° 7/X');
      }
    });
  });
}
