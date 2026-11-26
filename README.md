# Rond

App de barre des menus pour macOS (14+) qui réunit deux outils :

## 1. Menu circulaire — ⇧ + glisser un fichier

Glisse un fichier (Finder, Bureau…) et maintiens **⇧ Maj** : un cercle apparaît autour du curseur.

- **Anneau intérieur** : les formats de conversion.
- **Anneau extérieur** : les outils et actions.
- **Lâche sur une part** pour lancer l'action. Le résultat est enregistré à côté de l'original, sans jamais rien écraser.
- **Lâche au centre** pour annuler.
- Une bulle confirme le résultat. Clique dessus pour l'afficher dans le Finder.

Shift est le seul raccourci.

| Type | Anneau intérieur (formats) | Anneau extérieur (outils et actions) |
|---|---|---|
| Image | PNG, JPG, HEIC, WEBP, PDF, AVIF, TIFF, GIF, BMP | Rogner, Annoter, Caviarder, Retoucher, Fond, Détourer, Compresser, Texte (OCR), Réduire ÷2, Pivoter, Métadonnées, Zip, AirDrop, Chemin |
| PDF | PNG, JPG, DOCX, TXT, HEIC, RTF, TIFF, HTML | Rogner, Annoter, Caviarder, Fond, Compresser, Texte, Fusionner (plusieurs PDF), Pivoter, Métadonnées, Zip, AirDrop, Chemin |
| Document | PDF, DOCX, TXT, RTF, HTML, ODT, DOC | Texte, Zip, AirDrop, Chemin |
| Audio | M4A, MP3, WAV, AIFF, FLAC, OGG | Compresser, Zip, AirDrop, Chemin |
| Vidéo | MP4, MOV, GIF, M4A, MP3, WEBM, M4V | Compresser, Zip, AirDrop, Chemin |

### L'éditeur (Rogner, Annoter, Caviarder, Retoucher)

Les quatre outils ouvrent la même fenêtre. On passe d'un mode à l'autre en haut. **Enregistrer une copie** (⌘S) produit par exemple « photo (annoté).jpg ». L'original n'est jamais modifié.

- **Rogner** : cadre à poignées, formats Libre, Original, 1:1, 4:3, 3:2, 16:9 et 9:16. Pour un PDF, le cadre s'applique à toutes les pages, et le texte reste du vrai texte.
- **Annoter** : stylo, surligneur, flèche, rectangle, ellipse et texte, avec 8 couleurs et 3 épaisseurs. ⌘Z pour annuler.
- **Caviarder** : zones noires ou pixelisées. **Détecter les infos sensibles** masque automatiquement les e-mails, téléphones, adresses, IBAN, cartes bancaires et n° de sécurité sociale. Dans la copie, ce qui est masqué est réellement supprimé :
  - les pages PDF caviardées deviennent des images ;
  - les photos caviardées perdent leurs métadonnées.
- **Retoucher** (images) : Auto, exposition, contraste, saturation, chaleur, netteté, noir et blanc. Maintenir le clic sur l'image pour comparer avec l'original.

Tout se fait en local. Ces formats ont besoin d'un outil Homebrew et ne s'affichent que s'il est installé :
- WEBP : `cwebp`
- MP3, OGG, WEBM et GIF animé : `ffmpeg`

## 2. Barre de sélection de texte

Sélectionne du texte dans n'importe quelle app : une barre apparaît avec ces actions :
- Copier
- Ouvrir le lien ou écrire un e-mail
- `= résultat` d'un calcul
- Rechercher, Traduire
- Définition (un seul mot)
- Demander à Claude
- Aa (changer la casse)
- Nombre de mots

Elle a besoin de l'autorisation **Réglages Système → Confidentialité et sécurité → Accessibilité → Rond**.

## Installer

Il faut macOS 14 ou plus récent et Xcode (ou les outils en ligne de commande, avec Swift 5.10 ou plus).

```sh
git clone https://github.com/bovmii/rond.git
cd rond
./build.sh       # compile, installe dans /Applications et lance
```

`./build.sh app` compile seulement, sans installer. L'app est alors dans `.build/Rond.noindex/Rond.app`, un dossier que Spotlight ignore. Une seule copie de Rond reste sur le Mac : celle de /Applications.

Au premier lancement, Rond explique comment s'en servir et demande l'autorisation Accessibilité (pour la barre de sélection).

Mode test sans interface : `.build/release/Rond --convert photo.heic png` (voir `Sources/Rond/App/CLI.swift`).

## Licence

[PolyForm Noncommercial 1.0.0](LICENSE.md) : tu peux lire, utiliser, modifier et partager Rond gratuitement, pour tout usage non commercial. Toute utilisation commerciale (vendre l'app, l'intégrer dans un produit payant…) demande l'accord de l'auteur.
