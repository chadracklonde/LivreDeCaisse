# Livraison

Rien n'est publié sans l'accord explicite du propriétaire.

Pour la personne qui livre. Les étapes se suivent dans cet ordre ; chacune suppose la précédente réussie.

## Ce qui attend le propriétaire

- **Trois accords séparés**, à redemander à chaque version : les règles, la remise des installateurs, le site.
- **Où déposer les installateurs** : par défaut, les « Releases » de GitHub, tant que le dépôt est public. S'il devient privé, ces liens ne marchent plus pour la radio.
- **Clé Android** : confirmer que les téléphones ont l'application signée par elle, et en garder deux copies hors de l'ordinateur, avec les mots de passe. Perdue, plus aucune mise à jour n'est possible sans désinstaller. Puis créer les quatre secrets GitHub (`ANDROID_CLE_BASE64`, `ANDROID_CLE_ALIAS`, `ANDROID_CLE_MOT_DE_PASSE`, `ANDROID_MAGASIN_MOT_DE_PASSE`), ou construire l'APK sur le poste qui a la clé.
- **Windows** : accepter ou non de s'appuyer sur un composant que Firebase réserve au développement. Sinon, le site seul sous Windows.
- **Rapports de plantage** : actifs d'office, avec un interrupteur dans « Réglages ». Le confirmer et relire la page de confidentialité.
- **Vérification Android de 2027** : ouvrir un compte gratuit « distribution limitée » (50 appareils) et y enregistrer l'application.
- **Appareils d'essai** : un téléphone Android, un Mac, un poste Windows ordinaire.

## 1. Préparer la version

1. Changer le numéro aux trois endroits : `pubspec.yaml`, `lib/domain/app_version.dart`, `web/versions.json`. Le nombre après le `+` augmente toujours. `test/version_test.dart` refuse tout écart.
2. Écrire les nouveautés dans `notes` de `web/versions.json`. Y laisser les trois `null` : les liens viennent plus tard.
3. Contrôle complet :

   ```
   dart format lib test tool && flutter analyze && flutter test
   npx --prefix test/rules firebase emulators:exec --only firestore --project demo-livre-de-caisse "npm test --prefix test/rules"
   ```

4. Envoyer le commit et attendre que le contrôle de GitHub réussisse. **Tout ce qui suit part de ce commit exact.**

## 2. Construire les installateurs

Sur GitHub, « Actions », « Installateurs », « Run workflow », choix `tout`. Les fichiers sont gardés **5 jours**.

| Fichier | Contenu |
|---|---|
| `livre-de-caisse-android`, `-mac`, `-windows` | l'installateur et son `.sha256` |
| `versions` | `versions.json` avec les liens et les empreintes |

**Sans les quatre secrets**, Android échoue et `versions` ne se fait pas. Alors :

1. Relever `mac` et `windows` dans la même construction : ils se font quand même.
2. Construire l'APK sur le poste qui a la clé : `flutter build apk --release`.
3. **Contrôler sa signature.** Sans `android/key.properties`, la commande réussit quand même, avec la clé d'essai, et l'APK ne s'installerait pas par-dessus l'ancien :

   ```
   "$ANDROID_HOME/build-tools/<version>/apksigner" verify --print-certs build/app/outputs/flutter-apk/app-release.apk
   ```

   `apksigner` n'est pas une commande ordinaire : il est dans le dossier du kit Android, sous le numéro des outils installés (`ls "$ANDROID_HOME/build-tools"`).

   L'empreinte SHA-256 du certificat doit être `035eaaf7b50f6a1cab57f10d238168040e4528f5ac466dadb5e0d016c6d65bd4`.
4. Réunir les trois installateurs et leurs `.sha256` dans `remise/`. L'APK s'y nomme `Livre-de-Caisse-<version>.apk` ; son empreinte se fait dans ce dossier : `sha256sum Livre-de-Caisse-<version>.apk > Livre-de-Caisse-<version>.apk.sha256`.
5. Préparer le fichier des versions, qui sort dans `remise/versions.json` :

   ```
   dart tool/versions.dart --base-url https://github.com/chadracklonde/livredecaisse/releases/download/v<version>
   ```

## 3. Essayer, puis demander l'accord

**Ces installateurs écrivent dans les vrais livres de la radio.** Faire les essais dans un livre créé pour cela, nommé « Essai », et l'archiver ensuite : aucune écriture d'essai dans un livre qui sert. Les règles en ligne sont encore les anciennes : elles refusent ce qu'elles ne connaissent pas, dont la suppression d'un compte et l'envoi des rapports de plantage. Ces refus sont attendus jusqu'à la publication des nouvelles règles ; essayer ces deux points après.

- **Android** : installer par-dessus l'ancienne version ; la session et une saisie en attente sont conservées.
- **Mac**, si possible un Intel et un Apple : ouverture malgré l'avertissement, connexion, puis mise à jour par-dessus.
- **Windows 10 ou 11**, sans outils de développement : installation malgré SmartScreen, connexion, saisie sans réseau, redémarrage, envoi, PDF, impression.
- **Raccourcis**, sur Mac et Windows : `N` dans un livre et dans « Documents », `S` et Échap dans un formulaire.

Montrer le résultat au propriétaire et attendre ses trois accords.

## 4. Publier, dans cet ordre

**Les règles passent toujours avant l'application.** Dans l'autre sens, le serveur refuse ce que la nouvelle application lui envoie : la suppression d'un compte, par exemple.

1. **Règles et index** :

   ```
   firebase deploy --only firestore:rules,firestore:indexes --project livredecaissertcmali
   ```

2. **Attendre 10 minutes**, puis vérifier avec l'application en ligne qu'une saisie passe toujours.
3. **Déposer les installateurs** dans une « Release » dont l'étiquette est exactement `v<version>`, par exemple `v0.9.0`, posée sur le commit livré. Sans le `v`, ou avec un fichier renommé, les liens de `versions.json` ne mènent nulle part. Ouvrir chacun des trois liens dans une fenêtre privée.
4. **Construire le site** (section « Construire le site »).
5. **Mettre `plans-du-site/` à l'abri**, hors de cet ordinateur.
6. **Facultatif, avec l'accord du propriétaire : une adresse d'essai**, avant la vraie. C'est une mise en ligne : toute personne qui a l'adresse peut l'ouvrir. Elle disparaît après un jour.

   ```
   firebase hosting:channel:deploy essai --expires 1d --project livredecaissertcmali
   ```

   Ouvrir l'adresse affichée sur un iPhone, dans Safari sur un Mac et sur un téléphone Android : connexion, saisie avec photo, aperçu d'un PDF, impression. **Elle lit et écrit les vraies données** : tout faire dans le livre « Essai ».
7. **Site**, selon la livraison :

   - **Première livraison** (rien de plus récent que la 0.3.0 en ligne) : copier d'abord le `versions.json` préparé dans `build/web/`, à la place de celui qui s'y trouve, puis publier.
   - **Livraisons suivantes** : publier d'abord **avec les trois `null`**, sans rien copier. Le site passe à la nouvelle version, mais aucune application installée n'est invitée à se mettre à jour. Installer alors sur les appareils du Directeur, depuis la « Release » (étape 9). Si tout va bien, copier le `versions.json` préparé dans `build/web/`, **sans reconstruire**, et publier de nouveau.

   ```
   firebase deploy --only hosting --project livredecaissertcmali
   ```

   Copier `versions.json` après la construction, qui vide ce dossier, et jamais dans `web/`. Sans cette copie, la page dit « Demandez le fichier au Directeur ».

   **Un contrôle part tout seul avant chaque envoi**, adresse d'essai comprise : `dart tool/site.dart --verifier`. Il faut donc `dart` sur le poste. Il **arrête l'envoi** si le moteur d'affichage vient de Google, si un plan du code (`.map`) est resté dans `build/web/`, ou si `versions.json` est illisible ou porte un autre numéro que `pubspec.yaml`. Il **avertit sans arrêter** quand les trois liens sont `null` : c'est voulu au premier envoi d'une livraison suivante, une erreur sinon. Il ne sait pas si `build/web/` vient du bon commit.
8. **Vérifier en ligne** :

   ```
   curl -sI https://livredecaissertcmali.web.app/
   curl -s https://livredecaissertcmali.web.app/versions.json
   ```

   La première réponse porte `content-security-policy`, `permissions-policy`, `x-frame-options: DENY`, `x-content-type-options: nosniff`, `referrer-policy` et `cache-control: no-cache`. La seconde donne le bon numéro et, une fois `versions.json` copié, les trois liens, pas une page HTML. Puis, dans un navigateur : connexion, aperçu d'un PDF, `/telecharger`, `/confidentialite` et le code QR d'un reçu, sans « Content Security Policy » dans la console.
9. **Installer par-dessus**, sans désinstaller, **les appareils du Directeur d'abord**, les autres le lendemain. Désinstaller perdrait les saisies non envoyées.
10. **Prévenir** :

    - **Première livraison : personne ne reçoit d'avis.** Les applications déjà installées et les onglets ouverts sur la 0.3.0 ne savent pas chercher une nouvelle version. Envoyer soi-même à chacun l'adresse `https://livredecaissertcmali.web.app/telecharger`, et demander à ceux qui utilisent le site de **recharger la page**. Pendant une heure au plus, des icônes peuvent manquer ou être fausses : l'ancien site laissait le navigateur garder ces fichiers une heure. Recharger plus tard suffit.
    - **Livraisons suivantes** : les autres appareils voient l'avis dans la journée qui suit le second envoi, car l'application ne demande qu'une fois toutes les 24 heures. Les onglets ouverts, eux, le voient dès le premier envoi, dans le même délai.

## Revenir en arrière

- **Site** : console Firebase, « Hosting », remettre la version précédente. `versions.json` revient avec elle, mais un appareil peut encore annoncer la version retirée pendant 24 heures.
- **Règles** : **les garder**. Depuis la 0.3.0, elles n'ont fait que s'ajouter : l'application précédente marche avec elles ; les anciennes refuseraient ce que la nouvelle a déjà en attente.
- **Android** : un APK plus ancien ne s'installe pas par-dessus un plus récent. Corriger par une **version suivante**, jamais par un retour.
- **Mac et Windows** : corriger aussi par une version suivante. Retirer entre-temps le mauvais fichier de la « Release ».

## Construire le site

Toujours par cette commande, depuis la racine du dépôt, sur la version à livrer :

```
dart tool/site.dart
```

Elle lance `flutter build web --release --no-web-resources-cdn --source-maps`, puis :

- vérifie que le moteur d'affichage vient du site : `firebase.json` refuse celui de Google, et le site resterait blanc ;
- range le plan du code (`main.dart.js.map`) dans `plans-du-site/<version>-<empreinte>/` et n'en laisse aucun dans `build/web/`.

**Garder ce dossier `plans-du-site/`** à l'abri, pour chaque version mise en ligne : sans lui, un rapport de plantage venu du site est illisible. Il n'est ni dans le dépôt, ni sur le site. L'empreinte est le début du SHA-256 de `main.dart.js` : pour savoir quel plan correspond au site en ligne, la recalculer sur `https://livredecaissertcmali.web.app/main.dart.js`.

## Après une montée de paquet

Les tests `test/web_files_test.dart` et `test/firebase_config_test.dart` échouent si `firebase_core`, `firebase_auth`, `cloud_firestore` ou `printing` demandent une autre version que celle du site :

- **Firebase** : changer `FIREBASE` dans `web/demarrage.js`. **Revoir aussi `_shouldInitProactively`**, dans le même fichier : c'est un nom interne de Firebase, redéfini pour que téléphones et Safari ne chargent pas de script d'`apis.google.com`. Aucun test ne voit s'il change de nom : ouvrir le site en mode téléphone et chercher une violation dans la console.
- **Lecteur de PDF** : ajouter `web/pdfjs/<nouvelle version>/` avec les fichiers du paquet npm `pdfjs-dist` (`build/pdf.min.mjs`, `build/pdf.worker.min.mjs`, `LICENSE`) et changer l'adresse dans `web/demarrage.js`. **Garder le dossier de la version précédente**, et lui seul : un onglet resté ouvert y prend encore son lecteur, et son aperçu échouerait. Le supprimer à la montée suivante ; le test refuse un troisième dossier.
- **Impression** : si le petit script de `printing` a changé, reporter sa nouvelle empreinte `sha256-…` dans `firebase.json`.

Puis refaire l'essai dans un vrai navigateur, ordinateur et téléphone, avec les émulateurs : connexion, saisie avec photo, aperçu, impression, export, coupure du réseau, `/v/…`, `/telecharger`, `/confidentialite`. La console ne doit citer « Content Security Policy » nulle part.
