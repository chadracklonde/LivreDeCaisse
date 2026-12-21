import 'dart:typed_data';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/organization.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/organization_page.dart';

const _ws = 'w1';

Member _member(Role r) =>
    Member(uid: 'u', displayName: 'N', email: 'n@r.cd', role: r);

Uint8List _bytes(int n, [int v = 1]) => Uint8List.fromList(List.filled(n, v));

void main() {
  late FakeFirebaseFirestore db;
  late OrganizationRepository repo;
  Uint8List? next;

  setUp(() {
    db = FakeFirebaseFirestore();
    repo = OrganizationRepository(db);
    next = null;
  });

  Future<void> pumpPage(WidgetTester tester, Role role) async {
    tester.view.physicalSize = const Size(1000, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: OrganizationPage(
            me: _member(role),
            repo: repo,
            workspaceId: _ws,
            pickImage: () async => next,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  final saveButton = find.widgetWithText(FilledButton, 'Enregistrer');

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
    final b = await repo.watchBranding(_ws).first;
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
}
