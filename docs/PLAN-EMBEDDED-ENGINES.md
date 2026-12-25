# Plan : moteurs embarqués (Forma sans Homebrew)

## Objectif

Forma doit fonctionner dès l'installation, sans Homebrew. Aujourd'hui seul `vtracer` est embarqué
(`Contents/Helpers`). Les autres outils (ffmpeg, ImageMagick, whisper-cpp, yt-dlp…) sont cherchés dans
`/opt/homebrew/bin` et `/usr/local/bin` (`Forma/Core/Tools.swift`). Sans eux, la vidéo, l'audio, les formats rares et la
transcription haute qualité sont indisponibles.

Principe : **embarqué d'abord, Homebrew ensuite, PATH en dernier**. Si l'utilisateur a déjà Homebrew, rien ne change pour lui.

## Périmètre

| Lot | Outil | Pourquoi | Licence à respecter |
|---|---|---|---|
| 1 | **ffmpeg** (+ ffprobe si utilisé) | Vidéo, audio, sous-titres incrustés, assemblage, diaporama | Build **LGPL** uniquement : pas de `--enable-gpl` ni `--enable-nonfree` |
| 2 | **ImageMagick** | Formats sans moteur natif (JXL, WebP, etc.) | Apache-2.0 (ImageMagick License) |
| 3 | **whisper-cli** (whisper.cpp) | Transcription « Haute qualité » | MIT |
| 4 | **yt-dlp** | Déjà installable par Forma dans son dossier ; embarquer est optionnel | Unlicense |
| – | pngquant, oxipng, mozjpeg, gifsicle, pandoc, ghostscript | Compression poussée / documents | À décider un par un (pngquant GPL/commercial, ghostscript AGPL : **ne pas embarquer** sans avis) |
| – | LibreOffice | Trop gros | Rester en option (cask) |

Hors périmètre : LibreOffice, ghostscript, pandoc. Ils restent optionnels et détectés comme aujourd'hui.

## Étapes

### 1. Résolution des outils (`Forma/Core/Tools.swift`)
- Ajouter en tête de la liste de candidats : `Contents/Helpers/<outil>` du bundle (comme `Vectorizer.swift`).
- Garder Homebrew et `/opt/local/bin` ensuite.
- Réglage avancé (optionnel) : « Préférer les outils Homebrew », pour qui veut une version plus récente.
- `PATH` des sous-processus (`Tools.swift:107`) : y mettre `Contents/Helpers` en premier.
- Tests : le bundle gagne sur Homebrew ; l'absence de l'outil embarqué retombe sur Homebrew.

### 2. Construire les binaires (`scripts/build-<outil>.sh`)
Sur le modèle de `scripts/build-vtracer.sh` : tag épinglé, vérification du commit, clone temporaire supprimé.
- **ffmpeg** : compilé depuis les sources, `--disable-gpl --disable-nonfree --enable-videotoolbox --enable-audiotoolbox`,
  liaison statique, `--disable-doc --disable-ffplay`. Sous-titres incrustés : libass + freetype + fribidi + harfbuzz
  (tous permissifs ou LGPL). Pas de x264/x265 : l'encodage H.264/HEVC passe par VideoToolbox.
- **ImageMagick** : build statique avec les delegates utiles (libheif, libjxl, libwebp, lcms2, libraw si besoin).
  Un seul binaire `magick`, sans le dossier de dizaines de modules `.so`.
- **whisper-cli** : build Metal activé, statique.
- Architectures : arm64 d'abord. x86_64 seulement si Forma doit encore tourner sur Mac Intel (sinon l'ignorer).
- Les binaires construits ne sont pas commités : ils sont produits par le script dans `Vendor/bin` (ignoré par git) ;
  décider si on versionne un artefact de build ou si le script tourne à chaque release.

### 3. Les intégrer au projet (`project.yml`)
- Phase de build qui copie `Vendor/bin/*` dans `Contents/Helpers/` (comme pour vtracer).
- Vérifier que `Contents/Helpers` reste hors de `Frameworks` et qu'aucun binaire n'embarque de chemin Homebrew
  (`otool -L` : seulement `/usr/lib` et `/System`).

### 4. Signature et notarisation (`scripts/release.sh`)
- Étendre la boucle `HELPERS` pour signer chaque binaire avec `--options runtime --timestamp`.
- Contrôle avant notarisation : `codesign --verify --deep --strict` et `otool -L` propre.
- Pas de `Cmd+Q`/hardened runtime cassé : tester ffmpeg et ImageMagick lancés depuis l'app signée, pas depuis Xcode.

### 5. Interface et messages
- Réglages › Moteurs : afficher pour chaque outil la source (« Intégré », « Homebrew », « Absent »).
- Les messages « installer avec brew » ne s'affichent plus pour les outils intégrés.
- README, section *Engines* : documenter que Homebrew devient facultatif.

### 6. Conformité des licences
- Fichier `docs/THIRD-PARTY.md` : outil, version, licence, lien vers les sources, options de compilation.
- Copier les textes de licence dans `Contents/Resources` (comme `whisper.cpp-LICENSE.txt`).
- LGPL (ffmpeg) : rester sur de la liaison dynamique ou fournir de quoi relier, et publier les options de build et le
  tag source (le script épinglé le fait).
- Ne pas embarquer de composant GPL ou nonfree.

### 7. Taille et mises à jour
- Mesurer la taille du DMG avant/après (objectif : rester raisonnable ; ffmpeg et ImageMagick statiques pèsent
  plusieurs dizaines de Mo chacun). Strip des symboles, désactiver les codecs et formats inutiles.
- Chaque mise à jour de Forma (Sparkle) re-télécharge le DMG complet : envisager des deltas Sparkle si le poids gêne.
- Épingler les versions et noter dans les notes de release quand un moteur change.

## Vérification

1. Mac propre (ou compte utilisateur neuf) **sans Homebrew** : installer le DMG, lancer chaque outil
   (convertir une vidéo, assembler, diaporama, sous-titres incrustés, JXL/WebP, transcription haute qualité).
2. Mac avec Homebrew : le comportement est identique, et l'option « Préférer Homebrew » prend bien la main.
3. `spctl --assess` et notarisation acceptés avec les nouveaux binaires.
4. Suite de tests existante + nouveaux tests de résolution des outils.
5. `otool -L` sur chaque binaire : aucune dépendance hors du système.

## Ordre conseillé

1. Résolution (étape 1) + ffmpeg (lot 1) → release **2.1**.
2. ImageMagick (lot 2).
3. whisper-cli (lot 3), puis yt-dlp si utile.

## Décisions à prendre

- Mac Intel : supporté ou non ? (double la taille si universel)
- Quels outils de compression (pngquant, oxipng, gifsicle) embarquer, selon leur licence ?
- Versionner les binaires construits, ou les reconstruire à chaque release ?

## État (2026-12-25, branche `embedded-engines`)

Lots 1 à 3 faits : `ffmpeg`, `ffprobe`, `magick`, `cwebp`, `cjxl` et `whisper-cli` sont dans `Contents/Helpers`.

Décisions prises par défaut, à confirmer :
- **Mac Intel** : moteurs arm64 seulement ; sur Intel, Forma cherche Homebrew comme avant.
- **Compression** : pngquant et gifsicle (GPL) exclus. mozjpeg et oxipng (permissifs) possibles plus tard. `cwebp` et `cjxl`
  embarqués, car leurs bibliothèques sont déjà construites pour ImageMagick.
- **Binaires** : non versionnés ; construits une fois dans `Vendor/bin`, à refaire quand `scripts/engines/sources.txt` change.
  `release.sh --publish` refuse une app incomplète.
- **yt-dlp** : non embarqué, Forma l'installe et le met à jour déjà.
- **libheif, OpenJPEG, LibRaw** : non inclus, macOS lit et écrit ces formats.
- **x264 / x265** (GPL) : absents. Un encodage logiciel passe par un ffmpeg installé qui les a, sinon par VideoToolbox.

Taille du DMG : 19 Mo (2.0) → 59 Mo.
