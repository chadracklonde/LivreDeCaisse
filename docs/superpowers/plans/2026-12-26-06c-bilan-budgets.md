# Bilan du lot C : budgets, objectifs, récurrences, alertes, analyse (version 0.4.0)

Le lot est construit et vérifié (dernier code : `bc58ed1`, 3 336 tests de l'application). Rien de ce lot n'est publié.

## Ce qui est livré
- Budgets par livre, mois et catégorie, avec jauge et reprise du mois précédent.
- Objectifs d'épargne : mettre de côté sans sortir l'argent de la caisse.
- Dépenses et recettes qui se répètent, validées une à une.
- Seuils de solde bas et alertes sur l'accueil.
- Analyse du mois : dépenses par catégorie, comparaison sur six mois.

## Décisions prises en cours de route
| Décision | Ce que cela coûte si elle est mauvaise |
|---|---|
| Un paiement de facture annulé ne consomme pas de budget | une condition |
| Départ et fréquence d'une récurrence figés après la première échéance | suspendre et créer une nouvelle |
| Une échéance non confirmée par le serveur ne peut être ni corrigée, ni supprimée, ni déplacée | attendre le retour du réseau |
| Pas de validation tant qu'une modification de la récurrence n'est pas confirmée | attendre le retour du réseau |

## Publication
Les règles de ce lot s'ajoutent à celles de 0.3.0 sans les changer. Ordre : règles, attendre 10 minutes, site web, puis applications installées. Retour arrière : remettre le site 0.3.0 et **garder les nouvelles règles** ; demander avant à chacun de se connecter pour vider sa file.

## Limites connues
- Deux corrections hors ligne de suite sur une même opération : si la première est refusée, la seconde peut s'appliquer par-dessus celle d'un collègue (ancien, avant ce lot).
- Sur un appareil partagé, deux personnes qui valident la même échéance : la trace de la première peut être remplacée.
- La page des objectifs relit tous les apports d'un livre à chaque ouverture.
- Budgets, objectifs, « passer » et « suspendre » refusés après fermeture de l'application ne sont pas signalés (aucun argent en jeu).
- L'écran d'accueil peut coûter beaucoup de lectures aux plafonds : surveiller la page « Utilisation » de Firebase les premières semaines.
- Les écrans n'ont été vus sur aucun appareil réel.
