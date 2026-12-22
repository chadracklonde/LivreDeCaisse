import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/data/directory_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/domain/doc_settings.dart';
import 'package:livre_de_caisse/domain/organization.dart';
import 'package:livre_de_caisse/pdf/pdf_inputs.dart';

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
      isWeb: false,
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
      isWeb: false,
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
}

Uint8List _bytes(int n) => Uint8List.fromList(List<int>.filled(n, 1));
