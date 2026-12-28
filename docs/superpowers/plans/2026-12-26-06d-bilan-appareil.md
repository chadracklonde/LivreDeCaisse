# Bilan du lot D : verrou et rappels de l'appareil (version 0.5.0)

Le lot est construit et vérifié (dernier code : `cf13ef2`, 3 589 tests de l'application). Rien de ce lot n'est publié.

## Ce qui est livré
- Page « Réglages » : code à 6 chiffres, empreinte ou Touch ID.
- Écran de verrouillage à l'ouverture et après une minute d'absence.
- Rappels sur l'appareil (Android, Mac) : factures, dettes, récurrences, solde bas.
- Indicateur pendant la déconnexion.

## Décisions prises en cours de route
| Décision | Ce que cela coûte si elle est mauvaise |
|---|---|
| Sur le web et le Mac, perdre le focus de la fenêtre ne verrouille pas | une condition |
| Sur Android, aperçu des applications masqué tant qu'un code existe (avant Android 13, les captures d'écran sont aussi bloquées) | un réglage |
| Un rappel porte la date de l'échéance, jamais « aujourd'hui » | un texte |
| Factures impayées au-delà des 150 documents les plus récents : pas de rappel | lectures supplémentaires |

## Essais à faire sur de vrais appareils (aucun fait)
- Android : rappel reçu téléphone verrouillé, puis après redémarrage sans ouvrir l'application ; autorisation refusée puis accordée ; empreinte ; aperçu des applications ; déconnexion qui retire les rappels.
- Mac : demande d'autorisation, rappel application fermée, Touch ID (l'application n'est signée que localement).
- Navigateur : verrou avec deux fenêtres.

## Limites connues
- Le code arrête un curieux, pas quelqu'un qui copie les fichiers de l'appareil.
- Les réglages du verrou ne sont pas exclus de la sauvegarde Android.
- Avancer l'horloge écourte l'attente après des codes faux.
- Les rappels datent de la dernière ouverture avec connexion.
- La partie Windows n'est compilée nulle part : à faire avant tout installateur (plan 7).
- Un document illisible bloque le recalcul des rappels et le fait réessayer souvent.

## Publication
La version 0.5.0 contient la 0.4.0 : publier d'abord les règles du lot C (ce lot n'en ajoute aucune).
