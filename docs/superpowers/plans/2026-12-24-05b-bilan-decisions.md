# Plan 5 — bilan des décisions et des points reportés

> Bilan du plan 5 « Reçus et vérification par code QR » (`2026-12-24-05-recus.md`), écrit le 24 décembre 2026. Il garde les décisions du propriétaire, celles du plan et de la construction, les limites connues, les défauts corrigés, ce qu'il faut faire avant la mise en service et les questions au propriétaire. **Rien du plan 5 n'est publié**, ni des plans 2, 2b, 3, 4 et 4c ; seul le plan 1 est en ligne (https://livredecaissertcmali.web.app).

**Vérifications** (commit b3994e4 ; seuls des documents ont changé depuis) :

| Contrôle | Avant le plan 5 | Maintenant |
|---|---|---|
| Tests de l'application | 2 064 | **2 416**, tous réussis |
| Tests des règles et de la page publique, sur le serveur d'essai | 1 629 | **2 436**, tous réussis |
| dont tests de la page publique | 0 | 85 (77 sans le serveur d'essai) |
| Analyse et mise en forme du code | — | aucun problème, 253 fichiers |
| Version web | — | se construit ; la page de vérification y est copiée à l'identique |

Un test suit le parcours entier : facture, paiement, reçu émis en un geste, puis paiement annulé par le Caissier ; le reçu et sa fiche publique sont annulés, l'argent ressort du livre et le Directeur est averti. Il échoue bien si l'on retire l'annulation du reçu, celle de la fiche ou le lien entre paiement et reçu.

**Ce qui n'a pas été vérifié** : tout a été fait sur une base simulée ou un serveur d'essai, jamais sur le vrai projet ni sur un vrai téléphone. Aucun papier n'a été imprimé ni scanné : un logiciel a lu le code sur des images des PDF. La page publique n'a été ouverte que dans Chromium. Pendant ces essais, la page d'accueil de l'application, réglée sur le vrai projet, est restée ouverte 3 secondes ; personne ne s'est connecté et rien n'a été écrit.

## 1. Décisions

Les « D » sont ceux du plan 5. Les « R » suivent ceux des plans 4 et 4c.

### Décisions du propriétaire

| N° | Ce que vous avez décidé | Comment c'est construit | Ce que ça coûte si c'est faux |
|---|---|---|---|
| D10 | Tous les membres voient tous les reçus | Tout membre non révoqué ; pour un livre fermé au lecteur, l'écran écrit « Autre livre » | Filtrer par livre : le Caissier proposerait des numéros déjà pris |
| D11 | Hors ligne, un reçu est provisoire | Non confirmé par le serveur, il sort « PROVISOIRE », sans code, cachet ni signature, avec une phrase qui le dit | Un reçu officiel remis au client alors que le serveur le refuse ensuite |
| D16 | La page suit votre modèle HTML | Elle montre le montant, le client, chaque ligne avec son prix, les conditions, le signataire et les contacts. Remplace l'ancien §5.5 (« pas les lignes ni les coordonnées ») | Retirer des champs de la fiche et des blocs de la page |
| D22 | L'année commence à `0001/DR/RTC-MALI/2027`, sur 4 chiffres | Pour **toutes** les séries, par une seule constante (`yearStartWidth = 4`). Remplace « année sans zéros » (D7 du plan 3) | Changer la constante et deux tests |
| D23 | Le Directeur saisit le numéro de départ, et un numéro se change toujours à la main | Aucun numéro dans le code. Modifiable avant l'émission ; ensuite, le Directeur ou le Chargé le corrige, avec trace. Le Chargé peut aussi saisir le départ | — |
| D24 | Le Directeur signe les reçus | La signature est celle du **dernier** signataire du profil. Voir la question 1 | Un réglage de plus |

### Autres décisions du plan

| N° | Ce qui a été décidé | Ce que ça coûte si c'est faux |
|---|---|---|
| D1 | Une fiche publique à part (`verifications/{id}`), avec l'identifiant du document ou du reçu : 20 caractères au hasard, qu'on ne devine pas | Un second identifiant par document et une lecture de plus |
| D2 | La fiche est une copie prouvée : le serveur compare chaque champ au document écrit dans le même envoi | Une lecture de plus par écriture : 6 → 8 par envoi, 12 → 16 pour une transformation |
| D3 | Une page statique à part (`/v/…`), pas un écran de l'application | Une page à tenir à jour en dehors de Flutter |
| D4 | Un code sur tous les documents par défaut ; le Directeur ou le Chargé peut retirer une fiche et la rétablir, avec trace | Passer le défaut à « retiré » : une constante et une condition |
| D5 | Identifiant d'un reçu : celui du paiement ou de l'entrée, plus un rang. Le rang 2 demande que le rang 1 soit annulé | Une collection de verrous et deux lectures de plus |
| D6 | Le reçu part dans son propre envoi, après le paiement | Avec le paiement, l'envoi dépasserait 18 lectures |
| D7 | Annuler un paiement annule son reçu, par quiconque peut annuler ce paiement ; annuler un reçu **seul** est réservé au Directeur | Resserrer une règle ; le Caissier ne pourrait plus annuler un paiement qui a un reçu |
| D8 | Sur un reçu émis, seul le numéro se corrige (Directeur ou Chargé). Pour le reste, on annule et on refait | Une branche de plus par champ modifiable |
| D9 | Émettre un reçu, ou l'annuler avec son paiement, n'écrit rien au journal ; le reçu garde qui, quand, l'intérim et le motif. Écart assumé avec I8 | Ouvrir le journal aux Caissiers : deux lectures et une branche de plus |
| D12 | L'application empêche de changer une entrée de caisse qui a un reçu actif ; le serveur ne le vérifie pas | Une lecture et une condition sur les opérations, à alléger d'abord |
| D13 | Un reçu vient d'un paiement ou d'une entrée ; le plan 6 ajoutera les créances | Une branche de plus, sans migration |
| D14 | Pas d'alerte de plus à l'accueil pour les reçus | Une requête permanente à l'accueil |
| D15 | Pas de « bon de sortie » : aucun modèle n'est fourni | Une source de plus et un modèle de PDF |
| D17 | Les contacts de la page sont ceux d'aujourd'hui ; le signataire est celui du jour de l'émission | Copier les contacts obligerait à réécrire toutes les fiches à chaque changement |
| D18 | « Coordonnées publiques » : un écran à part, au Directeur seul, prérempli mais jamais publié sans son geste | Publier le profil entier, numéros internes compris |
| D19 | Trois conditions facultatives : acompte demandé, délai d'exécution, garantie ; imprimées si elles sont remplies. L'acompte n'est pas un paiement | Trois champs à retirer |
| D20 | « Remplacé » n'existe que pour un reçu ; une facture modifiée porte la mention « modifié depuis sa création » | Une lecture et une branche de moins |
| D21 | Pas de bouton « Télécharger le PDF » sur la page | Un hébergement de fichiers payant, ou un PDF refait par la page |

### Décisions prises pendant la construction (R63 à R77)

| N° | Ce qui a été décidé | Ce que ça coûte si c'est faux |
|---|---|---|
| R63 | Les décisions D1 à D24 sont suivies telles quelles | Voir chaque ligne ci-dessus |
| R64 | Le navigateur du visiteur garde les contacts de la radio 6 heures : une page vue coûte une lecture au lieu de deux. Pas de compteur de quota | Un nouveau numéro de téléphone peut apparaître avec 6 heures de retard |
| R65 | Les exemples des tests des règles suivent la numérotation à 4 chiffres | Aucun |
| R66 | Un état absent ou inconnu donne « Vérification impossible », jamais « valide » | Aucun |
| R67 | Le serveur refuse un tiret dans l'identifiant d'un nouveau document. Sinon une application modifiée pouvait créer un document dont le code ouvre la page d'un reçu, ou bloquer le reçu d'un paiement | Aucune lecture de plus |
| R68 | Après une déconnexion, les envois en cours sont libérés, et chaque envoi de reçu a sa propre place dans la file : le reçu en attente d'une personne n'en bloque plus une autre sur le même appareil | Deux reçus peuvent attendre pour le même argent ; le serveur n'en accepte qu'un, l'autre va dans « Saisies refusées » |
| R69 | L'écran « Profil de la radio », qui débordait sur un petit téléphone aux grands caractères, est corrigé ici | Aucun |
| R70 | Un numéro public qui commence par 0 après le « + » est refusé, par l'application et par le serveur | Aucun : aucun indicatif de pays ne commence par 0 |
| R71 | L'application demande au moins 10 chiffres pour WhatsApp ; le serveur en accepte de 8 à 15 | Un rare numéro étranger très court ne peut pas être publié |
| R72 | La page ne dit « retiré » que si la réponse du serveur est exactement celle attendue ; sinon « impossible ». Elle précise que l'heure est celle du téléphone | Un document retiré s'affiche « Vérification impossible » si le vrai serveur répond autrement |
| R73 | Avant que le script de la page démarre, elle affiche « Vérification impossible » et « Réessayer » | Sur une connexion lente, ce message apparaît un instant. Sur un vieux navigateur (Safari avant 14, Chrome avant 67), il reste |
| R74 | Le code mesure 25,4 mm partout ; le plan disait 24 | Un peu moins de place sur la page |
| R75 | Une seule taille pour tous les codes ; une fiche en attente d'envoi compte comme non confirmée ; les textes disent « n'a pas pu être confirmé par le serveur » | Un code absent un moment, avec une phrase qui le dit |
| R76 | Le reçu est relu juste avant de faire le PDF ; quitter le formulaire d'un reçu commencé demande confirmation | Une question de plus à la fermeture |
| R77 | Des paiements non confirmés n'enlèvent pas le code d'une facture : il atteste le document, pas son règlement. Le papier dit alors « Paiements non joints à cette copie. » | Un lecteur pourrait croire que le code couvre aussi le règlement |

### Autres choix à connaître
- Un reçu peut être émis pour une entrée d'un livre archivé.
- Un Caissier, ou toute personne sur un livre archivé, a maintenant un menu sur les entrées, avec la seule action « Émettre un reçu ».
- Un reçu confirmé hier mais exporté hors ligne sort aussi « PROVISOIRE ». Une facture non confirmée garde cachet et signatures ; seul le code manque.
- Dupliquer ou transformer un document reprend ses conditions.
- Un reçu annulé sans confirmation du serveur sort « ANNULÉ », sans code, cachet ni signature.

## 2. Limites connues et points reportés

Aucune n'affiche « valide » pour un document que la radio n'a pas enregistré. Le coût est dit quand il n'est pas évident.

### Hors ligne et file d'envoi
- **Courte fenêtre de perte** : une annulation de paiement attend jusqu'à 2,5 secondes, et un reçu environ 1,5 seconde, avant d'être gardés sur l'appareil. Si l'application se ferme à cet instant, la saisie est perdue sans message. L'écran n'annonce le succès qu'après.
- **Trois actions ne sont pas gardées dans la file des refus** : annuler un reçu seul, corriger un numéro, retirer ou rétablir une fiche. Si le serveur refuse après la fermeture de l'application, personne n'est prévenu ; une fiche qu'on croyait retirée peut rester publique. L'écran montre l'état du serveur : y retourner une fois connecté.
- **Un reçu non confirmé ou refusé reste sur l'appareil après la déconnexion**, non chiffré : numéro, payeur, montant en chiffres et en lettres, motif, date et livre. L'application ne le montre qu'à son auteur reconnecté (cahier, §9).
- Une saisie dont l'auteur ne se reconnecte jamais reste dans la file, visible par personne d'autre.
- Un paiement annulé hors ligne est refusé si son reçu a été annulé seul entre-temps sur un autre appareil : le refaire une fois connecté.
- Le message « un reçu a peut-être été émis » est inexact quand le reçu a en fait été annulé seul.
- Enregistrer un document peut attendre 0,5 seconde quand le profil n'est pas encore sur l'appareil.
- La proposition de reçu ne s'ouvre pas si l'on a quitté la facture ; le bouton reste sur le paiement.

### Entrée de caisse qui a un reçu (D12)
- Le blocage est dans l'application seule, d'après ce que l'appareil connaît. Hors ligne, une entrée peut donc changer sous un reçu actif ; la fiche du reçu affiche alors « À vérifier ».
- Il est contrôlé à l'ouverture, pas à l'enregistrement ; le contrôle peut durer 1,5 seconde sans signe d'activité.
- Si la lecture des reçus a échoué, une entrée peut s'ouvrir pendant l'annulation de son reçu (cas étroit, constaté à la lecture du code).
- « Voir le reçu » peut être proposé pour un ancien reçu annulé (sans danger).

### Ce que le serveur ne vérifie pas
- **Le nom du signataire** : l'application le déclare, seule sa longueur est contrôlée. Sans profil sur l'appareil, il est vide à la création, et reste l'ancien à la modification.
- **Les conditions** : 360 caractères au total, et non 120 chacune ; l'application, elle, limite chacune.
- Un nombre à virgule caché dans une ligne ; que la somme des lignes donne le total ; la forme de l'e-mail public. Il faudrait une application modifiée, ou une faute de frappe pour l'e-mail.
- Un membre révoqué peut encore marquer « remplacé » l'ancien reçu dont il a émis le remplaçant : c'est un fait exact.
- L'ancien reçu n'est pas forcé à passer « remplacé » : il reste au pire « annulé ».
- Avec une application modifiée, une entrée créée avec l'identifiant d'un paiement pourrait prendre la place de son reçu.
- Un même paiement ou une même entrée accepte 99 reçus successifs au plus.
- **Un document sans fiche ou sans les trois conditions ne se modifie plus et ne s'annule plus** : voir la partie 4.

### Numéros
- Hors ligne, deux personnes peuvent prendre le même numéro : le doublon est signalé, pas empêché. Un numéro sauté n'est pas signalé.
- Après `0001/…/2027`, un reçu daté du 31 décembre 2026 se voit proposer `0001/…/2026` : corriger à la main. L'application signale seulement une année qui ne correspond pas à la date.
- La proposition suit le **dernier reçu créé**. Après un reçu daté de 2026, le reçu suivant de 2027 se voit donc proposer de nouveau `0001/…/2027`, déjà pris. En ligne, l'application trouve le doublon et refuse l'émission. Hors ligne, elle ne le trouve que si l'autre reçu est déjà sur l'appareil ; sinon, il n'est signalé qu'après coup, dans la liste des reçus.
- Une série à 5 chiffres repart aussi à `0001`.
- Le numéro de départ ne sert plus dès qu'un reçu existe ; l'écran le dit, mais affiche encore un « Prochain ».
- Une très longue suite de chiffres dans un ancien numéro provoque une erreur au moment de proposer le suivant.
- `+2430812345678` (l'indicatif suivi du 0 local) est accepté comme numéro public, mais n'appelle personne.
- Une somme en lettres négative de moins d'une unité s'écrirait sans « moins » ; aucun écran n'y mène.

### PDF
- **Plus de documents sur deux pages** : le code prend environ 3,7 cm au bas de la dernière page. Sur la facture d'essai, une page contenait jusqu'à 13 lignes, 9 avec le code, et 10 puis 6 quand les trois conditions sont remplies. La page précédente peut rester à moitié vide.
- Une radio sans cachet ni signature enregistrés imprime quand même un code : l'absence est confirmée, pas supposée.
- Un Caissier qui exporte un document retiré n'a pas de code et n'en voit pas la raison.
- Si le profil devient illisible pendant que l'avis sur les paiements est ouvert, le PDF sort sans code et sans avertissement.
- « Refaites le PDF » peut apparaître pour un reçu retiré, dont le nouveau PDF n'aura pas de code non plus. Deux avertissements peuvent se suivre avant un export.
- Le nom du signataire n'est pas imprimé sur le reçu. Le montant s'écrit « 180,00 $ », et non « 180 USD » comme sur le modèle. Un emoji disparaît sans avis.
- Sur le web, le cadre « Signature » du reçu est vide.

### Page publique
- **Le quota est partagé** : 50 000 lectures par jour pour l'application et la page. L'usage prévu (500 vérifications par an, 1 000 lectures au plus) ne compte pas, mais rien ne limite un visiteur malveillant. Voir « Couper la page » en partie 4.
- **Toute personne qui tient le papier ou sa photo voit les prix**, sans limite de durée, sauf retrait.
- « Offre expirée » dépend de l'horloge du téléphone du visiteur : un téléphone en retard peut encore montrer « valide ».
- Le logo est celui livré avec l'application ; un logo changé dans « Profil de la radio » n'y apparaît pas. Les verts viennent du logo : aucune charte écrite n'a été trouvée.
- Sur une connexion bloquée, la page reste jusqu'à 20 secondes sur « en cours », sans bouton.
- L'explication « Que révèle ce code QR ? » parle d'un document, même pour un reçu, quand la page n'a pas pu lire la fiche.
- Sur un petit écran, un lecteur d'écran peut mal annoncer le tableau des lignes.
- Aucun essai sur Safari, sur un iPhone ou sur un téléphone Android réel.

### Écrans
- Quitter « Coordonnées publiques » sans publier demande confirmation ; un numéro tapé dans la fenêtre « Paiement enregistré », lui, se perd sans question à la fermeture.
- La recherche du numéro peut partir deux fois à l'ouverture de cette fenêtre (une lecture de trop).
- Les écrans ont été vus en images de rendu, y compris à 400 points de large et en grands caractères, pas sur un appareil. Le menu du livre et le bouton « Reçus » ont été testés, pas vus.

### Tests
- Six fichiers de test attendent vraiment, de 0,2 à 4,3 secondes à la fois, au lieu de simuler le temps ; le test le plus long attend 5 secondes en tout. D'autres attendent 0,1 seconde au plus. De plus, quelques dates viennent de l'horloge de la machine.
- Il manque des tests : annulation en attente sur la ligne du paiement, le menu du livre et la fiche ; passage du livre au reçu ; annulation refusée qui garde le blocage ; numéro corrigé pendant « PDF incomplet » ; libération de la file à la déconnexion ; propriétaire révoqué qui publie des coordonnées.
- Une partie du code a été écrite avant ses tests.
- La base simulée des tests de l'application n'applique pas les règles ; celles-ci sont testées à part. Le comportement hors ligne du vrai Firestore n'a pas été essayé.

## 3. Défauts corrigés

| Défaut trouvé pendant la construction | Corrigé dans |
|---|---|
| Un nombre entier pouvait être réécrit en nombre à virgule en retirant ou rétablissant une fiche | 22af63a |
| Une fiche à laquelle il manque un champ provoquait une erreur des règles sur le serveur d'essai | ce039e8 |
| Un document pouvait prendre l'identifiant d'un reçu (R67) | 3afaa74 |
| Le reçu en attente d'une personne bloquait les autres sur le même appareil (R68) | 433513d |
| Des coordonnées non confirmées étaient annoncées comme « déjà publiées » | aaf562e |
| La page restait sur « en cours » pour toujours si son script ne se chargeait pas (R73) | 49544eb |
| « Profil de la radio » débordait en grands caractères (R69) | dbcd060 |
| L'entrée de caisse se débloquait avant que le serveur ait confirmé l'annulation de son reçu | c08ac63 |
| Une annulation reçue pendant « PDF incomplet » était ignorée : la version active pouvait sortir avec un code (R76) | c08ac63 |
| Un paiement non confirmé enlevait le code de la facture (R77) | 25dbf9a |
| Un document en attente lors d'une déconnexion n'était jugé qu'après un redémarrage : un refus était annoncé en retard (rien n'était perdu) | b3994e4 |

## 4. Avant de déployer

Rien ne se publie sans l'accord explicite du propriétaire. Un seul déploiement apporte les plans 2, 2b, 3, 4, 4c et 5.

Les étapes marquées **« à faire par la personne qui déploie »** demandent les outils du projet ; les autres se font dans l'application, dans un navigateur, dans la console Firebase ou sur GitHub.

**Avant**
1. [ ] **Vérifier que rien des plans 2 à 5 n'est en ligne**, et que la vraie base ne contient que des données du plan 1. Les factures ont changé de format sans migration : une facture à l'ancien format serait illisible.
2. [ ] **Purger les données d'essai avant la vraie saisie**, dans la console Firebase : paiements, reçus, opérations, transferts, clôtures, **livres d'essai**, documents, tiers, articles, photos de pièces, taux d'essai et fiches publiques. Il n'y a peut-être rien à effacer avant le déploiement ; la même liste sert à l'étape 16. La console affiche les noms anglais :

   | Où | Collections |
   |---|---|
   | Dans `workspaces`, puis l'espace de la radio | `payments` (paiements), `receipts` (reçus), `transfers` (transferts et changes), `documents` (factures, pro forma, devis), `clients` (tiers), `articles`, `books` (livres), `rates` (taux de change : seulement ceux saisis pour les essais) |
   | Dans chaque livre de `books` | `operations` (opérations), `attachments` (photos des pièces), `closures` (clôtures) |
   | À la racine | `verifications` (fiches publiques) |

   **À ne pas effacer** : à la racine, `config` et `publicProfiles` (coordonnées publiques) ; dans l'espace de la radio, `members` (membres), `invites` (invitations), `organization` (profil), `branding` (logo, cachet, signatures), `numbering` (numéros de départ), `docSettings` (réglages des documents) et `audit` (journal). Les traces des essais restent dans le journal : l'application ne permet à personne de les effacer.

   - **Le solde est gardé dans le livre : effacer une opération dans la console ne le corrige pas.** Supprimer le livre d'essai lui-même, avec ses `operations`, ses `attachments` et ses `closures`. Ne pas faire d'essai dans un vrai livre : son solde resterait faux.
   - Les nouvelles règles refusent une date qui n'est pas à minuit (UTC). Un document créé avant le plan 5 n'a ni fiche ni les trois conditions : le serveur refuse de le modifier **et de l'annuler**.
3. [ ] **À faire par le propriétaire dans GitHub** : dans la page « Settings » du dépôt, section « General » :
   - passer le dépôt en privé (il contient les modèles avec cachet et signature) : tout en bas, « Danger Zone », « Change repository visibility », puis « Change visibility » ;
   - mettre `main` comme branche par défaut, une fois `main` à jour : « Default branch ».

**Publier, le même jour, dans cet ordre** *(à faire par la personne qui déploie)*
4. [ ] **La version complète, jamais le commit `02269d5` seul** : il refuse la plus grande clôture d'un intérimaire en période (corrigé au commit suivant, `3ffb0f0`).
5. [ ] **Règles et index d'abord** : `firebase deploy --only firestore:rules,firestore:indexes --project livredecaissertcmali`. Attendre que les **deux index** de `documents` soient « Activé » (type + date de création ; date du document + date de création) ; le plan 5 n'en ajoute pas. L'ancienne application ne sait pas écrire les fiches : entre les deux étapes, elle ne peut pas enregistrer de document. De nouvelles règles peuvent mettre jusqu'à 10 minutes à s'appliquer partout : attendre ce temps avant l'étape 7.
6. [ ] **Puis l'hébergement** : `flutter build web --release`, puis `firebase deploy --only hosting --project livredecaissertcmali`.

**Ensuite, avec un livre d'essai, avant d'ouvrir l'application à tous**

Les essais durent plusieurs jours, à cause de l'étape 13. Jusqu'à la fin de l'étape 16, seules les personnes qui font les essais se servent de l'application, sans aucune vraie saisie. Après l'étape 7, ne plus toucher à « Coordonnées publiques » ni à « Numérotation » : ce sont les vraies valeurs.

7. [ ] **Le Directeur prépare l'application, avec les vraies valeurs, avant le premier reçu** :
   - dans « Documents », « Reçus », il saisit le **dernier numéro de reçu utilisé**. Sans lui, aucun numéro n'est proposé ; et dès qu'un reçu existe, ce numéro de départ ne sert plus ;
   - dans « Profil de la radio », il enregistre le cachet et les signatures, puis ouvre « Coordonnées publiques » et publie téléphone, WhatsApp, e-mail, adresse, RCCM et Id. Nat. ;
   - il fait aussi le reste de `docs/premiere-installation.md`, partie 2, étape 3.
8. [ ] **Essayer d'abord UNE vraie vérification.** Créer le livre d'essai, y émettre un reçu et ouvrir son PDF. Son adresse n'est écrite nulle part en clair, elle est seulement dans le code QR : **scanner le code avec un téléphone**, copier le lien, puis l'ouvrir dans une fenêtre de navigation privée. La page doit dire « Document authentique et valide ». La lecture publique sans clé n'est prouvée que sur le serveur d'essai, et les réponses 403 et 404 n'ont pas pu être relevées sur le vrai serveur.
   - *À faire par la personne qui déploie, si la page dit « Vérification impossible » parce que Google refuse la demande sans clé* : ajouter à l'adresse appelée par la page la clé web publique déjà présente dans `lib/firebase_options.dart`, et publier de nouveau l'hébergement.
9. [ ] **Vérifier les autres réponses**, toujours en navigation privée :
    - un identifiant inventé, par exemple `https://livredecaissertcmali.web.app/v/inconnu` : « Document introuvable » ;
    - un reçu annulé : la page le dit annulé ;
    - un document retiré par « Retirer de la vérification » : « La radio a retiré ce document… ».
    - *À faire par la personne qui déploie, si l'une de ces pages dit « Vérification impossible »* : la réponse du vrai serveur diffère de celle attendue ; adapter la page.
10. [ ] Ouvrir `https://livredecaissertcmali.web.app/` : c'est toujours l'application. *À faire par la personne qui déploie* : vérifier les en-têtes d'une adresse `/v/…` : `Content-Security-Policy`, `Cache-Control: no-cache`, `X-Robots-Tag: noindex`, `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`.
11. [ ] **Imprimer une facture et un reçu, et les scanner avec un vrai téléphone.** Imprimer aussi un reçu annulé en noir et blanc : le cachet et la signature y restent sous une marque « ANNULÉ » pâle (16 %) ; vérifier qu'on ne peut pas le prendre pour un reçu valable.
12. [ ] **Essayer les paiements** : encaisser ; annuler (le reçu est annulé aussi, et l'alerte arrive chez le Directeur et le Chargé) ; payer en trop puis accepter ; encaisser à un taux très différent (l'alerte arrive aussi) ; encaisser hors ligne (la facture dit « (non confirmé) » et le reçu sort « PROVISOIRE » jusqu'à l'envoi).
13. [ ] **Essayer l'intérim**, avec un délai de **0 jour** puis de **3 jours** : une saisie envoyée après la fin est refusée à 0 jour ; à 3 jours, elle est acceptée avant la limite et refusée après. Il faut donc attendre plus de 3 jours après la fin de l'intérim pour voir ce dernier refus.
14. [ ] **Remesurer la marge des plus grosses écritures**, avant la purge et avant d'ouvrir l'application à tous *(à faire par la personne qui déploie)*.
    - **Ce qu'il faut** : le livre d'essai, le numéro de départ déjà saisi (étape 7), les plus grands documents permis (100 lignes, textes à leur longueur maximale), des paiements et des reçus, et un intérimaire **en période** (lui redonner une période après l'étape 13) pour ses saisies et sa clôture. Les plus grands cas sont décrits dans `test/rules` ; aucun outil n'est prêt pour les envoyer au vrai projet.
    - **Comment** : la mesure demande de publier pour un moment des règles **modifiées**. Dans une copie du projet, ajouter à la fonction mesurée 13 conditions toujours vraies, 11 pour la clôture (`&& d.status != 'zz'`, ou un autre champ de la même donnée, mais toujours le texte `zz`), publier, **attendre 10 minutes après chaque publication**, puis envoyer la plus grosse écriture. Acceptée, elle a au moins cette marge. Sans cette attente, l'écriture peut être jugée par les anciennes règles et acceptée, sans que rien n'ait été mesuré : Google annonce jusqu'à une minute pour les nouvelles demandes et jusqu'à 10 minutes pour une application complète. Recommencer pour chaque ligne du tableau des marges, ci-dessous, **sauf « Coordonnées publiques »**. Personne d'autre ne se sert de l'application pendant ce temps.
    - **Pourquoi ne pas mesurer « Coordonnées publiques »** : la radio n'en a qu'une fiche, et l'écriture d'essai remplacerait les vrais contacts. Seul l'écran du Directeur l'écrit, et sa marge est large (118 sur le serveur d'essai).
    - **Ne pas ouvrir** si une marge est sous 13, sauf la clôture d'un intérimaire, connue à 11. Faire quand même l'étape 15.
15. [ ] **Remettre ensuite les règles exactes**, même si la mesure a échoué ou s'est arrêtée en route.
    - *À faire par la personne qui déploie*, dans le dossier d'origine du projet : `git diff --exit-code HEAD -- firestore.rules` ne doit rien afficher ; puis `firebase deploy --only firestore:rules --project livredecaissertcmali`. **Attendre 10 minutes après cette publication** avant toute autre écriture : jusque-là, les règles de mesure peuvent encore s'appliquer.
    - **Vérifier** : lancer la même commande une seconde fois. Elle compare le fichier aux règles publiées et doit répondre « latest version of firestore.rules already up to date, skipping upload ».
    - *Sans ces outils* : dans la console Firebase, « Firestore Database », onglet des règles, chercher `zz` dans le texte publié. Il ne doit pas s'y trouver : le vrai fichier ne le contient nulle part. Cela montre que les conditions de mesure sont parties, pas que tout le texte est identique ; seule la commande le prouve.
16. [ ] **Purger ces essais comme à l'étape 2, livre d'essai compris**, puis contrôler les vraies valeurs.
    - **Avant d'effacer** : sur chaque appareil d'essai, se connecter au réseau et attendre qu'aucune saisie ne reste à envoyer. Sinon, une saisie d'essai pourrait encore partir après la purge. Ensuite, dans « Équipe », « Révoquer » les membres d'essai, intérimaire compris.
    - Un reçu ou un document effacé dans la console laisse sa fiche publique : effacer aussi celle de même identifiant dans `verifications`.
    - Le taux de change en vigueur est le plus récent : si un taux d'essai a été saisi, l'effacer dans `rates`, puis vérifier dans l'application que le vrai taux s'affiche.
    - **Détruire les papiers d'essai** : leurs numéros vont resservir pour de vrais reçus et de vraies factures, et leur code mène désormais à « Document introuvable ».
    - **Contrôler** : dans « Coordonnées publiques », les vrais contacts ; dans « Numérotation », les vrais numéros de départ, qui servent de nouveau une fois les essais effacés. Corriger avant d'ouvrir l'application à tous.

**Pour toujours**
17. [ ] **Ne changer ni le nom du site ni le chemin `/v/`** : ils sont imprimés sur les papiers.

### Documents créés avant le déploiement
Ils n'ont pas de fiche, donc pas de code, et rien ne la crée après coup. La vraie base n'en contient aucun à ce jour. S'il en existait un à garder, « Dupliquer » crée un nouveau document complet, avec un **nouveau numéro** ; l'ancien reste lisible, mais ne se modifie plus et ne s'annule plus.

### Couper la page en cas d'abus
*À faire par la personne qui déploie.* Fermer **deux** lectures publiques dans `firestore.rules`, puis publier les règles (jusqu'à 10 minutes pour un effet complet) :
1. `allow get` de `verifications` (les fiches) ;
2. `allow get` de `publicProfiles` (les coordonnées), ouverte à tous. L'identifiant qui y mène est dans chaque fiche : la première règle fermée seule, un programme qui a déjà lu une fiche pourrait continuer à épuiser le quota.

- **Conséquence** : tous les codes déjà imprimés affichent « La radio a retiré ce document », même pour des papiers valables. Prévenir les clients, et ne le faire que si le quota est menacé.
- **Coordonnées** : sans fiche à montrer, la page n'affiche plus les contacts de la radio non plus. Les clients doivent donc la joindre par un autre moyen. Si l'on ne fermait que `publicProfiles`, les fiches resteraient visibles, avec « Contacts indisponibles pour l'instant » (sauf dans les navigateurs qui gardent les contacts, 6 heures au plus).
- **Garder l'accès des membres.** Sans lui, l'application ne lit plus les fiches et ses nouveaux PDF sortent sans code, et le Directeur ne relit plus ses coordonnées. Conditions à écrire à la place de chaque `allow get`, les mêmes que dans le commentaire de `firestore.rules` (lues dans les règles, pas essayées) :
  - coordonnées : `isNotRevokedMember(ws)` ;
  - fiches : `(resource == null && signedIn()) || (resource != null && isNotRevokedMember(resource.data.ws))`.
- **Ne pas garder seulement `isNotRevokedMember(resource.data.ws)`** pour les fiches : une fiche qui n'existe pas n'a pas d'espace, et sa lecture serait refusée même à un membre. L'application ne pourrait plus distinguer « pas de fiche » d'une lecture refusée. Pour un document sans fiche, elle dirait « État de la vérification publique non confirmé par le serveur » au lieu de « Ce document n'a pas de fiche publique… ». Le PDF sort sans code dans les deux cas, jamais avec un code faux. Et si la fiche arrive au serveur juste après ce refus, la page déjà ouverte ne la voit pas : il faut la fermer et la rouvrir pour que le code revienne.
- Avec la condition conseillée, toute personne connectée, même hors de la radio, peut savoir qu'un identifiant n'existe pas, sans rien lire d'autre. Un visiteur sans compte voit « La radio a retiré ce document » même pour un code inventé.
- Rouvrir les deux règles rétablit tout. Il n'a pas été vérifié si une demande refusée compte dans le quota.

### Place qui reste dans les règles

**Lectures par envoi** (plafond fixé à 18), vérifiées par les tests des règles :

| Envoi | Lectures |
|---|---|
| Encaisser | 15 |
| Annuler un paiement avec son reçu | **18**, le plafond |
| Annuler un paiement sans reçu | 15 au calcul des tests, 14 en réalité |
| Accepter un excédent | 2 |
| Émettre le reçu d'un paiement ; en remplacer un ; reçu d'une entrée | 8 ; 9 ; 6 |
| Annuler un reçu seul ; corriger son numéro | 8 ; 8 |
| Créer, modifier ou annuler un document | 8 (6 avant) |
| Transformer un document | 16 (12 avant) |
| Retirer ou rétablir une fiche | 6 |
| Publier les coordonnées | 2 |

**Marges** sous la limite de 1 000 expressions par demande, en conditions simples, avec les plus grands documents et le rôle le plus coûteux. Le plan fixe un minimum de 13. Elles ont été mesurées sur le serveur d'essai pendant la construction (étapes 2, 3 et 5) ; aucun test ne les affiche ni ne les surveille. Les règles mesurées n'ont pas changé depuis ; celle des coordonnées publiques a été remesurée après sa correction.

| Écriture | Marge |
|---|---|
| Facture la plus grande : créer, modifier, annuler | 23, 26, 23 (31, 35, 32 avant le plan 5) |
| Devis le plus grand : créer, modifier, annuler | 24, 27, 25 |
| Fiche d'un document : création, copie, retrait, rétablissement | 115, 125, 105, 104 |
| Paiement : encaisser, annuler sans reçu, annuler avec reçu | 37, 75, 72 |
| Opération : d'un paiement, de son annulation, modification | 14, **13**, **13** |
| Envoi, réception ; annulation d'un transfert | 17, 16 ; 28 |
| Reçu : d'un paiement, d'une entrée | 25, 23 |
| Reçu qui en remplace un : paiement, entrée | 20, 19 |
| Lien du paiement ; reçu annulé avec son paiement | 129 ; 129 |
| Reçu annulé seul ; numéro corrigé | 86 à 94 ; 92 à 94 (selon la mesure) |
| Fiche d'un reçu : création, copie, remplacement | 113, 116, 131 |
| Coordonnées publiques | 118 |
| Clôture soumise par un intérimaire en période | **11** : sous le minimum, inchangée depuis le plan 4 (12 remesurées au plan 4c) |

Avant d'ajouter une condition aux clôtures, aux opérations ou à `canRecordIn`, les alléger. L'annulation d'un paiement avec son reçu ne peut plus rien lire de plus.

## 5. Questions pour le propriétaire

1. **Réimpression après un changement de Directeur** : un ancien reçu réimprimé porte la signature du **nouveau** Directeur, alors que la page publique montre le signataire du jour de l'émission. Le garder ainsi, ou réimprimer les anciens reçus sans signature ?
2. **Cachet et signatures** : les modèles `assets/source/modele_facture.pdf` et `modele_recu.pdf` les montrent, d'où le dépôt à passer en privé (partie 4, étape 3). Mais le projet n'a pas d'images séparées, à fond transparent, que l'application puisse imprimer ; leur place n'a été vue qu'avec des images d'essai. Le moyen prévu : le Directeur enregistre ces images dans « Profil de la radio », puis Android et les ordinateurs les reçoivent et les impriment ; sur le web, elles ne sont pas imprimées. Est-ce bien ainsi que vous voulez les fournir, et qui prépare les images ? Leur position est à vérifier sur le premier PDF réel.
3. **Numéros au 1er janvier** : une série écrite `145/DR-RTCMALI/2026` devient `0001/DR-RTCMALI/2027`. Le changement de présentation, de 3 à 4 chiffres, vous convient-il pour les factures, pro forma et devis ?

**À fournir dans l'application** : le dernier numéro de reçu utilisé, et les coordonnées publiques (partie 4, étape 7), avant le premier reçu.
