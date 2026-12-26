# ThermoKeto — Spécification de conception

**Date :** 26 décembre 2026
**Auteur :** Arnaud B. (`© 2026 Arnaud B.`)
**Licence :** GNU General Public License v3.0 (`GPL-3.0`)
**Workspace :** `/Users/arnaud/Documents/Dev/TMX`

---

## 1. Intention & Objectif

Construire **ThermoKeto**, une application web autonome 100 % en français, au design inspiré des *Apple Human Interface Guidelines* (macOS & iPhone), dédiée à la consultation et à la préparation en cuisine de recettes **Thermomix** (principalement cétogènes, mais couvrant aussi soupes, plats Varoma, pains, pâtes et desserts classiques).

La base de recettes est alimentée localement et de manière itérative à partir des bibliothèques personnelles de livres numériques :
- `/Users/arnaud/Documents/Livres/TMX` (132 PDF, ~5,5 Go — livres français, espagnols, éditions historiques et magazines *Thermomix et vous*).
- `/Users/arnaud/Documents/Livres/Keto` (8 livres `.epub`, dont un dossier `.epub` décompressé, et 2 PDF).

L'ensemble des documents doit pouvoir être traité de bout en bout, y compris les PDF scannés sans couche texte via un OCR local, tout en permettant d'interrompre et de reprendre l'extraction à tout moment sans perte.

---

## 2. Objectifs, Non-objectifs et Anti-objectifs

### Objectifs
- **Application web Apple HIG fluide (macOS, iPhone, Smart TV)** : HTML/CSS/JS vanilla, zéro dépendance runtime externe, installable en PWA hors-ligne sur iPhone (« Sur l'écran d'accueil ») et déployable telle quelle sur GitHub Pages.
- **Expérience cuisine pratique** : recherche instantanée sans sensibilité aux accents, filtrage multi-critères (catégorie, Keto, Varoma, glucides nets, livre source, favoris), ajustement dynamique des portions, liste de courses locale, et mode cuisine guidé étape par étape avec paramètres Thermomix (temps, température, vitesse, sens inverse), minuteur sonore compatible iOS et maintien de l'écran actif (`Wake Lock`).
- **Pipeline d'extraction local universel** : prise en charge des PDF texte (`pypdf`), des PDF scannés (OCR local automatique Apple Vision), des fichiers `.epub` (archives ZIP et dossiers décompressés), traduction/normalisation en français via Ollama local, validation stricte du schéma JSON, reprise exacte par checkpoint et base maître *append-only* dédupliquée par `id`.
- **Zéro duplication disque** : accès aux 5,5 Go de livres via liens symboliques dans `tmx_pdfs/`.

### Non-objectifs
- Pas de serveur backend distant, pas de compte utilisateur, pas de synchronisation cloud.
- Pas d'API LLM payante / cloud (100 % Ollama local).
- Pas d'application native Swift/Xcode pour iOS.

### Anti-objectifs (ce qui constituerait un échec)
- Perdre la progression d'extraction après plusieurs heures lors d'un arrêt (`Ctrl+C`), d'un timeout Ollama ou d'un PDF corrompu.
- Corrompre `thermoketo_recipes.json` ou écraser/dupliquer des recettes existantes.
- Produire des recettes hors schéma JSON (champs manquants, types invalides, catégories ou illustrations non conformes).
- Ignorer silencieusement les livres `.epub` du dossier Keto ou les PDF scannés du dossier TMX.
- Casser le chargement sur iOS Safari, GitHub Pages (chemins absolus), ou moteurs JS plus anciens (ex. Smart TV avec syntaxe ES2020+).

---

## 3. Approches envisagées et choix retenu

### Approche 1 (Retenue) — OCR natif Apple Vision (micro-outil Swift compilé) + Pipeline Python unifié + PWA Apple HIG
- **Comment** : un micro-utilitaire `ocr_pdf.swift` (~70–100 lignes, compilé une fois avec `/usr/bin/swiftc` en binaire `ocr_pdf`) utilise les frameworks natifs macOS `PDFKit` et `Vision` (`VNRecognizeTextRequest`, mode `.accurate`, langues `["fr-FR", "en-US", "es-ES"]`). `extract_recipes.py` l'appelle automatiquement dès qu'une page PDF contient trop peu de texte exploitable.
- **Avantages** : exécution matérielle sur Apple Silicon (Neural Engine), zéro dépendance Homebrew, excellente précision sur les mises en page multi-colonnes françaises/espagnoles/anglaises, rendu PDF direct en mémoire sans `poppler`/`pdftoppm`.
- **Compromis** : le binaire OCR est spécifique à macOS (acceptable car le pipeline d'extraction tourne localement sur ce Mac ; la PWA reste 100 % multi-plateforme).

### Approche 2 (Écartée) — OCR via Homebrew (`poppler` + `tesseract` ARM + `tesseract-lang`)
- **Pourquoi écartée** : le `tesseract` présent sur la machine est un binaire Intel (`/usr/local/bin/tesseract`) sans pack français (`eng` seul). Réinstaller `poppler` et `tesseract-lang` serait lourd, sensiblement plus lent, et moins fiable sur les magazines *Thermomix et vous*.

### Approche 3 (Écartée) — Mono-fichier `index.html` sans couche PWA
- **Pourquoi écartée** : empêcherait l'installation hors-ligne complète sur iPhone et la stratégie *Network-First* recommandée pour GitHub Pages.

---

## 4. Architecture & Structure du Workspace

```text
/Users/arnaud/Documents/Dev/TMX/
├── index.html                   # App web ThermoKeto (HTML/CSS/JS vanilla, zéro dépendance)
├── manifest.webmanifest         # Manifeste PWA (chemins relatifs GitHub Pages)
├── sw.js                        # Service Worker Network-First (hors-ligne)
├── icons/
│   ├── icon-192.png
│   ├── icon-512.png
│   └── apple-touch-icon.png     # 180×180 pour iOS
├── thermoketo_recipes.json      # Base maître append-only, dédupliquée par id (suivie par Git, servie par la PWA)
├── extract_recipes.py           # Pipeline d'extraction PDF + OCR + EPUB + Ollama
├── ocr_pdf.swift                # Source Swift de l'outil OCR natif (PDFKit + Vision)
├── ocr_pdf                      # Binaire arm64 compilé localement (ignoré par Git)
├── extraction_checkpoint.json   # État fin des fichiers/pages/chapitres déjà traités (ignoré par Git)
├── needs_ocr.log                # Journal des PDF/pages scannés (statut OCR) (ignoré par Git)
├── tmx_pdfs/                    # Dossier de liens symboliques locaux (ignoré par Git pour ne pas casser GitHub Pages)
│   ├── tmx -> /Users/arnaud/Documents/Livres/TMX
│   └── keto -> /Users/arnaud/Documents/Livres/Keto
├── .venv/                       # Environnement Python local (pypdf) (ignoré par Git)
├── requirements.txt             # pypdf
├── tests/                       # Tests unitaires Python & validation schéma
├── LICENSE                      # GNU GPL v3.0 (texte officiel complet)
├── .gitignore
└── README.md                    # Guide d'utilisation et commandes du pipeline
```

---

## 5. Schéma JSON strict (`thermoketo_recipes.json`)

Le fichier `thermoketo_recipes.json` est un tableau JSON (`[...]`) de recettes respectant **strictement** ce schéma :

```json
{
  "id": "slug-en-minuscules-sans-accents",
  "title": "Titre en français",
  "category": "Soupes & Potages | Poissons & Varoma | Plats Cétogènes | Gâteaux & Desserts Classiques | Pains & Pâtes | Autres",
  "tags": ["Cétogène", "Varoma", "Desserts", "Notebook TMX", "Notebook Keto"],
  "source": "Nom exact du livre PDF",
  "isKeto": true,
  "isVaroma": false,
  "illustration": "plat | soupe | poisson | cake | chocolat | millefeuille | pain | beurre",
  "servings": 4,
  "prepTimeMin": 10,
  "cookTimeMin": 20,
  "restTimeMin": 0,
  "difficulty": "Facile | Moyen | Difficile",
  "nutrition": { "calories": 0, "netCarbsG": 0, "fatG": 0, "proteinG": 0 },
  "ingredients": [{ "section": "Principal", "name": "Nom", "qty": 100, "unit": "g" }],
  "steps": [{ "instruction": "Action détaillée", "timeSec": 60, "temp": "100°C", "speed": "2", "reverse": false }]
}
```

### Règles de validation et normalisation (appliquées côté Python avant écriture)
- `id` : slug ASCII en minuscules `[a-z0-9-]+` généré depuis le titre français (sans accents). Déduplication stricte : si `id` existe déjà dans `thermoketo_recipes.json`, la recette existante est conservée (mode *append-only*).
- `title` : chaîne non vide, en français.
- `category` : exactement l'une des 6 valeurs autorisées :
  1. `Soupes & Potages`
  2. `Poissons & Varoma`
  3. `Plats Cétogènes`
  4. `Gâteaux & Desserts Classiques`
  5. `Pains & Pâtes`
  6. `Autres`
- `tags` : tableau de chaînes dédupliquées. Inclut automatiquement `Notebook TMX` pour les sources issues de `tmx_pdfs/tmx` et `Notebook Keto` pour les sources issues de `tmx_pdfs/keto`, ainsi que `Cétogène` si `isKeto` est vrai et `Varoma` si `isVaroma` est vrai.
- `source` : nom exact du fichier livre sans extension (ex. `Les Soupes en 4 Saisons`, `50 Nuances de gras, par Monsieur Keto...`).
- `isKeto`, `isVaroma` : booléens stricts.
- `illustration` : exactement l'une des 8 valeurs : `plat`, `soupe`, `poisson`, `cake`, `chocolat`, `millefeuille`, `pain`, `beurre` (avec heuristique de repli cohérente avec la catégorie/titre si Ollama renvoie une valeur hors liste).
- `servings`, `prepTimeMin`, `cookTimeMin`, `restTimeMin` : entiers `>= 0` (`servings >= 1`, défaut `4`).
- `difficulty` : `Facile`, `Moyen` ou `Difficile` (défaut `Facile`).
- `nutrition` : objet avec 4 nombres `>= 0` (`calories`, `netCarbsG`, `fatG`, `proteinG`), `0` si inconnu.
- `ingredients` : liste non vide d'objets `{ section: str, name: str, qty: number, unit: str }` (`section` défaut `"Principal"`, `qty` nombre `>= 0`, `unit` chaîne).
- `steps` : liste non vide d'objets `{ instruction: str, timeSec: int >= 0, temp: str, speed: str, reverse: bool }` (`temp` ex. `"100°C"`, `"Varoma"`, `""` ; `speed` ex. `"2"`, `"cuillère"`, `"Turbo"`, `"Épi"`, `""`).

---

## 6. Conception du Pipeline d'Extraction (`extract_recipes.py` + `ocr_pdf`)

### 6.1 Découverte des sources
- Parcours récursif de `tmx_pdfs/` en suivant les liens symboliques (`tmx/` et `keto/`), tri déterministe par chemin relatif.
- Formats supportés :
  - **PDF** (`.pdf`, `.PDF`).
  - **EPUB archive** (`.epub` fichier ZIP) : lecture via `zipfile` + `META-INF/container.xml` + fichier `.opf` (ordre du `<spine>`) + extraction texte propre des XHTML/HTML via `html.parser` (stdlib).
  - **EPUB dossier décompressé** (`.epub/` répertoire, format Apple Books comme `Régime Cétogène - Challenge - Jessica C. Harwell (2018).epub`) : même logique OPF/spine directement sur le système de fichiers.
- Les autres formats non-livres (`.xlsx`, `.rtf`, `.DS_Store`) sont ignorés proprement avec un log informatif.

### 6.2 Extraction de texte & OCR automatique Apple Vision
- Pour chaque page d'un PDF :
  1. Tentative d'extraction texte native avec `pypdf`.
  2. Si le texte nettoyé est sous le seuil exploitable (défaut : `< 50` caractères alphanumériques, ou forte proportion de caractères de contrôle/illisibles), la page est considérée comme scannée.
  3. Sauf si `--no-ocr` est activé, le pipeline invoque `./ocr_pdf <chemin_pdf> <page_1_indexed>` (binaire compilé depuis `ocr_pdf.swift`).
     - `ocr_pdf` charge la page via `PDFDocument`, la rasterise en mémoire à ~200 DPI sur fond blanc, puis exécute `VNRecognizeTextRequest` (`recognitionLevel = .accurate`, `usesLanguageCorrection = true`, `recognitionLanguages = ["fr-FR", "en-US", "es-ES"]`), trie les blocs de haut en bas (en respectant les colonnes lorsque pertinent) et renvoie le texte UTF-8 sur `stdout`.
     - Le pipeline supporte l'OCR par lots de pages contiguës (ex. `--pages 1-10` ou appel par page avec JSON en sortie) pour éviter de recharger un gros PDF de 500 Mo à chaque page.
  4. Chaque PDF ayant nécessité de l'OCR est journalisé dans `needs_ocr.log` (horodatage ISO, chemin relatif, numéros de pages, statut `OCR_OK` / `OCR_EMPTY` / `OCR_ERROR` / `SKIPPED_NO_OCR`).

### 6.3 Découpage & Extraction LLM (Ollama local)
- **Découverte du modèle** : interroge `http://localhost:11434/api/tags`. Sélectionne `qwen2.5:7b` s'il est installé (ou le modèle passé via `--model`), sinon bascule automatiquement sur le meilleur modèle disponible localement (en affichant clairement lequel est utilisé) et échoue proprement avec un message d'aide clair si Ollama est arrêté ou sans modèle.
- **Fenêtrage intelligent** :
  - Pour éviter de couper une recette qui chevauche 2 pages PDF, les pages sont traitées par fenêtres glissantes configurables (ex. blocs de 2 pages avec contexte ou regroupement jusqu'à ~3 500 caractères) ; pour les EPUB, chaque document XHTML du spine est découpé par sections/sous-blocs de taille maîtrisée (~3 500–4 500 caractères).
  - Les pages manifestement non-recettes (sommaires, couverture, pages blanches, mentions légales, index purs) sont filtrées rapidement avant appel Ollama pour économiser des heures de calcul sur les 134 fichiers.
- **Appel Ollama** : `POST http://localhost:11434/api/generate` avec `stream: false`, `format: "json"`, température basse (`0.1`), timeout généreux (180 s) et 2 tentatives en cas d'erreur transitoire.
- **Prompt** : demande une liste JSON `{"recipes": [...]}` conforme au schéma strict, en **français** (traduction automatique des livres anglais/espagnols, adaptation des étapes au Thermomix pour les livres Keto généraux tout en restant fidèle aux ingrédients et macros, estimation prudente des macros si absentes ou `0`).

### 6.4 Reprise exacte (`extraction_checkpoint.json`) & Persistance atomique
- `extraction_checkpoint.json` enregistre par fichier (clé = chemin relatif sous `tmx_pdfs/` + empreinte `size`/`mtime`) :
  - `status` : `in_progress` | `completed` | `error`
  - `total_units` (nombre de pages PDF ou chapitres EPUB)
  - `last_unit_index` (dernier index traité et sauvegardé)
  - `ocr_pages` (liste des pages passées à l'OCR)
  - `recipes_extracted` (compteur)
  - `updated_at`
- À la fin de chaque unité (ou petit lot), écriture atomique (`*.tmp` + `os.replace`) de `thermoketo_recipes.json` (si nouvelles recettes) puis de `extraction_checkpoint.json`.
- Gestion propre de `SIGINT` (`Ctrl+C`) et `SIGTERM` : termine proprement l'unité en cours, flush les fichiers et quitte sans corruption.

### 6.5 Interface CLI de `extract_recipes.py`
Options prévues :
- `--source [all|tmx|keto]` (défaut `all`)
- `--file <filtre_nom>` (traite uniquement les fichiers dont le nom contient la chaîne)
- `--limit-files N` / `--max-units N` (pratique pour tester ou avancer par sessions)
- `--model <nom_modele>` (override Ollama)
- `--no-ocr` (désactive l'OCR et journalise seulement dans `needs_ocr.log`)
- `--reprocess` (force le retraitement d'un fichier ciblé sans casser l'append-only)
- `--dry-run` (analyse les fichiers/pages sans appeler Ollama ni modifier le JSON)
- `--verbose`

---

## 7. Conception de l'Application Web ThermoKeto (Apple HIG & PWA)

### 7.1 Direction esthétique Apple HIG
- **Typographie** : pile système Apple (`-apple-system, BlinkMacSystemFont, "SF Pro Display", "SF Pro Text", system-ui, sans-serif`), hiérarchie nette (Large Title style iOS/macOS, sous-titres secondaires, chiffres tabulaires `font-variant-numeric: tabular-nums` pour les temps, quantités et macros).
- **Surface & Matériaux** : fond neutre clair/sombre (`#F5F5F7` / `#000000`), cartes élevées (`#FFFFFF` / `#1C1C1E`), barres translucides (`backdrop-filter: blur(20px) saturate(180%)`), bordures cheveux (`0.5px`/`1px`), accents sobres (vert sauge/émeraude Keto + bleu/orange système pour Varoma et minuteurs). Mode clair/sombre automatique (`prefers-color-scheme`) avec bascule manuelle mémorisée.
- **Responsive 3 niveaux** :
  - **iPhone** : vue 1 colonne fluide, safe areas (`env(safe-area-inset-top/bottom)`), filtres en bandeau horizontal tactile, fiche recette en panneau plein écran fluide, navigation tactile par onglets (Recettes / Favoris / Courses).
  - **macOS / iPad** : barre latérale de filtres & catégories + grille de cartes responsive + panneau détail riche (ou vue détail dédiée avec retour rapide).
  - **Grand écran / Smart TV** : breakpoint `@media (min-width: 820px) and (orientation: landscape)` avec typographie confortable, focus clavier/télécommande (`:focus-visible`) et bouton plein écran (masqué en mode standalone iOS).
- **Illustrations SVG intégrées** : 8 illustrations vectorielles soignées et cohérentes (une par valeur `illustration` : `plat`, `soupe`, `poisson`, `cake`, `chocolat`, `millefeuille`, `pain`, `beurre`), zéro dépendance image externe.

### 7.2 Fonctionnalités clés
1. **Recherche & Filtrage instantanés** :
   - Barre de recherche insensible à la casse et aux accents (titre, ingrédients, source, tags).
   - Filtres combinables : Catégorie (les 6 exactes), badge rapide **Cétogène**, badge rapide **Varoma**, **Favoris**, filtre **Glucides nets max** (ex. Tous / ≤ 5 g / ≤ 10 g / ≤ 20 g), filtre par **Livre source**, et tri (Pertinence/Titre, Temps total croissant, Glucides nets croissants, Calories).
   - Compteur dynamique de recettes affichées et statistiques rapides de la bibliothèque.
2. **Fiche Recette complète** :
   - En-tête avec illustration, badges (`Cétogène`, `Varoma`, difficulté, livre source, temps prépa / cuisson / repos).
   - Cartes nutritionnelles (Calories, Glucides nets, Lipides, Protéines) avec mise en avant des glucides nets.
   - **Calculateur de portions dynamique** (`-` / `+` de 1 à 24 portions) mettant à jour les quantités d'ingrédients en temps réel avec arrondi lisible (fractions propres ou décimales françaises).
   - **Ingrédients groupés par `section`** : cases à cocher pour vérifier son plan de travail + bouton « Ajouter à la liste de courses ».
   - **Étapes Thermomix structurées** : chaque étape affiche clairement ses badges machine (`timeSec` formaté `mm:ss` / `h min`, `temp`, `speed`, et indicateur visuel `Sens inverse` si `reverse: true`).
3. **Mode Cuisine Guidé (Étape par étape)** :
   - Vue plein écran épurée à fort contraste lisible à distance sur le plan de travail.
   - Affichage géant des 3 cadrans Thermomix de l'étape active (Temps, Température, Vitesse + Sens inverse).
   - **Minuteur intégré** pré-rempli avec `timeSec` de l'étape (Démarrer / Pause / Réinitialiser) avec signal sonore Web Audio API (débloqué au premier tap pour iOS Safari).
   - **Screen Wake Lock API** activé automatiquement en mode cuisine (et ré-acquis sur `visibilitychange`) pour éviter la mise en veille de l'iPhone les mains farinées.
   - Navigation Précédent / Suivant (boutons larges + raccourcis clavier `←`, `→`, `Espace`, `Échap`).
4. **Favoris & Liste de courses (`localStorage`)** :
   - Ajout/retrait de favoris par `id`.
   - Liste de courses regroupant les ingrédients ajoutés (fusion des mêmes nom+unité), cochage au supermarché, ajout manuel libre, et bouton « Effacer les cochés » / « Tout vider ».
5. **Chargement résilient des données (Option A retenue)** :
   - `thermoketo_recipes.json` est versionné et servi directement à côté d'`index.html` (dépôt privé GitHub Pages ou serveur local).
   - L'app charge `./thermoketo_recipes.json` via `fetch()` avec mise en cache *Network-First* dans `sw.js` (fonctionne hors-ligne une fois visité sur iPhone).
   - En cas d'ouverture directe via `file://` (où certains navigateurs bloquent `fetch`), propose automatiquement un bouton « Charger `thermoketo_recipes.json` » via `<input type="file">` afin que l'ouverture locale sans serveur reste possible.
   - `.gitignore` exclut strictement les artefacts locaux/machine (`tmx_pdfs/`, `extraction_checkpoint.json`, `needs_ocr.log`, `ocr_pdf`, `.venv/`, `__pycache__/`, `.DS_Store`) afin qu'aucun lien symbolique local ne casse un déploiement GitHub Pages.
6. **Compatibilité technique PWA** :
   - Chemins 100 % relatifs (`./index.html`, `./sw.js`, `./thermoketo_recipes.json`, `icons/...`).
   - JavaScript vanilla strictement compatible ES2019 (pas d'optional chaining `?.` ni de nullish coalescing `??`) vérifié par `node --check`.
   - Pied de page discret : `© 2026 Arnaud B. · Licence GNU GPL-3.0`.

---

## 8. Ce qui est laissé à la discrétion du bâtisseur (implémentation)
- Les valeurs exactes des tokens CSS (espacements, courbes d'animation, rayons de bordure) dans l'esprit Apple HIG.
- Le dessin exact des 8 icônes/illustrations SVG et des icônes PNG PWA (`icons/`).
- La formulation précise du prompt système Ollama et les heuristiques internes de filtrage des pages non-recettes (sommaires, couvertures).
- L'organisation interne des fonctions dans `extract_recipes.py` et `index.html` (tant que le code reste clair, modulaire, sans dépendance externe côté web, et couvert par des tests).

---

## 9. Stratégie de vérification
- **Tests unitaires Python** : validation/normalisation du schéma JSON, slug & déduplication *append-only*, lecteur EPUB (archive ZIP + dossier décompressé), gestion du checkpoint & reprise, parsing/réparation de réponses Ollama simulées.
- **Test OCR réel** : compilation de `ocr_pdf.swift` et exécution vérifiée sur une vraie page scannée de `/Users/arnaud/Documents/Livres/TMX` avec écriture vérifiée dans `needs_ocr.log`.
- **Test pipeline de bout en bout** : exécution réelle de `extract_recipes.py` sur un premier échantillon (livres Keto EPUB + TMX PDF) pour peupler un `thermoketo_recipes.json` initial authentique (si Ollama est joignable et dispose d'un modèle local).
- **Vérification Web App & PWA** : contrôle syntaxique `node --check` sur tout le JS (`sw.js` et script extrait d'`index.html`), puis vérification visuelle et interactive sur serveur HTTP local (vues macOS & iPhone : filtres, portions, mode cuisine + minuteur, liste de courses, 0 erreur console).
