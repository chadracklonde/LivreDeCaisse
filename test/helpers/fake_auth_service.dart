import 'dart:async';

import 'package:livre_de_caisse/data/auth_service.dart';

/// Service de connexion factice, piloté à la main par les tests.
class FakeAuthService implements AuthService {
  final StreamController<AuthUser?> _controller =
      StreamController<AuthUser?>.broadcast();

  AuthUser? _user;
  bool _hasEmitted = false;

  int signOutCalls = 0;
  int deleteCurrentUserCalls = 0;
  int createAccountWithEmailCalls = 0;
  final List<String> passwordResets = [];

  int signInWithEmailCalls = 0;

  /// Si renseigné, la connexion échoue avec cette erreur.
  AuthFailure? signInFailure;

  /// Si renseigné, la création de compte échoue avec cette erreur.
  AuthFailure? createAccountFailure;

  int reauthenticateCalls = 0;

  /// Si renseigné, la vérification du mot de passe échoue avec cette erreur.
  AuthFailure? reauthenticateFailure;

  /// Si vrai, la suppression du compte échoue (le compte reste connecté).
  bool deleteCurrentUserFails = false;

  /// Si renseigné, la création de compte attend ce signal.
  Completer<void>? createAccountGate;

  /// Définit l'utilisateur connecté (null = déconnecté) et le diffuse.
  set signedInUser(AuthUser? user) {
    _user = user;
    _hasEmitted = true;
    _controller.add(user);
  }

  @override
  Stream<AuthUser?> authStateChanges() async* {
    if (_hasEmitted) yield _user;
    yield* _controller.stream;
  }

  @override
  Future<AuthUser> signInWithEmail(String email, String password) async {
    signInWithEmailCalls++;
    final failure = signInFailure;
    if (failure != null) throw failure;
    final user = AuthUser(uid: 'uid-$email', email: email);
    signedInUser = user;
    return user;
  }

  @override
  Future<AuthUser> createAccountWithEmail(String email, String password) async {
    createAccountWithEmailCalls++;
    final failure = createAccountFailure;
    if (failure != null) throw failure;
    await createAccountGate?.future;
    final user = AuthUser(uid: 'uid-$email', email: email);
    signedInUser = user;
    return user;
  }

  @override
  Future<void> sendPasswordReset(String email) async {
    passwordResets.add(email);
  }

  @override
  Future<void> reauthenticate(String password) async {
    reauthenticateCalls++;
    if (reauthenticateFailure case final failure?) throw failure;
  }

  @override
  Future<void> deleteCurrentUser({String? uid}) async {
    deleteCurrentUserCalls++;
    if (uid != null && _user?.uid != uid) {
      throw fromFirebaseCode('no-current-user');
    }
    if (deleteCurrentUserFails) {
      throw const AuthFailure('Suppression impossible.');
    }
    if (_user != null) signedInUser = null;
  }

  @override
  Future<void> signOut() async {
    signOutCalls++;
    signedInUser = null;
  }
}
