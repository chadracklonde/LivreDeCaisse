#!/usr/bin/env python3
"""Génère les images de marque à partir de assets/brand/logo_source.png.

Usage (depuis la racine du dépôt) :
    python3 tool/make_logo.py              # images de marque
    python3 tool/make_logo.py --maskable   # après flutter_launcher_icons :
                                           # icônes web « maskable » sur fond vert

Produit :
  - assets/brand/logo.png            disque rogné en cercle, fond transparent, 1024x1024
  - assets/brand/icon_foreground.png logo à ~66 % sur canevas transparent 1024 (Android adaptatif)
  - assets/brand/logo_color.txt      vert du disque (#RRGGBB), repris dans pubspec.yaml

Dépendance : Pillow (pip install pillow).
"""
import sys
from pathlib import Path
from statistics import median

from PIL import Image, ImageChops, ImageDraw, ImageFilter

BRAND = Path(__file__).resolve().parent.parent / "assets" / "brand"
SIZE = 1024
SAFE = 0.66  # zone sûre des icônes adaptatives Android
SS = 4  # sur-échantillonnage du masque (bord lissé)
FEATHER = 1.5  # px du bord adouci, à l'échelle de SIZE


def disc_box(img: Image.Image) -> tuple[int, int, int, int]:
    """Boîte du disque : tout ce qui n'est pas (quasi) blanc ou transparent."""
    rgba = img.convert("RGBA")
    flat = Image.new("RGB", rgba.size, (255, 255, 255))
    flat.paste(rgba, mask=rgba.getchannel("A"))
    mask = flat.convert("L").point(lambda v: 255 if v < 235 else 0)
    # Les colombes blanches touchent le bord vert : le vert suffit à cadrer.
    box = mask.getbbox()
    if box is None:
        raise SystemExit("Aucun disque détecté dans logo_source.png")
    return box


def maskable() -> None:
    """Icônes web maskable : logo à SAFE sur fond vert plein (pas de coins vides)."""
    logo = Image.open(BRAND / "logo.png").convert("RGBA")
    hexa = (BRAND / "logo_color.txt").read_text().strip().lstrip("#")
    green = tuple(int(hexa[i : i + 2], 16) for i in (0, 2, 4))
    for px in (192, 512):
        canvas = Image.new("RGBA", (px, px), green + (255,))
        inner = round(px * SAFE)
        small = logo.resize((inner, inner), Image.LANCZOS)
        o = (px - inner) // 2
        canvas.paste(small, (o, o), small)
        out = BRAND.parent.parent / "web" / "icons" / f"Icon-maskable-{px}.png"
        canvas.save(out, optimize=True)
        print(out)


def main() -> None:
    if "--maskable" in sys.argv:
        maskable()
        return
    src = Image.open(BRAND / "logo_source.png").convert("RGBA")
    l, t, r, b = disc_box(src)
    w, h = r - l, b - t
    d = min(w, h)
    cx, cy = (l + r) / 2, (t + b) / 2
    # Rogne un peu à l'intérieur pour écarter la frange blanche du bord.
    inset = max(1.0, d * 0.008)
    rad = d / 2 - inset
    box = (round(cx - rad), round(cy - rad), round(cx + rad), round(cy + rad))
    crop = src.crop(box).resize((SIZE, SIZE), Image.LANCZOS)

    # Masque circulaire sur-échantillonné puis adouci.
    big = SIZE * SS
    m = Image.new("L", (big, big), 0)
    ImageDraw.Draw(m).ellipse((0, 0, big - 1, big - 1), fill=255)
    m = m.resize((SIZE, SIZE), Image.LANCZOS).filter(
        ImageFilter.GaussianBlur(FEATHER / 2)
    )
    crop.putalpha(ImageChops.multiply(crop.getchannel("A"), m))
    crop.save(BRAND / "logo.png", optimize=True)

    # Premier plan adaptatif : logo à SAFE sur canevas transparent.
    inner = round(SIZE * SAFE)
    fg = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    small = crop.resize((inner, inner), Image.LANCZOS)
    off = (SIZE - inner) // 2
    fg.paste(small, (off, off), small)
    fg.save(BRAND / "icon_foreground.png", optimize=True)

    # Vert du disque : médiane d'un anneau près du bord.
    px = crop.load()
    ring = []
    for i in range(360):
        import math

        a = math.radians(i)
        x = round(SIZE / 2 + math.cos(a) * SIZE * 0.45)
        y = round(SIZE / 2 + math.sin(a) * SIZE * 0.45)
        ring.append(px[x, y][:3])
    green = tuple(round(median(c[k] for c in ring)) for k in range(3))
    (BRAND / "logo_color.txt").write_text("#%02X%02X%02X\n" % green)
    print("logo.png, icon_foreground.png, couleur", "#%02X%02X%02X" % green)


if __name__ == "__main__":
    main()
