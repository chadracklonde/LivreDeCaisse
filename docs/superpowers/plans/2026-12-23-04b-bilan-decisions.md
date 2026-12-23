# Plan 4 — bilan des décisions et des points reportés

> Bilan du plan 4 « Liens » (paiements, « À encaisser », accueil unique), écrit le 23 décembre 2026. Il garde les décisions du propriétaire, celles prises pendant la construction, les points encore ouverts, la relecture finale, ce qu'il faut faire avant la mise en service et les questions qui attendent une réponse. **Rien du plan 4 n'est publié**, ni des plans 2, 2b et 3 ; seul le plan 1 est en ligne.

**Vérifications faites** (commit 1138283) : 1 967 tests de l'application passent et la version web se construit. Les 1 561 tests des règles sont passés au commit fc42230 ; les règles n'ont pas changé depuis. Tout a été fait sur une base simulée ou un serveur d'essai, jamais sur le vrai projet, ni sur un vrai téléphone, ni dans un navigateur.

## 1. Décisions

### Décisions du propriétaire (D1 à D6)

Le plan 2b et le plan 3 ont aussi leurs « D1, D2… » ; celles-ci sont celles du plan 4.

| N° | Ce que vous avez décidé | Comment c'est construit | Ce que ça coûte si c'est faux |
|---|---|---|---|
| D1 | « Même le caissier peut annuler un paiement, mais cela doit envoyer une notification au directeur et au chargé de finances » | Les quatre rôles annulent, dans un livre qui leur est ouvert, avec un motif obligatoire. L'avertissement est une alerte et une pastille **dans l'application** : 30 derniers jours, 50 annulations au plus, « vu » retenu par personne et par appareil | Resserrer une règle et un droit, sans migration |
| D2 | « N'importe quelle facture non annulée […] dans un livre qui leur est ouvert » | Aucun livre d'encaissement sur la facture | Un champ de plus sur la facture et une condition dans les règles |
| D3 | « Tous les membres non révoqués peuvent voir le paiement » | Un livre fermé au lecteur s'écrit « Autre livre » ; son solde reste illisible | Filtrer par livre, et accepter que le Caissier voie des états faux |
| D4 | « Il faut une période de grâce […] jusqu'à ce que le dernier élément sera synchronisé » | Ce qui est saisi pendant l'intérim est accepté jusqu'à **7 jours** après la fin. Remplace « pas de période de grâce » du plan 2b | Changer la constante à deux endroits (`interimGraceMs` dans les règles, `interimSyncGrace` dans l'application) |
| D5 | « Le paiement en trop est d'abord signalé […]. On signale et on va voir si on accepte » | Toujours enregistré, puis « à examiner » ; le Directeur ou le Chargé accepte l'excédent, ou un paiement est annulé. Aucun remboursement automatique | Retirer quatre champs et un bouton |
| D6 | « Quand une facture est en retard, je crois que les notifications peuvent venir pour essayer de rappeler » | Échéance facultative, sinon 30 jours ; alerte dans l'application. Les rappels sur l'appareil sont au plan 6 | Une constante (`defaultDueDays`) |

### Décisions prises pendant la construction (R33 à R53)

Un coût marqué * n'était pas chiffré dans le journal de construction : il est déduit de la décision.

| N° | Ce qui a été décidé | Ce que ça coûte si c'est faux |
|---|---|---|
| R33 | Construire la base en série, puis « Encaisser » et « Voir » en parallèle | Des difficultés de fusion ; il n'y en a pas eu |
| R34 | Afficher l'échéance sur la fiche d'une facture qui en porte une | Aucun |
| R35 | Un excédent accepté ne compte que s'il est dans la devise de la facture ; l'accord se pose sur le paiement actif le plus récent dans cette devise. Sinon, un accord en CDF pouvait cacher un trop-perçu en USD | Aucun (règle plus stricte) |
| R36 | L'annulation est datée par le **serveur**, et l'alerte cherche sur cette date : une horloge de téléphone fausse ne la cache plus | Une clé de plus sur le paiement ; réversible |
| R37 | Sous Windows, une annulation pas encore envoyée est retrouvée par une lecture du cache | Un peu de code en plus |
| R38 | Une facture dont les paiements ne sont pas chargés affiche « Paiements non chargés », jamais « En retard », et ne se modifie pas tant qu'aucun paiement actif n'est connu | Hors ligne, on ne peut pas modifier une telle facture |
| R39 | Répartition des fichiers de test entre les deux parcours | Aucun* |
| R40 | Un espace de travail séparé par parcours, réunis seulement après relecture | Aucun* |
| R41 | Recherche d'un tiers par numéro national (`0812…` = `+243 812…`) et mot « tiers » partout dans le répertoire | Des textes à reprendre* |
| R42 | Un livre choisi pour encaisser n'est jamais remplacé par un autre : s'il disparaît, il faut en choisir un. Texte du taux corrigé : « aucun paiement ne s'enregistre » | Un choix de plus à faire* ; un texte |
| R43 | Petites corrections du répertoire et tests d'échéance groupés avec la tâche suivante | Aucun* |
| R44 | Le paiement va dans le livre **affiché** ; si le seul livre proposé change avant tout choix, il faut choisir | Un choix de plus à faire* |
| R45 | Un fichier de test modifié hors de la liste prévue, accepté | Aucun* |
| R46 | Une facture dont un paiement est imputé dans une autre devise n'est jamais « en retard » : elle est « À vérifier » | Une facture réellement en retard n'apparaît pas dans l'alerte des retards, mais dans celle « à examiner »* |
| R47 | « Paiements non chargés » aussi quand l'appareil ne connaît qu'un paiement annulé | Aucun* |
| R48 | « Encaisser » reste possible hors ligne, avec un avertissement et sans montant proposé | Un trop-perçu signalé plus tard, contre un Caissier bloqué hors ligne |
| R49 | Les alertes « Facture annulée avec un paiement » et « devis expirés » sont montrées à tous les rôles | Deux alertes à réserver aux responsables* |
| R50 | Les factures à paiement d'une autre devise sont comptées dans l'alerte « à examiner », avec leur propre texte | Une alerte à séparer en deux* |
| R51 | Avant l'export d'un PDF aux paiements non confirmés, l'application dit qu'il sort **sans les paiements ni le reste à payer** | Un texte |
| R52 | Un paiement actif dans la devise de la facture, pas encore confirmé par le serveur, compte dans l'état affiché : « Payée » ou « Partiellement payée », sur la fiche et dans la liste. C'est ce que l'appareil a lui-même enregistré ou reçu, et l'écran dit déjà que des paiements peuvent manquer | Si le paiement a été annulé ailleurs, un « Payée » faux jusqu'à la réponse du serveur ; aucun effet sur l'argent |
| R53 | Un paiement dont le taux s'écarte de plus de 5 % du taux du jour enregistré est signalé sur sa ligne et dans une alerte au Directeur et au Chargé des finances. Les règles ne changent pas | Une alerte pour un taux négocié en toute régularité ; sans elle, une facture pouvait être soldée presque sans argent, à l'insu des responsables |

## 2. Points encore ouverts

Aucun n'a été jugé bloquant pendant la construction.

### Honnêteté des chiffres et de l'argent
- **Un paiement illisible** a son propre message sur la fiche de la facture, mais encore un message général dans le refus de modification, la liste et la feuille « Encaisser ». Si, en plus, la réponse n'est pas confirmée, la fiche ne dit plus qu'il peut manquer des paiements.
- **« Peut-être en retard »** peut s'afficher un instant entre la réponse de l'appareil et celle du serveur.
- **Liste d'annulations pleine** (50) dont toutes les lignes sont déjà vues ou faites par soi : l'accueil n'affiche rien ; seule la page dit que d'autres peuvent exister.
- **Annulations toutes illisibles** : l'accueil le dit, mais la page n'est pas accessible depuis cette phrase.
- **Lecture des clôtures à valider en échec** : l'accueil le dit, mais ne réessaie pas.
- **Saisie perdue** : la feuille « Encaisser » se ferme avant la réponse. Si la facture a changé entre-temps, le paiement est refusé et se ressaisit ; « Saisies refusées » en garde le détail (montant imputé dans l'autre devise, mode, payeur, note). Une annulation refusée ne garde pas son motif. Hors ligne, un changement de numéro ou de client de la facture suffit à le faire refuser.
- **Accord déjà donné** : la question « Payé en trop » dit encore qu'un responsable devra examiner l'excédent, même quand l'accord le couvre (cas rare).
- **Écart de taux de plus de 5 %** : l'avertissement donné pendant la saisie peut venir du seul arrondi sur un très petit montant. Il ne bloque jamais. L'alerte aux responsables, elle, ignore ces arrondis.
- **Alerte d'écart de taux** : elle ne porte que sur les documents chargés, et son texte (« N factures avec un paiement à écart de taux ») ne dit pas « à examiner ». Elle ne s'éteint pas par un accord (question 8).
- **Paiement en attente d'envoi** : il rend provisoires, jusqu'à la réponse du serveur, toutes les factures lues avec la sienne (30 au plus).
- **Ce que les règles ne contrôlent pas** : que l'excédent accepté est le vrai, que le montant imputé suit le taux, que la contre-écriture est datée du jour, que la devise d'une facture déjà payée ne change pas, que l'échéance tombe à minuit. L'application s'en charge, sauf pour le taux : le montant imputé se corrige à la main, et l'écart est signalé (R53). L'accord posé sur « le plus récent » ne voit que les paiements connus de l'appareil.
- **Heure de l'appareil** : un téléphone en avance de plus d'un jour ne peut ni encaisser, ni annuler, ni accepter un excédent. La date d'annulation donnée par l'appareil peut être fausse ; la page « Paiements annulés » montre les deux dates si elles diffèrent de plus de 5 minutes.
- **Délai de l'intérim** : une horloge reculée permet encore de saisir pendant les 7 jours ; révoquer le membre coupe tout de suite. Changer son rôle ou déplacer le début de sa période après ses saisies les fait refuser.

### Confort d'utilisation
- Plusieurs factures à examiner : l'alerte ouvre la liste des documents sans filtre (question 5).
- Dans le livre, l'entrée d'un paiement **déjà annulé** dit encore « annulez le paiement depuis la facture ». Une seconde annulation est refusée.
- Quand une facture ne se modifie pas à cause d'une annulation en attente d'envoi, le message dit que les paiements ne sont « pas encore chargés » ; « pas encore confirmés » serait exact (`document_detail_page.dart:45`).
- Pas d'accès permanent à « Paiements annulés » (question 1).
- Une facture « À vérifier » porte aussi son état de règlement (« En attente », par exemple), et les deux pastilles ne sont pas dans le même ordre sur la fiche et dans la liste.
- Avec « Tous les types », le filtre de statut ne propose ni « Partiellement payée », ni « Payée », ni « En retard » : il faut d'abord choisir « Facture ».
- Recherche par téléphone : « 08 » trouve tout numéro qui contient un 8 ; « +243 0812… » ne trouve pas « 0812… ».
- Taper à la main le nom exact d'un fournisseur sur une facture la lie à ce tiers (à reprendre au plan 6).
- Le répertoire dit encore « Le nom du client… » dans ses messages d'erreur.

### Tests et vérifications
- La base simulée n'applique pas les règles : les refus de bout en bout sont simulés. Les règles sont testées à part.
- La requête des clôtures à valider n'a pas été essayée contre les vraies règles ; celle des annulations l'a été sur le serveur d'essai, pas dans l'application.
- L'attente de confirmation d'un paiement n'est prouvée que sur une base simulée.
- La lecture du cache sous Windows, l'encaissement hors ligne et la mise en page n'ont pas été essayés sur un vrai appareil.
- Marges et lectures des règles mesurées sur le serveur d'essai seulement.
- Le branchement dans `main.dart` qui libère les annulations en cours à la déconnexion n'a pas besoin de test pour ne pas être oublié : le paramètre `onWiped` est obligatoire, et retirer la ligne est une erreur de compilation.
- Sans test : la fermeture de la fiche pendant l'attente des paiements ; une facture à l'ancien format dans les dépôts ; l'ordre de deux paiements du même jour dans le PDF. La première lecture du cache sous Windows n'est pas couverte par les essais de robustesse.
- Le test du message « livres non chargés » n'a jamais été vu en échec pour sa propre raison.
- Le test de bout en bout des paiements attend de vraies durées de 20 ms et ne calcule « aujourd'hui » qu'une fois : il peut échouer s'il tourne au passage de minuit.
- Les tests qui lisent le texte des PDF sont sautés si `pdftotext` manque.

### Mise en page du PDF
- Cas extrême (une seule ligne de 300 caractères, remise, mention de 5 lignes, plus de 5 paiements, excédent accepté et paiement d'une autre devise) : les signatures descendent d'environ 20 points dans le pied de page. À corriger dans `doc_table.dart` ou `paginate.dart`.
- Paiement « Mobile money » d'environ 10 millions FC ou plus : le libellé dépasse d'environ 2 points sur la colonne P.U ; il reste lisible.

### Architecture
- **Déplacement d'une opération** : `OperationRepository._moving` garde en mémoire les déplacements en cours, même si la déconnexion efface l'écriture. Le même défaut a été corrigé pour les annulations de paiement, pas ici. Sans suite en pratique : après l'effacement, l'application demande un redémarrage, qui vide cette mémoire.
- **Règles presque pleines** : la soumission d'une clôture par un intérimaire n'a plus que 11 conditions de marge sur la limite de 1 000. L'alléger avant d'ajouter une condition aux clôtures ou à `canRecordIn`.
- **Lectures par envoi** (plafond fixé à 18) : encaisser 15, annuler 14, accepter un excédent 2. C'est la place qui reste pour les reçus du plan 5.
- **Quota gratuit** : ouvrir les documents avec 150 factures lit jusqu'à 150 documents, plus tous leurs paiements.
- La fiche ne revérifie pas le droit de modifier après l'attente des paiements (le dépôt le contrôle), et la devise est bloquée ou non à l'ouverture du formulaire.
- Reste sans effet : deux commentaires parlent encore d'acompte (`quote_pdf.dart`, `doc_table.dart`).

## 3. Relecture finale de la branche

La branche entière a été relue (de 7814cc5 à 1aff90d) : aucun défaut critique, deux défauts importants. Ils ont été corrigés en une vague (de 99718bd à 1138283), relue à son tour sans nouveau défaut important.

### Défauts importants, corrigés
- **I1 — Un paiement en attente d'envoi passait pour confirmé.** Un paiement que le serveur n'avait pas encore accepté pouvait être imprimé sur le PDF remis au client (« Payé le… », « Reste à payer 0 »), puis être refusé. Désormais, tant qu'une écriture attend (`hasPendingWrites`), les paiements comptent comme non confirmés : ils ne s'impriment pas, et la fiche dit « provisoire ».
- **I2 — Une facture pouvait être soldée presque sans argent, sans que personne ne le sache.** Exemple : 1 000 FC reçus, 1 000 $ retirés de la facture. L'avertissement n'était montré qu'à la personne qui saisit. Désormais (R53), l'écart est écrit sur la ligne du paiement, pour tous, et une alerte à l'accueil prévient le Directeur et le Chargé des finances, avec les numéros des factures (cinq au plus). Ce qui reste possible : question 7.

### Mineurs corrigés
- **M1** : « Voir plus » dans « À encaisser », pour lire les factures plus anciennes ; les chiffres de l'accueil s'élargissent avec.
- **M2** : le PDF officiel d'une facture aux paiements non confirmés porte « Paiements non joints à cette copie. »
- **M4** : un paiement refusé garde le détail de la saisie.
- **M5** : dans le livre, l'entrée d'un paiement dit de l'annuler depuis la facture.
- **M6** : une opération modifiée garde son lien avec le paiement (`paymentId`).
- La constante `msgPaymentsMayMiss` s'appelle maintenant `msgPaymentsUnconfirmedExport` ; les PDF aux paiements en erreur ou illisibles sont testés.

### Tri des points restants
Aucun ne devait être corrigé avant la fusion. Le détail est en partie 2.

| Groupe | À corriger plus tard | Accepté tel quel |
|---|---|---|
| Règles | Date de la contre-écriture non contrôlée (M3), avec le prochain changement des règles ; marge de 11 des clôtures, à alléger avant le plan 5 | Échéance pas forcément à minuit ; motif fait d'espaces insécables, refusé par l'application ; téléphone en avance de plus d'un jour refusé ; commit 02269d5 à ne pas publier seul |
| Argent et données incertaines | Question « Payé en trop » malgré un accord ; textes d'un paiement illisible ; feuille fermée avant un refus ; devise bloquée ou non à l'ouverture du formulaire | Avertissement de 5 % sur de très petits montants ; montant proposé au-delà du maximum, refusé à l'enregistrement ; date d'annulation de l'appareil parfois fausse ; « Payée » avant confirmation (R52), à l'écran seulement ; « peut-être en retard » affiché un instant |
| Accueil et alertes | Liste non filtrée quand plusieurs factures sont à examiner ; accès permanent à « Paiements annulés », qui réglerait aussi le cas des annulations toutes illisibles ; clôtures non relues après un échec | Liste pleine de 50 annulations déjà vues, sans pastille |
| Répertoire | Nom exact d'un fournisseur qui lie la facture à ce tiers (plan 6) | Limites de la recherche par téléphone ; mot « client » restant |
| PDF | Signatures dans le pied de page (cas extrême) ; test de l'ordre de deux paiements du même jour | Libellé « Mobile money » trop long de 2 points |
| Tests et code | Lecture du cache à essayer sur un vrai Windows avant d'y publier ; attentes réelles de 20 ms et passage de minuit ; commentaires « acompte » | Anciennes factures non testées, à condition que les plans 2 et 3 n'aient jamais été publiés ; fiche fermée pendant l'attente ; droit de modifier non revérifié ; ordre des pastilles ; `_moving` |

## 4. Avant de déployer

Rien ne se publie sans l'accord explicite du propriétaire.

1. [ ] **Vérifier que rien des plans 2, 2b et 3 n'est en ligne** : les factures ont changé de format sans migration, et une facture à l'ancien format serait illisible.
2. [ ] **Publier la version complète**, jamais le commit `02269d5` seul : il refuse la plus grande clôture d'un intérimaire en période (corrigé au commit suivant, `3ffb0f0`).
3. [ ] **Règles et index d'abord** : `firebase deploy --only firestore:rules,firestore:indexes --project livredecaissertcmali`. Attendre que les **deux index** de `documents` soient « Activé » (type + date de création ; date du document + date de création). Le plan 4 n'en ajoute pas.
4. [ ] **Ensuite l'hébergement** : `flutter build web --release`, puis `firebase deploy --only hosting --project livredecaissertcmali`.
5. [ ] **Essayer** avec des données d'essai : encaisser, annuler (l'alerte arrive chez le Directeur et le Chargé), payer en trop puis accepter, encaisser à un taux très différent (l'alerte arrive aussi), encaisser hors ligne, une saisie d'intérim envoyée après la fin.
6. [ ] **Purger les données d'essai** dans la console Firebase (paiements, opérations, livres d'essai, documents, tiers, articles), avant la vraie saisie. Le solde est gardé dans le livre : effacer une opération dans la console ne le corrige pas.
7. [ ] **À faire par le propriétaire dans GitHub** : mettre `main` comme branche par défaut (Settings → Branches), une fois `main` à jour, et passer le dépôt en privé (il contient les modèles avec cachet et signature).

## 5. Questions pour le propriétaire

1. **« Paiements annulés »** : une fois les annulations vues, l'alerte disparaît et la page avec elle. Voulez-vous un accès permanent à cette page ?
2. **PDF remis au client** : un paiement imputé dans une autre devise s'y imprime « non déduit : à vérifier », alors qu'un excédent à examiner (D5) n'y figure pas, car c'est une question interne. Garder cette ligne ou la retirer aussi ?
3. **50 annulations au plus** dans l'alerte et la page ; au-delà, elles sont seulement sur la fiche de chaque facture. Est-ce suffisant ?
4. **7 jours** pour envoyer les saisies d'un intérim terminé : est-ce la bonne durée ?
5. **Factures à examiner** : quand il y en a plusieurs, voulez-vous une ligne par facture à l'accueil, au lieu d'une alerte groupée ?
6. **« Payée » avant la réponse du serveur** (R52) : une facture réglée par un paiement que le serveur n'a pas confirmé s'affiche « Payée ». Garder cela, ou écrire « Payée (non confirmé) » ? Le PDF, lui, n'imprime pas ce paiement.
7. **Application modifiée** : l'écart de taux se mesure contre le taux que l'appareil enregistre avec le paiement. Une personne qui modifierait l'application pourrait y mettre un faux taux, et rien ne se verrait. Seule une limite dans les règles l'empêcherait ; il faut d'abord y remesurer la place (11 conditions de marge pour les clôtures). L'accepter, ou le prévoir au prochain changement des règles ?
8. **Taux négocié** : l'alerte d'écart de taux n'a pas d'état « accepté ». Un taux négocié en toute régularité y reste jusqu'à l'annulation du paiement, ou jusqu'à ce que la facture sorte des documents chargés. Voulez-vous pouvoir l'accepter, comme un excédent ?
