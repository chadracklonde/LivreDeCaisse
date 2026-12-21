# Logo de la radio

## Où est la source

- `assets/brand/logo_source.png` : **seule image à remplacer**. C'est le logo tel
  qu'extrait du modèle de facture PDF (243 × 238 px, disque vert sur carré blanc).
- Tout le reste en découle : `assets/brand/logo.png` (disque sur fond
  transparent, 1024 × 1024), `assets/brand/icon_foreground.png` (premier plan
  des icônes adaptatives Android, zone sûre 66 %), `assets/brand/logo_color.txt`
  (vert du disque), et les icônes de chaque plateforme.

## Régénérer après avoir remplacé la source

Depuis la racine du dépôt (Pillow requis : `pip install pillow`) :

```bash
python3 tool/make_logo.py \
  && export PATH=/opt/flutter/bin:$PATH \
  && dart run flutter_launcher_icons \
  && python3 tool/make_logo.py --maskable
```

1. `make_logo.py` détecte le disque, le rogne en cercle (bord adouci de 1–2 px),
   le met à 1024 px (Lanczos) et écrit les images de marque.
2. `flutter_launcher_icons` (configuré dans `pubspec.yaml`) écrit les icônes
   Android (classiques + adaptatives), web, Windows et macOS.
3. `make_logo.py --maskable` refait les icônes web « maskable » sur fond vert
   (le générateur les laisse à coins transparents).

Si la nouvelle image a un autre vert, mettre à jour `adaptive_icon_background`
dans `pubspec.yaml` avec le contenu de `assets/brand/logo_color.txt`.
Les écrans utilisent `assets/brand/logo.png` via `lib/ui/brand_logo.dart`.
Dans l'application, le logo téléversé dans « Profil de la radio » remplace le
logo intégré quand il existe.

## Qualité actuelle : provisoire

L'image actuelle est une **extraction basse résolution** (environ 240 px) des
modèles PDF, agrandie à 1024 px : elle est floue sur les grandes icônes
(Windows, macOS, Play Store). Pour un rendu net, envoyer l'original :

- le logo en **PNG à fond transparent** (ou SVG), d'au moins **1024 × 1024 px**,
  disque entier visible, sans marge blanche ;
- à défaut, un PNG ou JPEG haute résolution du logo sur fond uni.

Il suffira de le copier sur `assets/brand/logo_source.png` et de lancer la
commande ci-dessus.
