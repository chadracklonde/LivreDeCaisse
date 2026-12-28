# Bilan du lot B : dettes et créances (version 0.3.0)

Le lot est construit et vérifié (dernier code : `87d8c94`). Rien n'est publié.

## Ce qui est livré
- Dettes et créances sans facture, par livre, en USD ou CDF, avec échéance.
- Remboursements partiels saisis comme des opérations de caisse, avec reçu possible.
- Fiche d'un client : factures, pro forma, devis, dettes, total dû par devise.

## Décisions prises en cours de route
| Décision | Ce que cela coûte si elle est mauvaise |
|---|---|
| Une opération rattachée dont le sens a changé est signalée et non comptée | un champ à retirer |
| Hors ligne, avec un remboursement en attente, l'application accepte et demande confirmation au-delà du reste connu | une dette « Remboursée en trop », corrigeable |
| Le montant n'est prérempli que s'il est confirmé par le serveur | une condition |
| Quand le lien d'une opération ne peut pas être vérifié, un avertissement prudent s'affiche | une phrase de trop |

## À savoir pour l'usage
- Créer une dette ne sort pas d'argent de la caisse : saisir à part l'argent prêté ou reçu.
- Un argent déjà saisi dans le livre (ou importé de CashBook) ne peut pas être rattaché à une dette : ne pas le saisir une seconde fois par « Rembourser ».
- Classer une dette soldée : la liste coûte moins de lectures.

## Publication
Les règles des dettes s'ajoutent sans gêner les anciennes versions de l'application. Le même fichier publie aussi la règle « aucun montant sans livre » : attribuer les livres d'abord (voir `2026-12-25-05e-bilan-retours.md`). Ordre : règles, attendre 10 minutes, site web, puis applications installées. Une fois des dettes saisies, ne pas revenir aux anciennes règles.

## Limites connues
- Deux appareils hors ligne peuvent rembourser en trop : la dette l'affiche.
- La liste des dettes classées et la fiche d'un client n'ont pas de plafond de lecture.
- Une dette créée ou corrigée hors ligne et refusée après fermeture de l'application n'est signalée à personne (aucun argent en jeu).
- Un élément illisible fait passer « à confirmer » un groupe de 30 dettes.
- « À confirmer » peut rester affiché jusqu'à « Actualiser ».
- Les écrans n'ont été vus sur aucun appareil réel.
