import 'package:flutter/foundation.dart';

import '../domain/member.dart';
import '../domain/permission.dart';

/// Ce qu'une personne choisit de mettre sur le PDF qu'elle sort. Un brouillon,
/// un papier annulé ou un reçu provisoire n'en porte jamais, quel que soit le
/// choix : chaque fabrique de PDF y veille.
@immutable
class SealChoice {
  const SealChoice({required this.stamp, required this.signatures});

  static const none = SealChoice(stamp: false, signatures: false);

  final bool stamp, signatures;

  bool get any => stamp || signatures;

  @override
  bool operator ==(Object other) =>
      other is SealChoice &&
      other.stamp == stamp &&
      other.signatures == signatures;

  @override
  int get hashCode => Object.hash(stamp, signatures);
}

/// Droit de mettre le cachet et les signatures sur un reçu ou sur un document.
/// L'application seule l'applique : le serveur ne sait pas à quel PDF servira
/// l'image lue.
Permission maySealWith({required bool receipt}) =>
    receipt ? Permission.sealReceipts : Permission.sealDocuments;

/// Cases à l'ouverture d'un écran : cochées dans l'application installée si [me]
/// en a le droit, décochées sur le web.
SealChoice initialSeals(
  Member me, {
  required bool receipt,
  required DateTime now,
  bool isWeb = kIsWeb,
}) => !isWeb && me.can(maySealWith(receipt: receipt), now)
    ? const SealChoice(stamp: true, signatures: true)
    : SealChoice.none;
