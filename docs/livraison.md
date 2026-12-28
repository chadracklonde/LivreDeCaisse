# Livraison

Rien n'est publié sans l'accord explicite du propriétaire.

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

- **Firebase** : changer `FIREBASE` dans `web/demarrage.js`.
- **Lecteur de PDF** : remplacer `web/pdfjs/<version>/` par les fichiers du paquet npm `pdfjs-dist` (`build/pdf.min.mjs`, `build/pdf.worker.min.mjs`, `LICENSE`) et changer l'adresse dans `web/demarrage.js`.
- **Impression** : si le petit script de `printing` a changé, reporter sa nouvelle empreinte `sha256-…` dans `firebase.json`.

Puis refaire l'essai dans un vrai navigateur, ordinateur et téléphone, avec les émulateurs : connexion, saisie avec photo, aperçu, impression, export, coupure du réseau, `/v/…`, `/telecharger`, `/confidentialite`. La console ne doit citer « Content Security Policy » nulle part.
