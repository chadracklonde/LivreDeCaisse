import '../data/auth_service.dart';

/// Messages communs aux parcours d'adhésion et de première installation.
const msgGeneric = 'Une erreur est survenue. Réessayez.';
const msgFieldsRequired = 'Renseignez tous les champs.';
const msgKeepAccount =
    'Une erreur est survenue. Vérifiez votre connexion, puis connectez-vous avec cet e-mail pour continuer.';
const msgInviteInvalid = "Code d'invitation invalide ou déjà utilisé.";
const msgInviteOtherEmail =
    'Cette invitation est réservée à une autre adresse e-mail.';
const msgNotConfigured = "Cette installation n'est pas encore configurée.";
const msgAlreadyConfigured = 'Cette installation est déjà configurée.';

/// Compte obtenu au début d'un parcours ; `created` dit s'il vient d'être
/// créé (et peut donc être supprimé en cas d'échec).
typedef FlowAccount = ({AuthUser user, bool created});

/// Crée le compte. Si l'adresse a déjà un compte (essai précédent
/// interrompu, par exemple par une coupure réseau), se connecte avec le mot
/// de passe saisi pour reprendre le parcours. Lève [AuthFailure] sinon.
Future<FlowAccount> createOrResumeAccount(
  AuthService auth,
  String email,
  String password,
) async {
  try {
    return (
      user: await auth.createAccountWithEmail(email, password),
      created: true,
    );
  } on AuthFailure catch (e) {
    if (!e.emailAlreadyInUse) rethrow;
    return (user: await auth.signInWithEmail(email, password), created: false);
  }
}

/// Annule un parcours échoué : supprime le compte s'il vient d'être créé
/// (aucun compte orphelin), sinon se contente de déconnecter (un compte qui
/// existait avant n'est jamais supprimé). Si la suppression échoue,
/// déconnecte au mieux.
Future<void> undoFlowAccount(AuthService auth, {required bool created}) async {
  if (created) {
    try {
      await auth.deleteCurrentUser();
      return;
    } catch (_) {
      // On tente la déconnexion ci-dessous.
    }
  }
  try {
    await auth.signOut();
  } catch (_) {
    // Rien de plus à tenter ; le message de la cause reste affiché.
  }
}
