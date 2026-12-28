import 'role.dart';

enum Permission {
  viewBooks,
  manageTeam,
  manageBooks,

  /// Profil de la radio (cahier §3) : Directeur, et Chargé des finances en
  /// lecture. Ni Caissier, ni Caissier par intérim.
  viewOrganization,
  editOrganization,
  setExchangeRate,
  recordCash,
  editOrDeleteCash,
  transfers,
  closingSubmit,
  closingValidate,
  manageDocuments,
  collectPayment,

  /// Tous les rôles, dans un livre qui leur est ouvert ; le Directeur et le
  /// Chargé des finances en sont avertis.
  cancelPayment,

  /// Tous les rôles, dans un livre qui leur est ouvert.
  issueReceipt,

  /// Directeur seul : annuler un reçu sans toucher au paiement. Annuler un
  /// paiement annule aussi son reçu, avec le droit [cancelPayment].
  cancelReceipt,

  /// Mettre le cachet et les signatures sur un document : Directeur et Chargé
  /// des finances.
  sealDocuments,

  /// Les mettre sur un reçu : tous les rôles, sauf l'intérimaire hors période.
  sealReceipts,
  manageBudgets,
  manageDebts,
  payDebts,
  exportReports,

  /// Directeur seul : le journal cite les opérations de tous les livres, même
  /// ceux qui ne sont pas ouverts au Chargé des finances (cahier §4.4).
  viewAudit,

  /// Directeur seul : lui seul lit tous les livres et le journal (D37).
  backup,
  useAi,
  useWeb,
}

const Set<Permission> _caissier = {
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
};

const Set<Permission> _interimInactif = {
  Permission.viewBooks,
  Permission.useWeb,
};

final Map<Role, Set<Permission>> _droits = {
  Role.directeur: Permission.values.toSet(),
  Role.chargeFinances: Permission.values.toSet()
    ..removeAll({
      Permission.manageTeam,
      Permission.manageBooks,
      Permission.editOrganization,
      Permission.viewAudit,
      Permission.cancelReceipt,
      Permission.backup,
    }),
  Role.caissier: _caissier,
  Role.caissierInterim: _caissier,
};

/// Un caissier par intérim n'a ses droits que pendant sa période ;
/// hors période, il est en lecture seule.
bool roleCan(Role role, Permission permission, {bool interimActive = true}) {
  if (role == Role.caissierInterim && !interimActive) {
    return _interimInactif.contains(permission);
  }
  return _droits[role]!.contains(permission);
}
