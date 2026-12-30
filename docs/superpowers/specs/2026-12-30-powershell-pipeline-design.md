# ThermoKeto — Pipeline PowerShell 7.6 unifié (Import → Archive, OCR, Extraction, Photos, Google Drive & Dashboard)

**Date** : 2026-12-30  
**Statut** : Prêt pour validation utilisateur  
**Cible** : Pipeline local macOS 100 % sans Python (PowerShell 7.6 + helper natif Swift PDFKit/Apple Vision + `cwebp`), alimentant `thermoketo_recipes.json`, `photos/` et Google Drive pour la PWA Blazor ThermoKeto.

---

## 1. Intention & Pourquoi

L'utilisateur souhaite **éliminer complètement Python** du projet et remplacer les scripts dispersés (`extract_recipes.py`, `extract_photos.py`, `sync_google_drive.py`, `deduplicate_recipes.py`, etc.) par **un pipeline PowerShell 7.6 unifié, lisible et autonome**, piloté par une boîte de dépôt **`import/` → `archive/`** avec déclenchement automatique, reprise après interruption et **dashboard HTML temps réel** d'avancement.

---

## 2. Objectifs, Non-Objectifs et Anti-Objectifs

### Objectifs
1. **Zéro Python dans le dépôt** : une fois le pipeline PowerShell testé et validé, supprimer proprement tous les anciens scripts `.py`, `requirements.txt`, `tests/test_*.py` et `.venv/`.
2. **Workflow `import/` → `archive/` automatique** :
   - Déposer un fichier `.pdf` ou `.epub` (ou un dossier `.epub/`) dans `import/` (ou `import/keto/` / `import/tmx/` pour attribuer le tag `Notebook Keto` / `Notebook TMX`) déclenche automatiquement tout le traitement en mode `-Watch`.
   - Chaque livre passe successivement par 5 étapes tracées : **Lecture / OCR (Apple Vision XY-Cut)** → **Extraction recettes (`qwen2.5:7b`)** → **Extraction & matching photos (`cwebp`)** → **Synchronisation Google Drive** → **Archivage dans `archive/`** (ou `archive/errors/` si le fichier est corrompu/illisible).
3. **Reprise fiable après interruption** :
   - Un fichier `pipeline_checkpoint.json` (écrit atomiquement à chaque unité/page) mémorise l'avancement exact par fichier (`fingerprint`, `lastUnitIndex`, `stage`, `recipesExtracted`, `ocrPages`).
   - Tant qu'un livre n'est pas arrivé au bout de ses étapes, il reste dans `import/`. Au redémarrage, le pipeline reprend exactement à l'unité ou à l'étape où il s'était arrêté sans dupliquer aucune recette.
4. **Conservation intégrale des données et acquis** :
   - Préserve sans perte `thermoketo_recipes.json` (schéma strict 16 clés, 1 750+ recettes), `photos/` + `photos/manifest.json` (576+ photos), `gdrive_credentials.json`, `.gdrive_token.json`, ainsi que la PWA Blazor (`blazor/`).
   - Conserve les optimisations clés du pipeline précédent : OCR Apple Vision **XY-Cut multi-colonnes**, **smart PDF page pairing** (ne fusionne deux pages que pour les vraies continuations), **dédoublonnage canonique** des titres à l'insertion, photos HD (`full`) + vignettes (`thumb`) avec filtrage des logos répétés, et synchro Google Drive incrémentale par SHA-1 sans jamais toucher à `recipes-changes.json` ni `user-photos/`.
5. **Dashboard HTML temps réel** (`pipeline/dashboard/index.html`) :
   - Servi localement par un serveur HTTP PowerShell intégré (`http://127.0.0.1:8780/`) et alimenté par `pipeline_status.json` (rafraîchissement auto toutes les 2 s).
   - Affiche : état global (`Traitement en cours` / `En veille` / `Erreur`), livre et étape actifs (`OCR`, `Extraction`, `Photos`, `Google Drive`, `Archivage`), barre de progression de l'unité courante, compteurs (recettes totales + par catégorie, photos, file `import/`, livres archivés, erreurs), file d'attente, historique des archives et journal en direct.
6. **Code PowerShell lisible & testé** : découpé en 1 script point d'entrée + 6 petits modules `.psm1` clairs, couverts par une suite de tests PowerShell autonome (`pipeline/tests/Invoke-PipelineTests.ps1`, zéro module externe à installer).

### Non-Objectifs
- Ne pas modifier la PWA Blazor (`blazor/`), ni le schéma JSON strict à 16 clés, ni la structure Google Drive attendue par Blazor.
- Ne pas déplacer ni altérer les fichiers sources originaux dans `/Users/arnaud/Documents/Livres/TMX` et `/Users/arnaud/Documents/Livres/Keto`.
- Ne pas réécrire un serveur d'édition local pour la PWA vanilla (`serve_thermoketo.py`) : la PWA Blazor + Google Drive porte désormais l'édition/suppression.
- Pas de dépendance Homebrew supplémentaire (`poppler` non requis : PDFKit + Apple Vision natifs macOS suffisent).

### Anti-Objectifs
- Un seul script `.ps1` monolithique de 2 000 lignes difficile à lire.
- Ouvrir un fichier dans `import/` alors qu'il est encore en cours de copie (Finder / téléchargement).
- Corruption de `thermoketo_recipes.json`, `photos/manifest.json` ou `pipeline_checkpoint.json` en cas de `Ctrl+C` ou arrêt brutal → toutes les écritures doivent être atomiques (`.tmp` + remplacement) sous verrou exclusif.
- Commiter des livres PDF/EPUB (`import/`, `archive/`), des photos de livres (`photos/`), ou des secrets OAuth dans Git.
- Afficher une mention de licence ou `Arnaud B.` dans le pied de page du dashboard HTML.

---

## 3. Contraintes techniques

- **Environnement cible** : macOS Apple Silicon (`arm64`), **PowerShell 7.6.3** (`/usr/local/bin/pwsh`), `swiftc` (SDK macOS natif PDFKit + Vision), `/opt/homebrew/bin/cwebp`, Ollama local (`http://127.0.0.1:11434`, modèle prioritaire `qwen2.5:7b`).
- **Compatibilité stricte des formats existants** :
  - `thermoketo_recipes.json` : tableau JSON de recettes strictes à 16 clés (`id`, `title`, `category` parmi les 6 exactes, `tags`, `source`, `isKeto`, `isVaroma`, `illustration` parmi les 8 exactes, `servings`, `prepTimeMin`, `cookTimeMin`, `restTimeMin`, `difficulty`, `nutrition`, `ingredients`, `steps`).
  - `photos/manifest.json` : `{ "<id>": { "file": "<id>.webp", "kind": "full"|"thumb", "w": int, "h": int } }`.
  - Google Drive `ThermoKeto/` : écrit uniquement `recipes-base.json`, `photos-manifest.json` (enrichi `sha1`) et `photos/<id>.webp` ; ne touche jamais à `recipes-changes.json` ni `user-photos/`.
  - Réutilise les fichiers locaux existants `gdrive_credentials.json` et `.gdrive_token.json`.
- **Dashboard HTML** : HTML/CSS/JS vanilla autonome (0 CDN externe), palette **Verrière Botanique** (`#F8F5F1` / `#131013`, `#822F50` / `#D66C95`, `#4C7434`, `#2F6F94`), JS strict ES2019 (pas de `?.` ni `??`).
- **`.gitignore`** : exclure `import/`, `archive/`, `pipeline_checkpoint.json`, `pipeline_status.json`, `pdf_helper`.

---

## 4. Approches étudiées et choix retenu

| Approche | Principe | Compromis | Décision |
| :--- | :--- | :--- | :--- |
| **Approche A** *(Retenue)* | **PowerShell 7.6 modulaire (`Invoke-ThermoKetoPipeline.ps1` + 6 `.psm1`) + 1 helper Swift PDFKit/Apple Vision unifié (`pdf_helper`)** | 0 Python, 0 dépendance Homebrew (`poppler`), lecture PDF native + OCR XY-Cut + découpe photos rapides, modules PowerShell courts et très lisibles. | **Retenue par l'utilisateur** — lisibilité maximale, zéro Python, zéro nouvelle dépendance. |
| **Approche B** | Monolithe PowerShell unique + `brew install poppler` (`pdftotext`/`pdfimages`) | Un seul fichier mais ~1 800 lignes difficiles à maintenir + dépendance Homebrew. | Écartée : nuit à la lisibilité. |
| **Approche C** | PowerShell 7.6 + NuGet `UglyToad.PdfPig` via `Add-Type` + `ocr_pdf`/`scan_pdf_photos` | Gestion de DLL NuGet plus lourde dans PowerShell et moins rapide que PDFKit natif déjà présent. | Écartée : complexité inutile sur macOS. |

---

## 5. Architecture détaillée

### 5.1 Organisation des fichiers

```text
/Users/arnaud/Documents/Dev/TMX/
├── import/                              # Boîte de dépôt (ignorée par Git) : racine, import/keto/, import/tmx/
├── archive/                             # Fichiers traités (ignorée par Git) : archive/, archive/keto/, archive/tmx/, archive/errors/
├── thermoketo_recipes.json              # Base maître 16 clés (préservée)
├── photos/                              # Photos WebP + manifest.json (préservées, ignorées par Git)
├── gdrive_credentials.json              # OAuth Desktop existant (ignoré par Git)
├── .gdrive_token.json                   # Token OAuth existant (ignoré par Git)
├── pipeline_checkpoint.json             # Suivi atomique de reprise (ignoré par Git)
├── pipeline_status.json                 # État temps réel pour le dashboard (ignoré par Git)
├── pdf_helper                           # Binaire Swift arm64 compilé (ignoré par Git)
├── blazor/                              # PWA Blazor .NET 11 — inchangée
└── pipeline/
    ├── Invoke-ThermoKetoPipeline.ps1    # Point d'entrée CLI (-Once | -Watch, -Port 8780, -NoDrive, -NoPhotos, -ForceReprocess, -AuthDrive, -DryRun)
    ├── pdf_helper.swift                 # Helper natif macOS : PDFKit texte + Apple Vision XY-Cut OCR + extraction photos PDF
    ├── com.thermoketo.pipeline.plist.template # Modèle launchd optionnel pour démarrage auto macOS
    ├── modules/
    │   ├── RecipeStore.psm1             # Normalisation 16 clés, slug, dédoublonnage canonique, I/O atomique & checkpoint
    │   ├── EpubReader.psm1              # Lecture EPUB (.epub zip ou dossier) via .NET ZipFile + XML + candidats photos EPUB
    │   ├── OllamaExtractor.psm1         # Sélection modèle (qwen2.5:7b), smart PDF pairing, appel Ollama, JSON tolérant
    │   ├── PhotoExtractor.psm1          # Matching 1-to-1 bilingue FR/EN, full vs thumb, conversion cwebp, photos/manifest.json
    │   ├── GoogleDriveSync.psm1         # Client Google Drive REST v3 + OAuth loopback + diff SHA-1 incrémental
    │   └── DashboardServer.psm1         # Écriture pipeline_status.json + serveur HTTP HttpListener en Runspace dédié
    ├── dashboard/
    │   └── index.html                   # Dashboard temps réel Verrière Botanique (auto-refresh 2 s)
    └── tests/
        ├── TestHarness.psm1             # Mini framework d'assertions PowerShell sans dépendance externe
        ├── Invoke-PipelineTests.ps1     # Lanceur global de tests (retourne code 0 si 100 % vert)
        ├── RecipeStore.Tests.ps1
        ├── EpubReader.Tests.ps1
        ├── OllamaExtractor.Tests.ps1
        ├── PhotoExtractor.Tests.ps1
        ├── GoogleDriveSync.Tests.ps1
        └── PipelineFlow.Tests.ps1       # Tests intégration import/ -> checkpoint/reprise -> archive/ + dashboard status
```

### 5.2 Helper Swift natif unifié (`pipeline/pdf_helper.swift`)
Remplace et unifie `ocr_pdf.swift` + `scan_pdf_photos.swift` en 3 sous-commandes JSON propres :
1. `pdf_helper info <pdf>` → `{ "pageCount": 124 }`
2. `pdf_helper extract-text <pdf> <page_spec> [--dpi 200] [--ocr-min-chars 40]` :
   - Pour chaque page demandée, extrait d'abord le texte natif PDFKit (`page.string`).
   - Si le texte natif nettoyé a moins de `ocr-min-chars` caractères (ou majoritairement illisible), lance automatiquement **Apple Vision** avec notre algorithme **XY-Cut multi-colonnes** (celui validé à `0,49 s/page` sur *La France Gourmande* p. 12).
   - Retourne `{ "pages": { "1": "...", ... }, "ocrPages": [1, ...], "errors": {} }`.
3. `pdf_helper extract-photos <pdf> <out_dir> [--dpi 150]` :
   - **Phase 1 (PDF natifs avec images embarquées)** : inspecte les flux images du PDF (via `CGPDFDictionary`/XObjects), élimine les logos/en-têtes répétés (`fréquence > 2` par `(w, h, sha1)`), extrait les photos plein cadre et vignettes inline en JPEG/PNG dans `<out_dir>`.
   - **Phase 2 (PDF scannés sans images embarquées exploitables)** : réutilise la logique Apple Vision éprouvée (`full_photo` avec pointeur Vorwerk `>` / `<`, grilles magazine 2×2 `quad_cards`, et recadrage `mixed_photo`).
   - Retourne un JSON `candidates` listant pour chaque image extraite : `file`, `page`, `w`, `h`, `titleHints`, `mode`.

### 5.3 Workflow `import/` → `archive/`, Surveillance Auto & Reprise
- **Convention de sous-dossiers dans `import/`** :
  - `import/keto/<fichier>` → tag `Notebook Keto` ; archivé dans `archive/keto/<fichier>`.
  - `import/tmx/<fichier>` ou `import/<fichier>` → tag `Notebook TMX` ; archivé dans `archive/tmx/<fichier>` (ou `archive/<fichier>`).
- **Détection & stabilité avant traitement (`-Watch`)** :
  - Un `System.IO.FileSystemWatcher` surveille `import/` (`IncludeSubdirectories = $true`, événements `Created` / `Renamed`) complété par un balayage de sécurité toutes les 5 secondes (les événements FSEvents macOS pouvant parfois être regroupés).
  - Avant de traiter un fichier détecté, le pipeline vérifie que sa taille et son `LastWriteTimeUtc` sont identiques sur 2 lectures espacées de `1,5 s` (évite de lire un gros PDF encore en cours de copie) et ignore les fichiers temporaires (`.DS_Store`, `*.tmp`, `*.part`, `*.crdownload`).
- **Machine à états par fichier & reprise après interruption** :
  - Chaque fichier dans `import/` est suivi dans `pipeline_checkpoint.json` par sa clé relative (`keto/mon-livre.epub`) et son empreinte (`taille:sha256_prefix`).
  - Étapes enregistrées : `extracting` (avec `lastUnitIndex` mis à jour atomiquement à chaque unité/page) → `photos` → `syncing` → `completed`.
  - Si le script est interrompu (`Ctrl+C`, erreur Ollama, extinction Mac) :
    - Le fichier **reste dans `import/`**.
    - Sur erreur Ollama transitoire (timeout / connexion), le checkpoint **n'avance pas** sur l'unité en échec.
    - Au redémarrage, le pipeline lit `pipeline_checkpoint.json` : si `stage == extracting`, il reprend à `lastUnitIndex + 1` ; si `stage == photos`, il passe directement aux photos ; si `stage == syncing`, il passe directement à Google Drive puis archive.
  - **Politique de résilience & erreurs en mode `-Watch` *(Arbitrage technique)* :**
    - **Ollama indisponible / timeout répété** : en mode `-Watch`, le pipeline reste actif (le dashboard HTTP reste en ligne), passe en `state: "error"` avec journal clair et réessaie avec backoff (`15 s → 30 s → 60 s`) dès qu'Ollama répond ; en mode `-Once`, il sort avec un code d'erreur non nul en préservant le checkpoint.
    - **Échec étape `photos`** (`pdf_helper` ou `cwebp`) : non bloquant — journalise un avertissement dans le dashboard et passe à `syncing` → `archive/` afin de ne jamais bloquer un livre déjà extrait.
    - **Échec étape `syncing` (Google Drive hors-ligne / token révoqué / 5xx)** : non bloquant sur l'archivage — le livre est archivé dans `archive/`, un drapeau `drivePendingSync = true` est persisté et la synchro Drive est retentée automatiquement au cycle suivant. En mode `-Watch` (non interactif / `launchd`), si `.gdrive_token.json` est absent ou révoqué, le pipeline **ne bloque jamais** sur une ouverture navigateur OAuth : il affiche un avertissement clair invitant à lancer `-AuthDrive`.
  - **Redépôt d'un fichier déjà traité *(Arbitrage technique)* :**
    - `pipeline_checkpoint.json` conserve les entrées `completed` (indexées par `fingerprint`). Si un fichier identique est redéposé par erreur dans `import/`, le pipeline l'ignore sans rappeler Ollama et l'archive immédiatement avec un log `"Déjà traité"`. L'option `-ForceReprocess` permet de forcer explicitement le retraitement complet (ex. nouveau modèle ou ré-extraction photos).
  - En fin de livre :
    1. Si `recipesExtracted > 0` et `-NoPhotos` non actif : `PhotoExtractor` extrait et associe les photos du livre, convertit en WebP via `cwebp`, met à jour `photos/manifest.json`.
    2. Si `-NoDrive` non actif et `gdrive_credentials.json` présent : `GoogleDriveSync` pousse incrémentalement `recipes-base.json`, les nouvelles photos WebP et `photos-manifest.json` vers Google Drive (ou pose `drivePendingSync = true` si hors-ligne).
    3. Le fichier est déplacé de `import/...` vers `archive/...` (avec suffixe horodaté si un fichier de même nom existe déjà dans `archive/`).
    4. Si un fichier est illisible/corrompu (impossible à ouvrir en PDF/EPUB), il est déplacé dans `archive/errors/` avec un fichier `.error.txt` à côté pour ne jamais bloquer les fichiers suivants.

### 5.4 Synchronisation Google Drive en PowerShell pur (`GoogleDriveSync.psm1`)
- Utilise `Invoke-RestMethod` sur `https://www.googleapis.com/drive/v3/files` et `https://www.googleapis.com/upload/drive/v3/files`.
- Lit directement `gdrive_credentials.json` et `.gdrive_token.json` (format 100 % compatible avec celui déjà créé aujourd'hui !).
- Rafraîchit automatiquement `access_token` via `refresh_token` (`https://oauth2.googleapis.com/token`), et lance un mini loopback `[System.Net.HttpListener]` uniquement si `.gdrive_token.json` est absent.
- Diff incrémental : compare le MD5 de `thermoketo_recipes.json` avec le `md5Checksum` distant de `recipes-base.json`, et le SHA-1 de chaque WebP local avec le `photos-manifest.json` distant → seuls les fichiers nouveaux ou modifiés sont uploadés.

### 5.5 Dashboard HTML temps réel (`DashboardServer.psm1` + `pipeline/dashboard/index.html`)
- **Serveur HTTP intégré** : un Runspace PowerShell dédié exécute `[System.Net.HttpListener]` sur `http://127.0.0.1:8780/` (port configurable via `-Port`) servant :
  - `GET /` → `pipeline/dashboard/index.html`
  - `GET /status.json` → contenu temps réel de `pipeline_status.json` (headers `Cache-Control: no-store`).
- **Contenu de `pipeline_status.json`** (mis à jour atomiquement à chaque événement) :
  - `state` : `"idle" | "processing" | "error" | "stopped"`
  - `watchMode` : bool, `startedAtUtc`, `updatedAtUtc`, `ollamaModel`
  - `currentJob` : `{ file, stage, unitIndex, totalUnits, percent, recipesExtracted, ocrPagesCount, startedAtUtc, unitsPerHour }` (ou `null` en veille)
  - `queue` : liste des fichiers en attente dans `import/`
  - `totals` : `{ recipesTotal, recipesByCategory, photosTotal, archivedCount, errorCount }`
  - `history` : 30 derniers livres archivés (nom, date, recettes extraites, photos associées, statut)
  - `logs` : 60 dernières lignes horodatées (`info`, `success`, `warn`, `error`)
- **Interface `index.html`** : palette *Verrière Botanique* clair/sombre, 0 dépendance externe, JS ES2019 strict, auto-refresh toutes les 2 s, barres de progression fluides, lien vers la PWA Blazor (`http://localhost:5088`), pied de page minimal `ThermoKeto — Pipeline local`.

---

## 6. Stratégie de migration & nettoyage Python *(Arbitrage technique)*

1. **Construction sans interruption** : tout le développement et les tests PowerShell se font dans un worktree isolé pendant que le daemon Python actuel continue d'avancer sur `1200 recettes pour thermomix.pdf`. Les données (`thermoketo_recipes.json`, `photos/`, `gdrive_credentials.json`, `.gdrive_token.json`) ne sont jamais altérées pendant la construction.
2. **Migration transparente du checkpoint (`extraction_checkpoint.json` → `pipeline_checkpoint.json`)** : au basculement, `RecipeStore.psm1` sait importer l'ancien `extraction_checkpoint.json` (en conservant les livres `completed` et les `last_unit_index` des livres `in_progress` comme `1200 recettes pour thermomix.pdf` si jamais il n'a pas encore fini) pour ne perdre aucune page déjà traitée.
3. **Suppression complète de Python** : une fois le pipeline PowerShell 100 % vert (tests unitaires + vérification bout-en-bout), on arrête le daemon Python, on supprime tous les fichiers Python et artefacts obsolètes (`extract_recipes.py`, `extract_photos.py`, `translate_recipes.py`, `adapt_thermomix.py`, `deduplicate_recipes.py`, `serve_thermoketo.py`, `sync_google_drive.py`, `requirements.txt`, `tests/`, `.venv/`, `ocr_pdf.swift`, `scan_pdf_photos.swift`, `ocr_pdf`, `scan_pdf_photos`, `needs_ocr.log`, ainsi que le dossier de liens symboliques `tmx_pdfs/` — sans jamais toucher aux vrais livres dans `/Users/arnaud/Documents/Livres/`).
4. Mise à jour de `.gitignore` et `README.md` pour refléter le projet 100 % `.NET 11 Blazor + PowerShell 7.6 + Swift PDFKit/Vision` (0 Python).

---

## 7. Stratégie de test & vérification

- **Tests PowerShell (`pwsh -NoProfile -File pipeline/tests/Invoke-PipelineTests.ps1`)** :
  - `RecipeStore.Tests.ps1` : normalisation stricte 16 clés, slug accents/ligatures (`œ`/`æ`), clé canonique de dédoublonnage pluriels/articles, écriture atomique append-only, reprise checkpoint.
  - `EpubReader.Tests.ps1` : lecture d'un `.epub` zip synthétique (OPF/spine/XHTML + filtrage des icônes répétées + extraction photo valide).
  - `OllamaExtractor.Tests.ps1` : smart PDF page pairing (ne fusionne pas deux recettes complètes, fusionne une continuation), parsing JSON tolérant aux troncatures, préservation checkpoint sur erreur Ollama.
  - `PhotoExtractor.Tests.ps1` : matching 1-to-1 FR/EN, rejet des faux positifs, classification `full` vs `thumb`, génération manifeste sans modifier `thermoketo_recipes.json`.
  - `GoogleDriveSync.Tests.ps1` : diff SHA-1 incrémental, non-altération de `recipes-changes.json` et `user-photos/`, comportement `-DryRun`.
  - `PipelineFlow.Tests.ps1` : test bout-en-bout sur `import/` → interruption simulée → reprise sans doublon → archivage dans `archive/` → fichier corrompu déplacé dans `archive/errors/` → vérification JSON `pipeline_status.json`.
- **Vérification Swift & Dashboard** :
  - Compilation `swiftc -O` sans erreur ni avertissement de `pipeline/pdf_helper.swift` + vérification live sur 1 PDF texte + 1 PDF scanné multi-colonnes + 1 PDF avec photos.
  - Contrôle ES2019 (`jsc`) sur le JS intégré dans `pipeline/dashboard/index.html`.
  - Vérification que `dotnet test blazor/ThermoKeto.slnx` reste 100 % vert (76/76) après suppression de Python.

---

## 8. Points laissés au choix du réalisateur (Builder)

- Détails internes de l'implémentation CGPDF XObject dans `pdf_helper.swift` (pourvu que les photos plein cadre, vignettes inline et le filtrage des logos répétés soient préservés).
- Format visuel précis des cartes et badges du dashboard HTML (dans le respect de la palette Verrière Botanique).
- Découpage précis des fonctions internes privées au sein de chaque `.psm1`.
