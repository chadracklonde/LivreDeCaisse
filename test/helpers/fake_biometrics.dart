import 'dart:async';

import 'package:livre_de_caisse/data/biometrics.dart';

/// Lecteur d'empreinte piloté par le test.
class FakeBiometrics implements Biometrics {
  bool isAvailable = true;

  /// Réponses à venir ; ensuite, « non ».
  List<bool> answers = [];

  /// Si renseigné, la demande attend ce signal.
  Completer<void>? gate;

  int asked = 0;

  @override
  Future<bool> available() async => isAvailable;

  @override
  Future<bool> ask() async {
    asked++;
    await gate?.future;
    return answers.isNotEmpty && answers.removeAt(0);
  }
}
