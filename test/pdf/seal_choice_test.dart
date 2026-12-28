import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/member.dart';
import 'package:livre_de_caisse/domain/permission.dart';
import 'package:livre_de_caisse/domain/role.dart';
import 'package:livre_de_caisse/pdf/seal_choice.dart';

import '../helpers/receipt_screens.dart' show member, receiptNow;

const _all = SealChoice(stamp: true, signatures: true);

void main() {
  SealChoice initial(Member me, {required bool receipt, bool? isWeb}) =>
      isWeb == null
      ? initialSeals(me, receipt: receipt, now: receiptNow)
      : initialSeals(me, receipt: receipt, now: receiptNow, isWeb: isWeb);

  test('égalité sur les deux champs', () {
    expect(_all, SealChoice(stamp: _all.stamp, signatures: true));
    expect(
      _all.hashCode,
      SealChoice(stamp: _all.stamp, signatures: true).hashCode,
    );
    expect(_all, isNot(const SealChoice(stamp: true, signatures: false)));
    expect(_all, isNot(const SealChoice(stamp: false, signatures: true)));
    expect(_all.any, isTrue);
    expect(const SealChoice(stamp: false, signatures: true).any, isTrue);
    expect(SealChoice.none.any, isFalse);
  });

  test('le droit suit le papier', () {
    expect(maySealWith(receipt: true), Permission.sealReceipts);
    expect(maySealWith(receipt: false), Permission.sealDocuments);
  });

  test('application installée : tout est coché, si le droit y est', () {
    for (final role in Role.values) {
      final me = member(role);
      expect(initial(me, receipt: true), _all, reason: '$role');
      expect(
        initial(me, receipt: false),
        role == Role.directeur || role == Role.chargeFinances
            ? _all
            : SealChoice.none,
        reason: '$role',
      );
    }
    final over = member(Role.caissierInterim, over: true);
    expect(initial(over, receipt: true), SealChoice.none);
  });

  test('web : rien n\'est coché', () {
    for (final receipt in [true, false]) {
      expect(
        initial(member(Role.directeur), receipt: receipt, isWeb: true),
        SealChoice.none,
      );
    }
  });
}
