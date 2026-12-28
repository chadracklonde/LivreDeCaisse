import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:livre_de_caisse/app.dart';
import 'package:livre_de_caisse/data/directory_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/domain/article.dart';
import 'package:livre_de_caisse/domain/client.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/ui/directory_pages.dart';
import 'package:livre_de_caisse/ui/offline_notice.dart';

const _ws = 'w1';

Member _m(String uid, Role role) => Member(
  uid: uid,
  displayName: 'Nom $uid',
  email: '$uid@radio.cd',
  role: role,
);

class _StubDirectory extends DirectoryRepository {
  _StubDirectory(super.db);

  int clientReads = 0, articleReads = 0;
  Stream<Loaded<List<Client>>>? clients;
  Stream<Loaded<List<Article>>>? articles;
  Future<String> Function(Client)? onSaveClient;

  @override
  Stream<Loaded<List<Client>>> watchClients(String ws) {
    clientReads++;
    return clients ?? super.watchClients(ws);
  }

  @override
  Stream<Loaded<List<Article>>> watchArticles(String ws) {
    articleReads++;
    return articles ?? super.watchArticles(ws);
  }

  @override
  Future<String> saveClient(String ws, Client c) =>
      onSaveClient != null ? onSaveClient!(c) : super.saveClient(ws, c);
}

void main() {
  late FakeFirebaseFirestore db;
  late _StubDirectory dir;

  setUp(() {
    db = FakeFirebaseFirestore();
    dir = _StubDirectory(db);
  });

  Future<void> pump(
    WidgetTester tester, {
    Member? me,
    Size size = const Size(800, 1000),
    double scale = 1,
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
              body: DirectoryPage(
                me: me ?? _m('dir', Role.directeur),
                workspaceId: _ws,
                directory: dir,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> seedClient(
    String id,
    String name, [
    String address = '',
    String phone = '',
    ClientKind kind = ClientKind.customer,
  ]) => db.doc('workspaces/$_ws/clients/$id').set({
    'name': name,
    'address': address,
    'phone': phone,
    'kind': kind.name,
  });

  Future<void> addClient(
    WidgetTester tester,
    String name, {
    String address = '',
  }) async {
    await tester.tap(find.byKey(const Key('add-clients')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('client-name')), name);
    if (address.isNotEmpty) {
      await tester.enterText(find.byKey(const Key('client-address')), address);
    }
    await tester.tap(find.byKey(const Key('client-save')));
    await tester.pumpAndSettle();
  }

  Future<void> openArticles(WidgetTester tester) async {
    await tester.tap(find.text('Articles'));
    await tester.pumpAndSettle();
  }

  group('clients', () {
    testWidgets('ajouter un client le fait apparaître dans la liste', (
      tester,
    ) async {
      await pump(tester);
      expect(find.byKey(const Key('empty-clients')), findsOneWidget);

      await addClient(tester, 'Étoile ONG', address: '12 avenue du Port');

      expect(find.text('Étoile ONG'), findsOneWidget);
      expect(find.text('12 avenue du Port'), findsOneWidget);
      expect(find.byKey(const Key('empty-clients')), findsNothing);
    });

    testWidgets('le nom est enregistré rogné, adresse comprise', (
      tester,
    ) async {
      await pump(tester);
      await addClient(tester, '   Étoile ONG   ', address: '  Kindu  ');

      final docs = (await db.collection('workspaces/$_ws/clients').get()).docs;
      expect(docs, hasLength(1));
      expect(docs.single.data(), {
        'name': 'Étoile ONG',
        'address': 'Kindu',
        'phone': '',
        'kind': 'customer',
      });
    });

    testWidgets('un nom de 120 lettres entouré d\'espaces est accepté, rogné', (
      tester,
    ) async {
      await pump(tester);
      final name = 'N' * 120;
      await addClient(tester, '  $name  ');

      final docs = (await db.collection('workspaces/$_ws/clients').get()).docs;
      expect(docs.single.data()['name'], name);
    });

    testWidgets('nom vide ou trop long : message, rien n\'est enregistré', (
      tester,
    ) async {
      await pump(tester);
      await addClient(tester, '   ');
      expect(find.text('Saisissez le nom.'), findsOneWidget);

      await tester.enterText(find.byKey(const Key('client-name')), 'N' * 121);
      await tester.tap(find.byKey(const Key('client-save')));
      await tester.pumpAndSettle();
      expect(
        find.text('Le nom ne peut pas dépasser 120 caractères.'),
        findsOneWidget,
      );
      expect(
        (await db.collection('workspaces/$_ws/clients').get()).docs,
        isEmpty,
      );
    });

    testWidgets('la recherche « etoile » trouve « Étoile ONG »', (
      tester,
    ) async {
      await seedClient('c1', 'Étoile ONG');
      await seedClient('c2', 'WCS / PNKB');
      await pump(tester);
      expect(find.text('WCS / PNKB'), findsOneWidget);

      await tester.enterText(find.byKey(const Key('search-clients')), 'etoile');
      await tester.pumpAndSettle();

      expect(find.text('Étoile ONG'), findsOneWidget);
      expect(find.text('WCS / PNKB'), findsNothing);

      await tester.enterText(find.byKey(const Key('search-clients')), 'zzz');
      await tester.pumpAndSettle();
      expect(find.text('Aucun résultat pour cette recherche.'), findsOneWidget);
    });

    testWidgets('la liste est triée sans tenir compte des accents', (
      tester,
    ) async {
      await seedClient('c1', 'Zèbre');
      await seedClient('c2', 'Étoile ONG');
      await seedClient('c3', 'Alpha');
      await pump(tester);

      final ys = [
        for (final n in ['Alpha', 'Étoile ONG', 'Zèbre'])
          tester.getTopLeft(find.text(n)).dy,
      ];
      expect(ys, [...ys]..sort());
    });

    testWidgets('renommer met à jour la ligne', (tester) async {
      await seedClient('c1', 'Étoile ONG');
      await pump(tester);

      await tester.tap(find.byKey(const Key('edit-clients-c1')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('client-name')),
        'Étoile SARL',
      );
      await tester.tap(find.byKey(const Key('client-save')));
      await tester.pumpAndSettle();

      expect(find.text('Étoile SARL'), findsOneWidget);
      expect(find.text('Étoile ONG'), findsNothing);
      final raw = await db.doc('workspaces/$_ws/clients/c1').get();
      expect(raw.data()!['name'], 'Étoile SARL');
    });

    testWidgets('supprimer demande confirmation, puis retire la ligne', (
      tester,
    ) async {
      await seedClient('c1', 'Étoile ONG');
      await pump(tester);

      await tester.tap(find.byKey(const Key('delete-clients-c1')));
      await tester.pumpAndSettle();
      expect(find.text('Supprimer ce tiers ?'), findsOneWidget);
      await tester.tap(find.text('Annuler'));
      await tester.pumpAndSettle();
      expect(find.text('Étoile ONG'), findsOneWidget);

      await tester.tap(find.byKey(const Key('delete-clients-c1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm-delete')));
      await tester.pumpAndSettle();

      expect(find.text('Étoile ONG'), findsNothing);
      expect(
        (await db.doc('workspaces/$_ws/clients/c1').get()).exists,
        isFalse,
      );
    });

    testWidgets(
      'hors ligne : le formulaire se ferme sans attendre le serveur',
      (tester) async {
        dir.onSaveClient = (_) => Completer<String>().future;
        await pump(tester);
        await addClient(tester, 'Étoile ONG');

        expect(find.byKey(const Key('client-save')), findsNothing);
      },
    );

    testWidgets('un refus du serveur s\'affiche en français', (tester) async {
      dir.onSaveClient = (_) => Future<String>.error(
        FirebaseException(plugin: 'firestore', code: 'permission-denied'),
      );
      await pump(tester);
      await addClient(tester, 'Étoile ONG');

      expect(
        find.text(
          "Action refusée : vous n'avez pas le droit de modifier le répertoire.",
        ),
        findsOneWidget,
      );
    });

    testWidgets('l\'erreur de bornes du dépôt s\'affiche telle quelle', (
      tester,
    ) async {
      dir.onSaveClient = (_) => Future<String>.error(
        ArgumentError('Le nom du client dépasse 120 caractères.'),
      );
      await pump(tester);
      await addClient(tester, 'Étoile ONG');

      expect(
        find.text('Le nom du client dépasse 120 caractères.'),
        findsOneWidget,
      );
    });
  });

  group('téléphone et sorte', () {
    Future<Map<String, dynamic>> stored(String id) async =>
        (await db.doc('workspaces/$_ws/clients/$id').get()).data()!;

    Future<void> chooseKind(WidgetTester tester, ClientKind kind) async {
      await tester.tap(find.byKey(const Key('client-kind')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(kind.labelFr).last);
      await tester.pumpAndSettle();
    }

    Finder inTile(String id, String text) => find.descendant(
      of: find.byKey(Key('clients-$id')),
      matching: find.textContaining(text),
    );

    testWidgets('l\'onglet s\'appelle « Clients et tiers »', (tester) async {
      await pump(tester);
      expect(find.widgetWithText(Tab, 'Clients et tiers'), findsOneWidget);
      expect(find.widgetWithText(Tab, 'Articles'), findsOneWidget);
    });

    testWidgets('ajout : clavier téléphone, « Client » par défaut, rogné', (
      tester,
    ) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('add-clients')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<EditableText>(
              find.descendant(
                of: find.byKey(const Key('client-phone')),
                matching: find.byType(EditableText),
              ),
            )
            .keyboardType,
        TextInputType.phone,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('client-kind')),
          matching: find.text('Client'),
        ),
        findsOneWidget,
      );
      await tester.enterText(find.byKey(const Key('client-name')), 'Étoile');
      await tester.enterText(
        find.byKey(const Key('client-phone')),
        '  +243 812 345 678 ',
      );
      await tester.tap(find.byKey(const Key('client-save')));
      await tester.pumpAndSettle();

      final docs = (await db.collection('workspaces/$_ws/clients').get()).docs;
      expect(docs.single.data(), {
        'name': 'Étoile',
        'address': '',
        'phone': '+243 812 345 678',
        'kind': 'customer',
      });
    });

    testWidgets('la sorte choisie est enregistrée', (tester) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('add-clients')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('client-name')), 'SNEL');
      await chooseKind(tester, ClientKind.supplier);
      await tester.tap(find.byKey(const Key('client-save')));
      await tester.pumpAndSettle();

      final docs = (await db.collection('workspaces/$_ws/clients').get()).docs;
      expect(docs.single.data()['kind'], 'supplier');
    });

    testWidgets('téléphone : 32 caractères acceptés, 33 refusés', (
      tester,
    ) async {
      await seedClient('c1', 'SNEL');
      await pump(tester);
      await tester.tap(find.byKey(const Key('edit-clients-c1')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('client-phone')),
        '1' * (maxClientPhoneLength + 1),
      );
      await tester.tap(find.byKey(const Key('client-save')));
      await tester.pumpAndSettle();
      expect(
        find.text('Le téléphone ne peut pas dépasser 32 caractères.'),
        findsOneWidget,
      );
      expect((await stored('c1'))['phone'], '');

      // Les espaces du bord ne comptent pas.
      await tester.enterText(
        find.byKey(const Key('client-phone')),
        ' ${'1' * maxClientPhoneLength} ',
      );
      await tester.tap(find.byKey(const Key('client-save')));
      await tester.pumpAndSettle();
      expect((await stored('c1'))['phone'], '1' * maxClientPhoneLength);
    });

    testWidgets('modifier le nom garde le téléphone et la sorte', (
      tester,
    ) async {
      await seedClient('c1', 'SNEL', 'Kindu', '0812 345 678', ClientKind.both);
      await pump(tester);
      await tester.tap(find.byKey(const Key('edit-clients-c1')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('client-name')), 'SNEL SA');
      await tester.tap(find.byKey(const Key('client-save')));
      await tester.pumpAndSettle();

      expect(await stored('c1'), {
        'name': 'SNEL SA',
        'address': 'Kindu',
        'phone': '0812 345 678',
        'kind': 'both',
      });
    });

    testWidgets('modifier et vider le téléphone, changer la sorte', (
      tester,
    ) async {
      await seedClient('c1', 'SNEL', '', '0812', ClientKind.supplier);
      await pump(tester);
      await tester.tap(find.byKey(const Key('edit-clients-c1')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('client-phone')), '');
      await chooseKind(tester, ClientKind.customer);
      await tester.tap(find.byKey(const Key('client-save')));
      await tester.pumpAndSettle();

      expect((await stored('c1'))['phone'], '');
      expect((await stored('c1'))['kind'], 'customer');
    });

    testWidgets('la ligne montre le téléphone, et la sorte sauf « Client »', (
      tester,
    ) async {
      await seedClient('c1', 'Alpha', 'Kindu', '0812 345 678');
      await seedClient('c2', 'Beta', '', '', ClientKind.supplier);
      await seedClient('c3', 'Gamma', 'Goma', '0990', ClientKind.both);
      await seedClient('c4', 'Delta');
      await pump(tester);

      expect(inTile('c1', '0812 345 678'), findsOneWidget);
      expect(inTile('c1', 'Kindu'), findsOneWidget);
      expect(inTile('c1', 'Client'), findsNothing);
      expect(inTile('c2', 'Fournisseur'), findsOneWidget);
      expect(inTile('c3', '0990'), findsOneWidget);
      expect(inTile('c3', 'Client et fournisseur'), findsOneWidget);
      expect(inTile('c3', 'Goma'), findsOneWidget);
      expect(
        tester.widget<ListTile>(find.byKey(const Key('clients-c4'))).subtitle,
        isNull,
      );
    });

    testWidgets('la recherche trouve par téléphone, espaces ignorés', (
      tester,
    ) async {
      await seedClient('c1', 'Alpha', '', '+243 812 345 678');
      await seedClient('c2', 'Beta', '', '0990111222');
      await seedClient('c3', 'Radio 45 Kindu');
      await pump(tester);

      Future<void> search(String q) async {
        await tester.enterText(find.byKey(const Key('search-clients')), q);
        await tester.pumpAndSettle();
      }

      for (final q in ['812345', '81 23 45', ' +243812 ']) {
        await search(q);
        expect(find.text('Alpha'), findsOneWidget, reason: q);
        expect(find.text('Beta'), findsNothing, reason: q);
      }
      await search('0990 111 222');
      expect(find.text('Beta'), findsOneWidget);
      expect(find.text('Alpha'), findsNothing);

      // Le nom se cherche toujours avec ses espaces.
      await search('radio 45');
      expect(find.text('Radio 45 Kindu'), findsOneWidget);
      expect(find.text('Alpha'), findsNothing);
    });
  });

  group('recherche par numéro, forme nationale', () {
    Future<void> search(WidgetTester tester, String q) async {
      await tester.enterText(find.byKey(const Key('search-clients')), q);
      await tester.pumpAndSettle();
    }

    testWidgets('« 0… », « +243… », « 00243… » et « 243… » se valent', (
      tester,
    ) async {
      const forms = {
        'Alpha': '+243 812 345 678',
        'Beta': '0812345678',
        'Gamma': '081-234-5678',
        'Delta': '00243 (812) 345.678',
        'Epsilon': '243812345678',
      };
      for (final (i, e) in forms.entries.indexed) {
        await seedClient('c$i', e.key, '', e.value);
      }
      await seedClient('autre', 'Autre', '', '+243 990 111 222');
      await pump(tester);

      for (final q in [...forms.values, '812345678', '0812 345']) {
        await search(tester, q);
        for (final name in forms.keys) {
          expect(find.text(name), findsOneWidget, reason: '$q → $name');
        }
        expect(find.text('Autre'), findsNothing, reason: q);
      }
    });

    testWidgets('un préfixe seul ne trouve pas tout le monde', (tester) async {
      await seedClient('c1', 'Alpha', '', '812 345 678');
      await seedClient('c2', 'Beta', '', '+243 990 111 222');
      await seedClient('c3', 'Gamma');
      await pump(tester);

      // La comparaison simple reste : seul un numéro qui contient le texte.
      for (final q in ['0', '243', '+243']) {
        await search(tester, q);
        expect(find.text('Beta'), findsOneWidget, reason: q);
        expect(find.text('Alpha'), findsNothing, reason: q);
        expect(find.text('Gamma'), findsNothing, reason: q);
      }
      for (final q in ['00243', '-', '()']) {
        await search(tester, q);
        expect(
          find.text('Aucun résultat pour cette recherche.'),
          findsOneWidget,
          reason: q,
        );
      }
    });
  });

  testWidgets('la page dit « tiers », pas « client », pour tous', (
    tester,
  ) async {
    await pump(tester);
    expect(find.text('Ajouter un tiers'), findsOneWidget);
    expect(find.text('Rechercher un tiers'), findsOneWidget);
    expect(
      find.text(
        'Aucun tiers enregistré. Ajoutez le premier avec '
        '« Ajouter un tiers ».',
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('add-clients')));
    await tester.pumpAndSettle();
    expect(find.text('Nouveau tiers'), findsOneWidget);
    expect(find.text('Nom'), findsOneWidget);
    await tester.tap(find.text('Annuler'));
    await tester.pumpAndSettle();

    await seedClient('c1', 'SNEL', '', '', ClientKind.supplier);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('edit-clients-c1')));
    await tester.pumpAndSettle();
    expect(find.text('Modifier le tiers'), findsOneWidget);
  });

  group('articles', () {
    Future<void> fillArticle(
      WidgetTester tester, {
      String designation = 'Spot radio',
      String unit = '',
      String price = '12,50',
      bool usd = false,
    }) async {
      await tester.tap(find.byKey(const Key('add-articles')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('article-designation')),
        designation,
      );
      await tester.enterText(find.byKey(const Key('article-unit')), unit);
      await tester.enterText(find.byKey(const Key('article-price')), price);
      if (usd) {
        await tester.tap(find.byKey(const Key('article-currency')));
        await tester.pumpAndSettle();
        await tester.tap(find.text(r'USD ($)').last);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byKey(const Key('article-save')));
      await tester.pumpAndSettle();
    }

    Future<Map<String, dynamic>> onlyArticle() async {
      final docs = (await db.collection('workspaces/$_ws/articles').get()).docs;
      expect(docs, hasLength(1));
      return docs.single.data();
    }

    testWidgets('désignation, unité, prix (virgule) et devise', (tester) async {
      await pump(tester);
      await openArticles(tester);
      await fillArticle(tester, unit: 'spot', price: '1 250,5', usd: true);

      expect(await onlyArticle(), {
        'designation': 'Spot radio',
        'unit': 'spot',
        'unitPriceCents': 125050,
        'currency': 'USD',
      });
      expect(find.text('Spot radio'), findsOneWidget);
      expect(
        find.text('spot · ${formatMoney(125050, Currency.usd)}'),
        findsOneWidget,
      );
    });

    testWidgets('devise par défaut : le franc congolais', (tester) async {
      await pump(tester);
      await openArticles(tester);
      await fillArticle(tester, price: '5000');

      final saved = await onlyArticle();
      expect(saved['currency'], 'CDF');
      expect(saved['unitPriceCents'], 500000);
    });

    testWidgets('désignation et unité enregistrées rognées', (tester) async {
      await pump(tester);
      await openArticles(tester);
      await fillArticle(tester, designation: '  Spot radio  ', unit: ' m ');

      final a = await onlyArticle();
      expect(a['designation'], 'Spot radio');
      expect(a['unit'], 'm');
    });

    testWidgets('un prix nul est accepté', (tester) async {
      await pump(tester);
      await openArticles(tester);
      await fillArticle(tester, price: '0');

      expect((await onlyArticle())['unitPriceCents'], 0);
    });

    testWidgets('prix vide, illisible, négatif ou trop haut : refusé', (
      tester,
    ) async {
      await pump(tester);
      await openArticles(tester);
      await fillArticle(tester, price: '');
      expect(find.text('Saisissez le prix unitaire.'), findsOneWidget);

      for (final bad in ['abc', '-5', '1,234']) {
        await tester.enterText(find.byKey(const Key('article-price')), bad);
        await tester.tap(find.byKey(const Key('article-save')));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Prix invalide'),
          findsOneWidget,
          reason: bad,
        );
      }

      // maxAmountCents = 100 000 000 000 centimes = 1 000 000 000,00
      await tester.enterText(
        find.byKey(const Key('article-price')),
        '1000000000,01',
      );
      await tester.tap(find.byKey(const Key('article-save')));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Le prix ne peut pas dépasser'),
        findsOneWidget,
      );

      await tester.enterText(
        find.byKey(const Key('article-price')),
        '1000000000',
      );
      await tester.tap(find.byKey(const Key('article-save')));
      await tester.pumpAndSettle();
      expect((await onlyArticle())['unitPriceCents'], maxAmountCents);
    });

    testWidgets('désignation vide, désignation et unité trop longues', (
      tester,
    ) async {
      await pump(tester);
      await openArticles(tester);
      await fillArticle(tester, designation: '  ');
      expect(find.text('Saisissez la désignation.'), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('article-designation')),
        'D' * 301,
      );
      await tester.enterText(find.byKey(const Key('article-unit')), 'u' * 21);
      await tester.tap(find.byKey(const Key('article-save')));
      await tester.pumpAndSettle();
      expect(
        find.text('La désignation ne peut pas dépasser 300 caractères.'),
        findsOneWidget,
      );
      expect(
        find.text("L'unité ne peut pas dépasser 20 caractères."),
        findsOneWidget,
      );
    });

    testWidgets('une unité qui commence par un chiffre est refusée', (
      tester,
    ) async {
      await pump(tester);
      await openArticles(tester);
      await fillArticle(tester, unit: '500 g');
      expect(
        find.textContaining("L'unité ne peut pas commencer par un chiffre"),
        findsOneWidget,
      );
      await tester.enterText(find.byKey(const Key('article-unit')), 'g');
      await tester.tap(find.byKey(const Key('article-save')));
      await tester.pumpAndSettle();
      expect(find.textContaining('commencer par un chiffre'), findsNothing);
    });

    testWidgets('modifier un article pré-remplit le prix et le met à jour', (
      tester,
    ) async {
      await db.doc('workspaces/$_ws/articles/a1').set({
        'designation': 'Spot radio',
        'unit': 'spot',
        'unitPriceCents': 1250,
        'currency': 'USD',
      });
      await pump(tester);
      await openArticles(tester);
      await tester.tap(find.byKey(const Key('edit-articles-a1')));
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<TextFormField>(find.byKey(const Key('article-price')))
            .controller!
            .text,
        '12,50',
      );
      await tester.enterText(find.byKey(const Key('article-price')), '15');
      await tester.tap(find.byKey(const Key('article-save')));
      await tester.pumpAndSettle();

      final raw = await db.doc('workspaces/$_ws/articles/a1').get();
      expect(raw.data()!['unitPriceCents'], 1500);
    });

    testWidgets('recherche sans accents et suppression avec confirmation', (
      tester,
    ) async {
      await db.doc('workspaces/$_ws/articles/a1').set({
        'designation': 'Émission spéciale',
        'unit': '',
        'unitPriceCents': 100,
        'currency': 'USD',
      });
      await db.doc('workspaces/$_ws/articles/a2').set({
        'designation': 'Spot',
        'unit': '',
        'unitPriceCents': 100,
        'currency': 'CDF',
      });
      await pump(tester);
      await openArticles(tester);

      await tester.enterText(
        find.byKey(const Key('search-articles')),
        'emission',
      );
      await tester.pumpAndSettle();
      expect(find.text('Émission spéciale'), findsOneWidget);
      expect(find.text('Spot'), findsNothing);

      await tester.tap(find.byKey(const Key('delete-articles-a1')));
      await tester.pumpAndSettle();
      expect(find.text('Supprimer cet article ?'), findsOneWidget);
      await tester.tap(find.byKey(const Key('confirm-delete')));
      await tester.pumpAndSettle();
      expect(
        (await db.doc('workspaces/$_ws/articles/a1').get()).exists,
        isFalse,
      );
    });
  });

  testWidgets('changer d\'onglet garde la recherche et ne réabonne pas', (
    tester,
  ) async {
    await seedClient('c1', 'Étoile ONG');
    await seedClient('c2', 'WCS / PNKB');
    await pump(tester);
    await tester.enterText(find.byKey(const Key('search-clients')), 'etoile');
    await tester.pumpAndSettle();

    await openArticles(tester);
    await tester.tap(find.text('Clients et tiers'));
    await tester.pumpAndSettle();

    expect(dir.clientReads, 1);
    expect(dir.articleReads, 1);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('search-clients')))
          .controller!
          .text,
      'etoile',
    );
    expect(find.text('WCS / PNKB'), findsNothing);
  });

  group('droits', () {
    for (final role in [Role.caissier, Role.caissierInterim]) {
      testWidgets('${role.name} : message, ni liste ni bouton', (tester) async {
        await seedClient('c1', 'Étoile ONG');
        await pump(tester, me: _m('x', role));

        expect(find.byKey(const Key('directory-no-access')), findsOneWidget);
        expect(find.text('Étoile ONG'), findsNothing);
        expect(find.byKey(const Key('add-clients')), findsNothing);
        expect(find.byType(TabBar), findsNothing);
        expect(dir.clientReads, 0);
        expect(dir.articleReads, 0);
      });
    }

    testWidgets('le Chargé des finances a accès', (tester) async {
      await seedClient('c1', 'Étoile ONG');
      await pump(tester, me: _m('cf', Role.chargeFinances));

      expect(find.text('Étoile ONG'), findsOneWidget);
    });

    testWidgets('un membre révoqué n\'a pas accès', (tester) async {
      await pump(
        tester,
        me: Member(
          uid: 'r',
          displayName: 'R',
          email: 'r@radio.cd',
          role: Role.chargeFinances,
          status: MemberStatus.revoked,
        ),
      );
      expect(find.byKey(const Key('directory-no-access')), findsOneWidget);
      expect(dir.clientReads, 0);
      expect(dir.articleReads, 0);
    });
  });

  group('données non chargées', () {
    testWidgets('en attente du premier résultat : indicateur, pas « aucun »', (
      tester,
    ) async {
      final c = StreamController<Loaded<List<Client>>>();
      addTearDown(c.close);
      dir.clients = c.stream;
      tester.view.physicalSize = const Size(800, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        LivreDeCaisseApp(
          home: Scaffold(
            body: DirectoryPage(
              me: _m('dir', Role.directeur),
              workspaceId: _ws,
              directory: dir,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byKey(const Key('empty-clients')), findsNothing);
    });

    testWidgets('lecture refusée (incomplète) : jamais présentée comme vide', (
      tester,
    ) async {
      dir.clients = Stream.value(
        const Loaded<List<Client>>([], incomplete: true),
      );
      await pump(tester);

      expect(find.byKey(const Key('not-loaded-clients')), findsOneWidget);
      expect(find.byKey(const Key('empty-clients')), findsNothing);
    });

    testWidgets('erreur du flux : message « non chargés »', (tester) async {
      dir.clients = Stream.error(StateError('boom'));
      await pump(tester);

      expect(find.byKey(const Key('not-loaded-clients')), findsOneWidget);
      expect(
        find.text(
          'Tiers non chargés : lecture impossible pour le moment. '
          'Réessayez plus tard.',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('empty-clients')), findsNothing);
    });

    testWidgets('liste vide du cache : « pas encore reçues »', (tester) async {
      dir.clients = Stream.value(
        const Loaded<List<Client>>([], fromCache: true),
      );
      await pump(tester);

      expect(find.text(msgNotReceived), findsOneWidget);
      expect(find.byKey(const Key('empty-clients')), findsNothing);
    });

    testWidgets('liste du cache non vide : avis hors ligne', (tester) async {
      dir.clients = Stream.value(
        const Loaded<List<Client>>([
          Client(id: 'c1', name: 'Étoile ONG'),
        ], fromCache: true),
      );
      await pump(tester);

      expect(find.text('Étoile ONG'), findsOneWidget);
      expect(find.text(msgOfflineData), findsOneWidget);
    });

    testWidgets(
      'documents illisibles ignorés : la liste dit qu\'elle est partielle',
      (tester) async {
        dir.clients = Stream.value(
          const Loaded<List<Client>>([
            Client(id: 'c1', name: 'Étoile ONG'),
          ], skipped: 2),
        );
        await pump(tester);

        expect(find.byKey(const Key('skipped-clients')), findsOneWidget);
      },
    );

    testWidgets('clients tous illisibles : jamais « aucun client »', (
      tester,
    ) async {
      dir.clients = Stream.value(const Loaded<List<Client>>([], skipped: 3));
      await pump(tester);

      expect(find.byKey(const Key('not-loaded-clients')), findsOneWidget);
      expect(find.byKey(const Key('empty-clients')), findsNothing);
    });

    testWidgets('articles tous illisibles : jamais « aucun article »', (
      tester,
    ) async {
      dir.articles = Stream.value(const Loaded<List<Article>>([], skipped: 1));
      await pump(tester);
      await openArticles(tester);

      expect(find.byKey(const Key('not-loaded-articles')), findsOneWidget);
      expect(find.byKey(const Key('empty-articles')), findsNothing);
    });

    testWidgets('articles : lecture refusée aussi', (tester) async {
      dir.articles = Stream.value(
        const Loaded<List<Article>>([], incomplete: true),
      );
      await pump(tester);
      await openArticles(tester);

      expect(find.byKey(const Key('not-loaded-articles')), findsOneWidget);
      expect(find.byKey(const Key('empty-articles')), findsNothing);
    });
  });

  group('mise en page', () {
    const long =
        'Association pour la protection de l\'environnement et le '
        'développement communautaire de la province du Maniema à Kindu';

    for (final (label, size, scale) in [
      ('téléphone', const Size(400, 800), 1.0),
      ('téléphone, texte agrandi', const Size(400, 800), 1.6),
      ('ordinateur', const Size(1000, 800), 1.0),
      ('ordinateur, texte agrandi', const Size(1000, 800), 1.6),
    ]) {
      testWidgets('clients et articles longs sans débordement ($label)', (
        tester,
      ) async {
        await seedClient(
          'c1',
          long,
          'Adresse $long',
          '+243 812 345 678 / 990 000 11122',
          ClientKind.both,
        );
        await seedClient('c2', 'Court', '', '', ClientKind.both);
        await db.doc('workspaces/$_ws/articles/a1').set({
          'designation': long,
          'unit': 'forfait mensuel',
          'unitPriceCents': maxAmountCents,
          'currency': 'CDF',
        });
        await pump(tester, size: size, scale: scale);
        expect(tester.takeException(), isNull);

        await tester.tap(find.byKey(const Key('edit-clients-c2')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Annuler'));
        await tester.pumpAndSettle();

        // Le nom, l'adresse et le téléphone longs, puis l'erreur.
        await tester.ensureVisible(find.byKey(const Key('edit-clients-c1')));
        await tester.tap(find.byKey(const Key('edit-clients-c1')));
        await tester.pumpAndSettle();
        expect(find.text('Modifier le tiers'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.enterText(
          find.byKey(const Key('client-phone')),
          '1' * (maxClientPhoneLength + 1),
        );
        await tester.tap(find.byKey(const Key('client-save')));
        await tester.pumpAndSettle();
        expect(
          find.text('Le téléphone ne peut pas dépasser 32 caractères.'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Annuler'));
        await tester.pumpAndSettle();

        await openArticles(tester);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const Key('add-articles')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('article-designation')),
          long,
        );
        await tester.tap(find.byKey(const Key('article-save')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  });
}
