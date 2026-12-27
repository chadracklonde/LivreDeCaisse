import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/directory_repository.dart';
import 'package:livre_de_caisse/data/document_outbox.dart';
import 'package:livre_de_caisse/data/document_repository.dart';
import 'package:livre_de_caisse/data/loaded.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/organization_repository.dart';
import 'package:livre_de_caisse/data/pending_writes.dart';
import 'package:livre_de_caisse/domain/client.dart';
import 'package:livre_de_caisse/domain/document.dart';
import 'package:livre_de_caisse/domain/document_math.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/organization.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/domain/verification.dart';

import '../domain/doc_fixtures.dart';
import '../helpers/gated_firestore.dart';
import '../helpers/recording_firestore.dart';
import '../helpers/scripted_firestore.dart';

const _ws = 'w1';
const _docs = 'workspaces/$_ws/documents';

Member _m(String uid, Role role, {String? name}) => Member(
  uid: uid,
  displayName: name ?? 'Nom $uid',
  email: '$uid@radio.cd',
  role: role,
);

final _dir = _m('dir', Role.directeur);
final _fin = _m('fin', Role.chargeFinances);

/// Un numéro au modèle, autre que celui de [_draft].
const _other = '0147/DR-RTC-MALI/2026';

/// Midi, heure de l'appareil : le jour est le même dans tous les fuseaux.
final _noon = DateTime(2026, 12, 22, 12);

/// Brouillon tel que le rendent les fonctions de copie : l'auteur, les dates
/// et la révision y sont faux exprès.
Document _draft({
  DocType type = DocType.invoice,
  String number = '0146/DR-RTC-MALI/2026',
  String client = 'Étoile ONG',
  int? dateMs,
}) => doc(
  id: '',
  type: type,
  number: number,
  clientName: client,
  dateMs: dateMs,
  sections: type == DocType.quote
      ? [
          QuoteSection(
            name: 'Studio',
            items: [line(100, 5000, 'Micro'), line(200, 1000, 'Câble')],
          ),
          QuoteSection(name: 'Antenne', items: [line(100, 300, 'Mât')]),
        ]
      : const [],
).copyWith(rev: 7, lastAuditId: 'faux');

final _malformed = throwsA(
  isA<NumberMalformed>().having(
    (e) => e.messageFr,
    'message',
    contains('0146/DR-RTC-MALI/2026'),
  ),
);

Matcher _invalid(DocumentIssue issue) =>
    throwsA(isA<DocumentInvalid>().having((e) => e.issue, 'issue', issue));

/// Répertoire dont le numéro de départ ne se charge jamais.
class _UnloadedSeed extends DirectoryRepository {
  _UnloadedSeed(super.db);

  @override
  Stream<String?> watchSeed(String ws, DocType t) =>
      StreamController<String?>().stream;
}

/// Répertoire qui ne répond jamais.
class _StuckDirectory extends DirectoryRepository {
  _StuckDirectory(super.db);

  @override
  Future<String> ensureClient(String ws, String name) =>
      Completer<String>().future;
}

/// Profil qui répond tout de suite : [org], ou l'erreur [error].
class _Orgs extends OrganizationRepository {
  _Orgs(super.db, this.org);

  Organization? org;
  Object? error;

  @override
  Stream<Loaded<Organization?>> watchLoaded(String ws) =>
      error == null ? Stream.value(Loaded(org)) : Stream.error(error!);
}

Organization _org(String name) => Organization(
  legalName: 'Radio',
  country: 'RDC',
  province: 'Maniema',
  city: 'Kindu',
  frequency: '105.1 MHz',
  signatories: [Signatory(name: name, title: 'Directeur')],
);

void main() {
  late FakeFirebaseFirestore db;
  late DirectoryRepository directory;
  late DocumentRepository repo;
  late DateTime now;

  DocumentRepository build(
    FirebaseFirestore db, {
    DirectoryRepository? dir,
    PendingWrites? pending,
    OrganizationRepository? orgs,
  }) => DocumentRepository(
    db,
    AuditLog(db),
    dir ?? DirectoryRepository(db),
    pending: pending,
    organizations: orgs,
    now: () => now,
  );

  setUp(() {
    now = _noon;
    db = FakeFirebaseFirestore();
    directory = DirectoryRepository(db);
    repo = build(db, dir: directory);
  });

  Future<Map<String, dynamic>> raw(String id) async =>
      (await db.doc('$_docs/$id').get()).data()!;

  Future<Document> read(String id) async => Document.fromMap(id, await raw(id));

  Future<int> count(String c) async =>
      (await db.collection('workspaces/$_ws/$c').get()).size;

  Future<List<Map<String, dynamic>>> audits(String targetId) async => [
    for (final d in (await db.collection('workspaces/$_ws/audit').get()).docs)
      if (d.data()['targetId'] == targetId) {...d.data(), 'id': d.id},
  ];

  /// Crée puis relit ; chaque création est postérieure à la précédente.
  Future<Document> make(Document draft) async {
    now = now.add(const Duration(minutes: 1));
    return read(await repo.create(_ws, _fin, draft));
  }

  Future<void> put(Document d) => db.doc('$_docs/${d.id}').set(d.toMap());

  group('create', () {
    test('le document et son audit, auteur et dates imposés', () async {
      final draft = _draft();
      final id = await repo.create(_ws, _fin, draft);
      final map = await raw(id);
      final entry = (await audits(id)).single;
      final clients = await db.collection('workspaces/$_ws/clients').get();
      expect(map, {
        ...draft.toMap(),
        'clientId': clients.docs.single.id,
        'createdByUid': 'fin',
        'createdByName': 'Nom fin',
        'createdAsInterim': false,
        'createdAt': dateToMs(now),
        'updatedAt': null,
        'lastAuditId': entry['id'],
        'rev': 1,
      });
      expect(entry['action'], 'documentCreated');
      expect(entry['uid'], 'fin');
      expect(entry['bookId'], isNull);
      expect(
        entry['detail'],
        startsWith('Facture n° 0146/DR-RTC-MALI/2026 — Étoile'),
      );
      expect(await count('audit'), 1);
    });

    test('dates ramenées à minuit UTC, numéro et client sans espaces '
        'autour', () async {
      final noon = DateTime.utc(2026, 12, 15, 13, 5).millisecondsSinceEpoch;
      final id = await repo.create(
        _ws,
        _dir,
        _draft(
          number: ' 0009/DR-RTC-MALI/2026 ',
          client: ' Radio ',
          dateMs: noon,
        ).copyWith(validUntilMs: noon),
      );
      final d = await read(id);
      expect(d.dateMs, day(2026, 12, 15));
      expect(d.validUntilMs, day(2026, 12, 15));
      expect((d.number, d.clientName), ('0009/DR-RTC-MALI/2026', 'Radio'));
    });

    test('le client est mémorisé une seule fois', () async {
      final a = await make(_draft(number: '0001/DR-RTC-MALI/2026'));
      final b = await make(
        _draft(number: '0002/DR-RTC-MALI/2026', client: 'etoile ong'),
      );
      expect(await count('clients'), 1);
      expect(b.clientId, a.clientId);
      expect(b.clientName, 'etoile ong');
    });

    test('devis sans client : aucun client créé', () async {
      final d = await make(_draft(type: DocType.quote, client: ''));
      expect(d.clientId, isNull);
      expect(await count('clients'), 0);
    });

    test(
      'renommer puis supprimer le client ne change pas le document (n° 5)',
      () async {
        final d = await make(_draft());
        final before = await raw(d.id);
        await directory.saveClient(_ws, Client(id: d.clientId!, name: 'Autre'));
        expect(await raw(d.id), before);
        await directory.deleteClient(_ws, d.clientId!);
        expect(await count('clients'), 0);
        expect(await raw(d.id), before);
        expect(before['clientName'], 'Étoile ONG');
      },
    );

    test(
      'même numéro : refusé pour le type, permis pour un autre (n° 1)',
      () async {
        await make(_draft());
        var sent = 0;
        await expectLater(
          repo.create(
            _ws,
            _dir,
            _draft(number: ' 0146/DR-RTC-MALI/2026', client: 'Nouveau'),
            onSent: () => sent++,
          ),
          throwsA(
            isA<NumberTaken>().having(
              (e) => e.messageFr,
              'message',
              'Ce numéro est déjà utilisé pour une facture.',
            ),
          ),
        );
        expect(sent, 0);
        expect(await count('documents'), 1);
        expect(await count('audit'), 1);
        expect(await count('clients'), 1, reason: 'aucun client orphelin');
        await make(_draft(type: DocType.proforma));
        expect(await count('documents'), 2);
      },
    );

    test('facture hors du modèle : refusée, rien n\'est écrit', () async {
      for (final bad in ['146', '146/DR-RTCMALI/2026']) {
        await expectLater(
          repo.create(_ws, _fin, _draft(number: bad)),
          _malformed,
          reason: bad,
        );
      }
      for (final c in ['documents', 'audit', 'clients']) {
        expect(await count(c), 0, reason: c);
      }
    });

    test('invalide, déjà annulé, sans numéro ou hors dates : rien n\'est '
        'écrit', () async {
      final good = _draft();
      await expectLater(
        repo.create(_ws, _fin, good.copyWith(lines: [])),
        _invalid(DocumentIssue.noLine),
      );
      await expectLater(
        repo.create(_ws, _fin, good.copyWith(totalCents: 1)),
        _invalid(DocumentIssue.totalMismatch),
      );
      await expectLater(
        repo.create(_ws, _fin, good.copyWith(status: DocStatus.cancelled)),
        _invalid(DocumentIssue.badStatus),
      );
      await expectLater(
        repo.create(_ws, _fin, good.copyWith(number: '  ')),
        throwsA(isA<NumberMissing>()),
      );
      for (final ms in [day(1970, 1, 1), day(2100, 1, 1)]) {
        await expectLater(
          repo.create(_ws, _fin, good.copyWith(dateMs: ms)),
          throwsA(isA<DocumentException>()),
        );
      }
      for (final c in ['documents', 'audit', 'clients']) {
        expect(await count(c), 0, reason: c);
      }
    });

    test('le détail d\'audit ne dépasse pas 300 caractères', () async {
      final d = await make(
        _draft(type: DocType.proforma, number: '9' * 60, client: 'C' * 120),
      );
      await repo.update(
        _ws,
        _fin,
        d,
        d.copyWith(number: '8' * 60, clientName: 'D' * 120),
      );
      for (final a in await audits(d.id)) {
        expect((a['detail'] as String).length, lessThanOrEqualTo(300));
      }
    });
  });

  // Ce que les règles refusent toujours ne doit jamais partir : l'écran
  // annoncerait un succès, et le serveur refuserait le lot plus tard.
  group('forme exigée par les règles', () {
    final stray = [
      QuoteSection(name: 'Reste', items: [line(100, 999)]),
    ];
    final cases = <String, (Document, Map<String, Object?>)>{
      'facture avec rubriques': (
        _draft().copyWith(sections: stray),
        {'sections': <Object?>[]},
      ),
      'pro forma avec rubriques': (
        _draft(type: DocType.proforma).copyWith(sections: stray),
        {'sections': <Object?>[]},
      ),
      'devis avec lignes': (
        _draft(type: DocType.quote).copyWith(lines: [line(100, 999)]),
        {'lines': <Object?>[]},
      ),
    };
    for (final MapEntry(key: name, value: (bad, fixed)) in cases.entries) {
      test('$name : la liste étrangère est vidée', () async {
        final created = await make(bad);
        expect(await raw(created.id), containsPair(fixed.keys.single, isEmpty));
        expect(created.totalCents, bad.totalCents);

        await repo.update(
          _ws,
          _fin,
          created,
          created.copyWith(
            subject: 'Modifié',
            lines: bad.lines,
            sections: bad.sections,
          ),
        );
        final updated = await raw(created.id);
        expect(updated['subject'], 'Modifié');
        expect(updated, containsPair(fixed.keys.single, isEmpty));
      });
    }

    for (final blank in ['', '  ']) {
      test('clientId « $blank » : jamais écrit', () async {
        final d = await make(_draft().copyWith(clientId: blank));
        final clients = await db.collection('workspaces/$_ws/clients').get();
        expect(d.clientId, clients.docs.single.id);

        await repo.update(_ws, _fin, d, d.copyWith(clientId: blank));
        expect((await raw(d.id))['clientId'], isNull);

        final q = await make(
          _draft(
            type: DocType.quote,
            client: '',
          ).copyWith(clientId: blank, sourceDocId: blank),
        );
        expect((q.clientId, q.sourceDocId), (null, null));
      });
    }
  });

  test('droits : le Caissier et l\'intérimaire n\'écrivent rien', () async {
    final d = await make(_draft());
    final q = await make(_draft(type: DocType.quote));
    for (final by in [
      _m('cai', Role.caissier),
      _m('int', Role.caissierInterim),
    ]) {
      final refused = throwsA(isA<DocumentException>());
      expect(
        () => repo.create(_ws, by, _draft(number: '0002/DR-RTC-MALI/2026')),
        refused,
      );
      expect(
        () => repo.update(
          _ws,
          by,
          d,
          d.copyWith(number: '0003/DR-RTC-MALI/2026'),
        ),
        refused,
      );
      expect(() => repo.setStatus(_ws, by, q, DocStatus.accepted), refused);
      expect(() => repo.cancel(_ws, by, d), refused);
      expect(() => repo.transform(_ws, by, q, DocType.invoice), refused);
      expect(() => repo.duplicate(_ws, by, d), refused);
      expect(() => repo.duplicateForNextMonth(_ws, by, d), refused);
    }
    await pumpEventQueue();
    expect(await count('documents'), 2);
    expect(await count('audit'), 2);
  });

  group('suggestNumber', () {
    final today = day(2026, 12, 22);

    test('sans document ni départ : null', () async {
      expect(await repo.suggestNumber(_ws, DocType.invoice, today), isNull);
    });

    test('départ jamais chargé : null, sans attendre', () async {
      final r = build(db, dir: _UnloadedSeed(db));
      final n = await r
          .suggestNumber(_ws, DocType.invoice, today)
          .timeout(const Duration(seconds: 4));
      expect(n, isNull);
    });

    test('à partir du départ, par type', () async {
      await directory.setSeed(
        _ws,
        DocType.invoice,
        '145/DR-RTCMALI/2026',
        _dir,
      );
      expect(
        await repo.suggestNumber(_ws, DocType.invoice, today),
        '0146/DR-RTC-MALI/2026',
      );
      expect(await repo.suggestNumber(_ws, DocType.quote, today), isNull);
    });

    test('le dernier créé l\'emporte sur le départ et sur la date ; nouvel '
        'an', () async {
      await directory.setSeed(_ws, DocType.invoice, '9/X/2026', _dir);
      await make(
        _draft(number: '0149/DR-RTC-MALI/2026', dateMs: day(2026, 12, 30)),
      );
      await make(
        _draft(number: '0150/DR-RTC-MALI/2026', dateMs: day(2026, 12, 2)),
      );
      await make(_draft(type: DocType.quote, number: '77/Q/2026'));
      expect(
        await repo.suggestNumber(_ws, DocType.invoice, today),
        '0151/DR-RTC-MALI/2026',
      );
      expect(
        await repo.suggestNumber(_ws, DocType.invoice, day(2027, 1, 2)),
        '0001/DR-RTC-MALI/2027',
      );
    });

    test('facture à l\'ancien numéro : la suite est au modèle', () async {
      await put(doc(id: 'old', number: '145/DR-RTCMALI/2026'));
      expect(
        await repo.suggestNumber(_ws, DocType.invoice, today),
        '0146/DR-RTC-MALI/2026',
      );
      expect(
        await repo.suggestNumber(_ws, DocType.invoice, day(2027, 1, 2)),
        '0001/DR-RTC-MALI/2027',
      );
    });

    test('pro forma et devis gardent le format du précédent', () async {
      await directory.setSeed(_ws, DocType.proforma, '12/PF/2026', _dir);
      await make(_draft(type: DocType.quote, number: '77/Q/2026'));
      expect(
        await repo.suggestNumber(_ws, DocType.proforma, today),
        '13/PF/2026',
      );
      expect(await repo.suggestNumber(_ws, DocType.quote, today), '78/Q/2026');
    });

    test('un document annulé reste le « dernier » (n° 6)', () async {
      await make(_draft(number: '0001/DR-RTC-MALI/2026'));
      final d = await make(_draft(number: '0002/DR-RTC-MALI/2026'));
      await repo.cancel(_ws, _fin, d);
      expect(
        await repo.suggestNumber(_ws, DocType.invoice, today),
        '0003/DR-RTC-MALI/2026',
      );
      expect(
        await repo.isNumberTaken(_ws, DocType.invoice, '0002/DR-RTC-MALI/2026'),
        isTrue,
      );
    });
  });

  test('isNumberTaken ignore la casse, les espaces et exceptId', () async {
    final d = doc(number: '1/DR A/2026');
    await put(d);
    Future<bool> taken(String n, {DocType t = DocType.invoice, String? but}) =>
        repo.isNumberTaken(_ws, t, n, exceptId: but);
    expect(await taken(' 1/dr   a/2026 '), isTrue);
    expect(await taken('1/DR A/2026', but: d.id), isFalse);
    expect(await taken('1/DR A/2026', t: DocType.quote), isFalse);
    expect(await taken('2/DR A/2026'), isFalse);
  });

  group('update', () {
    test('rev + 1, audit, et rien des champs figés', () async {
      final d = await make(_draft());
      final before = await raw(d.id);
      now = now.add(const Duration(hours: 1));
      var sent = 0;
      final forged = Document.fromMap(d.id, {
        ...d.toMap(),
        'number': '0200/DR-RTC-MALI/2026',
        'subject': 'Diffusion',
        'lines': [line(300, 10000).toMap()],
        'totalCents': 30000,
        'createdByUid': 'x',
        'createdByName': 'X',
        'createdAsInterim': true,
        'createdAt': 5,
        'sourceDocId': 'x',
        'rev': 40,
      });
      await repo.update(_ws, _dir, d, forged, onSent: () => sent++);
      final entries = await audits(d.id);
      final entry = entries.singleWhere((a) => a['action'] == 'documentEdited');
      expect(await raw(d.id), {
        ...before,
        'number': '0200/DR-RTC-MALI/2026',
        'subject': 'Diffusion',
        'lines': [line(300, 10000).toMap()],
        'totalCents': 30000,
        'updatedAt': dateToMs(now),
        'lastAuditId': entry['id'],
        'rev': 2,
      });
      expect(entry['uid'], 'dir');
      expect(
        entry['detail'],
        contains('0146/DR-RTC-MALI/2026 → 0200/DR-RTC-MALI/2026'),
      );
      expect(sent, 1);
    });

    test('échéance : minuit UTC, tracée, avant la date refusée', () async {
      final d = await make(_draft(dateMs: day(2026, 12, 20)));
      expect(d.dueMs, isNull);
      const hour = 3600000;
      await repo.update(
        _ws,
        _fin,
        d,
        d.copyWith(dueMs: day(2027, 1, 15) + 5 * hour),
      );
      var now = await read(d.id);
      expect(now.dueMs, day(2027, 1, 15));
      expect(
        (await audits(d.id)).map((a) => a['detail']),
        contains(contains('échéance : aucune → 15/01/2027')),
      );
      await expectLater(
        repo.update(_ws, _fin, now, now.copyWith(dueMs: day(2026, 12, 19))),
        _invalid(DocumentIssue.badDueDate),
      );
      await expectLater(
        repo.update(
          _ws,
          _fin,
          now,
          now.copyWith(dueMs: DateTime.utc(2100).millisecondsSinceEpoch),
        ),
        throwsA(isA<DocumentException>()),
      );
      await repo.update(_ws, _fin, now, now.copyWith(dueMs: null));
      now = await read(d.id);
      expect((now.dueMs, now.rev), (null, 3));
    });

    test('sans changement : rien n\'est écrit', () async {
      final d = await make(_draft());
      var sent = 0;
      await repo.update(_ws, _fin, d, d, onSent: () => sent++);
      expect(sent, 0);
      expect((await read(d.id)).rev, 1);
      expect(await count('audit'), 1);
    });

    test('refuse un contenu invalide, l\'annulation, un autre type ou un '
        'autre document', () async {
      final d = await make(_draft());
      await expectLater(
        repo.update(_ws, _fin, d, d.copyWith(discountCents: 999999)),
        _invalid(DocumentIssue.discountTooBig),
      );
      await expectLater(
        repo.update(_ws, _fin, d, d.copyWith(status: DocStatus.cancelled)),
        _invalid(DocumentIssue.badStatus),
      );
      await expectLater(
        repo.update(_ws, _fin, d, d.copyWith(number: '')),
        throwsA(isA<NumberMissing>()),
      );
      for (final other in [
        Document.fromMap('autre', d.toMap()),
        Document.fromMap(d.id, {
          ...d.toMap(),
          'type': 'proforma',
          'status': 'sent',
        }),
      ]) {
        await expectLater(
          repo.update(_ws, _fin, d, other),
          throwsA(isA<DocumentException>()),
        );
      }
      expect((await read(d.id)).rev, 1);
      expect(await count('audit'), 1);
    });

    test('version périmée : refusée au lieu d\'écraser l\'autre', () async {
      final d = await make(_draft());
      await repo.update(_ws, _dir, d, d.copyWith(subject: 'A'));
      await expectLater(
        repo.update(_ws, _fin, d, d.copyWith(subject: 'B')),
        throwsA(isA<DocumentException>()),
      );
      expect((await read(d.id)).subject, 'A');
    });

    test('nouveau numéro déjà pris : refusé ; un doublon hérité reste '
        'modifiable', () async {
      const one = '0001/DR-RTC-MALI/2026';
      await make(_draft(number: one));
      final d = await make(_draft(number: '0002/DR-RTC-MALI/2026'));
      await expectLater(
        repo.update(_ws, _fin, d, d.copyWith(number: one)),
        throwsA(isA<NumberTaken>()),
      );
      final twin = doc(id: 'twin', number: one);
      await put(twin);
      await repo.update(_ws, _fin, twin, twin.copyWith(subject: 'Vu'));
      expect((await read('twin')).subject, 'Vu');
    });

    test('facture à l\'ancien numéro : modifiable tant qu\'il ne change pas, '
        'puis au modèle seulement', () async {
      const old = '145/DR-RTCMALI/2026';
      await put(doc(id: 'old', number: old));
      await repo.update(
        _ws,
        _fin,
        await read('old'),
        (await read('old')).copyWith(subject: 'Vu', number: ' $old '),
      );
      final d = await read('old');
      expect((d.subject, d.number), ('Vu', old));
      for (final bad in ['146/DR-RTCMALI/2026', '145/dr-rtcmali/2026']) {
        await expectLater(
          repo.update(_ws, _fin, d, d.copyWith(number: bad)),
          _malformed,
          reason: bad,
        );
      }
      expect((await read('old')).rev, d.rev);
      await repo.update(
        _ws,
        _fin,
        d,
        d.copyWith(number: '0145/DR-RTC-MALI/2026'),
      );
      expect((await read('old')).number, '0145/DR-RTC-MALI/2026');
    });

    test('une facture au modèle n\'en sort pas, même par la casse', () async {
      final d = await make(_draft());
      await expectLater(
        repo.update(_ws, _fin, d, d.copyWith(number: '0146/dr-rtc-mali/2026')),
        _malformed,
      );
      expect((await read(d.id)).rev, 1);
    });

    test('annuler une facture à l\'ancien numéro : accepté', () async {
      await put(doc(id: 'old', number: '145/DR-RTCMALI/2026'));
      await repo.cancel(_ws, _fin, await read('old'));
      final d = await read('old');
      expect(
        (d.status, d.number),
        (DocStatus.cancelled, '145/DR-RTCMALI/2026'),
      );
    });

    test('pro forma et devis : numéro libre', () async {
      for (final type in [DocType.proforma, DocType.quote]) {
        final d = await make(_draft(type: type, number: '7/X/2026'));
        await repo.update(_ws, _fin, d, d.copyWith(number: '8/Y'));
        expect((await read(d.id)).number, '8/Y');
      }
    });
  });

  group('fiche publique', () {
    late RecordingFirestore recording;
    late _Orgs orgs;
    setUp(() {
      db = recording = RecordingFirestore();
      directory = DirectoryRepository(db);
      orgs = _Orgs(db, _org('Awa'));
      repo = build(db, dir: directory, orgs: orgs);
    });

    Future<Map<String, Object?>> fiche(String id) async =>
        (await db.doc('verifications/$id').get()).data()!;
    List<Object?> paths() => [
      for (final w in recording.batches.last)
        '${w['op']} ${'${w['path']}'.split('/').reversed.skip(1).first}',
    ];

    test('créée avec le document, dans le même lot', () async {
      final d = await make(
        _draft().copyWith(deposit: '50 %', delay: '10 jours', intro: 'Privé'),
      );
      expect(paths(), ['set documents', 'set verifications', 'set audit']);
      expect(await fiche(d.id), {
        ...documentVerification(_ws, d.toMap(), signer: 'Awa, Directeur'),
        'replacedBy': null,
        'withdrawn': false,
        'withdrawAuditId': null,
      });
      final read = Verification.fromMap(await fiche(d.id));
      expect((read.rev, read.status), (1, VerificationStatus.valid));
      expect((read.deposit, read.delay), ('50 %', '10 jours'));
      expect((await fiche(d.id)).values, isNot(contains('Privé')));
    });

    test('suit une modification, avec le signataire du jour', () async {
      final d = await make(_draft());
      orgs.org = _org('Bea');
      await repo.update(
        _ws,
        _fin,
        d,
        d.copyWith(subject: 'Studio', warranty: '1 an'),
      );
      expect(paths(), [
        'update documents',
        'update verifications',
        'set audit',
      ]);
      final f = await fiche(d.id);
      expect(
        (f['subject'], f['warranty'], f['rev'], f['signer']),
        ('Studio', '1 an', 2, 'Bea, Directeur'),
      );
      final sent = recording.batches.last[1]['data']! as Map<String, Object?>;
      for (final key in [
        'ws',
        'kind',
        'docNumber',
        'replacedBy',
        'withdrawn',
        'withdrawAuditId',
      ]) {
        expect(sent, isNot(contains(key)));
      }
      final edited = (await audits(d.id))
          .singleWhere((a) => a['action'] == 'documentEdited');
      expect(edited['detail'], contains('(présentation, conditions)'));
    });

    test('statut et annulation gardent le signataire à l\'émission', () async {
      final q = await make(_draft(type: DocType.quote));
      orgs.org = _org('Bea');
      await repo.setStatus(_ws, _fin, q, DocStatus.accepted);
      expect(recording.batches.last[1]['data'], isNot(contains('signer')));
      await repo.cancel(_ws, _fin, await read(q.id));
      expect(recording.batches.last[1]['data'], isNot(contains('signer')));
      final f = await fiche(q.id);
      expect(
        (f['status'], f['rev'], f['signer']),
        ('cancelled', 3, 'Awa, Directeur'),
      );
    });

    test('une transformation en écrit deux', () async {
      final q = await make(_draft(type: DocType.quote));
      final id = await repo.transform(
        _ws,
        _fin,
        q,
        DocType.invoice,
        number: _other,
      );
      expect(paths(), [
        'set documents',
        'set verifications',
        'set audit',
        'update documents',
        'update verifications',
        'set audit',
      ]);
      expect((await fiche(id))['kind'], 'invoice');
      final source = await fiche(q.id);
      expect((source['status'], source['rev']), ('valid', 2));
    });

    test('profil absent ou illisible : signataire vide à la création, '
        'inchangé ensuite', () async {
      for (final (i, error) in [null, StateError('illisible')].indexed) {
        orgs
          ..org = _org('Awa')
          ..error = null;
        final known = await make(_draft(number: '010$i/DR-RTC-MALI/2026'));
        orgs
          ..org = null
          ..error = error;
        final d = await make(_draft(number: '020$i/DR-RTC-MALI/2026'));
        expect((await fiche(d.id))['signer'], '');
        await repo.update(_ws, _fin, known, known.copyWith(subject: 'S'));
        final f = await fiche(known.id);
        expect((f['subject'], f['signer']), ('S', 'Awa, Directeur'));
      }
    });

    test('profil qui ne répond pas : 500 ms au plus', () async {
      final scripted = ScriptedFirestore();
      final r = build(scripted);
      var sent = 0;
      unawaited(
        r.create(
          _ws,
          _fin,
          _draft().copyWith(clientId: 'c1'),
          onSent: () => sent++,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(sent, 0);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(sent, 1);
    });
  });

  group('statut et annulation', () {
    test('setStatus bascule et trace', () async {
      final d = await make(_draft(type: DocType.quote));
      final before = await raw(d.id);
      var sent = 0;
      await repo.setStatus(
        _ws,
        _fin,
        d,
        DocStatus.accepted,
        onSent: () => sent++,
      );
      final entry = (await audits(d.id))
          .singleWhere((a) => a['action'] == 'documentEdited');
      expect(entry['detail'], 'Statut : Accepté');
      expect(await raw(d.id), {
        ...before,
        'status': 'accepted',
        'updatedAt': dateToMs(now),
        'lastAuditId': entry['id'],
        'rev': 2,
      });
      expect(sent, 1);
      await repo.setStatus(_ws, _fin, await read(d.id), DocStatus.sent);
      expect((await read(d.id)).status, DocStatus.sent);
    });

    test('setStatus n\'accepte que la bascule prévue', () async {
      final q = await make(_draft(type: DocType.quote));
      for (final s in [
        DocStatus.pending,
        DocStatus.sent,
        DocStatus.cancelled,
      ]) {
        await expectLater(
          repo.setStatus(_ws, _fin, q, s),
          _invalid(DocumentIssue.badStatus),
        );
      }
      expect((await read(q.id)).rev, 1);
    });

    test('une facture n\'a aucune bascule', () async {
      final d = await make(_draft());
      for (final s in DocStatus.values) {
        await expectLater(
          repo.setStatus(_ws, _fin, d, s),
          _invalid(DocumentIssue.badStatus),
        );
      }
      expect((await read(d.id)).rev, 1);
    });

    test('cancel garde le numéro et ne change que quatre champs', () async {
      final d = await make(_draft());
      final before = await raw(d.id);
      var sent = 0;
      await repo.cancel(_ws, _dir, d, onSent: () => sent++);
      final entry = (await audits(d.id))
          .singleWhere((a) => a['action'] == 'documentCancelled');
      expect(await raw(d.id), {
        ...before,
        'status': 'cancelled',
        'updatedAt': dateToMs(now),
        'lastAuditId': entry['id'],
        'rev': 2,
      });
      expect(sent, 1);
    });

    test('un document annulé est figé (n° 6), même vu d\'une version '
        'périmée', () async {
      final live = await make(_draft(type: DocType.quote));
      await repo.cancel(_ws, _fin, live);
      final dead = await read(live.id);
      final docs = await count('documents'), entries = await count('audit');
      final before = await raw(live.id);
      var sent = 0;
      void onSent() => sent++;
      for (final d in [dead, live]) {
        final edited = d.copyWith(subject: 'X');
        final accepted = DocStatus.accepted;
        for (final step in <Future<Object?> Function()>[
          () => repo.update(_ws, _fin, d, edited, onSent: onSent),
          () => repo.setStatus(_ws, _fin, d, accepted, onSent: onSent),
          () => repo.cancel(_ws, _fin, d, onSent: onSent),
          () => repo.transform(_ws, _fin, d, DocType.invoice, onSent: onSent),
          () => repo.duplicate(_ws, _fin, d, onSent: onSent),
          () => repo.duplicateForNextMonth(_ws, _fin, d, onSent: onSent),
        ]) {
          await expectLater(step(), _invalid(DocumentIssue.badStatus));
        }
      }
      expect(sent, 0);
      expect(await raw(live.id), before);
      expect(await count('documents'), docs);
      expect(await count('audit'), entries);
    });

    test('refus d\'un document annulé sans toucher à Firestore', () async {
      final scripted = ScriptedFirestore();
      final r = build(scripted);
      final d = doc(status: DocStatus.cancelled);
      for (final step in <Future<Object?> Function()>[
        () => r.update(_ws, _fin, d, d),
        () => r.setStatus(_ws, _fin, d, DocStatus.accepted),
        () => r.cancel(_ws, _fin, d),
        () => r.transform(_ws, _fin, d, DocType.invoice),
        () => r.duplicate(_ws, _fin, d),
        () => r.duplicateForNextMonth(_ws, _fin, d),
      ]) {
        await expectLater(step(), _invalid(DocumentIssue.badStatus));
      }
      expect(scripted.gets, isEmpty);
      expect(scripted.commits, isEmpty);
    });
  });

  group('transform', () {
    setUp(() => directory.setSeed(_ws, DocType.invoice, '145/X/2026', _dir));

    test(
      'devis en facture : un lot, deux fiches, deux audits distincts',
      () async {
        final recording = RecordingFirestore();
        db = recording;
        directory = DirectoryRepository(db);
        repo = build(db, dir: directory);
        await directory.setSeed(_ws, DocType.invoice, '145/X/2026', _dir);
        final q = await make(_draft(type: DocType.quote));
        final before = await raw(q.id);
        var sent = 0;
        final id = await repo.transform(
          _ws,
          _dir,
          q,
          DocType.invoice,
          onSent: () => sent++,
        );
        expect(sent, 1);
        expect(recording.batches.last, hasLength(6));

        final f = await read(id);
        expect(f.type, DocType.invoice);
        expect(f.number, '0146/DR-RTC-MALI/2026');
        expect(f.sourceDocId, q.id);
        expect(f.status, DocStatus.pending);
        expect(f.dateMs, day(2026, 12, 22));
        expect(f.lines.map((l) => l.designation), ['Micro', 'Câble', 'Mât']);
        expect(f.totalCents, q.totalCents);
        expect((f.createdByUid, f.createdByName), ('dir', 'Nom dir'));
        expect((f.rev, f.clientId), (1, q.clientId));
        expect(f.createdAt, now.toUtc());

        final created = (await audits(id)).single;
        final edited = (await audits(q.id))
            .singleWhere((a) => a['action'] == 'documentEdited');
        expect(created['action'], 'documentCreated');
        expect(f.lastAuditId, created['id']);
        expect(created['id'], isNot(edited['id']));
        expect(edited['detail'], startsWith('Statut : Accepté'));
        expect(await raw(q.id), {
          ...before,
          'status': 'accepted',
          'updatedAt': dateToMs(now),
          'lastAuditId': edited['id'],
          'rev': 2,
        });
      },
    );

    test('origine déjà acceptée : elle n\'est pas réécrite', () async {
      final q = await make(_draft(type: DocType.quote));
      await repo.setStatus(_ws, _fin, q, DocStatus.accepted);
      final before = await raw(q.id);
      final id = await repo.transform(
        _ws,
        _fin,
        await read(q.id),
        DocType.invoice,
      );
      expect((await read(id)).sourceDocId, q.id);
      expect(await raw(q.id), before);
      expect(await audits(id), hasLength(1));
      expect(await audits(q.id), hasLength(2));
    });

    test(
      'seulement devis → pro forma ou facture, pro forma → facture',
      () async {
        final f = await make(_draft());
        final p = await make(_draft(type: DocType.proforma, number: '1'));
        final q = await make(_draft(type: DocType.quote, number: '1'));
        for (final (d, t) in [
          (f, DocType.proforma),
          (f, DocType.quote),
          (f, DocType.invoice),
          (p, DocType.quote),
          (p, DocType.proforma),
          (q, DocType.quote),
        ]) {
          await expectLater(
            repo.transform(_ws, _fin, d, t),
            throwsA(isA<DocumentException>()),
          );
        }
        expect(await count('documents'), 3);
        await repo.transform(_ws, _fin, p, DocType.invoice);
        await repo.transform(_ws, _fin, q, DocType.proforma);
        expect((await read(p.id)).status, DocStatus.accepted);
        expect((await read(q.id)).status, DocStatus.accepted);
      },
    );

    test('sans numéro à proposer : refus, sauf numéro fourni', () async {
      final q = await make(_draft(type: DocType.quote));
      await expectLater(
        repo.transform(_ws, _fin, q, DocType.proforma),
        throwsA(isA<NumberMissing>()),
      );
      expect((await read(q.id)).status, DocStatus.sent);
      final id = await repo.transform(
        _ws,
        _fin,
        q,
        DocType.proforma,
        number: '12/P/2026',
      );
      expect((await read(id)).number, '12/P/2026');
    });

    test('vers une facture, un numéro hors du modèle est refusé', () async {
      final p = await make(_draft(type: DocType.proforma, number: '7/P/2026'));
      await expectLater(
        repo.transform(_ws, _fin, p, DocType.invoice, number: '146/X/2026'),
        _malformed,
      );
      expect((await read(p.id)).status, DocStatus.sent);
      expect(await count('documents'), 1);
    });

    test('pro forma avec remise : la facture garde remise et total', () async {
      final p = await make(
        _draft(type: DocType.proforma).copyWith(
          lines: [line(100, 100000)],
          discountCents: 10000,
          totalCents: 90000,
        ),
      );
      final f = await read(await repo.transform(_ws, _fin, p, DocType.invoice));
      expect((f.discountCents, f.totalCents), (10000, 90000));
    });

    test('devis sans client : une facture en exige un', () async {
      final q = await make(_draft(type: DocType.quote, client: ''));
      await expectLater(
        repo.transform(_ws, _fin, q, DocType.invoice),
        _invalid(DocumentIssue.noClient),
      );
      expect((await read(q.id)).status, DocStatus.sent);
    });
  });

  group('copies', () {
    test('duplicate : aujourd\'hui, nouveau numéro, statut initial', () async {
      final d = await make(_draft(type: DocType.proforma, number: '7/X/2026'));
      await repo.setStatus(_ws, _fin, d, DocStatus.accepted);
      var sent = 0;
      final id = await repo.duplicate(
        _ws,
        _dir,
        await read(d.id),
        onSent: () => sent++,
      );
      final c = await read(id);
      expect(sent, 1);
      expect((c.number, c.dateMs), ('8/X/2026', day(2026, 12, 22)));
      expect((c.status, c.rev), (DocStatus.sent, 1));
      expect((c.sourceDocId, c.createdByUid), (null, 'dir'));
      expect((await audits(id)).single['action'], 'documentCreated');
    });

    test('duplicateForNextMonth : un mois plus tard, compteur du nouvel '
        'an', () async {
      final d = await make(
        _draft(
          number: '0150/DR-RTC-MALI/2026',
          dateMs: day(2026, 12, 15),
        ).copyWith(lines: [line(100, 10000, 'Diffusion décembre 2026')]),
      );
      final id = await repo.duplicateForNextMonth(_ws, _fin, d);
      final c = await read(id);
      expect(c.dateMs, day(2027, 1, 15));
      expect(c.number, '0001/DR-RTC-MALI/2027');
      expect(c.lines.single.designation, 'Diffusion janvier 2027');
      expect((await read(d.id)).rev, 1);
      expect((await audits(id)).single['action'], 'documentCreated');
    });

    test('numéro proposé déjà pris : NumberTaken, un autre passe', () async {
      await make(_draft(number: '0008/DR-RTC-MALI/2026'));
      final d = await make(_draft(number: '0007/DR-RTC-MALI/2026'));
      await expectLater(
        repo.duplicate(_ws, _fin, d),
        throwsA(isA<NumberTaken>()),
      );
      const free = '0020/DR-RTC-MALI/2026';
      final id = await repo.duplicate(_ws, _fin, d, number: free);
      expect((await read(id)).number, free);
    });
  });

  group('watch', () {
    test('doublon de deux appareils : les deux sont rendus et signalés '
        '(n° 1)', () async {
      await put(doc(id: 'a', number: '146/DR/2026'));
      await put(doc(id: 'b', number: '146/dr/2026 '));
      await put(doc(id: 'c', number: '147/DR/2026'));
      await put(doc(id: 'd', type: DocType.proforma, number: '146/DR/2026'));
      final l = await repo.watch(_ws).first;
      expect(l.value.map((d) => d.id), unorderedEquals(['a', 'b', 'c', 'd']));
      expect(duplicateIds(l.value), {'a', 'b'});
    });

    test('par date puis création, décroissantes, dans la limite', () async {
      DateTime at(int h) => DateTime.utc(2026, 12, 20, h);
      final d20 = day(2026, 12, 20);
      await put(doc(id: 'matin', dateMs: d20, createdAt: at(8)));
      await put(doc(id: 'vieux', dateMs: day(2026, 1, 1), createdAt: at(23)));
      await put(doc(id: 'soir', dateMs: d20, createdAt: at(18)));
      await put(doc(id: 'neuf', dateMs: day(2026, 12, 21), createdAt: at(1)));
      final all = await repo.watch(_ws).first;
      expect(all.value.map((d) => d.id), ['neuf', 'soir', 'matin', 'vieux']);
      final two = await repo.watch(_ws, limit: 2).first;
      expect(two.value.map((d) => d.id), ['neuf', 'soir']);
    });

    test('un document illisible est ignoré et compté', () async {
      await put(doc(id: 'a'));
      await db.doc('$_docs/z').set({...doc().toMap(), 'type': 'futur'});
      await db.doc('$_docs/y').set({...doc().toMap(), 'lines': 'x'});
      final l = await repo.watch(_ws).first;
      expect(l.value.single.id, 'a');
      expect(l.skipped, 2);
    });

    test('écriture de cet appareil en attente : signalée à part', () async {
      final scripted = ScriptedFirestore();
      final first = build(scripted).watch(_ws).first;
      scripted.emitQuery(_docs, {}, pending: true);
      final l = await first;
      expect((l.pending, l.fromCache), (true, false));
    });

    test('la provenance est rendue', () async {
      final scripted = ScriptedFirestore();
      final first = build(scripted).watch(_ws).first;
      scripted.emitQuery(_docs, {'a': doc().toMap()}, cache: true);
      expect((await first).fromCache, isTrue);
    });
  });

  group('documents d\'un tiers', () {
    Future<void> putFor(String? clientId, Document d) =>
        db.doc('$_docs/${d.id}').set({...d.toMap(), 'clientId': clientId});

    test('les siens seulement, du plus récent au plus ancien', () async {
      DateTime at(int h) => DateTime.utc(2026, 12, 20, h);
      final d20 = day(2026, 12, 20);
      await putFor('c1', doc(id: 'vieux', dateMs: day(2026, 1, 1)));
      await putFor('c1', doc(id: 'soir', dateMs: d20, createdAt: at(18)));
      await putFor('c1', doc(id: 'matin', dateMs: d20, createdAt: at(8)));
      await putFor(
        'c1',
        doc(id: 'devis', type: DocType.quote, dateMs: day(2026, 12, 21)),
      );
      await putFor('c2', doc(id: 'autre'));
      await putFor(null, doc(id: 'nom seul'));
      final l = await repo.readForClient(_ws, 'c1');
      expect(l.value.map((d) => d.id), ['devis', 'soir', 'matin', 'vieux']);
      expect((l.fromCache, l.skipped), (false, 0));
    });

    test('au-delà de la limite : les plus récents, pas les premiers '
        'identifiants', () async {
      for (var i = 1; i <= 4; i++) {
        // L'ordre des identifiants est l'inverse de celui des dates.
        await putFor('c1', doc(id: 'd${5 - i}', dateMs: day(2026, 12, i)));
      }
      final l = await repo.readForClient(_ws, 'c1', limit: 2);
      expect(l.value.map((d) => d.id), ['d1', 'd2']);
    });

    test('un document illisible est compté', () async {
      await putFor('c1', doc(id: 'a'));
      await db.doc('$_docs/z').set({
        ...doc().toMap(),
        'clientId': 'c1',
        'type': 'futur',
      });
      final l = await repo.readForClient(_ws, 'c1');
      expect((l.value.single.id, l.skipped), ('a', 1));
    });

    test(
      'une égalité sur clientId, rien d\'autre ; serveur puis cache',
      () async {
        final f = ScriptedFirestore()
          ..onGet = (path, source) => source == Source.server
              ? throw FirebaseException(
                  plugin: 'firestore',
                  code: 'unavailable',
                )
              : {'a': doc().toMap()};
        final l = await build(f).readForClient(_ws, 'c1');
        expect(f.filters, [('clientId', 'c1')]);
        expect((l.value.length, l.fromCache), (1, true));
      },
    );

    test('un refus ressort, sans se rabattre sur le cache', () async {
      final f = ScriptedFirestore()
        ..onGet = (_, _) => throw FirebaseException(
          plugin: 'firestore',
          code: 'permission-denied',
        );
      await expectLater(
        build(f).readForClient(_ws, 'c1'),
        throwsA(isA<FirebaseException>()),
      );
      expect(f.gets, hasLength(1));
    });
  });

  group('envoi', () {
    test('onSent suit la remise du lot, sans attendre le serveur', () async {
      final scripted = ScriptedFirestore()..getData = doc(id: 'd1').toMap();
      final pending = PendingWrites();
      final r = build(scripted, pending: pending, orgs: _Orgs(scripted, null));
      final withClient = _draft().copyWith(clientId: 'c1');
      final quote = doc(
        type: DocType.quote,
        sections: _draft(type: DocType.quote).sections,
      ).copyWith(clientId: 'c1');
      final d = doc(id: 'd1');
      var expected = 0;
      for (final (data, writes, step)
          in <(Document, int, Future<Object?> Function(void Function()))>[
            (d, 3, (s) => r.create(_ws, _fin, withClient, onSent: s)),
            (
              d,
              3,
              (s) => r.update(_ws, _fin, d, d.copyWith(title: 'T'), onSent: s),
            ),
            (
              quote,
              3,
              (s) =>
                  r.setStatus(_ws, _fin, quote, DocStatus.accepted, onSent: s),
            ),
            (d, 3, (s) => r.cancel(_ws, _fin, d, onSent: s)),
            (d, 3, (s) => r.duplicate(_ws, _fin, d, number: _other, onSent: s)),
            (
              quote,
              6,
              (s) => r.transform(
                _ws,
                _fin,
                quote,
                DocType.invoice,
                number: _other,
                onSent: s,
              ),
            ),
          ]) {
        scripted.getData = data.toMap();
        int? atSent;
        unawaited(step(() => atSent = scripted.commits.length));
        // Rien n'est annoncé dans le même élan : le lot n'existe pas encore.
        expect(atSent, isNull);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expected++;
        expect(atSent, expected);
        expect(scripted.commits.last, hasLength(writes));
        expect(pending.current, expected);
      }
    });

    test(
      'onCreated : l\'identifiant, avec onSent, une fois, après le lot',
      () async {
        final scripted = ScriptedFirestore()..getData = doc(id: 'd1').toMap();
        final r = build(scripted, orgs: _Orgs(scripted, null));
        final log = <String>[];
        final created = <String>[];
        final src = doc(id: 'd1');
        unawaited(
          r.create(
            _ws,
            _fin,
            _draft().copyWith(clientId: 'c1'),
            onSent: () => log.add('sent:${scripted.commits.length}'),
            onCreated: (id) {
              created.add(id);
              log.add('created:${scripted.commits.length}');
            },
          ),
        );
        unawaited(
          r.duplicate(_ws, _fin, src, number: _other, onCreated: created.add),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(log, [
          'created:1',
          'sent:1',
        ], reason: 'après le lot, avant onSent');
        expect(created, hasLength(2), reason: 'une fois chacun');
        expect(created.every((id) => id.isNotEmpty), isTrue);
      },
    );

    test('onCreated rend l\'identifiant que renvoie la création', () async {
      final seen = <String>[];
      final id = await repo.create(
        _ws,
        _dir,
        _draft(client: 'Nouveau'),
        onCreated: seen.add,
      );
      expect(seen, [id]);
      final copy = await repo.duplicate(
        _ws,
        _dir,
        (await repo.watch(_ws).first).value.single,
        number: _other,
        onCreated: seen.add,
      );
      expect(seen, [id, copy]);
    });

    test('onCreated : jamais appelé sur un refus', () async {
      await make(_draft());
      var created = 0;
      await expectLater(
        repo.create(
          _ws,
          _dir,
          _draft(client: 'Nouveau'),
          onCreated: (_) => created++,
        ),
        throwsA(isA<NumberTaken>()),
      );
      await expectLater(
        repo.create(
          _ws,
          _dir,
          _draft(number: ' ', client: 'Nouveau'),
          onCreated: (_) => created++,
        ),
        throwsA(isA<DocumentException>()),
      );
      expect(created, 0);
    });

    test('aucune lecture ne répond : le lot part quand même', () async {
      final scripted = ScriptedFirestore()..getHangs = true;
      final r = build(scripted, dir: _StuckDirectory(scripted));
      var sent = 0;
      unawaited(r.create(_ws, _fin, _draft(), onSent: () => sent++));
      unawaited(r.cancel(_ws, _fin, doc(), onSent: () => sent++));
      await pumpEventQueue();
      expect((sent, scripted.commits.length), (0, 0));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(sent, 1, reason: 'annulation : 500 ms de cache au plus');
      await Future<void>.delayed(const Duration(milliseconds: 4300));
      expect((sent, scripted.commits.length), (2, 2));
    });

    test('numéro : serveur muet pendant 1 s, puis le cache', () async {
      final scripted = ScriptedFirestore()
        ..hangingSources.add(Source.server)
        ..queryDocs = {'a': doc(number: '146').toMap()};
      final r = build(scripted);
      final watch = Stopwatch()..start();
      expect(await r.isNumberTaken(_ws, DocType.invoice, '146'), isTrue);
      expect(watch.elapsedMilliseconds, inInclusiveRange(900, 1600));
      expect(scripted.gets.map((g) => g.$2), [Source.server, Source.cache]);
      expect(
        await r.isNumberTaken(_ws, DocType.invoice, '146', exceptId: 'a'),
        isFalse,
      );
      expect(
        await r.suggestNumber(_ws, DocType.invoice, day(2026, 1, 1)),
        '0147/DR-RTC-MALI/2026',
      );
    });

    test('numéro : le serveur ne cherche que le numéro exact', () async {
      final scripted = ScriptedFirestore()
        ..queryDocs = {'a': doc(number: '146/DR/2026').toMap()}
        ..cacheDocs = {};
      final r = build(scripted);
      Future<bool> taken({String? but}) =>
          r.isNumberTaken(_ws, DocType.invoice, ' 146/DR/2026 ', exceptId: but);
      expect(await taken(), isTrue, reason: 'inconnu du cache');
      expect(scripted.gets.single.$2, Source.server);
      expect(scripted.filters, [
        ('type', 'invoice'),
        ('number', '146/DR/2026'),
      ]);
      expect(await taken(but: 'a'), isFalse);
    });

    test('numéro : une variante est trouvée dans le cache', () async {
      final scripted = ScriptedFirestore()
        ..cacheDocs = {'a': doc(number: '146/dr/2026').toMap()};
      final r = build(scripted);
      Future<bool> taken({String? but}) =>
          r.isNumberTaken(_ws, DocType.invoice, ' 146/DR/2026 ', exceptId: but);
      expect(await taken(), isTrue);
      expect(scripted.gets.map((g) => g.$2), [Source.server, Source.cache]);
      expect(await taken(but: 'a'), isFalse);
    });

    test('documents illisibles faute de réseau et de cache : null, pas le '
        'départ', () async {
      final scripted = ScriptedFirestore()..getHangs = true;
      final fake = FakeFirebaseFirestore();
      final seeded = DirectoryRepository(fake);
      await seeded.setSeed(_ws, DocType.invoice, '145', _dir);
      final r = build(scripted, dir: seeded);
      expect(
        await r.suggestNumber(_ws, DocType.invoice, day(2026, 1, 1)),
        isNull,
      );
    });

    group('refus du serveur', () {
      late GatedFirestore gated;
      late DocumentRepository r;
      setUp(() {
        gated = GatedFirestore()..gate = Completer<void>();
        r = build(gated);
      });

      test('création absente du serveur : l\'erreur ressort', () async {
        var sent = 0;
        final f = r.create(_ws, _fin, _draft(), onSent: () => sent++);
        final check = expectLater(f, throwsA(isA<FirebaseException>()));
        await pumpEventQueue();
        expect(sent, 1);
        gated.gate!.completeError(
          FirebaseException(plugin: 'f', code: 'permission-denied'),
        );
        await check;
        expect((await gated.collection(_docs).get()).size, 0);
      });

      test('issue inconnue : création non confirmée', () async {
        final check = expectLater(
          r.create(_ws, _fin, _draft()),
          throwsA(isA<OperationUnconfirmedException>()),
        );
        await pumpEventQueue();
        gated.gate!.completeError(
          FirebaseException(plugin: 'f', code: 'unavailable'),
        );
        await check;
      });
    });
  });

  test('CashServices donne les dépôts des documents', () async {
    final cash = CashServices.fromFirestore(db);
    await cash.directory.setSeed(_ws, DocType.invoice, '1/X/2026', _dir);
    expect(
      await cash.documents.suggestNumber(
        _ws,
        DocType.invoice,
        day(2026, 12, 22),
      ),
      '0002/DR-RTC-MALI/2026',
    );
  });

  // Les lots exacts, rejoués sur les vraies règles par documents.test.js.
  test('lots conformes à test/rules/document_batches.json', () async {
    final recording = RecordingFirestore();
    db = recording;
    repo = build(db, orgs: _Orgs(db, _org('Awa')));
    now = DateTime.utc(2026, 12, 22, 12);
    final me = _m('fin', Role.chargeFinances, name: 'Nom');
    final q = await read(
      await repo.create(
        _ws,
        me,
        _draft(
          type: DocType.quote,
          number: '1/Q/2026',
        ).copyWith(validUntilMs: day(2027, 1, 15)),
      ),
    );
    await repo.update(
      _ws,
      me,
      q,
      q.copyWith(subject: 'Studio', number: '2/Q/2026'),
    );
    final id = await repo.transform(
      _ws,
      me,
      await read(q.id),
      DocType.invoice,
      number: _other,
    );
    final second = await repo.create(
      _ws,
      me,
      _draft(type: DocType.quote, number: '3/Q/2026'),
    );
    await repo.setStatus(_ws, me, await read(second), DocStatus.accepted);
    final copy = await repo.duplicateForNextMonth(_ws, me, await read(id));
    await repo.cancel(_ws, me, await read(copy));

    // Identifiants tirés au hasard : renommés dans l'ordre d'apparition.
    var text = recording
        .batchesJson()
        .replaceAll('workspaces/$_ws/', 'workspaces/wsA/')
        .replaceAll('"ws":"$_ws"', '"ws":"wsA"');
    final names = <String, String>{q.clientId!: 'client1'};
    final seen = <String, int>{};
    for (final m in RegExp(
      '"workspaces/wsA/(documents|audit)/([^"]+)"',
    ).allMatches(text)) {
      final kind = m.group(1)!;
      names.putIfAbsent(m.group(2)!, () {
        seen[kind] = (seen[kind] ?? 0) + 1;
        return '$kind${seen[kind]}';
      });
    }
    names.forEach((from, to) => text = text.replaceAll(from, to));
    expect(
      jsonDecode(text),
      jsonDecode(File('test/rules/document_batches.json').readAsStringSync()),
      reason: text,
    );
  });

  group('ce que le serveur sait d\'une écriture', () {
    final sent = doc(id: 'd', number: '1/DR/2026').copyWith(lastAuditId: 'a1');
    for (final (code, state) in [
      ('permission-denied', DocServerState.unprovable),
      ('unavailable', DocServerState.unreadable),
    ]) {
      test(
        switch (state) {
          DocServerState.unprovable =>
            'lecture refusée par le serveur : l\'écriture est invérifiable',
          _ => 'serveur injoignable : pas de réponse',
        },
        () async {
          final db = ScriptedFirestore()
            ..getError = FirebaseException(plugin: 'firestore', code: code);
          for (final action in [
            DocumentOutboxEntry.create,
            DocumentOutboxEntry.update,
          ]) {
            final entry = DocumentOutboxEntry(
              workspaceId: _ws,
              docId: 'd',
              byUid: 'fin',
              byName: 'Awa',
              action: action,
              snapshot: sent.toMap(),
              label: 'Facture 1/DR/2026',
              firedAtMs: _noon.millisecondsSinceEpoch,
            );
            final repo = DocumentRepository(
              db,
              AuditLog(db),
              DirectoryRepository(db),
            );
            expect(await repo.serverState(_ws, entry), state, reason: action);
          }
          expect(db.gets, everyElement(('$_docs/d', Source.server)));
        },
      );
    }
  });
}
