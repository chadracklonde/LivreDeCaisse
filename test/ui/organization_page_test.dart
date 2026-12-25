import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/public_profile_repository.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/organization.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/organization_page.dart';

const _ws = 'w1';

Member _member(Role r) =>
    Member(uid: 'u', displayName: 'N', email: 'n@r.cd', role: r);

Uint8List _bytes(int n, [int v = 1]) => Uint8List.fromList(List.filled(n, v));

class _CtlRepo extends OrganizationRepository {
  _CtlRepo(super.db, {this.org, this.brand});

  final Stream<Organization>? org;
  final Stream<Branding>? brand;

  @override
  Stream<Organization> watch(String ws) => org ?? super.watch(ws);

  @override
  Stream<Branding> watchBranding(String ws, {required bool includeSeals}) =>
      brand ?? super.watchBranding(ws, includeSeals: includeSeals);
}

void main() {
  late FakeFirebaseFirestore db;
  late OrganizationRepository repo;
  Uint8List? next;

  setUp(() {
    db = FakeFirebaseFirestore();
    repo = OrganizationRepository(db);
    next = null;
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
