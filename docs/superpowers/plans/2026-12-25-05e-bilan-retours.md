# Retours d'essai : bilan et mise en ligne

Code construit jusqu'à `deac91a`. Tests : 2 610 pour l'application, 2 466 pour les règles. Rien de ce plan n'est en ligne.

## Mise en ligne, dans l'ordre

1. Dans « Équipe », attribuer au moins un livre à chaque personne qui doit voir les factures, Chargé des finances compris.
2. Demander à chacun de se connecter pour envoyer les saisies en attente.
3. Publier les règles : `firebase deploy --only firestore:rules --project livredecaissertcmali`.
4. Attendre 10 minutes. Vérifier qu'un membre avec un livre lit une facture et saisit une opération.
5. `flutter build web --release`, puis `firebase deploy --only hosting --project livredecaissertcmali`. Recharger et fermer les anciens onglets.
6. Refaire Android et Mac. Installer par-dessus l'ancienne application (désinstaller fait perdre les saisies en attente). D'abord les appareils du Directeur.
7. Le Directeur ouvre le profil de la radio, touche « Reprendre le modèle de la radio », relit et enregistre.
8. Vérifier « Numérotation », puis le premier numéro de facture et de reçu.
9. Import CashBook en dernier : un export complet, dans un livre neuf sans solde d'ouverture, taux du jour saisi, depuis un ordinateur qui ne se met pas en veille. Comparer le solde final avec CashBook.

Retour arrière : republier les règles et le site de `759eeb4`. Les données restent valables ; les factures redeviennent visibles sans livre.

## Décisions prises

- Recopier un document refusé demande un livre : sans livre, le doublon de numéro ne peut pas être contrôlé.
- Une modification refusée d'un document que le serveur confirme reste cachetable : le serveur détient cette version.
- Pro forma et devis gardent leur numérotation.
- La restriction du cachet est appliquée par l'application seule.

## Limites connues

- Police du pied de page : Liberation Sans, le modèle est en Verdana.
- Une ancienne application efface la boîte postale si elle enregistre le profil, et appose encore le cachet comme avant.
- Ancien et nouveau format avec le même rang ne sont pas signalés comme doublon.
- L'import dure sans doute 20 à 45 minutes (non mesuré) et demande un écran qui reste allumé ; relancer le même fichier le reprend.
- Deux lignes identiques réparties dans deux exports partiels ne comptent qu'une fois.
- Se déconnecter avec deux onglets ouverts n'a pas été essayé dans un vrai navigateur.

## À reprendre plus tard

Page du reçu sans explication quand les images sont refusées ; logo manquant non signalé quand une case est cochée ; pas d'indicateur pendant l'effacement à la déconnexion ; adresse de plus de 14 lignes chevauchant la signature d'un reçu ; ancienne erreur gardée par « Reprendre le modèle » ; exemple de numéro des pro forma à l'ancienne orthographe ; message du journal d'import « vérifiez la connexion » quand les règles manquent ; avertir de ne pas verrouiller l'appareil pendant l'import ; version toujours `0.1.0+1`.
