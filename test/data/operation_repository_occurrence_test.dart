import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/data/audit_log.dart';
import 'package:livre_de_caisse/data/operation_repository.dart';
import 'package:livre_de_caisse/data/outbox.dart';
import 'package:livre_de_caisse/domain/book.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/money.dart';
import 'package:livre_de_caisse/domain/operation.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/receipt_screens.dart' show book, member, root, ws;
import '../helpers/recording_firestore.dart';
import '../helpers/scripted_firestore.dart' hide JsonMap;

const _id = 'rec_r1_0';
const _path = '$root/books/b1/operations/$_id';
const _waiting = "n'est pas encore confirmée par le serveur";
const _changed = 'a été modifiée entre-temps';

/// L'échéance validée par [by] : même identifiant et même révision partout.
Operation _op({
  String id = _id,
  required String by,
  int minute = 0,
  int cents = 12000,
  int rev = 1,
}) => Operation(
  id: id,
  bookId: 'b1',
  kind: OpKind.sortie,
  title: 'Loyer du studio',
  currency: Currency.usd,
  amountCents: cents,
  rateX100: 284550,
  date: DateTime.utc(2026, 12, 22),
  categoryId: 'loyerLocaux',
  note: 'Échéance du 30/09/2026',
  status: OpStatus.active,
  createdByUid: by,
  createdByName: 'Nom $by',
  createdAt: DateTime.utc(2026, 12, 22, 9, minute),
  createdAsInterim: false,
  updatedAt: null,
  lastAuditId: null,
  hasAttachment: false,
  rev: rev,
  transferId: null,
  toCurrency: null,
  toAmountCents: null,
);

Matcher _refusal(String part) => throwsA(
  isA<OperationException>().having((e) => e.messageFr, 'motif', contains(part)),
);

void main() {
  final me = member(Role.directeur);
  final target = book('b2', 'Studio');
  late SharedPreferences prefs;
  late RecordingFirestore db;
  late Operation mine, theirs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    db = RecordingFirestore();
    for (final Book b in [book('b1', 'Caisse'), target]) {
      await db.doc('$root/books/${b.id}').set(b.toCreateMap(lastAuditId: 'a0'));
    }
    mine = _op(by: me.uid);
    // Un collègue a validé la même échéance une minute avant.
    theirs = _op(by: 'collègue', minute: 1, cents: 15000);
  });

  OperationRepository repository(FirebaseFirestore base, [Outbox? box]) =>
      OperationRepository(base, AuditLog(base), outbox: box);

  final writes =
      <String, Future<void> Function(OperationRepository, Operation)>{
        'modifier': (r, op) => r.edit(
          ws,
          me,
          before: op,
          after: Operation.fromMap(op.bookId, op.id, {
            ...op.toMap(),
            'amountCents': 100,
          }),
        ),
        'supprimer': (r, op) => r.delete(ws, me, op),
        'déplacer': (r, op) => r.moveTo(ws, me, op, target: target),
      };

  OutboxEntry entry(Member by) => OutboxEntry(
    opId: _id,
    bookId: 'b1',
    bookName: 'Caisse',
    label: 'Sortie « Loyer du studio »',
    dateLabel: '22/12/2026',
    firedAtMs: mine.createdAt.millisecondsSinceEpoch,
    byUid: by.uid,
  );

  Future<void> expectTheirsIntact() async {
    expect((await db.doc(_path).get()).data(), theirs.toMap());
    expect(db.batches, isEmpty);
  }

  for (final MapEntry(key: name, value: write) in writes.entries) {
    group(name, () {
      test('création encore en file : refusé, même après un redémarrage, et '
          'l’échéance du collègue reste', () async {
        await db.doc(_path).set(theirs.toMap());
        final box = Outbox(prefs);
        await box.add(entry(me));
        for (final b in [box, Outbox(prefs)]) {
          await expectLater(write(repository(db, b), mine), _refusal(_waiting));
        }
        await expectTheirsIntact();
      });

      test('sans file, d’après l’écriture en attente du document : '
          'refusé', () async {
        final scripted = ScriptedFirestore()
          ..getData = mine.toMap()
          ..getPending = true;
        await expectLater(
          write(repository(scripted), mine),
          _refusal(_waiting),
        );
        expect(scripted.commits, isEmpty);
      });

      test('copie de l’appareil illisible : refusé', () async {
        final scripted = ScriptedFirestore()..getError = StateError('cache');
        await expectLater(
          write(repository(scripted), mine),
          _refusal("n'a pas pu être vérifiée"),
        );
        expect(scripted.commits, isEmpty);
      });

      test('écran ouvert avant le remplacement, même révision : '
          'refusé', () async {
        await db.doc(_path).set(theirs.toMap());
        await expectLater(write(repository(db), mine), _refusal(_changed));
        // Même personne, sur un autre appareil : l'heure les distingue.
        theirs = _op(by: me.uid, minute: 1);
        await db.doc(_path).set(theirs.toMap());
        await expectLater(write(repository(db), mine), _refusal(_changed));
        await expectTheirsIntact();
      });

      test('confirmée : permis, même si une autre personne attend encore sa '
          'réponse sur cet appareil', () async {
        await db.doc(_path).set(mine.toMap());
        final box = Outbox(prefs);
        await box.add(entry(member(Role.chargeFinances)));
        await write(repository(db, box), mine);
        final stored = (await db.doc(_path).get()).data()!;
        expect(stored['rev'], 2);
        expect(
          stored['status'],
          name == 'modifier' ? 'active' : OpStatus.deleted.name,
        );
      });
    });
  }

  test('correction en attente d’une échéance confirmée : une autre part', () {
    final edited = _op(by: me.uid, rev: 2);
    final scripted = ScriptedFirestore()
      ..getData = edited.toMap()
      ..getPending = true;
    unawaited(repository(scripted).delete(ws, me, edited));
    return pumpEventQueue().then((_) => expect(scripted.commits, hasLength(1)));
  });

  test('opération ordinaire en attente : son identifiant est à elle', () async {
    final plain = _op(id: 'op1', by: me.uid);
    final scripted = ScriptedFirestore()
      ..getData = plain.toMap()
      ..getPending = true;
    unawaited(repository(scripted).delete(ws, me, plain));
    await pumpEventQueue();
    expect(scripted.commits, hasLength(1));
  });
}
