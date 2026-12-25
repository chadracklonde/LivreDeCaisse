import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/public_profile_repository.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/organization.dart';
import 'package:livre_de_caisse/domain/public_profile.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/offline_notice.dart';
import 'package:livre_de_caisse/ui/organization_page.dart';
import 'package:livre_de_caisse/ui/public_profile_page.dart';

const _ws = 'w1';
const _path = 'publicProfiles/$_ws';
const _warning =
    'Ces informations seront visibles par toute personne qui scanne un code '
    'QR de la radio.';
const _fields = [
  'name',
  'phone',
  'whatsapp',
  'email',
  'address',
  'rccm',
  'idNat',
];

Member _member(Role r) =>
    Member(uid: 'u', displayName: 'N', email: 'n@r.cd', role: r);

final _org = Organization(
  legalName: 'Radio X',
  country: 'RDC',
  province: 'Maniema',
  city: 'Kindu',
  frequency: 'F',
  address: 'Av. 1',
  rccm: 'R1',
  idNat: 'N1',
  phones: const ['0812345678'],
  emails: const ['a@radio.cd'],
);

const _published = PublicProfile(
  name: 'Radio publiée',
  phone: '',
  whatsapp: '',
  email: '',
  address: '',
  rccm: '',
  idNat: '',
);

/// Lecture et envoi dictés par le test.
class _Repo extends PublicProfileRepository {
  _Repo(super.db, {super.writer});

  Stream<Loaded<PublicProfile?>>? stream;
  int reads = 0;

  @override
  Stream<Loaded<PublicProfile?>> watch(String ws) {
    reads++;
    return stream ?? super.watch(ws);
  }
}

void main() {
  late FakeFirebaseFirestore db;
  late OrganizationRepository organizations;
  late _Repo repo;

  setUp(() async {
    db = FakeFirebaseFirestore();
    organizations = OrganizationRepository(db);
    repo = _Repo(db);
    await organizations.save(_ws, _org);
  });

  Future<void> pump(
    WidgetTester tester,
    Widget page, {
    Size size = const Size(400, 2400),
    double scale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(LivreDeCaisseApp(home: page));
    await tester.pumpAndSettle();
  }

  Widget page([Role role = Role.directeur]) => PublicProfilePage(
    me: _member(role),
    workspaceId: _ws,
    repo: repo,
    organizations: organizations,
  );

  final save = find.byKey(const Key('public-save'));
  Finder field(String name) => find.byKey(Key('public-$name'));
  String text(WidgetTester t, String name) =>
      t.widget<TextField>(field(name)).controller!.text;
  bool enabled(WidgetTester t) =>
      t.widget<FilledButton>(save).onPressed != null;
  Future<Map<String, Object?>?> stored() async =>
      (await db.doc(_path).get()).data();

  Future<void> publish(WidgetTester tester) async {
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
  }

  group('depuis « Profil de la radio »', () {
    final open = find.byKey(const Key('public-profile-open'));

    Widget organizationPage(Role role) => Scaffold(
      body: OrganizationPage(
        me: _member(role),
        repo: organizations,
        publicProfiles: repo,
        workspaceId: _ws,
      ),
    );

    testWidgets('le Directeur ouvre l\'écran', (tester) async {
      await pump(
        tester,
        organizationPage(Role.directeur),
        size: const Size(1000, 4000),
        scale: 1.6,
      );
      expect(tester.getSize(open).height, greaterThanOrEqualTo(48));
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(find.byType(PublicProfilePage), findsOneWidget);
      expect(find.text(_warning), findsOneWidget);
    });

    for (final role in Role.values.where((r) => r != Role.directeur)) {
      testWidgets('rien pour ${role.labelFr}', (tester) async {
        await pump(tester, organizationPage(role));
        expect(open, findsNothing);
      });
    }
  });

  for (final role in Role.values.where((r) => r != Role.directeur)) {
    testWidgets('écran fermé à ${role.labelFr}, sans lecture', (tester) async {
      await pump(tester, page(role));
      expect(find.byKey(const Key('public-no-access')), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(save, findsNothing);
      expect(repo.reads, 0);
    });
  }

  testWidgets('prérempli, mais rien d\'enregistré avant « Publier »', (
    tester,
  ) async {
    await pump(tester, page());
    expect(find.text(_warning), findsOneWidget);
    expect(
      {for (final f in _fields) f: text(tester, f)},
      {
        'name': 'Radio X',
        'phone': '+243812345678',
        'whatsapp': '243812345678',
        'email': 'a@radio.cd',
        'address': 'Av. 1',
        'rccm': 'R1',
        'idNat': 'N1',
      },
    );
    expect(find.textContaining('Rien n\'est encore publié'), findsOneWidget);
    expect(await stored(), isNull);

    await tester.enterText(field('address'), 'Kindu centre');
    await tester.pumpAndSettle();
    expect(await stored(), isNull);

    await publish(tester);
    expect(await stored(), {
      'name': 'Radio X',
      'phone': '+243812345678',
      'whatsapp': '243812345678',
      'email': 'a@radio.cd',
      'address': 'Kindu centre',
      'rccm': 'R1',
      'idNat': 'N1',
    });
    expect(find.text('Coordonnées publiées.'), findsOneWidget);
  });

  testWidgets('déjà publiées : le profil de la radio ne les remplace pas', (
    tester,
  ) async {
    await db.doc(_path).set(_published.toMap());
    await pump(tester, page());
    expect(text(tester, 'name'), 'Radio publiée');
    expect(text(tester, 'phone'), '');
    expect(find.textContaining('Rien n\'est encore publié'), findsNothing);
  });

  testWidgets('tout champ peut être vidé, sauf le nom', (tester) async {
    await pump(tester, page());
    for (final f in _fields) {
      await tester.enterText(field(f), '');
    }
    await publish(tester);
    expect(find.text('Indiquez le nom de la radio.'), findsOneWidget);
    expect(await stored(), isNull);

    await tester.enterText(field('name'), ' Radio Y ');
    await publish(tester);
    expect(await stored(), {
      for (final f in _fields) f: f == 'name' ? 'Radio Y' : '',
    });
  });

  testWidgets('numéros locaux ramenés au format publié ; faux, signalés', (
    tester,
  ) async {
    await pump(tester, page());
    await tester.enterText(field('phone'), 'poste 12');
    await publish(tester);
    expect(find.textContaining('Téléphone'), findsWidgets);
    expect(find.byKey(const Key('public-error')), findsOneWidget);
    expect(await stored(), isNull);

    await tester.enterText(field('phone'), '099 000 00 00');
    await tester.enterText(field('whatsapp'), '+243 99 000 00 01');
    await publish(tester);
    expect(find.byKey(const Key('public-error')), findsNothing);
    final data = (await stored())!;
    expect(
      (data['phone'], data['whatsapp']),
      ('+243990000000', '243990000001'),
    );
    expect(text(tester, 'phone'), '+243990000000');
  });

  testWidgets('« publiées » seulement après la réponse du serveur', (
    tester,
  ) async {
    final server = Completer<void>();
    repo = _Repo(db, writer: (_, _) => server.future);
    await pump(tester, page());
    await tester.tap(save);
    await tester.pump();
    expect(find.text('Coordonnées publiées.'), findsNothing);
    expect(find.textContaining('Envoi en cours'), findsOneWidget);
    expect(enabled(tester), isFalse);
    server.complete();
    await tester.pumpAndSettle();
    expect(find.text('Coordonnées publiées.'), findsOneWidget);
    expect(find.textContaining('Envoi en cours'), findsNothing);
  });

  final denied = FirebaseException(
    plugin: 'firestore',
    code: 'permission-denied',
  );

  testWidgets('refus du serveur : dit, et la saisie reste', (tester) async {
    repo = _Repo(db, writer: (_, _) async => throw denied);
    await pump(tester, page());
    await tester.enterText(field('name'), 'Saisie');
    await publish(tester);
    expect(find.textContaining('Publication refusée'), findsOneWidget);
    expect(find.text('Coordonnées publiées.'), findsNothing);
    expect(text(tester, 'name'), 'Saisie');
    expect(enabled(tester), isTrue);
  });

  testWidgets('refus arrivé après la fermeture de l\'écran : dit aussi', (
    tester,
  ) async {
    final server = Completer<void>();
    repo = _Repo(db, writer: (_, _) => server.future);
    await pump(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                Navigator.of(context)
                    .push(MaterialPageRoute<void>(builder: (_) => page())),
            child: const Text('ouvrir'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('ouvrir'));
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pump();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    server.completeError(denied);
    await tester.pumpAndSettle();
    expect(find.textContaining('Publication refusée'), findsOneWidget);
  });

  group('quitter l\'écran', () {
    Future<void> open(WidgetTester tester, {double scale = 1}) async {
      await pump(
        tester,
        Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                Navigator.of(context)
                    .push(MaterialPageRoute<void>(builder: (_) => page())),
            child: const Text('ouvrir'),
          ),
        ),
        size: const Size(400, 800),
        scale: scale,
      );
      await tester.tap(find.text('ouvrir'));
      await tester.pumpAndSettle();
    }

    Future<void> back(WidgetTester tester) async {
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
    }

    testWidgets('sans saisie, ou une fois publié : sans question', (
      tester,
    ) async {
      await open(tester);
      await back(tester);
      expect(find.byType(PublicProfilePage), findsNothing);

      await tester.tap(find.text('ouvrir'));
      await tester.pumpAndSettle();
      await tester.enterText(field('name'), 'Radio Y');
      await publish(tester);
      await back(tester);
      expect(find.byType(PublicProfilePage), findsNothing);
    });

    testWidgets('saisie non publiée : demande, et la garde si on reste', (
      tester,
    ) async {
      await open(tester, scale: 1.6);
      await tester.enterText(field('name'), 'Radio Y');
      await tester.pump();
      await back(tester);
      expect(
        find.text('Vos modifications ne sont pas publiées.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const Key('discard-keep')));
      await tester.pumpAndSettle();
      expect(text(tester, 'name'), 'Radio Y');

      await back(tester);
      await tester.tap(find.byKey(const Key('discard-confirm')));
      await tester.pumpAndSettle();
      expect(find.byType(PublicProfilePage), findsNothing);
      expect(await stored(), isNull);
    });
  });

  testWidgets('rien reçu : pas de publication à l\'aveugle', (tester) async {
    final stream = StreamController<Loaded<PublicProfile?>>();
    addTearDown(stream.close);
    repo.stream = stream.stream;
    await pump(tester, page());
    expect(enabled(tester), isFalse);

    stream.add(const Loaded(null, fromCache: true));
    await tester.pumpAndSettle();
    expect(find.text(msgNotReceived), findsOneWidget);
    expect(text(tester, 'name'), '');
    expect(enabled(tester), isFalse);

    stream.add(const Loaded(null, incomplete: true));
    await tester.pumpAndSettle();
    expect(find.textContaining('illisibles'), findsOneWidget);
    expect(enabled(tester), isFalse);

    stream.add(const Loaded(_published, fromCache: true));
    await tester.pumpAndSettle();
    expect(find.text(msgOfflineData), findsOneWidget);
    expect(enabled(tester), isTrue);
  });

  testWidgets('publication en attente, écran rouvert : pas dite « publiée »', (
    tester,
  ) async {
    final stream = StreamController<Loaded<PublicProfile?>>();
    addTearDown(stream.close);
    repo.stream = stream.stream;
    await pump(tester, page());

    // Ce que rend `watch` tant que l'envoi attend le serveur.
    stream.add(const Loaded(_published, fromCache: true));
    await tester.pumpAndSettle();
    expect(text(tester, 'name'), 'Radio publiée');
    expect(find.textContaining('déjà publiées'), findsNothing);
    expect(
      find.textContaining('le serveur ne l\'a pas confirmé'),
      findsOneWidget,
    );

    stream.add(const Loaded(_published));
    await tester.pumpAndSettle();
    expect(find.textContaining('déjà publiées'), findsOneWidget);
    expect(find.textContaining('pas confirmé'), findsNothing);
  });

  testWidgets('une saisie en cours n\'est pas remplacée', (tester) async {
    await pump(tester, page());
    await tester.enterText(field('name'), 'Saisie');
    await db.doc(_path).set(_published.toMap());
    await tester.pumpAndSettle();
    expect(text(tester, 'name'), 'Saisie');
  });

  testWidgets('400 px, texte à 1,6 : rien ne déborde, cibles de 48 px', (
    tester,
  ) async {
    await pump(tester, page(), size: const Size(400, 800), scale: 1.6);
    await tester.enterText(field('phone'), 'poste 12');
    await publish(tester);
    expect(tester.takeException(), isNull);
    for (final f in _fields) {
      expect(tester.getSize(field(f)).height, greaterThanOrEqualTo(48));
    }
    expect(tester.getSize(save).height, greaterThanOrEqualTo(48));
    expect(find.byKey(const Key('public-error')), findsOneWidget);
  });
}
