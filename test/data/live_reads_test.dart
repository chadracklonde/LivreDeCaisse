import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/directory_repository.dart';
import 'package:livre_de_caisse/data/document_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/domain/doc_settings.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/organization.dart';

import '../domain/doc_fixtures.dart';
import '../helpers/scripted_firestore.dart';

const _ws = 'w1';

Future<void> _tick() => Future<void>.delayed(Duration.zero);

void main() {
  DocumentRepository docsOn(ScriptedFirestore f) =>
      DocumentRepository(f, AuditLog(f), DirectoryRepository(f));

  group('watchOne : un document suivi seul, avec sa provenance', () {
    test('présent, puis annulé ailleurs : il suit', () async {
      final db = FakeFirebaseFirestore();
      final repo = DocumentRepository(
        db,
        AuditLog(db),
        DirectoryRepository(db),
      );
      await db
          .doc('workspaces/$_ws/documents/a')
          .set(doc(id: 'a', number: '1/X').toMap());
      final seen = <Loaded<Document?>>[];
      final sub = repo.watchOne(_ws, 'a').listen(seen.add);
      await _tick();
      expect(seen.last.value?.status, DocStatus.pending);
      await db.doc('workspaces/$_ws/documents/a').update({
        'status': 'cancelled',
        'rev': 2,
      });
      await _tick();
      expect(seen.last.value?.status, DocStatus.cancelled);
      await sub.cancel();
    });

    test('absent confirmé : null sans cache ni incomplet', () async {
      final db = FakeFirebaseFirestore();
      final repo = DocumentRepository(
        db,
        AuditLog(db),
        DirectoryRepository(db),
      );
      final l = await repo.watchOne(_ws, 'zz').first;
      expect(l.value, isNull);
      expect(l.fromCache, isFalse);
      expect(l.incomplete, isFalse);
    });

    test('absent du cache : inconnu, pas « supprimé »', () async {
      final f = ScriptedFirestore();
      final seen = <Loaded<Document?>>[];
      final sub = docsOn(f).watchOne(_ws, 'a').listen(seen.add);
      f.emitDoc('workspaces/$_ws/documents/a', null, cache: true);
      await _tick();
      expect(seen.single.value, isNull);
      expect(seen.single.fromCache, isTrue);
      await sub.cancel();
    });

    test('écrit sur l\'appareil, pas encore reçu : non confirmé', () async {
      final f = ScriptedFirestore();
      final seen = <Loaded<Document?>>[];
      final sub = docsOn(f).watchOne(_ws, 'a').listen(seen.add);
      const path = 'workspaces/$_ws/documents/a';
      final data = doc(id: 'a', number: '1/X').toMap();
      f.emitDoc(path, data, pending: true);
      await _tick();
      expect(seen.single.value?.number, '1/X');
      expect(seen.single.fromCache, isTrue);
      f.emitDoc(path, data);
      await _tick();
      expect(seen.last.fromCache, isFalse);
      await sub.cancel();
    });

    test('lecture refusée : incomplète, jamais annulé ni absent', () async {
      final f = ScriptedFirestore();
      final seen = <Loaded<Document?>>[];
      final sub = docsOn(f).watchOne(_ws, 'a').listen(seen.add);
      f.emitDocError('workspaces/$_ws/documents/a', StateError('refusé'));
      await _tick();
      expect(seen.single.value, isNull);
      expect(seen.single.incomplete, isTrue);
      await sub.cancel();
    });

    test('document illisible : incomplet', () async {
      final f = ScriptedFirestore();
      final seen = <Loaded<Document?>>[];
      final sub = docsOn(f).watchOne(_ws, 'a').listen(seen.add);
      f.emitDoc('workspaces/$_ws/documents/a', {'type': 'zzz'});
      await _tick();
      expect(seen.single.value, isNull);
      expect(seen.single.incomplete, isTrue);
      await sub.cancel();
    });
  });

  group('watchSettingsLoaded', () {
    const path = 'workspaces/$_ws/docSettings/main';
    late ScriptedFirestore f;
    late List<Loaded<DocSettings?>> seen;
    late StreamSubscription<Loaded<DocSettings?>> sub;

    setUp(() {
      f = ScriptedFirestore();
      seen = [];
      sub = DirectoryRepository(f).watchSettingsLoaded(_ws).listen(seen.add);
    });
    tearDown(() => sub.cancel());

    test('absent du cache : inconnu', () async {
      f.emitDoc(path, null, cache: true);
      await _tick();
      expect(seen.single.value, isNull);
      expect(seen.single.fromCache, isTrue);
    });

    test('absent confirmé par le serveur', () async {
      f.emitDoc(path, null);
      await _tick();
      expect(seen.single.value, isNull);
      expect(seen.single.fromCache, isFalse);
      expect(seen.single.incomplete, isFalse);
    });

    test('valeur périmée du cache, puis valeur du serveur', () async {
      f.emitDoc(path, {
        'showWordsDefault': true,
        'strikeEmptyRows': true,
        'signOffLabel': 'ANCIEN',
      }, cache: true);
      f.emitDoc(path, {
        'showWordsDefault': false,
        'strikeEmptyRows': true,
        'signOffLabel': 'RÉEL',
      });
      await _tick();
      expect(seen.first.value?.signOffLabel, 'ANCIEN');
      expect(seen.first.fromCache, isTrue);
      expect(seen.last.value?.signOffLabel, 'RÉEL');
      expect(seen.last.fromCache, isFalse);
    });

    test('lecture refusée : incomplète, pas les valeurs d\'origine', () async {
      f.emitDocError(path, StateError('refusé'));
      await _tick();
      expect(seen.single.value, isNull);
      expect(seen.single.incomplete, isTrue);
    });

    test('réglages illisibles : incomplets', () async {
      f.emitDoc(path, {'showWordsDefault': 'oui'});
      await _tick();
      expect(seen.single.value, isNull);
      expect(seen.single.incomplete, isTrue);
    });
  });

  group('profil lu avec sa provenance', () {
    test('profil : cache vide = inconnu, serveur vide = confirmé', () async {
      final f = ScriptedFirestore();
      final seen = <Loaded<Organization?>>[];
      final sub = OrganizationRepository(f).watchLoaded(_ws).listen(seen.add);
      const path = 'workspaces/$_ws/organization/main';
      f.emitDoc(path, null, cache: true);
      f.emitDoc(path, null);
      await _tick();
      expect(seen.first.fromCache, isTrue);
      expect(seen.last.fromCache, isFalse);
      expect(seen.last.value, isNull);
      await sub.cancel();
    });

    test('profil refusé : erreur du flux, pas un profil vide', () async {
      final f = ScriptedFirestore();
      final errors = <Object>[];
      final sub = OrganizationRepository(f)
          .watchLoaded(_ws)
          .listen((_) {}, onError: errors.add);
      f.emitDocError('workspaces/$_ws/organization/main', StateError('x'));
      await _tick();
      expect(errors, hasLength(1));
      await sub.cancel();
    });

    test('images : la provenance suit le cache', () async {
      final f = ScriptedFirestore();
      final seen = <Loaded<Branding>>[];
      final sub = OrganizationRepository(f)
          .watchBrandingLoaded(_ws, includeSeals: true)
          .listen(seen.add);
      f.emitQuery('workspaces/$_ws/branding', {}, cache: true);
      f.emitQuery('workspaces/$_ws/branding', {});
      await _tick();
      expect(seen.first.fromCache, isTrue);
      expect(seen.last.fromCache, isFalse);
      await sub.cancel();
    });
  });
}
