# Bilan du lot A : les rapports (version 0.2.0)

Le lot est construit et vérifié (dernier code : `02c686f`). Rien n'est publié.

## Ce qui est livré
- Page « Rapports » : mois, année ou période choisie, un livre ou tous les livres accessibles.
- Rapport de caisse (ouverture, entrées, sorties, transferts, changes, clôture, détail) et rapport factures et reçus.
- Fichiers PDF, Excel et CSV ; enregistrement et partage.
- Mac : autorisation d'enregistrer les fichiers ajoutée (sans elle, aucun PDF ne pouvait être enregistré).
- Corrections des notes sur les PDF des factures et des reçus.

## Décisions prises en cours de route
| Décision | Ce que cela coûte si elle est mauvaise |
|---|---|
| Le solde d'ouverture est aussi contrôlé par la dernière opération du livre | un champ à retirer |
| Le total de caisse s'intitule « TOTAL DES N LIVRES » | un libellé à changer |
| Au-delà de 3 000 opérations à lire, l'application demande confirmation | une question de trop, ou un autre seuil |

## Publication
Les règles de sécurité en ligne suffisent aux rapports. Elles n'interdisent toutefois pas encore la lecture des factures à un membre sans livre : suivre l'ordre du bilan `2026-12-25-05e-bilan-retours.md`.

## À essayer sur les appareils
Enregistrer puis partager un PDF et un fichier Excel sur le web, Android et Mac. Aucun de ces gestes n'a encore été essayé sur un appareil. Dans un navigateur, le partage d'un fichier Excel peut se terminer par un téléchargement.

## Limites connues
- Une même opération modifiée deux fois pendant la lecture, avec des montants qui s'annulent, n'est pas détectée.
- Un transfert saisi pendant la lecture peut n'apparaître que d'un côté.
- Une date de facture modifiée et pas encore envoyée peut faire sortir la facture du rapport sans mention.
- Serveur muet : la lecture peut durer 30 secondes ou plus.
- Un livre illisible bloque le rapport « tous les livres » sans être nommé.
- Les copies de fichiers partagés restent dans le cache de l'appareil après un retrait d'accès.
- La feuille Excel d'un livre ne porte pas ses soldes d'ouverture et de clôture (ils sont dans la synthèse).
- Une devise sans montant connu n'a pas de colonne ; les libellés longs sont coupés dans le PDF.
- Le CSV ouvert avec la virgule comme séparateur peut scinder un libellé contenant « , » : préférer Excel.
- Un logo enregistré mais illisible est annoncé comme absent ; un siège très long n'est protégé que sur les reçus.
- Le message de quota dépassé n'a pas été vérifié sur un vrai dépassement.
