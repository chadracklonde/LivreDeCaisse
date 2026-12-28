# Première installation

Ces étapes se font une seule fois, avec le compte Google de la radio, avant de remettre l'application à qui que ce soit.

## 1. Préparer le projet Firebase

1. Créer un projet Firebase dédié (celui de la radio : `livredecaissertcmali`) sur l'offre gratuite **Spark**. **Ne lier aucun compte de facturation.**
2. *Authentication* : activer **E-mail/Mot de passe**, et rien d'autre.
3. *Firestore Database* : créer la base en **mode production** et choisir un emplacement européen proche. L'emplacement ne peut plus être changé ensuite.
4. Enregistrer les applications dans le projet, avec exactement ces identifiants :
   - Android : `cd.maniemalibertes.livredecaisse`
   - macOS (Apple) : `cd.maniemalibertes.livredecaisse`
   - Web : une application Web (aucun identifiant à saisir)
   - Windows : utilise la configuration de l'application Web.
5. Relier le dossier du projet au projet Firebase (outils `firebase` et `flutterfire` installés) :

   ```
   firebase login
   flutterfire configure --project=livredecaissertcmali --platforms=android,macos,web,windows
   ```

   `flutterfire configure` génère `lib/firebase_options.dart`, qui remplace le fichier provisoire. Tant que ce fichier n'est pas généré, l'application affiche seulement « Application non configurée ».
6. Déployer les règles de sécurité **et les index** depuis le dossier du projet :

   ```
   firebase deploy --only firestore:rules,firestore:indexes --project livredecaissertcmali
   ```

   Les index servent à la liste des documents (factures, pro forma, devis) et à la proposition du numéro suivant. Leur construction peut prendre quelques minutes : dans la console, *Firestore Database*, onglet *Index*, attendre que les deux index de `documents` soient marqués « Activé » avant d'ouvrir l'onglet « Documents » de l'application.

## 2. Créer l'espace de la radio, tout de suite

1. **Immédiatement après le déploiement des règles** (étape 1.6), et avant de distribuer une seule version de l'application, ouvrir l'application et choisir « Première installation de la radio ». Le compte utilisé devient celui du Directeur.
2. Dans la console Firebase (*Firestore Database*), vérifier :
   - que `config/app` désigne bien l'espace créé ;
   - que, dans cet espace, `members` contient **une seule fiche** : celle du Directeur, dont l'identifiant est celui de son compte (*Authentication*, colonne « UID de l'utilisateur »), avec le rôle `directeur`.
3. Dans l'application, avant le premier document et le premier reçu :
   - compléter le profil de la radio (coordonnées, signataires, logo, cachet, signatures) : c'est lui qui remplit les PDF ;
   - dans « Documents », menu « Clients, numérotation et réglages », choisir « Numérotation » et saisir le dernier numéro déjà émis pour les factures, les pro forma et les devis (par exemple `145/DR-RTCMALI/2026`) : le premier document prendra le suivant ;
   - **avant le premier reçu**, dans la même fenêtre « Numérotation », saisir aussi le dernier numéro de reçu utilisé (par exemple `0150/DR/RTC-MALI/2026`). Dès qu'un reçu existe, ce numéro de départ ne sert plus ;
   - **avant le premier reçu**, dans « Profil de la radio », ouvrir « Coordonnées publiques » et publier les contacts de la radio (téléphone, WhatsApp, e-mail, adresse, RCCM, Id. Nat.) : c'est ce que voit toute personne qui scanne le code QR d'un document ou d'un reçu. Seul le Directeur peut les publier.

## 3. Remettre l'application

1. Suivre `docs/livraison.md` : règles, installateurs, puis site.
2. Donner à chacun l'adresse https://livredecaissertcmali.web.app/telecharger. Elle porte les fichiers Android, Mac et Windows, et les étapes pour passer l'avertissement de chaque système. Tant qu'un fichier n'est pas en ligne, la page dit de le demander au Directeur.
3. Sans rien installer, l'application s'ouvre aussi dans un navigateur, toujours à la version du site.
4. **Garder deux copies de la clé de signature Android** hors de l'ordinateur, avec ses mots de passe : sans elle, plus aucune mise à jour possible sans désinstaller.
5. Facultatif, dans la console Google Cloud : limiter chaque clé publique aux services utilisés (connexion, jetons, Firestore). **Ne pas** limiter la clé Web aux adresses du site : l'application Windows s'en sert aussi.

## 4. Risques connus et acceptés

**Fenêtre de première installation.**
- Tant que l'espace n'est pas créé, la première personne qui crée un compte et lance la première installation devient Directeur.
- Cela vaut pour toute personne qui dispose des paramètres publics de l'application.
- C'est pourquoi l'étape 2 doit suivre aussitôt l'étape 1.
- Si quelqu'un d'autre a pris la place : dans la console, supprimer le document `config/app` et l'espace créé (avec ses sous-collections), puis recommencer l'étape 2.

**Le code d'invitation est le vrai secret.**
- L'adresse e-mail d'un invité n'est pas vérifiée au moment où il rejoint l'espace. Ce qui protège l'invitation, c'est son code.
- Transmettre chaque code directement à la personne concernée.
- Un code qui a circulé ailleurs doit être considéré comme compromis : le Directeur supprime l'invitation et en crée une nouvelle.
- Si le code a déjà servi à quelqu'un d'autre, le Directeur révoque ce membre.
