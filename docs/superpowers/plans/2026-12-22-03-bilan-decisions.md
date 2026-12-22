# Plan 3 — bilan des décisions et des points reportés

> Bilan du plan 3 « Documents », écrit le 22 décembre 2026. Il dit ce qui est construit, les décisions prises à votre place (et comment revenir dessus), ce qui reste à surveiller, et ce qu'il faut vérifier avant la mise en service. **Rien du plan 3 n'est encore publié** ; seule une version du plan 1 est en ligne (voir partie 4). À relire avant la mise en service, avec les bilans des plans 2 et 2b.

## 1. Ce que le plan 3 apporte

1. Un onglet **Documents** pour les factures, les factures pro forma et les devis (états de besoin), en USD ou en CDF.
2. Un **numéro proposé automatiquement** qui prolonge la série de chaque type (146 après 145), repart à 1 au nouvel an et reste modifiable.
3. Un **PDF A4** calqué sur votre modèle de facture : logo, encadré légal, tableau, total en lettres, deux signataires, cachet, pied de page ; à partager, imprimer ou enregistrer.
4. Des **devis à rubriques** (A, B…) avec sous-totaux, total général et date de validité.
5. Les **transformations** : devis en pro forma ou en facture, pro forma en facture ; et la copie, y compris « pour le mois suivant ».
6. Un **répertoire de clients et d'articles**, proposé pendant la frappe.
7. Des chiffres par devise (encaissé, à encaisser, chiffre d'affaires du mois), une recherche sans accents et des filtres.
8. L'**annulation sans suppression** : un document annulé garde son numéro et son PDF porte « ANNULÉE ».
9. Le **travail hors ligne**, avec une copie gardée sur l'appareil : un document refusé par le serveur se retrouve dans « Documents refusés ».
10. La **version web sort les PDF sans cachet ni signatures**.

**Vérifications faites** : 1 500 tests automatiques de l'application et 1 171 tests des règles de sécurité passent, et la version web se construit. Tout cela a été fait sur une base simulée ou un serveur d'essai, jamais sur le vrai projet ni sur un vrai téléphone.

## 2. Décisions prises à votre place

### Décisions de conception (D1 à D10)

D10 vous a été soumise et vous avez délégué le choix. Les neuf autres vous ont été présentées et ont été appliquées par défaut, sans réponse point par point : vous pouvez encore les contester. Attention, le plan 2b avait aussi des décisions « D1 à D6 » ; celles-ci sont celles du plan 3.

| N° | Ce qui a été décidé | Pourquoi | Ce que coûte une erreur | Comment revenir en arrière |
|---|---|---|---|---|
| D1 | Tous les membres non révoqués lisent les documents ; seuls le Directeur et le Chargé des finances les créent, les modifient, les annulent et ouvrent le répertoire | Le caissier devra retrouver une facture pour l'encaisser | Un caissier voit des montants que vous vouliez réserver | Restreindre la lecture dans les règles et masquer l'onglet |
| D2 | Un document ne se supprime jamais, il s'annule | Votre numérotation doit rester sans trou | Un document créé par erreur reste visible, marqué annulé | Ajouter un droit de suppression dans les règles (déconseillé) |
| D3 | Le serveur contrôle l'auteur, la forme et le total maximum, mais pas chaque ligne | Les règles gratuites ne savent pas parcourir une liste | Un membre autorisé, avec une application modifiée, enregistre une ligne fausse ; il pouvait déjà fausser une facture en la modifiant | Il faudrait du code sur un serveur, donc une offre payante |
| D4 | L'unicité du numéro est contrôlée par l'application, pas par le serveur | Il faut pouvoir créer un document hors ligne | Deux documents portent le même numéro jusqu'à correction ; ils sont signalés « Doublon » | Réserver chaque numéro sur le serveur, ce qui interdit la création hors ligne |
| D5 | Un devis transformé perd ses rubriques et ses sous-totaux ; il passe à « Accepté » | Une facture n'a pas de rubriques sur votre modèle | Le client ne retrouve pas le découpage du devis | Modifier la transformation (petit changement) |
| D6 | L'acompte est un seul montant | Les paiements arrivent au plan 4 | Deux acomptes doivent être additionnés à la main d'ici là | Remplacé d'office au plan 4 |
| D7 | Au nouvel an, `145` repart à `1` et `0150` à `0001` | Garder l'écriture de chaque série | Le premier numéro de l'année n'a pas la forme voulue | Corriger le numéro à la main : la suite s'appuie dessus |
| D8 | QR code, assistant de saisie, exports, sauvegarde, verrouillage, mises à jour et paiements restent hors de ce plan | Livrer d'abord des factures utilisables | Vous attendez ces fonctions plus longtemps | Changer l'ordre des plans 4 à 7 |
| D9 | Trois réglages communs à toute la radio (montant en lettres, trait de clôture, mention de signature) ; PDF en A4 alors que votre modèle est au format Letter | Un seul endroit à régler ; A4 est le format prévu au cahier | Les PDF n'ont pas exactement les proportions de l'original | Réglages modifiables dans l'application ; format de page à changer dans le programme |
| D10 | Un document non confirmé est gardé en entier sur l'appareil, et montré s'il est refusé | Une facture faite hors ligne ne doit pas disparaître sans bruit | Du travail en plus, sans effet sur le reste | Retirer la page « Documents refusés » |

### Décisions prises pendant la construction (R1 à R32)

| N° | Ce qui a été décidé | Pourquoi | Ce que coûte une erreur | Comment revenir en arrière |
|---|---|---|---|---|
| R1 | Un document annulé ne se copie pas et ne se transforme pas | Un document annulé est figé | Il faut ressaisir la facture à la main | Autoriser la copie d'un document annulé |
| R2 | Le serveur exige aussi un nom de client sur une facture et une pro forma (pas sur un devis) | Même exigence que l'application | Aucun | Retirer la condition des règles |
| R3 | Les parties sensibles (règles, argent, PDF, file hors ligne) ont été confiées au modèle d'IA le plus fort parmi ceux employés, les autres à un modèle plus léger | Aller vite sans risquer l'essentiel | Aucun sur l'application ; voir aussi R25 | Sans objet |
| R4 | Un seul composant (`printing`) pour partager et imprimer ; l'enregistrement passe par celui qui servait déjà aux images | Moins de composants à entretenir | Aucun | Ajouter un autre composant de partage |
| R5 | Une copie repart sans acompte ; les montants de moins d'un dollar se lisent « cinquante cents » ; une copie n'a pas d'identité avant son enregistrement ; un document transformé en devis forme une seule rubrique | L'acompte appartient à la facture d'origine | Vous vouliez peut-être recopier l'acompte | Changement d'une ligne |
| R6 | L'heure de création est celle de l'appareil, comme pour les opérations de caisse | Un document fait hors ligne doit compter tout de suite dans la numérotation | Un appareil mal à l'heure fausse le numéro proposé (modifiable, doublons signalés) | Passer à l'heure du serveur |
| R7 | Une date de création très en avance n'est pas refusée | Ne pas bloquer le travail hors ligne | Un appareil réglé dans le futur sert de référence à la numérotation jusqu'à cette date | Ajouter une limite dans les règles |
| R8 | On peut fournir le numéro au moment de transformer ou de copier | Sinon le bouton restait bloqué quand le numéro manquait ou était pris | Aucun | Sans objet |
| R9 | De pro forma à facture, la remise est reprise ; l'acompte repart à zéro | Le client a accepté le prix remisé | Vous préfériez peut-être ressaisir la remise | Changement d'une ligne |
| R10 | Pour vérifier un numéro, l'application ne demande au serveur que ce numéro exact | Ne pas relire toutes les factures, le quota gratuit étant limité | Une variante d'espaces ou de majuscules peut passer ; elle est signalée ensuite | Relire tous les documents du type |
| R11 | Le PDF d'un document annulé porte une grande mention en travers | Un PDF annulé ne doit pas passer pour valable | Aucun | Retirer la mention |
| R12 | « ANNULÉE » sur une facture ou une pro forma, « ANNULÉ » sur un devis | Accord grammatical | Aucun | Changement d'un mot |
| R13 | Chaque lecture du profil doit dire si elle demande le cachet et les signatures | Un oubli aurait mis le cachet dans un PDF du web | Aucun. À savoir : l'écran « Profil de la radio » les affiche aussi sur le web, pour que le Directeur puisse les gérer | Interdire la gestion du cachet sur le web |
| R14 | Une rubrique sans nom n'imprime pas de titre vide | Éviter un « A. » seul sur le devis | Aucun ; le formulaire exige de toute façon un nom | Sans objet |
| R15 | La touche Entrée ne choisit une proposition que si l'on s'est déplacé avec les flèches | Taper « Étoile » puis Entrée aurait pu écrire « Étoile ONG » | Un geste de plus au clavier | Rétablir le choix automatique |
| R16 | Le formulaire distingue un nom tapé d'un nom choisi dans le répertoire | Ne pas relier une facture au mauvais client | Aucun | Sans objet |
| R17 | Un répertoire illisible affiche « non chargés », jamais « Aucun client » | Ne pas laisser croire que les clients ont disparu | Aucun | Sans objet |
| R18 | Le nouveau document est identifié dès son envoi, sans attendre le serveur | Permettre de l'ouvrir aussitôt, même hors ligne | Aucun | Sans objet |
| R19 | Une unité d'article ne commence pas par un chiffre (« 500 g » est refusé : mettre 500 en quantité et « g » en unité) | « 1 » et « 500 g » se lisaient 1 500 g, et le total était faux | Des unités comme « 2x4 » sont refusées aussi | Séparer quantité et unité en deux champs |
| R20 | Tous les membres non révoqués lisent les réglages des documents | Le PDF d'un caissier doit être identique à celui du Directeur | Un caissier voit trois réglages sans secret | Réserver de nouveau la lecture dans les règles |
| R21 | On ne peut pas enregistrer les réglages tant qu'ils n'ont pas été lus | Sinon des valeurs par défaut écrasaient les vraies | Hors ligne, il faut parfois attendre le réseau | Sans objet |
| R22 | La fiche d'un document suit le document lui-même, pas la liste | Un document annulé ailleurs gardait ses boutons | Une lecture de plus par fiche ouverte | Sans objet |
| R23 | Avant d'exporter, l'application attend brièvement le profil ; s'il manque, elle propose « Réessayer » ou « Exporter quand même ». Un intérimaire hors période sort un PDF sans cachet ni signatures | Un document officiel ne doit pas partir incomplet sans qu'on le sache ; le cachet reste protégé | Hors ligne, le premier export attend jusqu'à 3 secondes | Raccourcir l'attente |
| R24 | Hors du web, un profil non confirmé par le serveur et sans cachet ou sans signature compte comme incomplet | Un PDF partait sans cachet et sans avertissement | Une question de trop si vous n'avez pas de cachet et travaillez hors ligne | Assouplir la condition |
| R25 | Le modèle d'IA demandé pour la fin du plan (« fable ») exigeait des crédits payants ; « opus », le plus fort disponible sans frais, l'a remplacé | Contrainte de coût zéro | Une relecture peut-être un peu moins poussée | Refaire la relecture avec l'autre modèle, à vos frais |
| R26 | Une copie abîmée sur l'appareil est montrée comme « Document illisible » et ne s'efface qu'à la main | La cacher aurait fait croire que tout allait bien | Une ligne incompréhensible à fermer | Sans objet |
| R27 | Si l'appareil ne peut pas garder de copie (mémoire pleine, par exemple), l'application prévient et conseille d'exporter le PDF | Ne pas annoncer comme gardé ce qui ne l'est pas | Un avertissement de plus | Retirer l'avertissement |
| R28 | Une personne dont l'accès est retiré voit combien de documents restent sur l'appareil, mais ne peut pas les lire | Retirer un accès doit vraiment le retirer | Ces documents ne servent que si l'accès est rendu | Ajouter une page de lecture (contraire au retrait d'accès) |
| R29 | Trois petites corrections finales n'ont pas eu de relecture séparée ; la relecture d'ensemble du plan doit les couvrir | Elles ne changeaient surtout que des phrases | Une formulation maladroite | Sans objet |
| R30 | La tâche 12 (documentation seule) n'a pas eu de relecture séparée ; la relecture finale de la branche l'a couverte | Aucun code n'y changeait | Une inexactitude de documentation trouvée une étape plus tard | Sans objet |
| R31 | Une seule vague de corrections après la relecture finale, puis une seule relecture ciblée | Ne pas enchaîner les relectures sans fin | Un défaut résiduel vous serait signalé à la fin | Demander une relecture de plus |
| R32 | Deux petits défauts de l'avertissement de changement de devise laissés tels quels | Pas de seconde vague de corrections après la relecture finale ; ils ne touchent aucune donnée enregistrée | Un acompte ou une remise saisi avant tout prix, puis une devise changée, serait lu dans la nouvelle devise sans avertissement (les totaux affichent le nouveau symbole et l'enregistrement exige une ligne chiffrée) | Réactiver l'avertissement quand un acompte ou une remise est déjà saisi, et le remettre à zéro quand les prix sont vidés (`document_form.dart`, lignes 624-629 et 1017-1024) |

## 3. Ce qui reste à décider ou à surveiller

**À décider par vous**
- Les décisions D1 à D9 ci-dessus, si l'une ne vous convient pas.
- **Coordonnées à imprimer** : vos deux modèles ne donnent pas les mêmes (siège, téléphones, e-mails, site). Le PDF reprend celles du profil de la radio. La ligne « Poste : B.P. 47 » du modèle n'a pas de champ à elle : elle n'est pas imprimée.
- **Modèles de pro forma et de devis** : dérivés de la facture, faute de modèle fourni.
- **Transfert entre deux caissiers** (plan 2b) : on ne peut envoyer que vers un livre auquel on a accès ; vous avez choisi de partager le livre plutôt que d'ouvrir le transfert.
- **Dépôt à passer en privé** : vous avez prévu de le faire avec la construction de l'application ; vos modèles, avec cachet et signature, y sont d'ici là.

**À surveiller**
- **Lectures des règles** : le serveur refuse un envoi qui demande plus de 20 vérifications ; nous nous arrêtons à 18 pour garder une marge de deux. L'envoi le plus lourd des documents, une transformation, en demande 12. Celui de toute l'application reste l'annulation d'un transfert (plan 2b), à 18 : on ne peut plus rien y ajouter.
- **Longueur des règles** : le serveur s'arrête après 1 000 opérations de calcul. Il reste de la place pour environ 35 conditions simples sur les documents, d'après une mesure sur le serveur d'essai. Ce message (« maximum of 1000 expressions ») apparaît dans son journal pour certaines écritures de toute façon refusées. À mesurer de nouveau si le plan 4 ajoute des conditions.
- **Version web** : elle se construit, mais n'a pas été essayée dans un navigateur. L'aperçu du PDF y charge un composant depuis un site extérieur (unpkg) : sans connexion, l'aperçu est indisponible et les montants restent affichés.
- **Copies gardées sur l'appareil** : effacer les données du navigateur ou de l'application les efface aussi. Sur le web, deux onglets ouverts ne voient pas la même file avant rechargement.
- **Ordinateur partagé** : se déconnecter efface la base locale, mais pas les copies des documents que le serveur n'a pas confirmés ou a refusés. Ces documents de la radio restent sur l'appareil, navigateur compris, jusqu'à la confirmation du serveur ou jusqu'à ce que leur auteur les ferme. L'application ne les montre qu'au même membre, une fois reconnecté ; mais ils ne sont pas chiffrés, et une personne qui sait fouiller les données du navigateur pourrait les lire. La liste des opérations de caisse non confirmées ou refusées (livre, libellé, montant, date) reste de la même façon. Sur un ordinateur partagé, attendre la confirmation avant de se déconnecter.
- **Chargé des finances** : si sa modification est recouverte par celle d'un autre avant la réponse du serveur, elle peut rester « en attente de confirmation » jusqu'à ce qu'il la ferme, car seul le Directeur lit le journal qui permettrait de trancher.
- **Photos de pièces justificatives** (plan 2b) : elles ne sont jamais supprimées et l'espace gratuit est de 1 Go.
- **Répertoire** : rien n'empêche d'y ajouter deux fois le même nom de client.

## 4. Avant de déployer

Rien du plan 3 n'est publié, et **rien ne le sera sans votre accord explicite**.

**Une version du plan 1 est déjà en ligne** depuis le 21 décembre 2026, à l'adresse https://livredecaissertcmali.web.app : connexion, équipe et profil de la radio, sans la caisse (plans 2 et 2b) ni les documents (plan 3). **À confirmer par vous dans la console Firebase** (Firestore Database) : le document `config/app` existe, et le seul Directeur dans `members` est bien vous. Une vérification rapide suffit : une fois l'espace de la radio créé, plus personne ne peut refaire la première installation. Si `config/app` n'existe pas, faites cette installation sans attendre (`docs/premiere-installation.md`, partie 2).

1. **Votre accord**, sur ce bilan et sur les vérifications en attente des plans 2 et 2b (jamais publiés non plus).
2. **Règles et index d'abord** : `firebase deploy --only firestore:rules,firestore:indexes --project livredecaissertcmali`.
3. **Attendre que les deux index** de la collection `documents` soient « Activé » dans la console Firebase (Firestore Database, onglet Index) : type + date de création, et date du document + date de création. Sans eux, la liste et le numéro proposé ne fonctionnent pas.
4. **Ensuite seulement l'hébergement** : `flutter build web --release`, puis `firebase deploy --only hosting --project livredecaissertcmali`.
5. **Vérifier sur le vrai projet**, avec des données d'essai :
   - [ ] créer une facture, la marquer payée, la remettre en attente, puis l'annuler ;
   - [ ] transformer un devis en facture : le devis passe à « Accepté » ;
   - [ ] ouvrir le PDF sur Android, Windows, Mac et web, et le comparer à `assets/source/modele_facture.pdf` ;
   - [ ] sur le web, vérifier qu'il n'y a **ni cachet ni signature** ;
   - [ ] avec un compte de Caissier : il lit la liste et sort un PDF, sans aucun bouton pour créer ou modifier ;
   - [ ] **document refusé** : un Chargé des finances d'essai se met hors ligne et crée une facture ; le Directeur le passe Caissier ; à la reconnexion, la facture doit apparaître dans « Documents refusés », avec sa raison et son PDF « BROUILLON » ;
   - [ ] redémarrer l'application hors ligne avec un document en attente, puis reconnecter.
6. **Purger les essais.** Un document ne se supprime pas depuis l'application : effacer les documents, clients et articles d'essai dans la console Firebase. Sinon, ils restent dans la liste et la numérotation continue à partir d'eux.
7. **Saisir les vrais numéros de départ** (Documents, menu « Clients, numérotation et réglages », « Numérotation »), après la purge : ils ne servent que tant qu'aucun document de ce type n'existe.

## 5. Mineurs reportés

Tous les petits points notés pendant la construction, avec leur état. Aucun ne bloque la mise en service. Cette partie s'adresse surtout à la personne qui reprendra le programme.

### Modèle et calculs (tâche 1)
- Les fichiers `lib/domain/document.dart` et `document_math.dart` s'importent l'un l'autre.
- Les plafonds de texte (titre 120, objet 300, introduction 500, nom de rubrique 120) ont été choisis sans vous ; tous ne sont pas testés à leur limite côté application.
- `validate` accepte une rubrique vide ou sans nom ; le formulaire, lui, les refuse (`lib/ui/quote_sections_editor.dart`).
- L'expiration d'un devis (`isExpired`) est testée avec des nombres arbitraires, pas de vraies dates.
- Sur le web, un nombre comme 9500,0 ne se distingue pas d'un entier à la lecture (`Document.fromMap`).
- Conversion des dates de création : *réglé* par R6.

### Numérotation, lettres et copies (tâche 2)
- Une date de création absente compte comme la plus ancienne (`lib/domain/numbering.dart`) : *sans effet depuis R6*, elle est toujours remplie.
- La valeur `-1 << 62` de `numbering.dart` est une écriture fragile une fois traduite pour le web.
- La recherche sans accents ne traite pas œ, æ, ñ ni ÿ (`foldText`, `lib/domain/document_ops.dart`).
- Tests des copies avec remise et acompte : *ajoutés en partie* avec R9.
- Quelques nombres en lettres ne sont pas testés : 100 000, 1 000 080, 80 000 000, 200 000 000, 1 000 000 000.
- « DÉCEMBRE » en capitales devient « Janvier » dans la copie du mois suivant (`lib/domain/month_labels.dart`).
- Une faute de frappe du texte de la tâche (« ngo » pour « ong ») a laissé une recherche de plus dans `test/domain/document_ops_test.dart` ; sans effet.
- Titre vide d'une rubrique sans nom : *réglé* par R14 et par le formulaire.
- Auteur recopié de l'original dans un brouillon : *réglé*, le dépôt impose toujours l'auteur réel (`lib/data/document_repository.dart`).

### Règles de sécurité (tâche 3)
- Journal : « Document créé » au lieu d'une phrase comme « a créé un document » (`lib/ui/audit_page.dart`).
- Une date de création très en avance est acceptée (R7).
- Le serveur accepte un nom de client ou un numéro fait seulement d'espaces ; l'application les refuse.
- Le serveur n'exige pas que la date de validité soit à minuit ; l'application l'écrit toujours ainsi.
- Le plafond de 100 articles sur l'ensemble des rubriques n'est pas contrôlé par le serveur (D3).
- La marge de calcul des règles (environ 35 conditions) n'a été mesurée que sur le serveur d'essai.
- Essais de robustesse des règles : deux conditions retirées volontairement n'étaient pas détectées ; l'une a reçu un test, l'autre est sans effet.

### Répertoire et réglages (tâche 4)
- Pour le numéro proposé, un numéro de départ absent, non lu ou abîmé donne le même résultat, un champ vide (`watchSeed`) ; la fenêtre « Numérotation », elle, les distingue.
- Les limites d'un article ne sont pas vérifiées à la lecture (`Article.fromMap`, `lib/domain/article.dart`).
- Deux créations simultanées du même client peuvent donner deux fiches (`ensureClient`, `lib/data/directory_repository.dart`).
- Refus de lecture, absence de réseau et délais ne sont pas tous testés ; le test des articles regroupe plusieurs cas ; aucun test ne vérifie que supprimer un client laisse ses documents intacts.
- Les listes du répertoire se rafraîchissent plus souvent que nécessaire.
- Le dépôt vérifie les noms sans leurs espaces, mais les enregistre tels quels ; les écrans les retirent avant.
- Commentaires mal placés autour de `WriteFn` (`directory_repository.dart`).
- Si l'ajout automatique d'un client échoue, seule une trace technique le dit ; le document garde le nom.
- Le rapport de correction de cette tâche donne le nombre de tests sans leur sortie.

### Enregistrement des documents (tâche 5)
- Hors ligne, sans document en mémoire, le numéro proposé vient du numéro de départ et peut être déjà pris (`suggestNumber`).
- Transformer deux fois le même document crée deux factures, sans avertissement.
- Test « sans changement » qui ne vérifiait pas l'absence d'annonce : *réglé*.
- Une modification peut garder l'ancien client avec un nouveau nom : *évité* par le formulaire, qui oublie le lien quand on retape le nom.
- Commentaire dépassé dans `lib/domain/document.dart` : *réglé*.
- Après une copie pour le mois suivant numérotée `1/DR/2027`, un numéro déjà pris peut être proposé en fin d'année ; il est refusé et se saisit à la main.
- Vérifier un numéro peut demander deux lectures (serveur, puis appareil).
- Tests des règles non relancés après la correction de cette tâche : *réglé*, relancés ensuite.
- Une variante d'espaces ou de majuscules inconnue de l'appareil passe, même en ligne ; elle est signalée ensuite (R10).
- L'outil de test `test/helpers/scripted_firestore.dart` ignore un filtre dont la valeur est vide.

### PDF de facture (tâche 6)
- De vrais noms de signataires et des coordonnées figurent dans `test/pdf/invoice_pdf_test.dart` ; ils sont déjà dans les modèles, mais seraient à remplacer par des noms fictifs.
- Les tests qui lisent le texte des PDF sont sautés si l'outil `pdftotext` manque ; un comptage de pages qui n'en dépend pas a été *ajouté*.
- « facture proforma » dans la phrase en lettres : *réglé*, « facture pro forma » partout.
- Des tirets sont devenus des « ? » dans `assets/fonts/LICENSE.txt`.
- Les émojis et l'arabe s'impriment comme des cases vides (police choisie).
- Aucune protection si le bas de la dernière page devenait négatif ; impossible avec les plafonds actuels.
- Jusqu'à quatre polices entières sont mises dans chaque PDF, ce qui l'alourdit.
- L'aperçu sur le web a besoin d'un composant extérieur : `printing` le charge lui-même, `web/index.html` n'a pas changé.
- « Poste : B.P. 47 » manque au pied de page : le profil n'a pas ce champ.
- « Page 1/1 » s'imprime aussi sur un document d'une seule page (`lib/pdf/doc_table.dart`) ; gardé.

### PDF de devis, partage et cachets (tâche 7)
- Reste de réglage `skip: false` dans `test/pdf/quote_pdf_test.dart` : *réglé*.
- Le choix entre PDF de facture et de devis n'était testé que par la taille des fichiers : *réglé*, un test compare le titre imprimé.
- La lecture du logo seul se rafraîchit plus souvent que nécessaire (`lib/data/organization_repository.dart`).
- Le retrait d'une signature dans l'écran du profil n'est pas testé à l'écran.
- Un test écrit des PDF d'exemple dans `build/`.
- Le test de position des signatures repose sur des mesures fixes.
- `watchBrandingForPdf` ne sert plus que dans son test : les écrans passent par `watchBrandingLoadedForPdf` (`lib/pdf/pdf_inputs.dart`), qui suit la même règle pour le web.
- Une rubrique sans nom garde sa lettre dans « Sous-total A » ; le formulaire exige un nom.
- Détails de présentation du code : ordre des imports, nom de test trop long.
- Une construction peu lisible dans le test de la rubrique sans nom.

### Écrans du répertoire (tâche 8)
- La touche Entrée dans le dernier champ d'une fiche n'enregistre pas (`lib/ui/directory_pages.dart`).
- Pas de bouton pour vider la recherche.
- Les propositions n'ont pas d'indication pour les lecteurs d'écran (`lib/ui/typeahead_field.dart`).
- La fin d'une période d'intérim n'est prise en compte qu'au rafraîchissement suivant de l'écran.
- `directory_pages.dart` est long (667 lignes), à découper.
- Le test de mise en page n'ouvre ni la fiche d'un client au nom long, ni les propositions sur petit écran en grands caractères.
- Le répertoire ne change pas de source si l'écran est reconstruit avec d'autres données.
- Après une flèche, un départ puis un retour dans le champ, Entrée peut choisir la première proposition affichée.
- La première flèche vers le haut choisit la première proposition, non la dernière.
- Le champ à propositions peut ajouter un arrêt de trop avec la touche Tab.
- Le test de `unitPriceTooHigh` est rangé dans le mauvais groupe (`test/domain/money_test.dart`).
- La partie « réserves » du rapport de cette tâche est dépassée.

### Formulaire (tâche 9)
- En modification, retaper le nom d'un client existant ne rétablit pas le lien avec sa fiche ; le nom imprimé reste juste, et un commentaire de `lib/ui/document_form.dart` dit le contraire.
- « Aucun numéro précédent trouvé » s'affiche aussi quand la lecture a échoué.
- Profil et réglages lus une seule fois pour l'aperçu : *réglé* par R23.
- Un modèle d'un autre type garde son type ; les écrans n'en passent pas, mais rien ne le vérifie.
- Enregistrer par le formulaire ne marque pas le devis d'origine « Accepté » : *réglé*, l'écran passe par la transformation.
- Un article sans unité gardait l'unité précédente : *réglé*.
- Une date de validité antérieure à la date du devis est acceptée.
- « Les montants ci-contre » est inexact quand l'aperçu occupe toute la page (`lib/ui/pdf_preview_pane.dart`).
- `document_form.dart` est très long (1 400 lignes), à découper.
- Le formulaire n'est pas testé avec un membre révoqué.
- Le vrai aperçu PDF et son message hors ligne sur le web n'ont pas été essayés.
- Choisir un article remplace une quantité illisible par « 1 » quand l'unité est refusée, et réécrit « 3,0 » en « 3 » (`lib/ui/line_editor.dart`).
- Une unité légitime comme « 2x4 » est refusée, et le message ne donne que l'exemple du gramme.
- L'identifiant rendu dès l'envoi n'est testé que pour la création et la copie simple.

### Liste, fiche et réglages (tâche 10)
- Transformer un devis sans client fait deux envois : le client, puis la transformation. Rien n'est perdu si le second échoue, mais le premier n'est pas annoncé ; annuler la demande de numéro n'est pas testé.
- Un devis déjà accepté peut être transformé de nouveau sans avertissement (même point qu'en tâche 5).
- Si le nouveau document n'arrive pas en 3 secondes, il ne s'ouvre pas et rien ne le dit ; il est dans la liste.
- Aucun message après un « Enregistrer le PDF » réussi.
- `documents_page.dart` (982 lignes) et `document_detail_page.dart` (994 lignes) sont à découper.
- Tests manquants : document sorti de la liste, lecture du profil en échec, absence de lecture du répertoire par un caissier.
- Modifier un réglage affiché depuis la mémoire de l'appareil peut réenregistrer les deux autres avec d'anciennes valeurs.
- Après l'échec d'un « Voir plus », la liste ne se met plus à jour toute seule jusqu'au prochain « Voir plus ».
- La vérification « document figé » avant chaque action n'est pas testée directement.
- Un cachet ou une signature abîmés sont ignorés sans avertissement, et le PDF passe pour complet.
- Le message « maximum of 1000 expressions » apparaît sur certains refus du serveur d'essai (voir partie 3).
- La question posée par R24 n'est testée qu'au travers de la fiche.
- Un test de la fiche compare la taille d'un PDF fait sans profil.
- Le formulaire écoute le profil dès son ouverture, même quand l'aperçu ne sert pas.

### File des documents refusés (tâche 11)
- Deux modifications hors ligne de suite par un Chargé des finances : le message d'attente peut être imprécis.
- Le titre de l'application déborde de 30 points sur un petit écran en très grands caractères (`lib/ui/home_shell.dart`) ; ce défaut est antérieur au plan 3.
- Un membre dont la fiche a été supprimée voit « Votre accès n'a pas encore été accordé », sans le nombre de documents restés sur l'appareil.
- La file des opérations de caisse n'avertit pas quand l'appareil ne peut rien garder ; ce défaut est antérieur au plan 3.
- Les copies écrites avant la dernière correction n'indiquent pas la facture liée ; sans effet, rien n'étant publié.
- Une transformation refusée compte pour deux dans le badge : le devis et la facture.

- **Avertissement de changement de devise** (`document_form.dart:1017-1024`, `:624-629`) : il revient à tort sur des prix retapés dans la nouvelle devise, et il ne se déclenche pas quand seul un acompte ou une remise est saisi (voir R32).
- **Texte de la révocation** (cahier §9) : il dit que les données locales sont effacées, alors que les copies non confirmées ou refusées restent aussi après un retrait d'accès (l'exception n'est écrite que pour la déconnexion).
- **Nom de projet historique** : `docs/superpowers/plans/2026-12-21-01-fondations.md:16` et `test/startup_test.dart` utilisent encore `livre-de-caisse-rml` (plan ancien et données factices, sans effet).

## 6. Comment tester à la main

À faire avec un compte de Directeur ou de Chargé des finances, sur des données d'essai (voir la purge en partie 4).

1. **Numéro de départ** : onglet « Documents », menu « Clients, numérotation et réglages », « Numérotation ». Saisir `145/DR-RTCMALI/2026` pour les factures et un numéro pour les devis, puis enregistrer.
2. **Un client** : même menu, « Clients et articles », « Ajouter un client ». Revenir aux documents.
3. **Une facture** : « Nouveau document », « Nouvelle facture ». Le numéro 146 est proposé pour une date de 2026 (1 pour une date de 2027). Taper le début du nom du client et choisir la proposition, ajouter une ligne (quantité 3, prix 60), vérifier le total de 180, puis « Enregistrer ».
4. **Le PDF** : ouvrir la facture, « Enregistrer le PDF » ou « Partager », et comparer avec votre modèle. Sur le web, le cachet et les signatures doivent manquer.
5. **Un devis** : « Nouveau document », « Nouveau devis », avec une rubrique et un article. L'ouvrir, « Transformer en facture » : la facture s'ouvre et le devis passe à « Accepté ».
6. **Hors ligne** : couper le réseau, créer une facture ; elle apparaît dans la liste. Fermer puis rouvrir l'application, rétablir le réseau : elle doit rester dans la liste et se voir sur un autre appareil.
7. **Annuler** : ouvrir une facture d'essai, « Annuler le document ». Elle garde son numéro ; pour la revoir, activer « Afficher les annulés ».
