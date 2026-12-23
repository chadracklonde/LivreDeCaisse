import 'dart:io';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/cash_services.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/role.dart';

const _ws = 'w1';
const _book = 'workspaces/$_ws/books/b1';

Member _m(
  String uid,
  Role role, {
  MemberStatus status = MemberStatus.active,
  DateTime? from,
  DateTime? until,
}) => Member(
  uid: uid,
  displayName: 'Nom $uid',
  email: '$uid@radio.cd',
  role: role,
  status: status,
  interimFrom: from,
  interimUntil: until,
  bookIds: const ['b1'],
);

/// Listes de clés telles qu'écrites dans `firestore.rules`.
final String _rules = File('firestore.rules')
    .readAsLinesSync()
    .where((line) => !line.trimLeft().startsWith('//'))
    .join('\n');

Set<String> _strings(String source) => {
  for (final m in RegExp("'([^']*)'").allMatches(source)) m.group(1)!,
};

String _body(String function) => RegExp(
  'function $function\\([^)]*\\) \\{(.*?)\\n    \\}',
  dotAll: true,
).firstMatch(_rules)!.group(1)!;

/// Liste d'un `affectedKeys().hasOnly([...])` de la fonction [function].
Set<String> _hasOnly(String function) => _strings(
  RegExp(r'affectedKeys\(\)\s*\.hasOnly\(\[([^\]]*)\]')
      .firstMatch(_body(function))!
      .group(1)!,
);

/// Équivalent de `diff(old).affectedKeys()` des règles.
Set<String> _affected(Map<String, dynamic> old, Map<String, dynamic> now) => {
  for (final k in {...old.keys, ...now.keys})
    if (old.containsKey(k) != now.containsKey(k) || old[k] != now[k]) k,
};

Operation _with(
  Operation o, {
  OpKind? kind,
  String? title,
  Currency? currency,
  int? amountCents,
  int? rateX100,
  DateTime? date,
  String? categoryId,
  String? note,
  OpStatus? status,
  String? id,
  String? createdByName,
  bool? hasAttachment,
  String? transferId,
  Currency? toCurrency,
  int? toAmountCents,
}) => Operation(
  id: id ?? o.id,
  bookId: o.bookId,
  kind: kind ?? o.kind,
  title: title ?? o.title,
  currency: currency ?? o.currency,
  amountCents: amountCents ?? o.amountCents,
  rateX100: rateX100 ?? o.rateX100,
  date: date ?? o.date,
  categoryId: categoryId ?? o.categoryId,
  note: note ?? o.note,
  status: status ?? o.status,
  createdByUid: o.createdByUid,
  createdByName: createdByName ?? o.createdByName,
  createdAt: o.createdAt,
  createdAsInterim: o.createdAsInterim,
  updatedAt: o.updatedAt,
  lastAuditId: o.lastAuditId,
  hasAttachment: hasAttachment ?? o.hasAttachment,
  rev: o.rev,
  transferId: transferId ?? o.transferId,
  toCurrency: toCurrency ?? o.toCurrency,
  toAmountCents: toAmountCents ?? o.toAmountCents,
);

Matcher get _refused => throwsA(
  isA<OperationException>().having((e) => e.messageFr, 'messageFr', isNotEmpty),
);

void main() {
  late FakeFirebaseFirestore db;
  late OperationRepository repo;
  final dir = _m('dir', Role.directeur);
  final fin = _m('fin', Role.chargeFinances);
  final cai = _m('cai', Role.caissier);

  Future<Map<String, dynamic>> doc(String path) async =>
      (await db.doc(path).get()).data()!;
  Future<Map<String, dynamic>> rawOp(String id) => doc('$_book/operations/$id');
  Future<Operation> op(String id) async =>
      Operation.fromMap('b1', id, Map<String, Object?>.from(await rawOp(id)));
  Future<List<int>> balances() async {
    final b = await doc(_book);
    return [b['balanceUsdCents'] as int, b['balanceCdfCents'] as int];
  }

  Future<int> count(String path) async =>
      (await db.collection(path).get()).docs.length;
  Future<List<Map<String, dynamic>>> audits() async => [
    for (final d in (await db.collection('workspaces/$_ws/audit').get()).docs)
      {'id': d.id, ...d.data()},
  ];

  Future<String> record({
    Member? by,
    OpKind kind = OpKind.entree,
    String title = 'Vente',
    Currency currency = Currency.usd,
    int amountCents = 500,
    int rateX100 = 284550,
    DateTime? date,
    String categoryId = 'ventesRecettes',
    String note = '',
    Uint8List? photo,
  }) => repo.record(
    _ws,
    by ?? cai,
    bookId: 'b1',
    bookName: 'Caisse',
    kind: kind,
    title: title,
    currency: currency,
    amountCents: amountCents,
    rateX100: rateX100,
    date: date ?? DateTime(2026, 12, 21, 15, 30),
    categoryId: categoryId,
    note: note,
    photo: photo,
  );

  /// Rien n'a bougé : ni livre, ni audit, ni opération, ni photo de plus.
  Future<void> expectUntouched(
    Future<void> Function() action, {
    int operations = 0,
  }) async {
    final book = await doc(_book);
    final auditCount = (await audits()).length;
    final photos = await count('$_book/attachments');
    await expectLater(action(), _refused);
    expect(await doc(_book), book);
    expect((await audits()).length, auditCount);
    expect(await count('$_book/operations'), operations);
    expect(await count('$_book/attachments'), photos);
  }

  setUp(() async {
    db = FakeFirebaseFirestore();
    repo = OperationRepository(db, AuditLog(db));
    await db.doc(_book).set({
      'name': 'Caisse',
      'type': 'caisseEspeces',
      'color': 1,
      'archived': false,
      'openingUsdCents': 1000,
      'openingCdfCents': 0,
      'balanceUsdCents': 1000,
      'balanceCdfCents': 0,
      'createdAt': 1700000000000,
      'lastAuditId': 'a0',
    });
  });

  group('record', () {
    test('écrit l\'opération et le solde, sans audit', () async {
      final before = await doc(_book);
      final id = await record(title: '  Vente  ', note: 'n');
      final o = await rawOp(id);
      expect(o.keys.toSet(), _strings(_body('opKeys')));
      expect(o.keys.toSet(), (await op(id)).toMap().keys.toSet());
      expect(o['kind'], 'in');
      expect(o['title'], 'Vente');
      expect(o['currency'], 'USD');
      expect(o['amountCents'], 500);
      expect(o['rateX100'], 284550);
      expect(o['categoryId'], 'ventesRecettes');
      expect(o['note'], 'n');
      expect(o['status'], 'active');
      expect(o['rev'], 1);
      expect(o['createdByUid'], 'cai');
      expect(o['createdByName'], 'Nom cai');
      expect(o['createdAsInterim'], false);
      expect(o['createdAt'], isA<int>());
      expect(o['updatedAt'], isNull);
      expect(o['lastAuditId'], isNull);
      expect(o['hasAttachment'], false);
      expect(o['date'], DateTime.utc(2026, 12, 21).millisecondsSinceEpoch);

      final after = await doc(_book);
      expect(_affected(before, after), {'balanceUsdCents', 'lastOpId'});
      expect(after['lastOpId'], id);
      expect(await balances(), [1500, 0]);
      expect(await audits(), isEmpty);
      expect(await count('$_book/attachments'), 0);
    });

    test('une sortie CDF laisse le solde USD intact', () async {
      final before = await doc(_book);
      await record(
        kind: OpKind.sortie,
        currency: Currency.cdf,
        amountCents: 300,
      );
      expect(await balances(), [1000, -300]);
      expect(_affected(before, await doc(_book)), {
        'balanceCdfCents',
        'lastOpId',
      });
    });

    test('deux saisies s\'additionnent', () async {
      await record();
      final id = await record(amountCents: 200);
      expect(await balances(), [1700, 0]);
      expect((await doc(_book))['lastOpId'], id);
      expect(await count('$_book/operations'), 2);
    });

    test('deux saisies lancées ensemble s\'additionnent', () async {
      await Future.wait([
        record(),
        record(kind: OpKind.sortie, amountCents: 200),
      ]);
      expect(await balances(), [1300, 0]);
    });

    test('un intérimaire en période est marqué createdAsInterim', () async {
      final now = DateTime.now().toUtc();
      final interim = _m(
        'int',
        Role.caissierInterim,
        from: now.subtract(const Duration(hours: 1)),
        until: now.add(const Duration(hours: 1)),
      );
      final id = await record(by: interim);
      expect((await rawOp(id))['createdAsInterim'], true);
    });

    test('avec photo : pièce jointe et hasAttachment', () async {
      final bytes = Uint8List(maxPhotoBytes)..fillRange(0, 9, 7);
      final id = await record(photo: bytes);
      expect((await rawOp(id))['hasAttachment'], true);
      final a = await doc('$_book/attachments/$id');
      expect(a.keys.toSet(), {'bytes', 'contentType'});
      expect(a['contentType'], 'image/jpeg');
      expect((a['bytes'] as Blob).bytes, bytes);
    });

    test('les valeurs limites passent', () async {
      await record(amountCents: 1, rateX100: 1, title: 'x' * 120);
      await record(
        amountCents: maxAmountCents,
        rateX100: maxRateX100,
        note: 'n' * 500,
      );
      expect(await balances(), [1001 + maxAmountCents, 0]);
    });

    final invalid = <String, Future<void> Function()>{
      'montant 0': () => record(amountCents: 0),
      'montant négatif': () => record(amountCents: -5),
      'montant trop grand': () => record(amountCents: maxAmountCents + 1),
      'taux 0': () => record(rateX100: 0),
      'taux négatif': () => record(rateX100: -1),
      'taux trop grand': () => record(rateX100: maxRateX100 + 1),
      'titre vide': () => record(title: ''),
      'titre blanc': () => record(title: '   '),
      'titre trop long': () => record(title: 'x' * 121),
      'note trop longue': () => record(note: 'x' * 501),
      'catégorie inconnue': () => record(categoryId: 'inconnue'),
      'date avant 1970': () => record(date: DateTime(1969, 12, 31)),
      'date après 2099': () => record(date: DateTime(2100, 1, 1)),
      'photo trop lourde': () => record(photo: Uint8List(maxPhotoBytes + 1)),
      'photo vide': () => record(photo: Uint8List(0)),
      'membre révoqué': () =>
          record(by: _m('rev', Role.caissier, status: MemberStatus.revoked)),
      'intérimaire hors période': () => record(
        by: _m(
          'int',
          Role.caissierInterim,
          from: DateTime.utc(2020),
          until: DateTime.utc(2021),
        ),
      ),
    };
    invalid.forEach((name, action) {
      test('refus sans écriture : $name', () => expectUntouched(action));
    });

    test('taux absent : le message le dit', () async {
      await expectLater(
        record(rateX100: 0),
        throwsA(
          isA<OperationException>().having(
            (e) => e.messageFr,
            'messageFr',
            contains('Aucun taux'),
          ),
        ),
      );
    });
  });

  group('edit', () {
    test('500 → 800 USD : +300, rev 2, audit lié', () async {
      final id = await record();
      final before = await op(id);
      final rawBefore = await rawOp(id);
      final bookBefore = await doc(_book);
      await repo.edit(
        _ws,
        fin,
        before: before,
        after: _with(before, amountCents: 800),
      );
      final o = await rawOp(id);
      expect(await balances(), [1800, 0]);
      expect(o['rev'], 2);
      expect(o['updatedAt'], isA<int>());
      expect(_affected(rawBefore, o), {
        'amountCents',
        'rev',
        'updatedAt',
        'lastAuditId',
      });
      final bookAfter = await doc(_book);
      expect(_affected(bookBefore, bookAfter), {'balanceUsdCents'});
      expect(bookAfter['lastOpId'], id);

      final a = (await audits()).single;
      expect(a['id'], o['lastAuditId']);
      expect(a.keys.toSet()..remove('id'), _strings(_body('auditKeys')));
      expect(a['action'], 'operationEdited');
      expect(a['bookId'], 'b1');
      expect(a['targetId'], id);
      expect(a['uid'], 'fin');
      expect(a['role'], 'chargeFinances');
      expect(a['asInterim'], false);
      expect(a['detail'], contains('montant'));
    });

    test('détail : ancien → nouveau pour titre, montant et date', () async {
      final id = await record(date: DateTime(2026, 12, 1));
      final o = await op(id);
      await repo.edit(
        _ws,
        fin,
        before: o,
        after: _with(
          o,
          title: 'Don',
          amountCents: 800,
          date: DateTime(2026, 11, 30),
        ),
      );
      expect(
        (await audits()).single['detail'],
        'Opération modifiée (montant : 5,00 \$ → 8,00 \$, '
        'titre : « Vente » → « Don », date : 01/12/2026 → 30/11/2026)',
      );
      final v2 = await op(id);
      await repo.edit(
        _ws,
        fin,
        before: v2,
        after: _with(v2, note: 'x'),
      );
      expect(
        (await audits()).map((a) => a['detail']),
        contains('Opération modifiée : « Don » (note)'),
      );
    });

    test('détail le plus long : jamais tronqué', () async {
      for (final title in ['T' * 120, '😀' * 60]) {
        final id = await record(title: title, amountCents: maxAmountCents);
        final o = await op(id);
        for (final after in [title, 'U' * 120]) {
          final now = await op(id);
          await repo.edit(
            _ws,
            fin,
            before: now,
            after: _with(
              now,
              title: after,
              kind: now.kind == OpKind.entree ? OpKind.sortie : OpKind.entree,
              currency: Currency.cdf,
              amountCents: maxAmountCents - now.rev,
              rateX100: o.rateX100 + now.rev,
              date: DateTime(2026, 11, now.rev),
              categoryId: now.rev == 1 ? 'autre' : 'fournitures',
              note: 'note ${now.rev}',
            ),
            newPhoto: Uint8List.fromList([1]),
          );
        }
      }
      for (final a in await audits()) {
        final detail = a['detail'] as String;
        expect(detail.length, lessThan(AuditLog.maxDetailLength));
        expect(detail, endsWith('photo)'));
      }
    });

    test('deux modifications : deux audits distincts', () async {
      final id = await record();
      final v1 = await op(id);
      await repo.edit(_ws, dir, before: v1, after: _with(v1, amountCents: 800));
      final v2 = await op(id);
      await repo.edit(_ws, dir, before: v2, after: _with(v2, amountCents: 100));
      final v3 = await op(id);
      expect(v3.rev, 3);
      expect(v3.lastAuditId, isNot(v2.lastAuditId));
      expect(await balances(), [1100, 0]);
      expect(await audits(), hasLength(2));
    });

    test('USD → CDF corrige les deux soldes', () async {
      final id = await record();
      final o = await op(id);
      await repo.edit(
        _ws,
        fin,
        before: o,
        after: _with(o, currency: Currency.cdf, amountCents: 900),
      );
      expect(await balances(), [1000, 900]);
    });

    test('entrée → sortie compte double', () async {
      final id = await record();
      final o = await op(id);
      await repo.edit(
        _ws,
        fin,
        before: o,
        after: _with(o, kind: OpKind.sortie),
      );
      expect(await balances(), [500, 0]);
    });

    test('titre seul : solde inchangé et entier, lastOpId écrit', () async {
      final id = await record();
      await record(amountCents: 1);
      final bookBefore = await doc(_book);
      final o = await op(id);
      await repo.edit(
        _ws,
        fin,
        before: o,
        after: _with(o, title: 'Autre'),
      );
      final bookAfter = await doc(_book);
      expect(_affected(bookBefore, bookAfter), {'lastOpId'});
      expect(bookAfter['lastOpId'], id);
      expect(bookAfter['balanceUsdCents'], isA<int>());
      expect(bookAfter['balanceCdfCents'], isA<int>());
      expect((await rawOp(id))['title'], 'Autre');
    });

    test('toutes les clés modifiables, jamais celles de la saisie', () async {
      final id = await record();
      final raw = await rawOp(id);
      final o = await op(id);
      await repo.edit(
        _ws,
        fin,
        before: o,
        after: _with(
          o,
          kind: OpKind.sortie,
          title: 'T' * 120,
          currency: Currency.cdf,
          amountCents: maxAmountCents,
          rateX100: 300000,
          date: DateTime(2026, 11, 30, 23, 59),
          categoryId: 'autre',
          note: 'note',
          createdByName: 'Usurpé',
        ),
        newPhoto: Uint8List.fromList([1, 2]),
      );
      final now = await rawOp(id);
      final protected = _strings(
        RegExp(r'hasAny\(\s*\[([^\]]*)\]')
            .firstMatch(_body('isOperationEdit'))!
            .group(1)!,
      );
      expect(
        _affected(raw, now),
        _strings(_body('opKeys')).difference({...protected, 'status'}),
      );
      expect(now['date'], DateTime.utc(2026, 11, 30).millisecondsSinceEpoch);
      expect(now['createdByName'], 'Nom cai');
      final detail = (await audits()).single['detail'] as String;
      expect(detail.length, lessThan(AuditLog.maxDetailLength));
    });

    test('une date non modifiée reste le même jour', () async {
      final id = await record(date: DateTime(2026, 12, 1, 0, 30));
      final ms = DateTime.utc(2026, 12, 1).millisecondsSinceEpoch;
      expect((await rawOp(id))['date'], ms);
      final o = await op(id);
      await repo.edit(
        _ws,
        fin,
        before: o,
        after: _with(o, title: 'Autre'),
      );
      expect((await rawOp(id))['date'], ms);
    });

    test('nouvelle photo : ajoutée puis remplacée', () async {
      final id = await record();
      var o = await op(id);
      await repo.edit(
        _ws,
        fin,
        before: o,
        after: o,
        newPhoto: Uint8List.fromList([1, 2]),
      );
      expect((await rawOp(id))['hasAttachment'], true);
      o = await op(id);
      await repo.edit(
        _ws,
        fin,
        before: o,
        after: _with(o, hasAttachment: false),
        newPhoto: Uint8List.fromList([3]),
      );
      expect((await rawOp(id))['hasAttachment'], true);
      expect(await repo.loadPhoto(_ws, 'b1', id), [3]);
      expect(await balances(), [1500, 0]);
      expect(await audits(), hasLength(2));
    });

    test('hasAttachment ne suit que la photo réellement stockée', () async {
      final id = await record();
      final o = await op(id);
      await repo.edit(
        _ws,
        fin,
        before: o,
        after: _with(o, title: 'Autre', hasAttachment: true),
      );
      expect((await rawOp(id))['hasAttachment'], false);
    });

    test('sans aucun changement : rien n\'est écrit', () async {
      final id = await record();
      final raw = await rawOp(id);
      final o = await op(id);
      await repo.edit(_ws, fin, before: o, after: o);
      expect(await rawOp(id), raw);
      expect(await audits(), isEmpty);
    });

    test('refusé au caissier, rien d\'écrit', () async {
      final o = await op(await record());
      await expectUntouched(
        () => repo.edit(_ws, cai, before: o, after: _with(o, amountCents: 800)),
        operations: 1,
      );
    });

    test('valeurs invalides refusées, rien d\'écrit', () async {
      final o = await op(await record());
      for (final after in [
        _with(o, amountCents: 0),
        _with(o, amountCents: maxAmountCents + 1),
        _with(o, rateX100: 0),
        _with(o, title: ' '),
        _with(o, note: 'x' * 501),
        _with(o, categoryId: 'inconnue'),
        _with(o, date: DateTime(2100)),
        _with(o, status: OpStatus.deleted),
        _with(o, id: 'autre'),
      ]) {
        await expectUntouched(
          () => repo.edit(_ws, fin, before: o, after: after),
          operations: 1,
        );
      }
      await expectUntouched(
        () => repo.edit(
          _ws,
          fin,
          before: o,
          after: o,
          newPhoto: Uint8List(maxPhotoBytes + 1),
        ),
        operations: 1,
      );
    });

    test('refusé sur une version périmée ou une opération supprimée', () async {
      final id = await record();
      final v1 = await op(id);
      await repo.edit(_ws, fin, before: v1, after: _with(v1, amountCents: 800));
      await expectUntouched(
        () =>
            repo.edit(_ws, dir, before: v1, after: _with(v1, amountCents: 600)),
        operations: 1,
      );
      final v2 = await op(id);
      await repo.delete(_ws, fin, v2);
      // Objet encore marqué actif, puis objet relu comme supprimé.
      for (final stale in [v2, await op(id)]) {
        await expectUntouched(
          () => repo.edit(
            _ws,
            fin,
            before: stale,
            after: _with(stale, title: 'Autre'),
          ),
          operations: 1,
        );
      }
      expect(await balances(), [1000, 0]);
    });
  });

  group('delete', () {
    test('restitue le solde, ne change que les quatre clés', () async {
      final id = await record(photo: Uint8List.fromList([1]));
      final raw = await rawOp(id);
      final bookBefore = await doc(_book);
      await repo.delete(_ws, fin, await op(id));
      final o = await rawOp(id);
      final four = _hasOnly('isOperationEdit');
      expect(four, {'status', 'updatedAt', 'lastAuditId', 'rev'});
      expect(_affected(raw, o), four);
      expect(o['status'], 'deleted');
      expect(o['rev'], 2);
      expect(await balances(), [1000, 0]);
      final bookAfter = await doc(_book);
      expect(_affected(bookBefore, bookAfter), {'balanceUsdCents'});
      expect(bookAfter['balanceCdfCents'], isA<int>());
      expect(bookAfter['lastOpId'], id);
      final a = (await audits()).single;
      expect(a['id'], o['lastAuditId']);
      expect(a.keys.toSet()..remove('id'), _strings(_body('auditKeys')));
      expect(a['action'], 'operationDeleted');
      expect(a['bookId'], 'b1');
      expect(a['targetId'], id);
      expect(await count('$_book/attachments'), 1);
    });

    test('une sortie CDF supprimée rend le solde CDF', () async {
      final id = await record(kind: OpKind.sortie, currency: Currency.cdf);
      await record();
      await repo.delete(_ws, dir, await op(id));
      expect(await balances(), [1500, 0]);
      expect((await doc(_book))['lastOpId'], id);
    });

    test('supprimer deux fois ne restitue qu\'une fois', () async {
      final id = await record();
      final o = await op(id);
      await repo.delete(_ws, fin, o);
      await expectUntouched(() => repo.delete(_ws, fin, o), operations: 1);
      final gone = await op(id);
      await expectUntouched(() => repo.delete(_ws, fin, gone), operations: 1);
      expect(await balances(), [1000, 0]);
      expect((await rawOp(id))['rev'], 2);
    });

    test('refusé au caissier, périmé ou introuvable', () async {
      final id = await record();
      final o = await op(id);
      await expectUntouched(() => repo.delete(_ws, cai, o), operations: 1);
      await expectUntouched(
        () => repo.delete(_ws, fin, _with(o, id: 'absent')),
        operations: 1,
      );
      await repo.edit(_ws, fin, before: o, after: _with(o, amountCents: 800));
      await expectUntouched(() => repo.delete(_ws, fin, o), operations: 1);
    });
  });

  group('change et lien de transfert', () {
    /// Change de 10,00 $ contre 28 000,00 FC, déjà compté dans le livre.
    Future<Operation> seedChange() async {
      final o = _with(
        await op(await record()),
        id: 'x',
        kind: OpKind.change,
        title: 'Change USD → CDF',
        amountCents: 1000,
        toCurrency: Currency.cdf,
        toAmountCents: 2800000,
      );
      await db.doc('$_book/operations/x').set(o.toMap());
      await db.doc(_book).update({
        'balanceUsdCents': 500,
        'balanceCdfCents': 2800000,
      });
      return o;
    }

    test('supprimer un change rend les deux montants', () async {
      await repo.delete(_ws, fin, await seedChange());
      expect(await balances(), [1500, 0]);
      expect((await rawOp('x'))['status'], 'deleted');
      expect(
        (await audits()).single['detail'],
        'Opération supprimée : « Change USD → CDF » (change, '
        '${formatMoney(1000, Currency.usd)} → '
        '${formatMoney(2800000, Currency.cdf)})',
      );
    });

    test(
      'un change ne se modifie pas, une entrée n\'en devient pas un',
      () async {
        final x = await seedChange();
        await expectUntouched(
          () => repo.edit(
            _ws,
            dir,
            before: x,
            after: _with(x, title: 'Autre'),
          ),
          operations: 2,
        );
        final o = await op(await record());
        await expectUntouched(
          () => repo.edit(
            _ws,
            dir,
            before: o,
            after: _with(
              o,
              kind: OpKind.change,
              toCurrency: Currency.cdf,
              toAmountCents: 1,
            ),
          ),
          operations: 3,
        );
      },
    );

    test('record ne crée pas un change', () async {
      await expectUntouched(() => record(kind: OpKind.change));
    });

    test('une opération liée ne se modifie ni ne se supprime', () async {
      final id = await record();
      await db.doc('$_book/operations/$id').update({'transferId': 't1'});
      final o = await op(id);
      expect(o.transferId, 't1');
      await expectUntouched(() => repo.delete(_ws, dir, o), operations: 1);
      await expectUntouched(
        () => repo.edit(
          _ws,
          dir,
          before: o,
          after: _with(o, title: 'Autre'),
        ),
        operations: 1,
      );
    });

    test('une opération liée à une facture non plus', () async {
      final id = await record();
      await db.doc('$_book/operations/$id').update({'paymentId': 'p1'});
      final o = await op(id);
      final linked = throwsA(
        isA<OperationException>().having(
          (e) => e.messageFr,
          'messageFr',
          'Cette opération est liée à une facture : annulez le paiement '
              'depuis la facture.',
        ),
      );
      await expectLater(repo.delete(_ws, dir, o), linked);
      await expectLater(
        repo.edit(
          _ws,
          dir,
          before: o,
          after: _with(o, title: 'Autre'),
        ),
        linked,
      );
      expect((await rawOp(id))['status'], 'active');
      expect(await audits(), isEmpty);
    });
  });

  group('watchMonth', () {
    test('le mois demandé, du plus récent au plus ancien, supprimées '
        'comprises', () async {
      await record(title: 'nov', date: DateTime(2026, 11, 30, 23, 59));
      await record(title: 'd1', date: DateTime(2026, 12, 1));
      final gone = await record(title: 'd15', date: DateTime(2026, 12, 15));
      await record(title: 'd31', date: DateTime(2026, 12, 31, 23, 59));
      await record(title: 'jan', date: DateTime(2027, 1, 1));
      await repo.delete(_ws, fin, await op(gone));
      final list = await repo.watchMonth(_ws, 'b1', 2026, 12).first;
      expect(list.map((o) => o.title), ['d31', 'd15', 'd1']);
      expect(list[1].status, OpStatus.deleted);
      expect(list.every((o) => o.bookId == 'b1'), true);
    });

    test(
      'un document illisible est ignoré, les autres gardent leur ordre',
      () async {
        await record(title: 'd1', date: DateTime(2026, 12, 1));
        final bad = await record(title: 'd2', date: DateTime(2026, 12, 2));
        await record(title: 'd3', date: DateTime(2026, 12, 3));
        await db.doc('$_book/operations/$bad').update({'kind': 'zzz'});
        final list = await repo.watchMonth(_ws, 'b1', 2026, 12).first;
        expect(list.map((o) => o.title), ['d3', 'd1']);
        final l = await repo.watchMonthLoaded(_ws, 'b1', 2026, 12).first;
        expect(l.value.map((o) => o.title), ['d3', 'd1']);
        expect(l.fromCache, false);
        expect(l.skipped, 1);
      },
    );

    test('un instant de 23 h 59 en fin de mois reste dans le mois', () async {
      final id = await record();
      final late = DateTime.utc(2026, 12, 31, 23, 59, 59, 999);
      await db.doc('$_book/operations/$id').update({
        'date': late.millisecondsSinceEpoch,
      });
      expect(await repo.watchMonth(_ws, 'b1', 2026, 12).first, hasLength(1));
      expect(await repo.watchMonth(_ws, 'b1', 2027, 1).first, isEmpty);
    });

    test('une saisie du 1er décembre reste au 1er décembre', () async {
      // Minuit et demi : la veille en UTC pour Kinshasa et Lubumbashi.
      await record(date: DateTime(2026, 12, 1, 0, 30));
      final list = await repo.watchMonth(_ws, 'b1', 2026, 12).first;
      expect(list.single.date, DateTime.utc(2026, 12, 1));
      expect(await repo.watchMonth(_ws, 'b1', 2026, 11).first, isEmpty);
    });

    test('le même jour, la dernière saisie vient en tête', () async {
      final ids = [await record(), await record(), await record()];
      for (final (i, id) in [ids[1], ids[2], ids[0]].indexed) {
        await db.doc('$_book/operations/$id').update({
          'createdAt': 1700000000000 + i,
        });
      }
      final list = await repo.watchMonth(_ws, 'b1', 2026, 12).first;
      expect(list.map((o) => o.id), [ids[0], ids[2], ids[1]]);
    });
  });

  test('loadPhoto rend les octets, ou null', () async {
    final id = await record(photo: Uint8List.fromList([1, 2, 3]));
    expect(await repo.loadPhoto(_ws, 'b1', id), [1, 2, 3]);
    expect(await repo.loadPhoto(_ws, 'b1', 'absent'), isNull);
  });

  test('maxPhotoBytes est la limite des règles', () {
    expect(
      _body('isPhotoWrite'),
      contains('d.bytes.size() <= $maxPhotoBytes\n'),
    );
  });

  test('CashServices.fromFirestore relie les quatre dépôts', () async {
    final cash = CashServices.fromFirestore(db);
    await cash.rates.setRate(_ws, dir, 284550);
    final rate = await cash.rates.watchCurrent(_ws).first;
    expect(rate!.rateX100, 284550);
    expect(await cash.books.watchBooks(_ws, dir).first, hasLength(1));
    expect(await cash.operations.watchMonth(_ws, 'b1', 2026, 12).first, []);
    expect(await cash.audit.watchRecent(_ws).first, hasLength(1));
  });
}
