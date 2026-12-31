import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/public_profile_repository.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/organization.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/domain/transparent_image.dart';
import 'package:livre_de_caisse/ui/organization_page.dart';

const _ws = 'w1';

Member _member(Role r) =>
    Member(uid: 'u', displayName: 'N', email: 'n@r.cd', role: r);

Uint8List _bytes(int n, [int v = 1]) => Uint8List.fromList(List.filled(n, v));

class _CtlRepo extends OrganizationRepository {
  _CtlRepo(super.db, {this.org, this.brand, this.loaded});

  final Stream<Loaded<Organization?>>? loaded;

  final Stream<Organization>? org;
  final Stream<Branding>? brand;

  @override
  Stream<Loaded<Organization?>> watchLoaded(String ws) =>
      org?.map(Loaded<Organization?>.new) ?? loaded ?? super.watchLoaded(ws);

  @override
  Stream<Branding> watchBranding(String ws, {required bool includeSeals}) =>
      brand ?? super.watchBranding(ws, includeSeals: includeSeals);
}

/// Dépôt dont l'enregistrement du profil attend un signal du test.
class _SlowRepo extends OrganizationRepository {
  _SlowRepo(super.db);

  final gate = Completer<void>();

  @override
  Future<void> save(String ws, Organization org) async {
    await gate.future;
    return super.save(ws, org);
  }
}

void main() {
  late FakeFirebaseFirestore db;
  late OrganizationRepository repo;
  Uint8List? next;
  Future<Uint8List?> Function(Uint8List)? removeWhite;

  setUp(() {
    db = FakeFirebaseFirestore();
    repo = OrganizationRepository(db);
    next = null;
    removeWhite = null;
  });

  Future<void> pumpPage(
    WidgetTester tester,
    Role role, {
    Size size = const Size(1000, 4000),
    double scale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: OrganizationPage(
            me: _member(role),
            repo: repo,
            publicProfiles: PublicProfileRepository(db),
            workspaceId: _ws,
            pickImage: () async => next,
            removeWhite: removeWhite,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  final saveButton = find.widgetWithText(FilledButton, 'Enregistrer');

  testWidgets('400 px, texte à 1,6 : rien ne déborde, images comprises', (
    tester,
  ) async {
    await repo.save(
      _ws,
      Organization(
        legalName: 'Radio X',
        country: 'RDC',
        province: 'P',
        city: 'Kindu',
        frequency: 'F',
        phones: const ['0812345678'],
        emails: const ['a@radio.cd'],
        signatories: const [Signatory(name: 'Jean', title: 'Directeur')],
      ),
    );
    await repo.saveBranding(_ws, Branding(logo: _bytes(5)));
    await pumpPage(
      tester,
      Role.directeur,
      size: const Size(400, 4000),
      scale: 1.6,
    );
    expect(tester.takeException(), isNull);
    for (final key in ['pick-logo', 'remove-logo', 'pick-stamp']) {
      final box = tester.getRect(find.byKey(Key(key)));
      expect(box.left, greaterThanOrEqualTo(0), reason: key);
      expect(box.right, lessThanOrEqualTo(400), reason: key);
      expect(box.height, greaterThanOrEqualTo(48), reason: key);
    }
    // Le libellé se lit en entier, sur une ligne.
    expect(tester.getSize(find.text('Cachet')).height, lessThan(40));
  });

  for (final role in [Role.chargeFinances, Role.caissier]) {
    testWidgets('lecture seule pour ${role.labelFr}', (tester) async {
      await repo.save(
        _ws,
        Organization(
          legalName: 'Radio X',
          country: 'RDC',
          province: 'P',
          city: 'Kindu',
          frequency: 'F',
          phones: const ['111'],
        ),
      );
      await repo.saveBranding(_ws, Branding(logo: _bytes(5)));
      await pumpPage(tester, role);

      expect(find.text('Radio X'), findsOneWidget);
      expect(find.text('111'), findsOneWidget);
      expect(saveButton, findsNothing);
      expect(find.text('Enregistrer'), findsNothing);
      expect(find.byKey(const Key('pick-logo')), findsNothing);
      expect(find.byKey(const Key('phone-add')), findsNothing);
      final fields = tester.widgetList<TextField>(find.byType(TextField));
      expect(fields, isNotEmpty);
      expect(fields.every((f) => f.enabled == false), isTrue);
      expect(find.byKey(const Key('preview-logo')), findsOneWidget);
    });
  }

  testWidgets('le Directeur voit les valeurs initiales et peut modifier', (
    tester,
  ) async {
    await pumpPage(tester, Role.directeur);
    expect(saveButton, findsOneWidget);
    expect(find.text('Kindu'), findsOneWidget);
    expect(find.text('105.1 MHz'), findsOneWidget);
    final fields = tester.widgetList<TextField>(find.byType(TextField));
    expect(fields.every((f) => f.enabled == true), isTrue);
  });

  testWidgets('enregistre les valeurs saisies (état Firestore)', (
    tester,
  ) async {
    await pumpPage(tester, Role.directeur);
    await tester.enterText(find.byKey(const Key('legalName')), 'Radio Neuve');
    await tester.enterText(find.byKey(const Key('slogan')), 'Libre');
    await tester.tap(find.byKey(const Key('phone-add')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('phone-add')));
    await tester.pump();
    await tester.enterText(find.byKey(const Key('phone-0')), '0812345678');
    await tester.enterText(find.byKey(const Key('phone-1')), '0998765432');
    await tester.tap(find.byKey(const Key('email-add')));
    await tester.pump();
    await tester.enterText(find.byKey(const Key('email-0')), 'a@radio.cd');
    await tester.tap(find.byKey(const Key('signatory-add')));
    await tester.pump();
    await tester.enterText(find.byKey(const Key('signatory-name-0')), 'Jean');
    await tester.enterText(
      find.byKey(const Key('signatory-title-0')),
      'Directeur général',
    );
    await tester.tap(saveButton);
    await tester.pumpAndSettle();

    final raw = (await db.doc('workspaces/$_ws/organization/main').get())
        .data()!;
    expect(raw['legalName'], 'Radio Neuve');
    expect(raw['slogan'], 'Libre');
    expect(raw['city'], 'Kindu');
    expect(raw['phones'], ['0812345678', '0998765432']);
    expect(raw['emails'], ['a@radio.cd']);
    expect(raw['signatories'], [
      {'name': 'Jean', 'title': 'Directeur général'},
    ]);
    expect(find.text('Profil enregistré.'), findsOneWidget);
    // Pas d'image modifiée : aucun document d'image.
    expect(
      (await db.collection('workspaces/$_ws/branding').get()).docs,
      isEmpty,
    );
  });

  testWidgets('images choisies : enregistrées une par document', (
    tester,
  ) async {
    await pumpPage(tester, Role.directeur);
    next = _bytes(20, 1);
    await tester.tap(find.byKey(const Key('pick-logo')));
    await tester.pumpAndSettle();
    next = _bytes(21, 2);
    await tester.tap(find.byKey(const Key('pick-stamp')));
    await tester.pumpAndSettle();
    next = _bytes(22, 3);
    await tester.tap(find.byKey(const Key('pick-signature-new')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('preview-logo')), findsOneWidget);
    expect(find.byKey(const Key('preview-signature-0')), findsOneWidget);

    await tester.tap(saveButton);
    await tester.pumpAndSettle();

    final ids = (await db.collection('workspaces/$_ws/branding').get()).docs
        .map((d) => d.id)
        .toSet();
    expect(ids, {'logo', 'stamp', 'signature0'});
    final b = await repo.watchBranding(_ws, includeSeals: true).first;
    expect(b.logo, _bytes(20, 1));
    expect(b.stamp, _bytes(21, 2));
    expect(b.signatures, [_bytes(22, 3)]);
  });

  testWidgets('image trop lourde : message, rien d\'enregistré', (
    tester,
  ) async {
    await pumpPage(tester, Role.directeur);
    await tester.enterText(find.byKey(const Key('legalName')), 'Autre nom');
    next = _bytes(250 * 1024 + 1);
    await tester.tap(find.byKey(const Key('pick-logo')));
    await tester.pumpAndSettle();
    await tester.tap(saveButton);
    await tester.pumpAndSettle();

    expect(find.text('Image trop lourde (250 Ko maximum).'), findsOneWidget);
    expect(
      (await db.collection('workspaces/$_ws/branding').get()).docs,
      isEmpty,
    );
    expect(
      (await db.doc('workspaces/$_ws/organization/main').get()).exists,
      isFalse,
    );
  });

  testWidgets('annuler le sélecteur ne change rien', (tester) async {
    await pumpPage(tester, Role.directeur);
    next = null;
    await tester.tap(find.byKey(const Key('pick-logo')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('preview-logo')), findsNothing);
  });

  testWidgets('au plus deux signataires proposés', (tester) async {
    await pumpPage(tester, Role.directeur);
    await tester.tap(find.byKey(const Key('signatory-add')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('signatory-add')));
    await tester.pump();
    expect(find.byKey(const Key('signatory-add')), findsNothing);
  });

  Future<void> pumpWith(WidgetTester tester, OrganizationRepository r) async {
    tester.view.physicalSize = const Size(1000, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: OrganizationPage(
            me: _member(Role.directeur),
            repo: r,
            publicProfiles: PublicProfileRepository(db),
            workspaceId: _ws,
            pickImage: () async => next,
            removeWhite: removeWhite,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  FilledButton btn(WidgetTester t) => t.widget<FilledButton>(saveButton);

  testWidgets('Enregistrer désactivé avant le premier chargement', (
    tester,
  ) async {
    final org = StreamController<Organization>();
    final brand = StreamController<Branding>();
    addTearDown(org.close);
    addTearDown(brand.close);
    await pumpWith(tester, _CtlRepo(db, org: org.stream, brand: brand.stream));
    expect(btn(tester).onPressed, isNull);
    expect(
      tester.widget<TextButton>(find.byKey(const Key('pick-logo'))).onPressed,
      isNull,
    );
    org.add(Organization.initial());
    await tester.pumpAndSettle();
    expect(btn(tester).onPressed, isNotNull);
    // Les images restent verrouillées tant que le branding n'a pas chargé.
    expect(
      tester.widget<TextButton>(find.byKey(const Key('pick-logo'))).onPressed,
      isNull,
    );
    brand.add(const Branding());
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextButton>(find.byKey(const Key('pick-logo'))).onPressed,
      isNotNull,
    );
  });

  testWidgets('flux du profil en erreur : message, enregistrement désactivé', (
    tester,
  ) async {
    final org = StreamController<Organization>();
    addTearDown(org.close);
    await pumpWith(tester, _CtlRepo(db, org: org.stream));
    org.addError(StateError('x'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Profil indisponible pour le moment.'), findsOneWidget);
    expect(btn(tester).onPressed, isNull);
  });

  testWidgets(
    'flux des images en erreur : note, profil affiché, pas d\'images',
    (tester) async {
      await repo.save(
        _ws,
        Organization(
          legalName: 'Radio X',
          country: 'RDC',
          province: 'P',
          city: 'Kindu',
          frequency: 'F',
        ),
      );
      final brand = StreamController<Branding>();
      addTearDown(brand.close);
      await pumpWith(tester, _CtlRepo(db, brand: brand.stream));
      brand.addError(FirebaseException(plugin: 'x', code: 'permission-denied'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Les images ne sont pas disponibles.'), findsOneWidget);
      expect(find.text('Radio X'), findsOneWidget);
      expect(
        tester.widget<TextButton>(find.byKey(const Key('pick-logo'))).onPressed,
        isNull,
      );
      await tester.enterText(find.byKey(const Key('slogan')), 'Libre');
      await tester.tap(saveButton);
      await tester.pumpAndSettle();
      expect(
        (await db.doc('workspaces/$_ws/organization/main').get())
            .data()!['slogan'],
        'Libre',
      );
      expect(
        (await db.collection('workspaces/$_ws/branding').get()).docs,
        isEmpty,
      );
    },
  );

  Future<void> seedTwo() async {
    await repo.save(
      _ws,
      Organization(
        legalName: 'R',
        country: 'C',
        province: 'P',
        city: 'V',
        frequency: 'F',
        signatories: const [
          Signatory(name: 'Jean', title: 'Directeur'),
          Signatory(name: 'Marie', title: 'Comptable'),
        ],
      ),
    );
    await repo.saveBranding(
      _ws,
      Branding(signatures: [_bytes(7, 1), _bytes(7, 2)]),
    );
  }

  Future<List<Uint8List?>> storedSignatures() async => [
    for (var i = 0; i < 2; i++)
      switch ((await db.doc('workspaces/$_ws/branding/signature$i').get())
          .data()?['data']) {
        final String data => base64Decode(data),
        _ => null,
      },
  ];

  testWidgets('retirer le premier signataire retire sa signature, pas celle '
      'du second', (tester) async {
    await seedTwo();
    await pumpPage(tester, Role.directeur);
    await tester.tap(find.byKey(const Key('signatory-remove-0')));
    await tester.pumpAndSettle();
    await tester.tap(saveButton);
    await tester.pumpAndSettle();
    final org = (await db.doc('workspaces/$_ws/organization/main').get())
        .data()!;
    expect(
      [for (final s in org['signatories'] as List) (s as Map)['name']],
      ['Marie'],
    );
    expect(await storedSignatures(), [_bytes(7, 2), null]);
  });

  testWidgets('vider le premier signataire sans le retirer décale aussi les '
      'signatures', (tester) async {
    await seedTwo();
    await pumpPage(tester, Role.directeur);
    await tester.enterText(find.byKey(const Key('signatory-name-0')), '');
    await tester.enterText(find.byKey(const Key('signatory-title-0')), '');
    await tester.tap(saveButton);
    await tester.pumpAndSettle();
    expect(await storedSignatures(), [_bytes(7, 2), null]);
  });

  testWidgets('profil absent du cache seul : rien à saisir ni à enregistrer, '
      'puis le vrai profil s\'affiche', (tester) async {
    final org = StreamController<Loaded<Organization?>>();
    addTearDown(org.close);
    await pumpWith(tester, _CtlRepo(db, loaded: org.stream));
    org.add(const Loaded<Organization?>(null, fromCache: true));
    await tester.pumpAndSettle();
    expect(find.text('Kindu'), findsNothing);
    expect(
      tester.widget<TextField>(find.byKey(const Key('slogan'))).enabled,
      isFalse,
    );
    expect(btn(tester).onPressed, isNull);

    org.add(
      Loaded<Organization?>(
        Organization(
          legalName: 'Radio Réelle',
          country: 'RDC',
          province: 'P',
          city: 'Goma',
          frequency: 'F',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Goma'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byKey(const Key('slogan'))).enabled,
      isTrue,
    );
  });

  testWidgets('modifier le cachet seul ne touche pas aux autres images', (
    tester,
  ) async {
    await repo.saveBranding(
      _ws,
      Branding(
        logo: _bytes(5, 1),
        stamp: _bytes(6, 2),
        signatures: [_bytes(7, 3)],
      ),
    );
    await db.doc('workspaces/$_ws/branding/logo').update({'updatedAt': 111});
    await db.doc('workspaces/$_ws/branding/signature0').update({
      'updatedAt': 222,
    });
    await pumpPage(tester, Role.directeur);
    next = _bytes(8, 8);
    await tester.tap(find.byKey(const Key('pick-stamp')));
    await tester.pumpAndSettle();
    await tester.tap(saveButton);
    await tester.pumpAndSettle();
    final snap = await db.collection('workspaces/$_ws/branding').get();
    final byId = {for (final d in snap.docs) d.id: d.data()};
    expect(byId.keys.toSet(), {'logo', 'stamp', 'signature0'});
    expect(byId['logo']!['updatedAt'], 111);
    expect(byId['signature0']!['updatedAt'], 222);
    final b = await repo.watchBranding(_ws, includeSeals: true).first;
    expect(b.stamp, _bytes(8, 8));
    expect(b.logo, _bytes(5, 1));
  });

  testWidgets(
    'une émission tardive rafraîchit un formulaire intact mais pas modifié',
    (tester) async {
      final org = StreamController<Organization>();
      addTearDown(org.close);
      await pumpWith(tester, _CtlRepo(db, org: org.stream));
      org.add(Organization.initial());
      await tester.pumpAndSettle();
      expect(find.text('Kindu'), findsOneWidget);

      org.add(
        Organization(
          legalName: 'Radio Réelle',
          country: 'RDC',
          province: 'P',
          city: 'Goma',
          frequency: 'F',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Goma'), findsOneWidget);
      expect(find.text('Radio Réelle'), findsOneWidget);

      await tester.enterText(find.byKey(const Key('slogan')), 'Ma saisie');
      org.add(
        Organization(
          legalName: 'Autre',
          country: 'RDC',
          province: 'P',
          city: 'Bunia',
          frequency: 'F',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Ma saisie'), findsOneWidget);
      expect(find.text('Goma'), findsOneWidget);
      expect(find.text('Bunia'), findsNothing);
    },
  );

  group('fond transparent', () {
    Uint8List png(int ink) => img.encodePng(
      img.Image(width: 40, height: 20)
        ..clear(img.ColorRgb8(255, 255, 255))
        ..setPixelRgb(3, 3, ink, 0, 0),
    );
    final stamp = png(1), signature = png(2), cleaned = png(3);
    const label = 'Rendre le fond transparent';
    const refused =
        'Cette image a déjà un fond transparent, ou n\'a pas pu être traitée.';
    final onStamp = find.byKey(const Key('transparent-stamp'));

    Future<void> seed() => repo.saveBranding(
      _ws,
      Branding(logo: png(4), stamp: stamp, signatures: [null, signature]),
    );

    Uint8List shown(WidgetTester t, String key) =>
        (t.widget<Image>(find.byKey(Key(key))).image as MemoryImage).bytes;

    Future<Branding> stored() =>
        repo.watchBranding(_ws, includeSeals: true).first;

    Future<void> tap(WidgetTester t, Finder f) async {
      await t.tap(f);
      await t.pumpAndSettle();
    }

    testWidgets('sous le cachet et chaque signature, pas sous le logo', (
      tester,
    ) async {
      await seed();
      await pumpPage(tester, Role.directeur);
      expect(find.text(label), findsNWidgets(2));
      expect(onStamp, findsOneWidget);
      expect(find.byKey(const Key('transparent-signature-1')), findsOneWidget);
    });

    testWidgets('en lecture seule : aucun bouton', (tester) async {
      await seed();
      await pumpPage(tester, Role.chargeFinances);
      expect(find.byKey(const Key('preview-stamp')), findsOneWidget);
      expect(find.text(label), findsNothing);
    });

    testWidgets('aperçu, puis « Utiliser » : écrit à « Enregistrer » seul', (
      tester,
    ) async {
      await seed();
      final asked = <Uint8List>[];
      removeWhite = (b) async {
        asked.add(b);
        return cleaned;
      };
      await pumpPage(tester, Role.directeur);
      await tap(tester, onStamp);
      expect(asked, [stamp]);
      expect(shown(tester, 'transparent-before'), stamp);
      expect(shown(tester, 'transparent-after'), cleaned);
      expect(find.byKey(const Key('checkerboard')), findsNWidgets(2));
      expect(find.text('Avant'), findsOneWidget);
      expect(find.text('Après'), findsOneWidget);

      await tap(tester, find.text('Utiliser cette image'));
      expect(find.byType(AlertDialog), findsNothing);
      expect(shown(tester, 'preview-stamp'), cleaned);
      expect((await stored()).stamp, stamp);

      await tap(tester, saveButton);
      final b = await stored();
      expect(b.stamp, cleaned);
      expect(b.logo, png(4));
      expect(b.signatures, [null, signature]);
    });

    testWidgets('signature : sa propre case seulement', (tester) async {
      await seed();
      removeWhite = (_) async => cleaned;
      await pumpPage(tester, Role.directeur);
      await tap(tester, find.byKey(const Key('transparent-signature-1')));
      await tap(tester, find.text('Utiliser cette image'));
      await tap(tester, saveButton);
      final b = await stored();
      expect(b.stamp, stamp);
      expect(b.signatures, [null, cleaned]);
    });

    testWidgets('« Garder l\'original » et fermer à côté ne changent rien', (
      tester,
    ) async {
      await seed();
      removeWhite = (_) async => cleaned;
      await pumpPage(tester, Role.directeur);
      for (final outside in [false, true]) {
        await tap(tester, onStamp);
        if (outside) {
          await tester.tapAt(const Offset(5, 5));
          await tester.pumpAndSettle();
        } else {
          await tap(tester, find.text('Garder l\'original'));
        }
        expect(find.byType(AlertDialog), findsNothing);
        expect(shown(tester, 'preview-stamp'), stamp);
      }
      await tap(tester, saveButton);
      expect((await stored()).stamp, stamp);
    });

    testWidgets('rien à faire ou échec : message, effacé par un autre choix', (
      tester,
    ) async {
      await seed();
      final answers = <Future<Uint8List?> Function()>[
        () async => null,
        () async => throw StateError('x'),
      ];
      removeWhite = (_) => answers.removeAt(0)();
      await pumpPage(tester, Role.directeur);
      for (var i = 0; i < 2; i++) {
        await tap(tester, onStamp);
        expect(tester.takeException(), isNull);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text(refused), findsOneWidget);
        expect(shown(tester, 'preview-stamp'), stamp);
      }
      next = png(9);
      await tap(tester, find.byKey(const Key('pick-stamp')));
      expect(find.text(refused), findsNothing);
    });

    testWidgets('pendant le traitement : attente dite, un seul à la fois', (
      tester,
    ) async {
      await seed();
      final work = Completer<Uint8List?>();
      var calls = 0;
      removeWhite = (_) {
        calls++;
        return work.future;
      };
      await pumpPage(tester, Role.directeur);
      await tester.tap(onStamp);
      await tester.pump();
      expect(find.text('Traitement en cours…'), findsOneWidget);
      await tester.tap(onStamp);
      await tester.tap(find.byKey(const Key('transparent-signature-1')));
      await tester.pump();
      expect(calls, 1);

      // Le cachet est retiré avant la réponse : elle ne le fait pas revenir.
      await tester.tap(find.byKey(const Key('remove-stamp')));
      work.complete(cleaned);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byKey(const Key('preview-stamp')), findsNothing);
      expect(find.text('Traitement en cours…'), findsNothing);
    });

    testWidgets('page fermée pendant le traitement : aucune erreur', (
      tester,
    ) async {
      await seed();
      final work = Completer<Uint8List?>();
      removeWhite = (_) => work.future;
      await pumpPage(tester, Role.directeur);
      await tester.tap(onStamp);
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      work.complete(cleaned);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('cachet changé pendant l\'aperçu : dit, rien de remplacé', (
      tester,
    ) async {
      final brand = StreamController<Branding>();
      addTearDown(brand.close);
      removeWhite = (_) async => cleaned;
      await pumpWith(tester, _CtlRepo(db, brand: brand.stream));
      brand.add(Branding(stamp: stamp));
      await tester.pumpAndSettle();
      await tap(tester, onStamp);
      brand.add(Branding(stamp: signature));
      await tester.pumpAndSettle();
      await tap(tester, find.text('Utiliser cette image'));
      expect(shown(tester, 'preview-stamp'), signature);
      expect(
        find.text('Cette image a changé entre-temps. Recommencez.'),
        findsOneWidget,
      );
    });

    testWidgets('image acceptée pendant un enregistrement lent : pas perdue', (
      tester,
    ) async {
      await seed();
      removeWhite = (_) async => cleaned;
      final slow = _SlowRepo(db);
      await pumpWith(tester, slow);
      await tap(tester, onStamp);
      await tester.ensureVisible(saveButton);
      // L'aperçu s'ouvre avant l'appui, et se ferme pendant l'envoi.
      final save = tester.widget<FilledButton>(saveButton).onPressed!;
      save();
      await tester.pump();
      await tester.tap(find.text('Utiliser cette image'));
      await tester.pump(const Duration(milliseconds: 500));
      slow.gate.complete();
      await tester.pumpAndSettle();
      expect(shown(tester, 'preview-stamp'), cleaned);
      await tap(tester, saveButton);
      final kept = await stored();
      expect(kept.stamp, cleaned);
    });

    test('hors du fil de l\'interface : même résultat', () async {
      expect(
        await removeWhiteInBackground(stamp),
        removeWhiteBackground(stamp),
      );
      expect(await removeWhiteInBackground(Uint8List(3)), isNull);
    });

    testWidgets('traitement réel, sans doublure', (tester) async {
      await seed();
      await pumpPage(tester, Role.directeur);
      await tester.runAsync(() async {
        await tester.tap(onStamp);
        for (var i = 0; i < 100; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pump();
          if (find.byType(AlertDialog).evaluate().isNotEmpty) break;
        }
      });
      await tester.pumpAndSettle();
      final after = img.decodePng(shown(tester, 'transparent-after'))!;
      expect(after.getPixel(0, 0).a, 0);
      expect(after.getPixel(3, 3).a, 255);
    });

    testWidgets('400 px, texte à 1,6 : bouton et aperçu utilisables', (
      tester,
    ) async {
      await seed();
      removeWhite = (_) async => cleaned;
      await pumpPage(
        tester,
        Role.directeur,
        size: const Size(400, 5000),
        scale: 1.6,
      );
      expect(tester.getSize(onStamp).height, greaterThanOrEqualTo(48));
      expect(tester.getRect(onStamp).right, lessThanOrEqualTo(400));
      tester.view.physicalSize = const Size(400, 640);
      await tester.pumpAndSettle();
      await tester.ensureVisible(onStamp);
      await tap(tester, onStamp);
      for (final key in ['transparent-no', 'transparent-yes']) {
        final box = tester.getRect(find.byKey(Key(key)));
        expect(box.height, greaterThanOrEqualTo(48), reason: key);
        expect(box.right, lessThanOrEqualTo(400), reason: key);
        expect(box.bottom, lessThanOrEqualTo(640), reason: key);
      }
      await tester.ensureVisible(find.byKey(const Key('transparent-after')));
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('« Reprendre le modèle » efface l\'erreur précédente', (
    tester,
  ) async {
    await pumpPage(tester, Role.directeur);
    next = _bytes(250 * 1024 + 1);
    await tester.tap(find.byKey(const Key('pick-logo')));
    await tester.pumpAndSettle();
    await tester.tap(saveButton);
    await tester.pumpAndSettle();
    expect(find.text('Image trop lourde (250 Ko maximum).'), findsOneWidget);
    await tester.tap(find.byKey(const Key('footer-model')));
    await tester.pumpAndSettle();
    expect(find.text('Image trop lourde (250 Ko maximum).'), findsNothing);
  });

  group('modèle de pied de page', () {
    final button = find.byKey(const Key('footer-model'));

    Future<Map<String, Object?>?> stored() async =>
        (await db.doc('workspaces/$_ws/organization/main').get()).data();

    String text(WidgetTester t, String key) =>
        t.widget<TextField>(find.byKey(Key(key))).controller!.text;

    Future<void> saveProfile({
      String address = '',
      List<String> phones = const [],
    }) => repo.save(
      _ws,
      Organization(
        legalName: 'Radio X',
        country: 'RDC',
        province: 'P',
        city: 'Kindu',
        frequency: 'F',
        address: address,
        phones: phones,
      ),
    );

    void expectModel(WidgetTester t) {
      expect(text(t, 'address'), footerModel.address);
      expect(text(t, 'postalBox'), footerModel.postalBox);
      expect(text(t, 'website'), footerModel.website);
      for (final (i, p) in footerModel.phones.indexed) {
        expect(text(t, 'phone-$i'), p);
      }
      for (final (i, e) in footerModel.emails.indexed) {
        expect(text(t, 'email-$i'), e);
      }
      expect(find.byKey(const Key('phone-3')), findsNothing);
      expect(find.byKey(const Key('email-2')), findsNothing);
    }

    testWidgets('champs vides : remplis sans question, rien d\'enregistré', (
      tester,
    ) async {
      await pumpPage(tester, Role.directeur);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expectModel(tester);
      expect(await stored(), isNull);

      // Une seconde fois, rien n'est à remplacer.
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);

      await tester.tap(saveButton);
      await tester.pumpAndSettle();
      final raw = (await stored())!;
      expect(raw['address'], footerModel.address);
      expect(raw['postalBox'], 'B.P. 47');
      expect(raw['phones'], footerModel.phones);
      expect(raw['emails'], footerModel.emails);
      expect(raw['website'], footerModel.website);
      expect(raw['city'], 'Kindu');
    });

    for (final yes in [false, true]) {
      testWidgets('déjà saisi : demande, réponse $yes', (tester) async {
        await saveProfile(phones: const ['0812345678', '1', '2', '3']);
        await pumpPage(tester, Role.directeur);
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(
          find.text('Remplacer les coordonnées saisies ?'),
          findsOneWidget,
        );
        await tester.tap(find.text(yes ? 'Remplacer' : 'Annuler'));
        await tester.pumpAndSettle();
        if (yes) {
          expectModel(tester);
        } else {
          expect(text(tester, 'phone-0'), '0812345678');
          expect(text(tester, 'address'), '');
        }
        expect((await stored())!['phones'], ['0812345678', '1', '2', '3']);
      });
    }

    testWidgets('chaque champ rempli autrement fait poser la question', (
      tester,
    ) async {
      await pumpPage(tester, Role.directeur);
      for (final key in ['address', 'postalBox', 'website', 'email-0']) {
        if (key == 'email-0') {
          await tester.tap(find.byKey(const Key('email-add')));
          await tester.pump();
        }
        await tester.enterText(find.byKey(Key(key)), 'autre');
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget, reason: key);
        await tester.tap(find.text('Annuler'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(Key(key)), '');
      }
    });

    testWidgets('Directeur seul', (tester) async {
      await pumpPage(tester, Role.chargeFinances);
      expect(button, findsNothing);
    });

    testWidgets('400 px, texte à 1,6 : siège sur quatre lignes, bouton et '
        'question utilisables', (tester) async {
      await saveProfile(address: 'Ailleurs');
      await pumpPage(
        tester,
        Role.directeur,
        size: const Size(400, 5000),
        scale: 1.6,
      );
      expect(
        find.text('Siège, une ligne par ligne du pied de page'),
        findsOneWidget,
      );
      expect(
        tester.getSize(find.byKey(const Key('address'))).height,
        greaterThan(4 * 16 * 1.6),
      );
      expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
      expect(tester.getRect(button).right, lessThanOrEqualTo(400));
      await tester.tap(button);
      await tester.pumpAndSettle();
      for (final label in ['Annuler', 'Remplacer']) {
        final b = find.ancestor(
          of: find.text(label),
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
        );
        expect(tester.getSize(b.first).height, greaterThanOrEqualTo(48));
      }
      await tester.tap(find.text('Remplacer'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expectModel(tester);
    });
  });
}
