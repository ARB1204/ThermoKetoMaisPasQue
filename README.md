# ThermoKeto

Application web autonome **100 % en français**, au design inspiré des *Apple Human Interface Guidelines* (macOS, iPhone PWA hors-ligne & Smart TV), dédiée aux recettes **Thermomix** et **cétogènes**, accompagnée de son pipeline d'extraction local (**PDF** + **OCR natif Apple Vision** + **EPUB** + **Ollama**).

---

## Structure du projet

```text
.
├── index.html                   # App web responsive Apple HIG (HTML/CSS/JS vanilla, zéro dépendance)
├── manifest.webmanifest         # Manifeste PWA (chemins relatifs GitHub Pages)
├── sw.js                        # Service Worker Network-First (fonctionnement hors-ligne)
├── icons/                       # Icônes PNG (192×192, 512×512, apple-touch-icon 180×180)
├── thermoketo_recipes.json      # Base maître des recettes (append-only, dédupliquée par id)
├── extract_recipes.py           # Pipeline Python d'extraction résumable (PDF, OCR, EPUB, Ollama)
├── ocr_pdf.swift                # Source Swift de l'outil OCR natif macOS (PDFKit + Apple Vision)
├── extraction_checkpoint.json   # Suivi exact des fichiers/pages/chapitres traités (ignoré par Git)
├── needs_ocr.log                # Journal des pages/PDF scannés passés à l'OCR (ignoré par Git)
├── tmx_pdfs/                    # Liens symboliques vers vos bibliothèques locales (ignoré par Git)
├── tests/                       # Suite de tests unitaires et d'intégration (pytest)
└── LICENSE                      # Licence GNU GPL v3.0
```

---

## Installation locale (macOS Apple Silicon)

### 1. Environnement Python & liens symboliques
```bash
python3 -m venv .venv
.venv/bin/pip install -r requirements.txt

mkdir -p tmx_pdfs
ln -sfn /Users/arnaud/Documents/Livres/TMX tmx_pdfs/tmx
ln -sfn /Users/arnaud/Documents/Livres/Keto tmx_pdfs/keto
```

### 2. Compilation de l'outil OCR natif (Apple Vision)
Aucune installation Homebrew requise : `ocr_pdf.swift` exploite `PDFKit` et `Vision` (`fr-FR`, `en-US`, `es-ES`) directement sur le Neural Engine :
```bash
swiftc -O -framework PDFKit -framework Vision -framework CoreGraphics ocr_pdf.swift -o ocr_pdf
```

### 3. Ollama local
Assurez-vous qu'Ollama tourne localement et dispose de `qwen2.5:7b` (ou d'un autre modèle installé, détecté automatiquement) :
```bash
ollama serve
ollama pull qwen2.5:7b
```

---

## Extraction des recettes (`extract_recipes.py`)

Le script écrit de manière atomique à chaque page/chapitre : vous pouvez interrompre à tout moment avec **`Ctrl+C`** et relancer la même commande pour reprendre exactement où vous vous êtes arrêté.

```bash
# Lister toutes les sources détectées (PDF, PDF majuscules, EPUB) sans appeler Ollama
.venv/bin/python extract_recipes.py --dry-run

# Test rapide sur 1 livre Keto (10 premiers chapitres)
.venv/bin/python extract_recipes.py --source keto --limit-files 1 --max-units 10 --verbose

# Traiter toute la bibliothèque Keto (EPUB + PDF)
.venv/bin/python extract_recipes.py --source keto

# Traiter un livre spécifique (avec OCR automatique si PDF scanné)
.venv/bin/python extract_recipes.py --file "Les Soupes en 4 Saisons" --verbose

# Traiter l'ensemble des bibliothèques TMX + Keto (reprise automatique par checkpoint)
.venv/bin/python extract_recipes.py

# Forcer un modèle Ollama précis ou désactiver l'OCR
.venv/bin/python extract_recipes.py --model qwen2.5:7b
.venv/bin/python extract_recipes.py --no-ocr
```

---

## Lancer ThermoKeto (macOS, iPhone & GitHub Pages)

### En local
```bash
python3 -m http.server 8080
```
Ouvrez ensuite `http://localhost:8080` dans Safari ou Chrome.

*(En ouverture directe `file://index.html`, un bouton **Charger un fichier JSON** permet également de charger `thermoketo_recipes.json` sans serveur.)*

### Sur iPhone (PWA hors-ligne) & GitHub Pages
1. Déployez le dépôt sur GitHub Pages (branche `main`, dossier `/`).
2. Ouvrez l'URL dans **Safari sur iPhone** puis touchez **Partager → Sur l'écran d'accueil**.
3. Le Service Worker (`sw.js`, stratégie *Network-First*) met automatiquement en cache l'application et `thermoketo_recipes.json` pour une utilisation 100 % hors-ligne en cuisine.

---

## Tests

```bash
.venv/bin/python -m pytest -v
```

---

## Licence

© 2026 Arnaud B. — Distribué sous **Licence GNU GPL-3.0**. Voir [LICENSE](LICENSE).
