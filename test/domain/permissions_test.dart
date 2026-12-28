import 'package:flutter_test/flutter_test.dart';
import 'package:livre_de_caisse/domain/permission.dart';
import 'package:livre_de_caisse/domain/role.dart';

void main() {
  const toutes = Permission.values;
  final attendu = <Role, Set<Permission>>{
    Role.directeur: toutes.toSet(),
    Role.chargeFinances: toutes.toSet()
      ..removeAll({
        Permission.manageTeam,
        Permission.manageBooks,
        Permission.editOrganization,
        // Réservé au Directeur tant qu'il n'est pas filtré par livre.
        Permission.viewAudit,
        Permission.cancelReceipt,
        Permission.backup,
      }),
    Role.caissier: {
      Permission.viewBooks,
      Permission.recordCash,
      Permission.transfers,
      Permission.closingSubmit,
      Permission.collectPayment,
      Permission.cancelPayment,
      Permission.issueReceipt,
      Permission.sealReceipts,
      Permission.payDebts,
      Permission.useWeb,
    },
  };
  attendu[Role.caissierInterim] = attendu[Role.caissier]!;

  test('matrice des droits du cahier', () {
    for (final role in Role.values) {
      for (final p in Permission.values) {
        expect(
          roleCan(role, p),
          attendu[role]!.contains(p),
          reason: '$role / $p',
        );
      }
    }
  });

  test('intérim inactif : lecture seule', () {
    for (final p in Permission.values) {
      expect(
        roleCan(Role.caissierInterim, p, interimActive: false),
        p == Permission.viewBooks || p == Permission.useWeb,
        reason: '$p',
      );
    }
  });

  test('profil de la radio : Directeur et Chargé des finances seulement', () {
    expect(roleCan(Role.directeur, Permission.viewOrganization), isTrue);
    expect(roleCan(Role.chargeFinances, Permission.viewOrganization), isTrue);
    expect(roleCan(Role.caissier, Permission.viewOrganization), isFalse);
    expect(roleCan(Role.caissierInterim, Permission.viewOrganization), isFalse);
    expect(
      roleCan(
        Role.caissierInterim,
        Permission.viewOrganization,
        interimActive: false,
      ),
      isFalse,
    );
    expect(roleCan(Role.chargeFinances, Permission.editOrganization), isFalse);
  });

  test('reçus : tous les rôles émettent, le Directeur seul annule', () {
    for (final role in Role.values) {
      expect(roleCan(role, Permission.issueReceipt), isTrue, reason: '$role');
      expect(
        roleCan(role, Permission.cancelReceipt),
        role == Role.directeur,
        reason: '$role',
      );
    }
    for (final p in [Permission.issueReceipt, Permission.cancelReceipt]) {
      expect(
        roleCan(Role.caissierInterim, p, interimActive: false),
        isFalse,
        reason: '$p',
      );
    }
  });

  test('cachet et signatures : factures au Directeur et au Chargé, reçus à '
      'tous, sauf l\'intérimaire hors période', () {
    for (final role in Role.values) {
      expect(
        roleCan(role, Permission.sealDocuments),
        role == Role.directeur || role == Role.chargeFinances,
        reason: '$role',
      );
      expect(roleCan(role, Permission.sealReceipts), isTrue, reason: '$role');
    }
    for (final p in [Permission.sealDocuments, Permission.sealReceipts]) {
      expect(
        roleCan(Role.caissierInterim, p, interimActive: false),
        isFalse,
        reason: '$p',
      );
    }
  });

  test('les autres rôles ignorent interimActive', () {
    expect(
      roleCan(Role.caissier, Permission.recordCash, interimActive: false),
      isTrue,
    );
  });
}
