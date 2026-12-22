import 'dart:convert';
import 'dart:typed_data';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/domain/organization.dart';

import '../helpers/scripted_firestore.dart';

Uint8List _bytes(int n, [int v = 1]) => Uint8List.fromList(List.filled(n, v));

void main() {
  late FakeFirebaseFirestore db;
  late OrganizationRepository repo;
  const ws = 'w1';

  setUp(() {
    db = FakeFirebaseFirestore();
    repo = OrganizationRepository(db);
  });

  group('organisation', () {
    test(
      'watch donne les valeurs initiales tant que rien n\'est enregistré',
      () async {
        final o = await repo.watch(ws).first;
        expect(o.toMap(), Organization.initial().toMap());
      },
    );

    test(
      'save écrit workspaces/ws/organization/main et watch le relit',
      () async {
        final o = Organization(
          legalName: 'R',
          country: 'C',
          province: 'P',
          city: 'V',
          frequency: 'F',
          phones: const ['1', '2'],
          signatories: const [Signatory(name: 'A', title: 'B')],
        );
        await repo.save(ws, o);
        final raw = (await db.doc('workspaces/$ws/organization/main').get())
            .data()!;
        expect(raw['legalName'], 'R');
        expect(raw['phones'], ['1', '2']);
        expect((await repo.watch(ws).first).toMap(), o.toMap());
      },
    );

    test('un document partiel ne fait pas planter watch', () async {
      await db.doc('workspaces/$ws/organization/main').set({'city': 'Kindu'});
      final o = await repo.watch(ws).first;
      expect(o.city, 'Kindu');
      expect(o.phones, isEmpty);
    });
  });

  group('images', () {
    test('une image par document, au format { data, updatedAt }', () async {
      await repo.saveBranding(
        ws,
        Branding(
          logo: _bytes(10, 1),
          stamp: _bytes(11, 2),
          signatures: [_bytes(12, 3), _bytes(13, 4)],
        ),
      );
      final snap = await db.collection('workspaces/$ws/branding').get();
      expect(snap.docs.map((d) => d.id).toSet(), {
        'logo',
        'stamp',
        'signature0',
        'signature1',
      });
      for (final d in snap.docs) {
        expect(d.data()['data'], isA<String>());
        expect(d.data()['updatedAt'], isA<int>());
      }
      expect(
        await db.doc('workspaces/$ws/branding/main').get(),
        predicate<dynamic>((s) => !s.exists),
      );
    });

    test('watchBranding recompose les quatre documents', () async {
      final b = Branding(
        logo: _bytes(10, 1),
        stamp: _bytes(11, 2),
        signatures: [_bytes(12, 3), _bytes(13, 4)],
      );
      await repo.saveBranding(ws, b);
      final r = await repo.watchBranding(ws, includeSeals: true).first;
      expect(r.logo, b.logo);
      expect(r.stamp, b.stamp);
      expect(r.signatures, b.signatures);
    });

    test('watchBranding sans rien : tout vide', () async {
      final r = await repo.watchBranding(ws, includeSeals: true).first;
      expect(r.logo, isNull);
      expect(r.stamp, isNull);
      expect(r.signatures, isEmpty);
    });

    test(
      'seule la seconde signature : elle garde la case 1, la case 0 est vide',
      () async {
        await repo.saveBrandingChanges(ws, {'signature1': _bytes(9, 5)});
        final r = await repo.watchBranding(ws, includeSeals: true).first;
        expect(r.signatures, [null, _bytes(9, 5)]);
        // Un aller-retour garde les cases.
        await repo.saveBranding(ws, r);
        final snap = await db.collection('workspaces/$ws/branding').get();
        expect(snap.docs.map((d) => d.id).toSet(), {'signature1'});
        expect(
          (await repo.watchBranding(ws, includeSeals: true).first).signatures,
          r.signatures,
        );
      },
    );

    test(
      'seule la première signature : une case, sans case vide derrière',
      () async {
        await repo.saveBrandingChanges(ws, {'signature0': _bytes(9, 5)});
        expect(
          (await repo.watchBranding(ws, includeSeals: true).first).signatures,
          [_bytes(9, 5)],
        );
      },
    );

    test('includeSeals: false ne rend que le logo', () async {
      await repo.saveBranding(
        ws,
        Branding(
          logo: _bytes(10, 1),
          stamp: _bytes(11, 2),
          signatures: [_bytes(12, 3), _bytes(13, 4)],
        ),
      );
      final r = await repo.watchBranding(ws, includeSeals: false).first;
      expect(r.logo, _bytes(10, 1));
      expect(r.stamp, isNull);
      expect(r.signatures, isEmpty);
    });

    test('includeSeals: false sans logo : tout vide', () async {
      await repo.saveBrandingChanges(ws, {'stamp': _bytes(11, 2)});
      final r = await repo.watchBranding(ws, includeSeals: false).first;
      expect(r.logo, isNull);
      expect(r.stamp, isNull);
    });

    test('includeSeals: false ne lit ni le cachet ni les signatures (base scriptée)', () async {
      final scripted = ScriptedFirestore();
      final seen = <Branding>[];
      final sub = OrganizationRepository(scripted)
          .watchBranding(ws, includeSeals: false)
          .listen(seen.add);
      addTearDown(sub.cancel);
      String b64(int n, int v) => base64Encode(_bytes(n, v));
      const base = 'workspaces/$ws/branding';
      // Tout ce que le serveur pourrait envoyer pour les cachets et les
      // signatures, par document ou par collection : rien n'est écouté.
      scripted
        ..emitDoc('$base/stamp', {'data': b64(4, 2)})
        ..emitDoc('$base/signature0', {'data': b64(4, 3)})
        ..emitDoc('$base/signature1', {'data': b64(4, 4)})
        ..emitQuery(base, {
          'logo': {'data': b64(4, 1)},
          'stamp': {'data': b64(4, 2)},
          'signature0': {'data': b64(4, 3)},
        })
        ..emitDoc('$base/logo', {'data': b64(4, 1)});
      await Future<void>.delayed(Duration.zero);
      expect(seen, hasLength(1));
      expect(seen.single.logo, _bytes(4, 1));
      expect(seen.single.stamp, isNull);
      expect(seen.single.signatures, isEmpty);
      expect(scripted.gets, isEmpty);
    });

    test('les images absentes sont supprimées', () async {
      await repo.saveBranding(
        ws,
        Branding(
          logo: _bytes(5),
          stamp: _bytes(5),
          signatures: [_bytes(5), _bytes(5)],
        ),
      );
      await repo.saveBranding(
        ws,
        Branding(logo: _bytes(6), signatures: [_bytes(7)]),
      );
      final snap = await db.collection('workspaces/$ws/branding').get();
      expect(snap.docs.map((d) => d.id).toSet(), {'logo', 'signature0'});
      final r = await repo.watchBranding(ws, includeSeals: true).first;
      expect(r.logo, _bytes(6));
      expect(r.stamp, isNull);
      expect(r.signatures, [_bytes(7)]);
    });

    for (final kind in ['logo', 'stamp', 'signature0', 'signature1']) {
      test(
        '$kind : 250 Ko exactement accepté, +1 octet refusé sans écriture',
        () async {
          Branding make(int n) => Branding(
            logo: kind == 'logo' ? _bytes(n) : null,
            stamp: kind == 'stamp' ? _bytes(n) : null,
            signatures: [
              if (kind == 'signature0') _bytes(n),
              if (kind == 'signature1') ...[_bytes(3), _bytes(n)],
            ],
          );
          await repo.saveBranding(ws, make(250 * 1024));
          final before = await db.collection('workspaces/$ws/branding').get();
          expect(before.docs, isNotEmpty);

          // Un autre état valide, puis un refus : rien ne doit changer.
          await expectLater(
            repo.saveBranding(
              ws,
              Branding(logo: _bytes(1), stamp: _bytes(250 * 1024 + 1)),
            ),
            throwsA(isA<BrandingTooLarge>()),
          );
          await expectLater(
            repo.saveBranding(ws, make(250 * 1024 + 1)),
            throwsA(isA<BrandingTooLarge>()),
          );
          final after = await db.collection('workspaces/$ws/branding').get();
          expect(
            {for (final d in after.docs) d.id: d.data()},
            {for (final d in before.docs) d.id: d.data()},
          );
        },
      );
    }

    test('trop lourd sur une base vide : aucun document écrit', () async {
      await expectLater(
        repo.saveBranding(
          ws,
          Branding(logo: _bytes(1), stamp: _bytes(250 * 1024 + 1)),
        ),
        throwsA(isA<BrandingTooLarge>()),
      );
      expect(
        (await db.collection('workspaces/$ws/branding').get()).docs,
        isEmpty,
      );
    });

    test('plus de deux signatures : ArgumentError', () async {
      expect(
        () => repo.saveBranding(
          ws,
          Branding(signatures: [_bytes(1), _bytes(1), _bytes(1)]),
        ),
        throwsArgumentError,
      );
    });
  });

  group('mise à jour partielle', () {
    test('ne touche que l\'emplacement modifié', () async {
      await repo.saveBranding(
        ws,
        Branding(
          logo: _bytes(5, 1),
          stamp: _bytes(6, 2),
          signatures: [_bytes(7, 3)],
        ),
      );
      await db.doc('workspaces/$ws/branding/logo').update({'updatedAt': 111});
      await db.doc('workspaces/$ws/branding/signature0').update({
        'updatedAt': 222,
      });
      await repo.saveBrandingChanges(ws, {'stamp': _bytes(9, 9)});
      final logo = (await db.doc('workspaces/$ws/branding/logo').get()).data()!;
      final sig = (await db.doc('workspaces/$ws/branding/signature0').get())
          .data()!;
      expect(logo['updatedAt'], 111);
      expect(sig['updatedAt'], 222);
      final r = await repo.watchBranding(ws, includeSeals: true).first;
      expect(r.logo, _bytes(5, 1));
      expect(r.stamp, _bytes(9, 9));
      expect(r.signatures, [_bytes(7, 3)]);
    });

    test('null retire seulement cet emplacement', () async {
      await repo.saveBranding(ws, Branding(logo: _bytes(5), stamp: _bytes(6)));
      await repo.saveBrandingChanges(ws, {'stamp': null});
      final ids = (await db.collection('workspaces/$ws/branding').get()).docs
          .map((d) => d.id)
          .toSet();
      expect(ids, {'logo'});
    });

    test('trop lourd : rien d\'écrit', () async {
      await expectLater(
        repo.saveBrandingChanges(ws, {
          'logo': _bytes(1),
          'stamp': _bytes(250 * 1024 + 1),
        }),
        throwsA(isA<BrandingTooLarge>()),
      );
      expect(
        (await db.collection('workspaces/$ws/branding').get()).docs,
        isEmpty,
      );
    });

    test('emplacement inconnu : ArgumentError', () {
      expect(
        () => repo.saveBrandingChanges(ws, {'x': _bytes(1)}),
        throwsArgumentError,
      );
    });
  });

  test(
    'un document base64 corrompu est ignoré, les autres images se chargent',
    () async {
      await repo.saveBranding(ws, Branding(logo: _bytes(5, 1)));
      await db.doc('workspaces/$ws/branding/stamp').set({
        'data': '%%%pas-base64',
        'updatedAt': 1,
      });
      final r = await repo.watchBranding(ws, includeSeals: true).first;
      expect(r.logo, _bytes(5, 1));
      expect(r.stamp, isNull);
    },
  );
}
