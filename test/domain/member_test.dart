import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/invite.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/permission.dart';
import 'package:livre_de_caisse/domain/role.dart';

Member interim({
  MemberStatus status = MemberStatus.active,
  Role role = Role.caissierInterim,
  int? graceDays,
}) => Member(
  uid: 'u1',
  displayName: 'Awa',
  email: 'awa@example.com',
  role: role,
  status: status,
  interimFrom: DateTime.utc(2026, 12, 21),
  interimUntil: DateTime.utc(2026, 12, 28),
  interimGraceDays: graceDays,
);

void main() {
  final from = DateTime.utc(2026, 12, 21);
  final until = DateTime.utc(2026, 12, 28);
  const ms = Duration(milliseconds: 1);

  test('bornes de l\'intérim', () {
    final m = interim();
    expect(m.interimActiveAt(from), isTrue);
    expect(m.interimActiveAt(from.subtract(ms)), isFalse);
    expect(m.interimActiveAt(until.subtract(ms)), isTrue);
    expect(m.interimActiveAt(until), isFalse);
  });

  test('dernier jour pour synchroniser : 7 jours après la fin', () {
    final m = Member(
      uid: 'u1',
      displayName: 'Awa',
      email: 'awa@example.com',
      role: Role.caissierInterim,
      interimFrom: DateTime.utc(2026, 12, 15),
      interimUntil: DateTime.utc(2026, 12, 22),
    );
    expect(interimSyncGrace, const Duration(days: 7));
    expect(m.interimSyncDeadline, DateTime.utc(2026, 12, 29));
    // Le délai ne vaut que pour l'envoi : rien de nouveau après la fin.
    expect(m.interimActiveAt(DateTime.utc(2026, 12, 22)), isFalse);
    expect(m.can(Permission.recordCash, DateTime.utc(2026, 12, 22)), isFalse);
  });

  test('le dernier jour suit le délai de la fiche', () {
    expect(
      interim(graceDays: 0).interimSyncDeadline,
      DateTime.utc(2026, 12, 28),
    );
    expect(
      interim(graceDays: 30).interimSyncDeadline,
      DateTime.utc(2027, 1, 27),
    );
    expect(interim().graceDays, 7);
    expect(interim(graceDays: 0).graceDays, 0);
  });

  test('délai : écrit seulement s\'il existe, relu tel quel', () {
    expect(interim().toMap().containsKey('interimGraceDays'), isFalse);
    expect(Member.fromMap('u', interim().toMap()).interimGraceDays, isNull);
    expect(
      Member.fromMap('u', interim(graceDays: 3).toMap()).interimGraceDays,
      3,
    );
    Invite invite(int? days) => Invite(
      code: 'C1',
      email: 'a@b.cd',
      createdByUid: 'dir',
      role: Role.caissierInterim,
      interimGraceDays: days,
    );
    expect(invite(null).toMap().containsKey('interimGraceDays'), isFalse);
    expect(invite(null).graceDays, 7);
    expect(Invite.fromMap('C1', invite(3).toMap()).interimGraceDays, 3);
  });

  test('texte du délai', () {
    expect([0, 1, 7].map(graceText), [
      "jusqu'à la fin de la période",
      "jusqu'à 1 jour après la fin",
      "jusqu'à 7 jours après la fin",
    ]);
  });

  test('sans fin d\'intérim : pas de dernier jour', () {
    const m = Member(
      uid: 'u1',
      displayName: 'Awa',
      email: 'awa@example.com',
      role: Role.caissier,
    );
    expect(m.interimSyncDeadline, isNull);
  });

  test('autre rôle : intérim toujours vrai', () {
    expect(
      interim(role: Role.caissier)
          .interimActiveAt(until.add(const Duration(days: 99))),
      isTrue,
    );
  });

  test('membre révoqué : aucun droit', () {
    final m = interim(status: MemberStatus.revoked, role: Role.directeur);
    for (final p in Permission.values) {
      expect(m.can(p, from), isFalse);
    }
  });

  test('intérim hors période : lecture seule', () {
    final m = interim();
    final now = until;
    for (final p in Permission.values) {
      expect(
        m.can(p, now),
        p == Permission.viewBooks || p == Permission.useWeb,
        reason: p.name,
      );
    }
    expect(m.can(Permission.recordCash, from), isTrue);
    expect(m.can(Permission.cancelPayment, from), isTrue);
  });

  test('hasAnyBook : Directeur toujours, les autres avec un livre', () {
    Member member(Role role, {required List<String> bookIds}) => Member(
      uid: 'u1',
      displayName: 'Awa',
      email: 'awa@example.com',
      role: role,
      bookIds: bookIds,
    );
    expect(member(Role.directeur, bookIds: []).hasAnyBook, isTrue);
    for (final r in [
      Role.chargeFinances,
      Role.caissier,
      Role.caissierInterim,
    ]) {
      expect(member(r, bookIds: []).hasAnyBook, isFalse, reason: r.name);
      expect(member(r, bookIds: ['b1']).hasAnyBook, isTrue, reason: r.name);
    }
  });

  test('aller-retour Member', () {
    final m = Member(
      uid: 'u1',
      displayName: 'Awa',
      email: 'a@b.cd',
      role: Role.caissierInterim,
      status: MemberStatus.active,
      interimFrom: from,
      interimUntil: until,
      bookIds: const ['b1', 'b2'],
    );
    final back = Member.fromMap('u1', m.toMap());
    expect(back.toMap(), m.toMap());
    expect(back.interimFrom, from);
    expect(back.interimFrom!.isUtc, isTrue);
    expect(back.phone, isNull);
    expect(back.bookIds, ['b1', 'b2']);
    final p = Member(
      uid: 'u2',
      displayName: 'B',
      email: 'b@b.cd',
      phone: '+243812345678',
      role: Role.caissier,
      status: MemberStatus.revoked,
    );
    final pb = Member.fromMap('u2', p.toMap());
    expect(pb.phone, '+243812345678');
    expect(pb.status, MemberStatus.revoked);
    expect(pb.interimFrom, isNull);
  });

  test('aller-retour Invite', () {
    final i = Invite(
      code: 'C1',
      email: 'a@b.cd',
      createdByUid: 'dir',
      role: Role.caissierInterim,
      status: InviteStatus.used,
      bookIds: const ['b1'],
      interimFrom: from,
      interimUntil: until,
      claimedByUid: 'u9',
    );
    final back = Invite.fromMap('C1', i.toMap());
    expect(back.toMap(), i.toMap());
    expect(back.code, 'C1');
    expect(back.role, Role.caissierInterim);
    expect(back.status, InviteStatus.used);
    expect(back.interimUntil, until);
    expect(back.claimedByUid, 'u9');
    final pend = Invite.fromMap(
      'C2',
      Invite(
        code: 'C2',
        email: 'x@y.z',
        createdByUid: 'd',
        role: Role.caissier,
      ).toMap(),
    );
    expect(pend.status, InviteStatus.pending);
    expect(pend.claimedByUid, isNull);
    expect(pend.interimFrom, isNull);
  });
}
