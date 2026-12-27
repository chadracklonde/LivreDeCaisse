import 'dart:convert';
import 'dart:typed_data';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/app_lock.dart';
import 'package:livre_de_caisse/data/auth_service.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/member_session.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/team_repository.dart';
import 'package:livre_de_caisse/data/workspace_repository.dart';
import 'package:livre_de_caisse/domain/link_state.dart';
import 'package:livre_de_caisse/ui/app_root.dart';
import 'package:livre_de_caisse/ui/brand_logo.dart';
import 'package:livre_de_caisse/ui/home_shell.dart';
import 'package:livre_de_caisse/ui/sign_in_page.dart';

import '../helpers/fake_auth_service.dart';
import '../helpers/fake_reminders.dart';

const _dir = AuthUser(uid: 'dir', email: 'directeur@radio.cd');

const _phone = Size(360, 640);
const _desktop = Size(1200, 800);

/// Petit PNG valide (disque plein) pour tenir lieu de logo téléversé.
Uint8List _png() {
  final i = img.Image(width: 8, height: 8);
  img.fill(i, color: img.ColorRgb8(200, 30, 30));
  return Uint8List.fromList(img.encodePng(i));
}

class _Wipe implements LocalWipe {
  @override
  Future<void> wipe() async {}
}

Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

void useView(WidgetTester tester, Size size, double scale) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

void main() {
  group('BrandLogo', () {
    testWidgets('sans logo du profil : logo intégré', (tester) async {
      await tester.pumpWidget(_wrap(const BrandLogo(size: 64)));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('brand-logo-bundled')), findsOneWidget);
      expect(find.byKey(const Key('brand-logo-organization')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('octets vides : logo intégré', (tester) async {
      await tester.pumpWidget(
        _wrap(BrandLogo(organizationLogoBytes: Uint8List(0))),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('brand-logo-bundled')), findsOneWidget);
    });

    testWidgets('octets illisibles : retombe sur le logo intégré', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await tester.pumpWidget(
          _wrap(BrandLogo(organizationLogoBytes: Uint8List.fromList([1, 2]))),
        );
        // Laisse le décodage échouer.
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('brand-logo-bundled')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('octets valides : montre le logo fourni', (tester) async {
      await tester.pumpWidget(_wrap(BrandLogo(organizationLogoBytes: _png())));
      expect(find.byKey(const Key('brand-logo-organization')), findsOneWidget);
      expect(find.byKey(const Key('brand-logo-bundled')), findsNothing);
    });

    testWidgets('libellé accessible et taille demandée', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(_wrap(const Center(child: BrandLogo(size: 40))));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Logo Radio Maniema Libertés'), findsOne);
      expect(tester.getSize(find.byType(BrandLogo)), const Size(40, 40));
      handle.dispose();
    });

    testWidgets('ne déborde pas dans un espace plus petit', (tester) async {
      await tester.pumpWidget(
        _wrap(const Center(child: SizedBox(width: 20, child: BrandLogo()))),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.byType(BrandLogo)).width,
        lessThanOrEqualTo(20),
      );
    });
  });

  group('écran de connexion', () {
    testWidgets('montre le logo, le titre et le sous-titre', (tester) async {
      await tester.pumpWidget(_wrap(SignInPage(auth: FakeAuthService())));
      await tester.pumpAndSettle();
      expect(find.byType(BrandLogo), findsOneWidget);
      expect(find.text('Livre de Caisse'), findsOneWidget);
      expect(find.text('Radio Maniema Libertés'), findsOneWidget);
    });

    for (final (name, size, scale) in [
      ('360×640 ×1,5', _phone, 1.5),
      ('1200×800', _desktop, 1.0),
    ]) {
      testWidgets('sans débordement, $name', (tester) async {
        useView(tester, size, scale);
        await tester.pumpWidget(
          _wrap(
            SignInPage(auth: FakeAuthService(), onJoin: () {}, onSetup: () {}),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('coquille', () {
    late FakeFirebaseFirestore db;
    late String ws;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      db = FakeFirebaseFirestore();
      ws = await WorkspaceRepository(db)
          .createWorkspace(director: _dir, name: 'Radio', displayName: 'Awa');
    });

    Future<void> pumpShell(WidgetTester tester, Size size, double scale) async {
      useView(tester, size, scale);
      final auth = FakeAuthService()..signedInUser = _dir;
      final cash = CashServices.fromFirestore(db);
      await tester.pumpWidget(
        LivreDeCaisseApp(
          home: AppRoot(
            services: AppServices(
              auth: auth,
              workspaces: WorkspaceRepository(db),
              session: FirestoreMemberSession(db),
              wipe: _Wipe(),
              organizations: OrganizationRepository(db),
              team: TeamRepository(db),
              cash: cash,
              lock: AppLock(),
              reminders: noReminders(cash),
              link: () => Stream.value(LinkState.online),
              pendingWrites: () => cash.pendingWrites.count,
              waitForPendingWrites: () async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(HomeShell), findsOneWidget);
    }

    for (final (name, size, scale) in [
      ('360×640 ×1,5', _phone, 1.5),
      ('1200×800', _desktop, 1.0),
    ]) {
      testWidgets('logo intégré et sans débordement, $name', (tester) async {
        await pumpShell(tester, size, scale);
        expect(find.byType(BrandLogo), findsOneWidget);
        expect(find.byKey(const Key('brand-logo-bundled')), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('large : le logo est en tête de la barre latérale', (
      tester,
    ) async {
      await pumpShell(tester, _desktop, 1);
      expect(
        find.descendant(
          of: find.byType(NavigationRail),
          matching: find.byType(BrandLogo),
        ),
        findsOneWidget,
      );
    });

    testWidgets('étroit : le logo est dans la barre d\'application', (
      tester,
    ) async {
      await pumpShell(tester, _phone, 1);
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byType(BrandLogo),
        ),
        findsOneWidget,
      );
    });

    testWidgets('utilise le logo téléversé dans le profil de la radio', (
      tester,
    ) async {
      await db.doc('workspaces/$ws/branding/logo').set({
        'data': base64Encode(_png()),
      });
      await pumpShell(tester, _phone, 1);
      expect(find.byKey(const Key('brand-logo-organization')), findsOneWidget);
    });
  });
}
