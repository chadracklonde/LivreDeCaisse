import 'dart:typed_data';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/domain/organization.dart';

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
      final r = await repo.watchBranding(ws).first;
      expect(r.logo, b.logo);
      expect(r.stamp, b.stamp);
      expect(r.signatures, b.signatures);
    });

    test('watchBranding sans rien : tout vide', () async {
      final r = await repo.watchBranding(ws).first;
      expect(r.logo, isNull);
      expect(r.stamp, isNull);
      expect(r.signatures, isEmpty);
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
      final r = await repo.watchBranding(ws).first;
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
}
