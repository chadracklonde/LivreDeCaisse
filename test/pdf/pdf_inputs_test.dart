import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/data/directory_repository.dart';
import 'package:livre_de_caisse/data/document_repository.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/payment_repository.dart';
import 'package:livre_de_caisse/data/verification_repository.dart';
import 'package:livre_de_caisse/domain/doc_settings.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/organization.dart';
import 'package:livre_de_caisse/domain/payment.dart';
import 'package:livre_de_caisse/domain/verification.dart';
import 'package:livre_de_caisse/pdf/pdf_inputs.dart';
import 'package:livre_de_caisse/pdf/qr_box.dart';
import 'package:livre_de_caisse/pdf/seal_choice.dart';

import '../domain/doc_fixtures.dart';
import '../domain/payment_fixtures.dart';
import '../helpers/scripted_firestore.dart';

/// Un flux par abonnement, que le test alimente à la main.
class _Orgs extends OrganizationRepository {
  _Orgs(super.db);

  final org = <StreamController<Loaded<Organization?>>>[];
  final branding = <StreamController<Loaded<Branding>>>[];
  final sealsAsked = <bool>[];

  @override
  Stream<Loaded<Organization?>> watchLoaded(String ws) {
    final c = StreamController<Loaded<Organization?>>();
    org.add(c);
    return c.stream;
  }

  @override
  Stream<Loaded<Branding>> watchBrandingLoaded(
    String ws, {
    required bool includeSeals,
  }) {
    sealsAsked.add(includeSeals);
    final c = StreamController<Loaded<Branding>>();
    branding.add(c);
    return c.stream;
  }
}

class _Dir extends DirectoryRepository {
  _Dir(super.db);

  final settings = <StreamController<Loaded<DocSettings?>>>[];

  @override
  Stream<Loaded<DocSettings?>> watchSettingsLoaded(String ws) {
    final c = StreamController<Loaded<DocSettings?>>();
    settings.add(c);
    return c.stream;
  }
}

class _Payments implements PaymentRepository {
  final asked = <List<String>>[];
  final flows = <StreamController<Loaded<List<Payment>>>>[];

  @override
  Stream<Loaded<List<Payment>>> watchForDocs(String ws, List<String> docIds) {
    asked.add(docIds);
    final c = StreamController<Loaded<List<Payment>>>();
    flows.add(c);
    return c.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Documents implements DocumentRepository {
  final asked = <String>[];
  final flows = <StreamController<Loaded<Document?>>>[];

  @override
  Stream<Loaded<Document?>> watchOne(String ws, String id) {
    asked.add(id);
    final c = StreamController<Loaded<Document?>>();
    flows.add(c);
    return c.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Verifications implements VerificationRepository {
  final asked = <String>[];
  final flows = <StreamController<Loaded<Verification?>>>[];

  @override
  Stream<Loaded<Verification?>> watch(String id) {
    asked.add(id);
    final c = StreamController<Loaded<Verification?>>();
    flows.add(c);
    return c.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Verification _fiche({bool withdrawn = false}) => Verification.fromMap({
  ...documentVerification('w1', doc().toMap(), signer: 'X'),
  'replacedBy': null,
  'withdrawn': withdrawn,
  'withdrawAuditId': withdrawn ? 'a1' : null,
});

const _short = Duration(milliseconds: 50);

void main() {
  late _Orgs orgs;
  late _Dir dir;
  late PdfInputsSource source;

  setUp(() {
    final db = FakeFirebaseFirestore();
    orgs = _Orgs(db);
    dir = _Dir(db);
    source = PdfInputsSource(
      organizations: orgs,
      directory: dir,
      workspaceId: 'w1',
      wait: _short,
      seals: _all,
    );
    addTearDown(source.dispose);
  });

  final org = Organization.fromMap({'legalName': 'Radio Mali'});

  void confirmEverything() {
    source.start();
    orgs.org.last.add(Loaded<Organization?>(org));
    orgs.branding.last.add(Loaded(Branding(logo: _bytes(5))));
    dir.settings.last.add(const Loaded<DocSettings?>(null));
  }

  test('tout confirmé : complet, profil et réglages lus', () async {
    confirmEverything();
    final i = await source.current();
    expect(i.complete, isTrue);
    expect(i.org.legalName, 'Radio Mali');
    expect(i.branding.logo, isNotNull);
    expect(i.settings.signOffLabel, DocSettings.defaults.signOffLabel);
    expect(orgs.sealsAsked, [true]);
  });

  test('profil en erreur : incomplet, jamais présenté comme complet', () async {
    source.start();
    orgs.org.last.addError(
      FirebaseException(plugin: 'cloud_firestore', code: 'unavailable'),
    );
    orgs.branding.last.add(Loaded(Branding(logo: _bytes(5))));
    dir.settings.last.add(const Loaded<DocSettings?>(null));
    final i = await source.current();
    expect(i.complete, isFalse);
  });

  test(
    'profil absent du cache seulement : incomplet après l\'attente',
    () async {
      source.start();
      orgs.org.last.add(const Loaded<Organization?>(null, fromCache: true));
      orgs.branding.last.add(Loaded(Branding(logo: _bytes(5))));
      dir.settings.last.add(const Loaded<DocSettings?>(null));
      expect((await source.current()).complete, isFalse);
    },
  );

  test('rien ne répond : incomplet, au bout de l\'attente', () async {
    final i = await source.current().timeout(const Duration(seconds: 2));
    expect(i.complete, isFalse);
  });

  test('réglages illisibles : incomplets', () async {
    source.start();
    orgs.org.last.add(Loaded<Organization?>(org));
    orgs.branding.last.add(Loaded(Branding(logo: _bytes(5))));
    dir.settings.last.add(const Loaded<DocSettings?>(null, incomplete: true));
    expect((await source.current()).complete, isFalse);
  });

  test('images partielles du cache, puis complètes : les complètes', () async {
    final slow = PdfInputsSource(
      organizations: orgs,
      directory: dir,
      workspaceId: 'w1',
      wait: const Duration(seconds: 2),
      seals: _all,
    );
    addTearDown(slow.dispose);
    slow.start();
    orgs.org.last.add(Loaded<Organization?>(org));
    dir.settings.last.add(const Loaded<DocSettings?>(null));
    orgs.branding.last.add(Loaded(Branding(logo: _bytes(5)), fromCache: true));
    // La réponse du serveur arrive pendant l'attente : on la prend.
    Timer(const Duration(milliseconds: 20), () {
      orgs.branding.last.add(
        Loaded(
          Branding(logo: _bytes(5), stamp: _bytes(7), signatures: [_bytes(9)]),
        ),
      );
    });
    final i = await slow.current();
    expect(i.branding.stamp, isNotNull);
    expect(i.branding.signatures, hasLength(1));
    expect(i.complete, isTrue);
  });

  test(
    'une valeur plus récente passe devant : rien n\'est mis en cache',
    () async {
      source.start();
      orgs.org.last.add(Loaded<Organization?>(org));
      dir.settings.last.add(const Loaded<DocSettings?>(null));
      orgs.branding.last.add(Loaded(Branding(logo: _bytes(5))));
      expect((await source.current()).branding.stamp, isNull);
      orgs.branding.last.add(
        Loaded(Branding(logo: _bytes(5), stamp: _bytes(7))),
      );
      await Future<void>.delayed(Duration.zero);
      expect((await source.current()).branding.stamp, isNotNull);
    },
  );

  test('un échec n\'est pas gardé : la relecture le remplace', () async {
    source.start();
    orgs.org.last.addError(StateError('x'));
    orgs.branding.last.add(Loaded(Branding(logo: _bytes(5))));
    dir.settings.last.add(const Loaded<DocSettings?>(null));
    expect((await source.current()).complete, isFalse);
    // « Réessayer » : nouveaux abonnements, le profil arrive.
    final retry = source.current(retry: true);
    await Future<void>.delayed(Duration.zero);
    orgs.org.last.add(Loaded<Organization?>(org));
    orgs.branding.last.add(Loaded(Branding(logo: _bytes(5))));
    dir.settings.last.add(const Loaded<DocSettings?>(null));
    final i = await retry;
    expect(i.complete, isTrue);
    expect(i.org.legalName, 'Radio Mali');
    expect(orgs.org, hasLength(2));
  });

  test('images refusées par les droits : sans images, mais complet', () async {
    source.start();
    orgs.org.last.add(Loaded<Organization?>(org));
    dir.settings.last.add(const Loaded<DocSettings?>(null));
    orgs.branding.last.addError(
      FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'),
    );
    final i = await source.current();
    expect(i.brandingDenied, isTrue);
    expect(i.complete, isTrue);
    expect(i.branding.stamp, isNull);
  });

  test('images en erreur autre que les droits : incomplet', () async {
    source.start();
    orgs.org.last.add(Loaded<Organization?>(org));
    dir.settings.last.add(const Loaded<DocSettings?>(null));
    orgs.branding.last.addError(
      FirebaseException(plugin: 'cloud_firestore', code: 'unavailable'),
    );
    final i = await source.current();
    expect(i.brandingDenied, isFalse);
    expect(i.complete, isFalse);
  });

  test('images vides du cache : inconnues, donc incomplet', () async {
    source.start();
    orgs.org.last.add(Loaded<Organization?>(org));
    dir.settings.last.add(const Loaded<DocSettings?>(null));
    orgs.branding.last.add(const Loaded(Branding(), fromCache: true));
    expect((await source.current()).complete, isFalse);
  });

  test('l\'attente épuisée n\'est pas refaite à chaque appel', () async {
    source.start();
    orgs.org.last.add(const Loaded<Organization?>(null, fromCache: true));
    final sw = Stopwatch()..start();
    await source.current();
    final first = sw.elapsedMilliseconds;
    sw.reset();
    await source.current();
    expect(sw.elapsedMilliseconds, lessThan(first));
  });
  group('paiements', () {
    late _Payments payments;

    PdfInputsSource open({String? invoiceId = 'd1'}) {
      payments = _Payments();
      source = PdfInputsSource(
        organizations: orgs,
        directory: dir,
        workspaceId: 'w1',
        payments: payments,
        invoiceId: invoiceId,
        wait: _short,
        seals: _all,
      );
      addTearDown(source.dispose);
      confirmEverything();
      return source;
    }

    test('sans facture : aucune lecture, rien ne manque', () async {
      open(invoiceId: null);
      final i = await source.current();
      expect(payments.asked, isEmpty);
      expect(i.payments, isEmpty);
      expect(i.paymentsConfirmed, isTrue);
      expect(i.complete, isTrue);
    });

    test('reçus du serveur : complet', () async {
      open();
      payments.flows.single.add(Loaded([pay()]));
      final i = await source.current();
      expect(payments.asked, [
        ['d1'],
      ]);
      expect([for (final p in i.payments) p.id], ['p1']);
      expect(i.paymentsConfirmed, isTrue);
      expect(i.complete, isTrue);
    });

    for (final (name, loaded) in [
      ('du cache', Loaded([pay()], fromCache: true)),
      ('avec un illisible', Loaded([pay()], skipped: 1)),
      ('incomplets', Loaded([pay()], incomplete: true)),
    ]) {
      test('$name : montrés, mais pas confirmés', () async {
        open();
        payments.flows.single.add(loaded);
        final i = await source.current();
        expect(i.payments, hasLength(1));
        expect(i.paymentsConfirmed, isFalse);
        expect(i.profileComplete, isTrue);
        expect(i.complete, isFalse);
      });
    }

    test('en erreur, ou sans réponse : pas confirmés', () async {
      open();
      expect((await source.current()).paymentsConfirmed, isFalse);
      payments.flows.single.addError(StateError('x'));
      final i = await source.current();
      expect(i.paymentsConfirmed, isFalse);
      expect(i.complete, isFalse);
    });

    test(
      'une erreur après une réponse : les derniers connus restent',
      () async {
        open();
        payments.flows.single
          ..add(Loaded([pay()]))
          ..addError(StateError('x'));
        await Future<void>.delayed(Duration.zero);
        expect(source.snapshot.payments, hasLength(1));
        expect(source.snapshot.paymentsConfirmed, isFalse);
      },
    );

    test('« Réessayer » les relit, sans vider l\'écran entre-temps', () async {
      open();
      payments.flows.single.add(Loaded([pay()]));
      await source.current();
      final retry = source.current(retry: true);
      expect(payments.asked, hasLength(2));
      expect(source.snapshot.payments, hasLength(1));
      expect(source.snapshot.paymentsConfirmed, isFalse);
      orgs.org.last.add(Loaded<Organization?>(org));
      orgs.branding.last.add(Loaded(Branding(logo: _bytes(5))));
      dir.settings.last.add(const Loaded<DocSettings?>(null));
      payments.flows.last.add(Loaded([pay(), pay(id: 'p2')]));
      final i = await retry;
      expect(i.payments, hasLength(2));
      expect(i.complete, isTrue);
    });

    test('attend la réponse du serveur sur les paiements', () async {
      open();
      payments.flows.single.add(const Loaded([], fromCache: true));
      Timer(const Duration(milliseconds: 10), () {
        payments.flows.single.add(Loaded([pay()]));
      });
      final i = await source.current();
      expect(i.payments, hasLength(1));
      expect(i.complete, isTrue);
    });

    test('le vrai dépôt : les paiements de cette facture seulement', () async {
      final db = FakeFirebaseFirestore();
      for (final p in [pay(), pay(id: 'p2', docId: 'autre')]) {
        await db.doc('workspaces/w1/payments/${p.id}').set(p.toMap());
      }
      final s = PdfInputsSource(
        organizations: OrganizationRepository(db),
        directory: DirectoryRepository(db),
        workspaceId: 'w1',
        payments: CashServices.fromFirestore(db).payments,
        invoiceId: 'd1',
        seals: _all,
      );
      addTearDown(s.dispose);
      final i = await s.current();
      expect([for (final p in i.payments) p.id], ['p1']);
      expect(i.complete, isTrue);
    });
  });

  group('document et fiche publique', () {
    late _Documents documents;
    late _Verifications fiches;

    void open() {
      documents = _Documents();
      fiches = _Verifications();
      source = PdfInputsSource(
        organizations: orgs,
        directory: dir,
        workspaceId: 'w1',
        documents: documents,
        verifications: fiches,
        documentId: 'd1',
        wait: _short,
        seals: _all,
      );
      addTearDown(source.dispose);
      confirmEverything();
    }

    Future<PdfInputs> read(
      Loaded<Document?>? d,
      Loaded<Verification?>? v,
    ) async {
      open();
      if (d != null) documents.flows.single.add(d);
      if (v != null) fiches.flows.single.add(v);
      return source.current();
    }

    test('sans document à suivre : aucune lecture, pas de code', () async {
      confirmEverything();
      final i = await source.current();
      expect(i.qr, QrState.unconfirmed);
      expect(i.document, isNull);
      expect(i.complete, isTrue);
    });

    test(
      'les deux confirmés : le code, et le document de cette lecture',
      () async {
        final d = doc(number: '7/X');
        final i = await read(Loaded(d), Loaded(_fiche()));
        expect(documents.asked, ['d1']);
        expect(fiches.asked, ['d1']);
        expect(i.qr, QrState.shown);
        expect(i.document, same(d));
        expect(i.complete, isTrue);
      },
    );

    test('fiche retirée', () async {
      final i = await read(Loaded(doc()), Loaded(_fiche(withdrawn: true)));
      expect(i.qr, QrState.withdrawn);
    });

    final d = doc();
    for (final (name, document, fiche) in [
      (
        'document en cache ou en attente',
        Loaded<Document?>(d, fromCache: true),
        Loaded<Verification?>(_fiche()),
      ),
      (
        'document incomplet',
        Loaded<Document?>(d, incomplete: true),
        Loaded<Verification?>(_fiche()),
      ),
      (
        'document illisible',
        const Loaded<Document?>(null, incomplete: true),
        Loaded<Verification?>(_fiche()),
      ),
      (
        'document absent',
        const Loaded<Document?>(null),
        Loaded<Verification?>(_fiche()),
      ),
      ('document jamais reçu', null, Loaded<Verification?>(_fiche())),
      (
        'fiche en cache ou en attente',
        Loaded<Document?>(d),
        Loaded<Verification?>(_fiche(), fromCache: true),
      ),
      (
        'fiche illisible',
        Loaded<Document?>(d),
        const Loaded<Verification?>(null, incomplete: true),
      ),
      (
        'fiche absente',
        Loaded<Document?>(d),
        const Loaded<Verification?>(null),
      ),
      ('fiche jamais reçue', Loaded<Document?>(d), null),
    ]) {
      test('$name : pas de code, sans rendre le profil incomplet', () async {
        final i = await read(document, fiche);
        expect(i.qr, QrState.unconfirmed);
        expect(i.document, document?.value);
        expect(i.complete, isTrue);
      });
    }

    test('un flux en erreur après une confirmation : plus de code', () async {
      for (final broken in [0, 1]) {
        open();
        documents.flows.single.add(Loaded(doc()));
        fiches.flows.single.add(Loaded(_fiche()));
        expect((await source.current()).qr, QrState.shown);
        (broken == 0 ? documents.flows : fiches.flows).single.addError(
          StateError('x'),
        );
        await Future<void>.delayed(Duration.zero);
        expect(source.snapshot.qr, QrState.unconfirmed);
      }
    });

    test('attend la réponse du serveur sur les deux', () async {
      open();
      documents.flows.single.add(Loaded(doc(), fromCache: true));
      fiches.flows.single.add(Loaded(_fiche(), fromCache: true));
      Timer(const Duration(milliseconds: 5), () {
        documents.flows.single.add(Loaded(doc(number: '8/X')));
      });
      Timer(const Duration(milliseconds: 10), () {
        fiches.flows.single.add(Loaded(_fiche()));
      });
      final i = await source.current();
      expect(i.qr, QrState.shown);
      expect(i.document!.number, '8/X');
    });

    test('« Réessayer » relit les deux ; le document connu reste, non '
        'confirmé', () async {
      open();
      documents.flows.single.add(Loaded(doc()));
      fiches.flows.single.add(Loaded(_fiche()));
      await source.current();
      final retry = source.current(retry: true);
      expect(documents.asked, hasLength(2));
      expect(fiches.asked, hasLength(2));
      expect(source.snapshot.document, isNotNull);
      expect(source.snapshot.qr, QrState.unconfirmed);
      orgs.org.last.add(Loaded<Organization?>(org));
      orgs.branding.last.add(Loaded(Branding(logo: _bytes(5))));
      dir.settings.last.add(const Loaded<DocSettings?>(null));
      documents.flows.last.add(Loaded(doc()));
      fiches.flows.last.add(Loaded(_fiche()));
      expect((await retry).qr, QrState.shown);
    });
  });

  group('cachets non confirmés par le serveur (R24)', () {
    Map<String, Map<String, Object?>> images(List<String> names) => {
      for (final n in names)
        n: {
          'data': base64Encode([1, 2, 3]),
        },
    };

    /// Le vrai dépôt, profil et réglages en cache, serveur muet.
    Future<PdfInputs> read({
      required SealChoice seals,
      required Map<String, Map<String, Object?>> branding,
      bool cache = true,
      int signers = 1,
      bool receipt = false,
    }) async {
      final f = ScriptedFirestore();
      final s = PdfInputsSource(
        organizations: OrganizationRepository(f),
        directory: DirectoryRepository(f),
        workspaceId: 'w1',
        wait: const Duration(milliseconds: 80),
        seals: seals,
        receipt: receipt,
      )..start();
      f.emitDoc('workspaces/w1/organization/main', {
        'legalName': 'Radio Mali',
        'signatories': [
          for (var i = 0; i < signers; i++) {'name': 'S$i', 'title': 'T'},
        ],
      }, cache: cache);
      f.emitDoc('workspaces/w1/docSettings/main', {
        'showWordsDefault': true,
        'strikeEmptyRows': true,
        'signOffLabel': 'X',
      }, cache: cache);
      f.emitQuery('workspaces/w1/branding', branding, cache: cache);
      // Sans case cochée, seul le logo est lu.
      f.emitDoc('workspaces/w1/branding/logo', branding['logo'], cache: cache);
      final i = await s.current();
      s.dispose();
      return i;
    }

    test(
      'logo seul en cache, serveur muet : incomplet, cases cochées',
      () async {
        final i = await read(seals: _all, branding: images(['logo']));
        expect(i.branding.logo, isNotNull);
        expect(i.branding.stamp, isNull);
        expect(i.complete, isFalse);
      },
    );

    test('le même résultat sans case cochée : le logo suffit', () async {
      final i = await read(seals: SealChoice.none, branding: images(['logo']));
      expect(i.complete, isTrue);
    });

    test('cachet sans signature, en cache : incomplet', () async {
      final i = await read(seals: _all, branding: images(['logo', 'stamp']));
      expect(i.complete, isFalse);
    });

    test('en cache : complet si chaque signature imprimée est là', () async {
      const s0 = 'signature0', s1 = 'signature1';
      for (final (signers, names, document, receipt) in [
        (2, [s0, s1], true, true),
        (2, [s0], false, false),
        // Le reçu ne porte que celle du dernier signataire.
        (2, [s1], false, true),
        (1, [s0], true, true),
        (1, [s1], false, false),
        (0, [s0], true, true),
        // Sans signataire, le reçu n'en porte aucune.
        (0, <String>[], false, true),
      ]) {
        for (final (isReceipt, complete) in [
          (false, document),
          (true, receipt),
        ]) {
          final i = await read(
            seals: _all,
            branding: images(['logo', 'stamp', ...names]),
            signers: signers,
            receipt: isReceipt,
          );
          expect(
            i.complete,
            complete,
            reason: '$signers signataires, $names, reçu : $isReceipt',
          );
        }
      }
    });

    test('image cochée absente : incomplet ; non cochée : complet', () async {
      const stampOnly = SealChoice(stamp: true, signatures: false);
      const signaturesOnly = SealChoice(stamp: false, signatures: true);
      for (final (names, seals, complete) in [
        (['logo', 'stamp'], stampOnly, true),
        (['logo', 'signature0'], stampOnly, false),
        (['logo', 'signature0'], signaturesOnly, true),
        (['logo', 'stamp'], signaturesOnly, false),
      ]) {
        final i = await read(seals: seals, branding: images(names));
        expect(i.profileComplete, complete, reason: '$names');
        expect(i.seals, seals);
      }
    });

    test('absence confirmée par le serveur : complet', () async {
      final i = await read(
        seals: _all,
        branding: images(['logo']),
        cache: false,
      );
      expect(i.branding.stamp, isNull);
      expect(i.complete, isTrue);
    });
  });

  group('choix du cachet et des signatures', () {
    const stampOnly = SealChoice(stamp: true, signatures: false);
    late _Payments payments;

    /// Tout est confirmé, sans case cochée.
    Future<void> open() async {
      payments = _Payments();
      source = PdfInputsSource(
        organizations: orgs,
        directory: dir,
        workspaceId: 'w1',
        payments: payments,
        invoiceId: 'd1',
        wait: _short,
      );
      addTearDown(source.dispose);
      confirmEverything();
      payments.flows.single.add(const Loaded([]));
      await source.current();
    }

    test('sans choix : le logo seul est demandé', () async {
      await open();
      final i = await source.current();
      expect(orgs.sealsAsked, [false]);
      expect(i.seals, SealChoice.none);
      expect(i.complete, isTrue);
    });

    test('cocher ne relit que les images ; décocher les oublie', () async {
      await open();
      source.seals = stampOnly;
      expect(orgs.sealsAsked, [false, true]);
      expect(orgs.branding.first.hasListener, isFalse);
      expect((orgs.org.length, dir.settings.length), (1, 1));
      expect(payments.asked, hasLength(1));
      // Le logo déjà lu reste ; le cachet manque encore.
      expect(source.snapshot.branding.logo, isNotNull);
      expect(source.snapshot.complete, isFalse);
      orgs.branding.last.add(
        Loaded(
          Branding(logo: _bytes(5), stamp: _bytes(7), signatures: [_bytes(9)]),
        ),
      );
      final i = await source.current();
      expect(i.branding.stamp, isNotNull);
      expect(i.complete, isTrue);

      source.seals = SealChoice.none;
      expect(orgs.sealsAsked, [false, true, false]);
      final none = source.snapshot;
      expect(none.branding.stamp, isNull);
      expect(none.branding.signatures, isEmpty);
      expect(none.branding.logo, isNotNull);
      expect(none.complete, isTrue);
    });

    test('une seconde case ne relit rien, mais prévient', () async {
      await open();
      source.seals = stampOnly;
      final version = source.version;
      var told = 0;
      source.addListener(() => told++);
      source.seals = _all;
      expect(orgs.sealsAsked, [false, true]);
      expect((told, source.version > version), (1, true));
      source.seals = _all;
      expect(told, 1);
    });

    test('cochée puis réseau coupé : incomplet', () async {
      await open();
      source.seals = stampOnly;
      // Le cache ne connaît que le logo ; le serveur ne répond pas.
      orgs.branding.last.add(
        Loaded(Branding(logo: _bytes(5)), fromCache: true),
      );
      final i = await source.current();
      expect(i.profileComplete, isFalse);
      expect(i.complete, isFalse);
    });

    test('cochée, aucune réponse du tout : incomplet', () async {
      await open();
      source.seals = stampOnly;
      expect((await source.current()).profileComplete, isFalse);
    });

    test('cochée, absence confirmée par le serveur : complet', () async {
      await open();
      source.seals = stampOnly;
      orgs.branding.last.add(Loaded(Branding(logo: _bytes(5))));
      expect((await source.current()).profileComplete, isTrue);
    });

    test('« Réessayer » garde le choix', () async {
      await open();
      source.seals = stampOnly;
      final retry = source.current(retry: true);
      expect(orgs.sealsAsked, [false, true, true]);
      await retry;
    });
  });
}

const _all = SealChoice(stamp: true, signatures: true);

Uint8List _bytes(int n) => Uint8List.fromList(List<int>.filled(n, 1));
