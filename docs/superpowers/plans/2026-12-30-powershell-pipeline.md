# ThermoKeto — Pipeline PowerShell 7.6 unifié Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Remplacer intégralement tous les scripts Python de ThermoKeto par un pipeline PowerShell 7.6 modulaire (`import/` → `archive/`), un helper natif macOS Swift unifié (PDFKit + Apple Vision XY-Cut + extraction photos), la synchro incrémentale Google Drive et un dashboard HTML temps réel, puis supprimer toute trace de Python du dépôt.

**Architecture:** Un script orchestrateur `pipeline/Invoke-ThermoKetoPipeline.ps1` (`-Once` / `-Watch`) coordonne 6 modules PowerShell 7.6 indépendants (`RecipeStore`, `EpubReader`, `OllamaExtractor`, `PhotoExtractor`, `GoogleDriveSync`, `DashboardServer`) et 1 binaire Swift natif (`pdf_helper`). Tout le développement et les tests s'exécutent dans un worktree isolé (`.worktrees/powershell-pipeline`) sans perturber le daemon d'extraction actuel ni altérer les données existantes jusqu'au basculement final (Task 9).

**Tech Stack:** PowerShell 7.6.3 (`/usr/local/bin/pwsh`), Swift macOS (`PDFKit`, `Vision`, `CoreGraphics`, `ImageIO`, `CryptoKit`), `/opt/homebrew/bin/cwebp`, Ollama REST API (`qwen2.5:7b`), Google Drive REST API v3, HTML/CSS/JS vanilla ES2019 (Verrière Botanique).

**Spec:** `docs/superpowers/specs/2026-12-30-powershell-pipeline-design.md`

## Global Constraints

- Zéro Python dans le dépôt après le basculement (Task 9) et zéro module externe PowerShell requis (`pipeline/tests/TestHarness.psm1` autonome ; sous sandbox, exécuter `pwsh` avec `HOME=/tmp/pwsh-home pwsh -NoProfile ...`).
- Compatibilité stricte du schéma `thermoketo_recipes.json` à 16 clés exactes : `id`, `title`, `category` (`Soupes & Potages` | `Poissons & Varoma` | `Plats Cétogènes` | `Gâteaux & Desserts Classiques` | `Pains & Pâtes` | `Autres`), `tags`, `source`, `isKeto`, `isVaroma`, `illustration` (`plat` | `soupe` | `poisson` | `cake` | `chocolat` | `millefeuille` | `pain` | `beurre`), `servings`, `prepTimeMin`, `cookTimeMin`, `restTimeMin`, `difficulty` (`Facile` | `Moyen` | `Difficile`), `nutrition` (`calories`, `netCarbsG`, `fatG`, `proteinG`), `ingredients` (`section`, `name`, `qty`, `unit`), `steps` (`instruction`, `timeSec`, `temp`, `speed`, `reverse`).
- Compatibilité stricte de `photos/manifest.json` (`{ "<id>": { "file": "<id>.webp", "kind": "full"|"thumb", "w": int, "h": int } }`) et de Google Drive `ThermoKeto/` (`recipes-base.json`, `photos-manifest.json` enrichi `sha1`, `photos/<id>.webp` — ne jamais toucher à `recipes-changes.json` ni `user-photos/`).
- Toutes les écritures sur `thermoketo_recipes.json`, `photos/manifest.json`, `pipeline_checkpoint.json` et `pipeline_status.json` sont atomiques (`.tmp` + remplacement) ; les accès à `thermoketo_recipes.json` passent par un verrou exclusif (`.thermoketo_recipes.json.lock`).
- Dashboard HTML (`pipeline/dashboard/index.html`) : 0 CDN externe, palette *Verrière Botanique* (`#F8F5F1`/`#131013`, `#822F50`/`#D66C95`, `#4C7434`, `#2F6F94`), JS strict **ES2019** (aucun `?.` ni `??`), pied de page `ThermoKeto — Pipeline local` (aucune mention de licence ni `Arnaud B.`).
- Ne jamais modifier `blazor/` ni les livres originaux dans `/Users/arnaud/Documents/Livres/TMX` et `/Users/arnaud/Documents/Livres/Keto`, et ne jamais commiter `import/`, `archive/`, `photos/`, `pipeline_checkpoint.json`, `pipeline_status.json`, `pdf_helper`, `gdrive_credentials.json` ni `.gdrive_token.json`.

## Review Focus

1. **Pièges `ConvertTo-Json` PowerShell (tableau à 1 élément & `-Depth 2`)** : sauvegarder une base de 1 recette avec `ingredients`/`steps`/`nutrition` imbriqués doit produire un vrai tableau JSON `[ { ... } ]` sans aucune chaîne `"System.Collections.Hashtable"` → testé dans Task 1 (`RecipeStore.Tests.ps1`).
2. **Dossiers `.epub/` décompressés ou imbriqués (format Apple Books)** : un dossier `.epub` contenant `META-INF/container.xml` ou un `.epub` interne déposé dans `import/` doit passer le contrôle de stabilité, être lu correctement par `EpubReader` et archivé entier dans `archive/` → testé dans Task 3 (`EpubReader.Tests.ps1`) et Task 8 (`PipelineFlow.Tests.ps1`).
3. **Récupération sur `pipeline_checkpoint.json` corrompu & migration `extraction_checkpoint.json`** : un checkpoint tronqué doit être sauvegardé en `.corrupt.<ts>` et réinitialisé sans faire planter le pipeline ; la migration depuis l'ancien format Python doit conserver `completed` et `last_unit_index` → testé dans Task 1 (`RecipeStore.Tests.ps1`).
4. **Résilience non bloquante Google Drive en mode `-Watch`** : si `.gdrive_token.json` est absent/révoqué ou l'API renvoie une erreur 5xx, le pipeline ne doit jamais ouvrir de navigateur ni bloquer l'archivage : il archive le livre, persiste `drivePendingSync = true` et logue un avertissement invitant à lancer `-AuthDrive` → testé dans Task 6 (`GoogleDriveSync.Tests.ps1`) et Task 8 (`PipelineFlow.Tests.ps1`).
5. **Collision de nom dans `archive/` & redépôt idempotent** : archiver un fichier portant un nom déjà présent dans `archive/` doit ajouter un suffixe horodaté UTC sans écraser l'archive précédente ; redéposer un fichier au `fingerprint` déjà `completed` sans `-ForceReprocess` doit sauter Ollama et archiver directement → testé dans Task 8 (`PipelineFlow.Tests.ps1`).

---

### Task 1: Foundation, `.gitignore`, Test Harness & `RecipeStore.psm1`

**Files:**
- Modify: `.gitignore`
- Create: `pipeline/tests/TestHarness.psm1`
- Create: `pipeline/tests/Invoke-PipelineTests.ps1`
- Create: `pipeline/modules/RecipeStore.psm1`
- Test: `pipeline/tests/RecipeStore.Tests.ps1`

**Interfaces:**
- Consumes: rien (première tâche).
- Produces (`TestHarness.psm1`):
  - `Describe ([string]$Name, [scriptblock]$Body)`
  - `It ([string]$Name, [scriptblock]$Body)`
  - `Assert-Equal ($Actual, $Expected, [string]$Message = '')`
  - `Assert-True ([bool]$Condition, [string]$Message = '')`
  - `Assert-False ([bool]$Condition, [string]$Message = '')`
  - `Assert-Throws ([scriptblock]$Script, [string]$MessagePattern = '')`
  - `Get-TestSummary` → `[pscustomobject]@{ Passed; Failed; Failures }`
  - `Reset-TestSummary`
- Produces (`RecipeStore.psm1`):
  - Constantes exportées : `$ValidCategories`, `$ValidIllustrations`, `$ValidDifficulties`, `$RequiredRecipeKeys`, `$NutritionKeys`
  - `ConvertTo-RecipeSlug ([string]$Text) -> [string]`
  - `Get-CanonicalRecipeTitleKey ([string]$Title) -> [string]`
  - `ConvertTo-NormalizedRecipe ($RawRecipe, [string]$Source, [string]$NotebookTag) -> [ordered hashtable | $null]`
  - `Test-RecipeSchema ($Recipe) -> [string[]]` (tableau vide si valide)
  - `Invoke-WithRecipesLock ([string]$RecipesPath, [scriptblock]$Action) -> $result`
  - `Read-RecipeDatabase ([string]$RecipesPath) -> [object[]]`
  - `Add-RecipesAtomic ([string]$RecipesPath, [object[]]$NewRecipes) -> [pscustomobject]@{ Added; Skipped; Total }`
  - `Get-FileFingerprint ([string]$Path) -> [string]` (`"<bytes>:<sha256_16hex>"` pour un fichier, `"dir:<count>:<totalBytes>"` pour un dossier `.epub`)
  - `Read-PipelineCheckpoint ([string]$CheckpointPath) -> [hashtable]` (structure `@{ version = 2; drivePendingSync = $false; files = @{} }`)
  - `Save-PipelineCheckpointAtomic ([string]$CheckpointPath, [hashtable]$Checkpoint) -> [void]`
  - `Import-LegacyCheckpoint ([string]$LegacyPath, [string]$TargetCheckpointPath) -> [hashtable]`

- [ ] **Step 1: Mettre à jour `.gitignore` et créer `pipeline/tests/TestHarness.psm1` + `pipeline/tests/Invoke-PipelineTests.ps1`**

Ajouter dans `.gitignore` (en gardant les règles existantes) :
```gitignore
# PowerShell unified pipeline local runtime files
import/
archive/
pipeline_checkpoint.json
pipeline_status.json
pdf_helper
```
Implémenter `TestHarness.psm1` (compteur de tests en mémoire, affichage vert/rouge par `Describe`/`It`, exception claire sur échec) et `Invoke-PipelineTests.ps1` (découvre `pipeline/tests/*.Tests.ps1`, accepte `-Filter <pattern>`, affiche le résumé et fait `exit 1` si `Failed -gt 0`, sinon `exit 0`).

- [ ] **Step 2: Écrire les tests en échec dans `pipeline/tests/RecipeStore.Tests.ps1`**

```powershell
Import-Module "$PSScriptRoot/TestHarness.psm1" -Force
Import-Module "$PSScriptRoot/../modules/RecipeStore.psm1" -Force

Describe 'RecipeStore' {
    It 'slugifies French accents and ligatures (oe/ae)' {
        Assert-Equal (ConvertTo-RecipeSlug "Bœuf bourguignon à l'ancienne — Été!") 'boeuf-bourguignon-a-l-ancienne-ete'
        Assert-Equal (ConvertTo-RecipeSlug 'Cæsar & Épinards') 'caesar-epinards'
    }

    It 'computes canonical title key ignoring articles and plurals' {
        $k1 = Get-CanonicalRecipeTitleKey 'Les Crèmes au Chocolat Facile'
        $k2 = Get-CanonicalRecipeTitleKey 'Crème de chocolat'
        Assert-Equal $k1 $k2
        Assert-Equal (Get-CanonicalRecipeTitleKey 'Coquilles St Jacques') (Get-CanonicalRecipeTitleKey 'Coquille Saint-Jacques')
    }

    It 'normalizes strict 16-key recipe and converts imperial units to French metric' {
        $raw = @{
            title       = 'Saumon vapeur citron'
            category    = 'Inconnue'
            isKeto      = 'oui'
            isVaroma    = $true
            servings    = '4 personnes'
            prepTimeMin = '10 min'
            cookTimeMin = 20
            difficulty  = 'intermédiaire'
            nutrition   = @{ calories = '420 kcal'; netCarbsG = '2,5'; fatG = 28; proteinG = 35 }
            ingredients = @(
                @{ name = 'Pavés de saumon'; qty = '1 lb'; unit = 'lb' },
                @{ name = 'Huile d''olive'; qty = '2'; unit = 'tbsp' }
            )
            steps       = @(
                @{ instruction = 'Cuire au Varoma'; timeSec = 1200; temp = 'Varoma'; speed = '1'; reverse = $false }
            )
        }
        $rec = ConvertTo-NormalizedRecipe -RawRecipe $raw -Source 'Mon Livre' -NotebookTag 'Notebook Keto'
        Assert-Equal (Test-RecipeSchema $rec).Count 0
        Assert-Equal $rec.category 'Poissons & Varoma'
        Assert-Equal $rec.illustration 'poisson'
        Assert-Equal $rec.difficulty 'Moyen'
        Assert-Equal $rec.ingredients[0].unit 'g'
        Assert-Equal $rec.ingredients[0].qty 455
        Assert-Equal $rec.ingredients[1].unit 'c. à soupe'
    }

    It 'preserves valid JSON array and nested objects even with 1 single recipe (Review Focus #1)' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("tk-store-" + [guid]::NewGuid())
        $dbPath = Join-Path $tmp 'recipes.json'
        try {
            $rec = ConvertTo-NormalizedRecipe -RawRecipe @{
                title = 'Velouté de brocoli'; isKeto = $true; servings = 2; prepTimeMin = 5; cookTimeMin = 15
                ingredients = @(@{ name = 'Brocoli'; qty = 300; unit = 'g' })
                steps = @(@{ instruction = 'Mixer'; timeSec = 30; temp = ''; speed = '8'; reverse = $false })
            } -Source 'TestBook' -NotebookTag 'Notebook Keto'

            $res1 = Add-RecipesAtomic -RecipesPath $dbPath -NewRecipes @($rec)
            Assert-Equal $res1.Added 1
            $rawJson = Get-Content -Path $dbPath -Raw
            Assert-True ($rawJson.TrimStart().StartsWith('[')) '1-element DB must remain a JSON array'
            Assert-False ($rawJson -match 'System\.Collections') 'Nested objects must not truncate at Depth 2'

            # Dedup by canonical title in same source
            $dup = ConvertTo-NormalizedRecipe -RawRecipe @{
                title = 'Le Velouté de Brocolis'; isKeto = $true; servings = 2; prepTimeMin = 5; cookTimeMin = 15
                ingredients = @(@{ name = 'Brocoli'; qty = 300; unit = 'g' })
                steps = @(@{ instruction = 'Mixer'; timeSec = 30; temp = ''; speed = '8'; reverse = $false })
            } -Source 'TestBook' -NotebookTag 'Notebook Keto'
            $res2 = Add-RecipesAtomic -RecipesPath $dbPath -NewRecipes @($dup)
            Assert-Equal $res2.Added 0
            Assert-Equal $res2.Skipped 1
        } finally {
            if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
        }
    }

    It 'backs up corrupt checkpoint and migrates legacy extraction_checkpoint.json (Review Focus #3)' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("tk-cp-" + [guid]::NewGuid())
        New-Item -ItemType Directory -Path $tmp -Force | Out-Null
        try {
            $cpPath = Join-Path $tmp 'pipeline_checkpoint.json'
            Set-Content -Path $cpPath -Value '{corrupt json' -Encoding UTF8
            $loaded = Read-PipelineCheckpoint -CheckpointPath $cpPath
            Assert-Equal $loaded.version 2
            Assert-Equal $loaded.files.Count 0
            Assert-True ((Get-ChildItem $tmp -Filter 'pipeline_checkpoint.json.corrupt.*').Count -eq 1)

            $legacyPath = Join-Path $tmp 'extraction_checkpoint.json'
            @{
                'keto/Done.epub' = @{ status = 'completed'; fingerprint = '100:200'; total_units = 10; last_unit_index = 9; ocr_pages = @(); recipes_extracted = 12 }
                'tmx/InProg.pdf' = @{ status = 'in_progress'; fingerprint = '500:600'; total_units = 50; last_unit_index = 24; ocr_pages = @(1,2); recipes_extracted = 20 }
            } | ConvertTo-Json -Depth 5 | Set-Content -Path $legacyPath -Encoding UTF8

            $migrated = Import-LegacyCheckpoint -LegacyPath $legacyPath -TargetCheckpointPath $cpPath
            Assert-Equal $migrated.files['keto/Done.epub'].stage 'completed'
            Assert-Equal $migrated.files['tmx/InProg.pdf'].stage 'extracting'
            Assert-Equal $migrated.files['tmx/InProg.pdf'].lastUnitIndex 24
            Assert-Equal $migrated.files['tmx/InProg.pdf'].recipesExtracted 20
        } finally {
            if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
        }
    }
}
```

- [ ] **Step 3: Lancer les tests pour vérifier l'échec (RED)**

Run: `HOME=/tmp/pwsh-home pwsh -NoProfile -File pipeline/tests/Invoke-PipelineTests.ps1 -Filter RecipeStore`
Expected: FAIL car `pipeline/modules/RecipeStore.psm1` n'existe pas encore.

- [ ] **Step 4: Implémenter `pipeline/modules/RecipeStore.psm1`**

Points techniques clés :
- Normalisation `Normalize([System.Text.NormalizationForm]::FormD)` + suppression `NonSpacingMark` + remplacement `œ`/`Œ` → `oe`, `æ`/`Æ` → `ae`.
- Conversion unités impériales identique au comportement validé (`lb`→`g` ×453.6 arrondi à 5, `oz`→`g` ×28.35, `fl oz`→`ml` ×29.57, `cup`→`ml` ×240, `tbsp`→`c. à soupe`, `tsp`→`c. à café`, `clove`→`gousse(s)`, etc.) et inférence `category`/`illustration` (jamais `poisson` sur un plat de viande sans poisson).
- Écriture atomique via `[System.IO.File]::WriteAllText($tmpPath, $json, [System.Text.UTF8Encoding]::new($false))` puis `[System.IO.File]::Move($tmpPath, $Path, $true)`. Utiliser `ConvertTo-Json -Depth 12 -AsArray` pour la base de recettes.
- Verrou exclusif multi-processus via `[System.IO.FileStream]::new($lockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)` avec boucle de retry (jusqu'à 10 s, pas 100 ms) + `Dispose()` en `finally`.
- `Get-FileFingerprint` : pour un fichier, SHA-256 des premiers 64 Ko + taille (`"<len>:<16hex>"`) afin de rester instantané même sur un PDF de 200 Mo ; pour un dossier, `"dir:<nbFichiers>:<tailleTotale>"`.

- [ ] **Step 5: Lancer les tests et vérifier le passage (GREEN)**

Run: `HOME=/tmp/pwsh-home pwsh -NoProfile -File pipeline/tests/Invoke-PipelineTests.ps1 -Filter RecipeStore`
Expected: PASS (5/5 tests verts, code retour 0).

- [ ] **Step 6: Commit**

```bash
git add .gitignore pipeline/tests/TestHarness.psm1 pipeline/tests/Invoke-PipelineTests.ps1 pipeline/modules/RecipeStore.psm1 pipeline/tests/RecipeStore.Tests.ps1
git commit -m "feat(pipeline): add PowerShell test harness and RecipeStore module"
```

---

### Task 2: Helper Swift natif unifié (`pipeline/pdf_helper.swift`)

**Files:**
- Create: `pipeline/pdf_helper.swift`
- Test: `pipeline/tests/PdfHelper.Tests.ps1`

**Interfaces:**
- Consumes: SDK macOS natif (`Foundation`, `PDFKit`, `Vision`, `CoreGraphics`, `ImageIO`, `CryptoKit`).
- Produces (CLI `pdf_helper`, exit `0` en succès, non nul sur fichier introuvable/corrompu/arguments invalides) :
  - `pdf_helper info <pdf>` → stdout JSON `{"pageCount": 12}`
  - `pdf_helper extract-text <pdf> <page_spec> [--dpi 200] [--ocr-min-chars 40]` → stdout JSON `{"pages": {"1": "..."}, "ocrPages": [1], "errors": {}}`
  - `pdf_helper extract-photos <pdf> <out_dir> [--dpi 150] [--pages <spec>]` → stdout JSON `{"mode": "embedded"|"scanned", "candidates": [{"file": "p001_img01.jpg", "page": 1, "w": 640, "h": 480, "titleHints": "...", "nearbyText": "...", "mode": "embedded"|"full_photo"|"quad_card"|"mixed_photo"}], "errors": {}}`

- [ ] **Step 1: Écrire les tests en échec dans `pipeline/tests/PdfHelper.Tests.ps1`**

Le test génère un PDF natif minimal de 2 pages via CoreGraphics (ou un mini helper temporaire Swift/ASCII PDF valide) et vérifie :
- `swiftc -O -module-cache-path /tmp/swift-module-cache pipeline/pdf_helper.swift -o <tmp>/pdf_helper` réussit avec exit 0.
- `pdf_helper info <sample.pdf>` retourne `pageCount = 2`.
- `pdf_helper extract-text <sample.pdf> 1-2` retourne un JSON valide avec clés `pages`, `ocrPages`, `errors` et le texte exact des 2 pages.
- `pdf_helper info <nonexistent.pdf>` retourne un code de sortie non nul (`$LASTEXITCODE -ne 0`).
- `pdf_helper extract-photos <sample.pdf> <out_dir>` retourne un JSON valide avec clé `candidates` (tableau, éventuellement vide sur un PDF texte pur).

- [ ] **Step 2: Lancer le test pour vérifier l'échec (RED)**

Run: `HOME=/tmp/pwsh-home pwsh -NoProfile -File pipeline/tests/Invoke-PipelineTests.ps1 -Filter PdfHelper`
Expected: FAIL car `pipeline/pdf_helper.swift` n'existe pas encore.

- [ ] **Step 3: Implémenter `pipeline/pdf_helper.swift`**

Unifier proprement les deux helpers existants :
- Sous-commande `info` : ouvre `PDFDocument(url:)`, retourne `{"pageCount": document.pageCount}`.
- Sous-commande `extract-text` :
  - Pour chaque page de `parsePageSpec(pageSpec)` : lit `page.string ?? ""`.
  - Applique l'heuristique OCR (`alnumCount < ocrMinChars` ou > 15 % de caractères de contrôle / `\u{FFFD}`).
  - Si nécessaire, rend la page via `renderPDFPage(_:dpi:)` et lance **Apple Vision + XY-Cut multi-colonnes** (`orderRegions`, `findVerticalGutter`, `findHorizontalSplits`, `formatRegionLines` repris fidèlement de `ocr_pdf.swift`), ajoute le numéro de page à `ocrPages`.
- Sous-commande `extract-photos` :
  - **Phase 1 (XObjects embarqués)** : parcourt `CGPDFPage.dictionary` → `Resources` → `XObject` récursivement (y compris `Form` XObjects) pour extraire les images `Subtype == Image` (`w >= 100`, `h >= 80`, ratio `[0.32, 3.2]`). Calcule un hash SHA-256 par image, élimine celles apparaissant sur `> 2` pages (logos/en-têtes répétés), sauvegarde chaque photo retenue en JPEG/PNG dans `<out_dir>` avec le texte natif de la page (ou page adjacente) dans `nearbyText`/`titleHints`.
  - **Phase 2 (Fallback PDF scanné)** : si Phase 1 ne trouve aucune image exploitable (ex. PDF scanné où chaque page est 1 seule image pleine page), réutilise la détection Apple Vision éprouvée de `scan_pdf_photos.swift` (`full_photo` avec pointeurs Vorwerk `>` / `<` sur pages voisines, grilles magazine `quad_cards` 2×2, recadrage `mixed_photo`).

- [ ] **Step 4: Compiler `pdf_helper` et exécuter les tests (GREEN)**

Run:
```bash
swiftc -O -module-cache-path /tmp/swift-module-cache pipeline/pdf_helper.swift -o pdf_helper && HOME=/tmp/pwsh-home pwsh -NoProfile -File pipeline/tests/Invoke-PipelineTests.ps1 -Filter PdfHelper
```
Expected: compilation sans erreur ni warning, tests `PdfHelper` PASS.

- [ ] **Step 5: Commit**

```bash
git add pipeline/pdf_helper.swift pipeline/tests/PdfHelper.Tests.ps1
git commit -m "feat(pipeline): add unified native macOS Swift pdf_helper (PDFKit + Vision XY-Cut + photos)"
```

---

### Task 3: `EpubReader.psm1` (Lecture EPUB & Candidats Photos)

**Files:**
- Create: `pipeline/modules/EpubReader.psm1`
- Test: `pipeline/tests/EpubReader.Tests.ps1`

**Interfaces:**
- Consumes: `System.IO.Compression.ZipFile`, `System.Xml.XmlDocument` (.NET intégré).
- Produces (`EpubReader.psm1`):
  - `Get-ImageDimensions ([byte[]]$Bytes) -> [pscustomobject]@{ Width; Height }` (PNG, JPEG, GIF, WebP)
  - `Get-EpubTextUnits ([string]$EpubPath, [int]$MaxChars = 2400, [int]$Overlap = 300) -> [object[]]` (tableau d'objets `[pscustomobject]@{ Index; Total; Label; Text; UsedOcr = $false }`)
  - `Get-EpubPhotoCandidates ([string]$EpubPath, [string]$SourceName, [int]$MinWidth = 100, [int]$MinHeight = 80, [int]$MinBytes = 1500) -> [object[]]` (tableau d'objets `[pscustomobject]@{ SourceName; MemberName; ImageBytes; Width; Height; NearbyTitle; NearbyText }`)

- [ ] **Step 1: Écrire les tests en échec dans `pipeline/tests/EpubReader.Tests.ps1`**

Le test construit un `.epub` zip synthétique (avec `META-INF/container.xml`, `OEBPS/content.opf`, `OEBPS/toc.ncx`, 2 chapitres XHTML, 1 image PNG valide 400×300 ≥ 1500 octets liée à une recette, et 1 logo 120×120 répété 3 fois) ainsi qu'un dossier `.epub/` décompressé (Review Focus #2) et vérifie :
- `Get-EpubTextUnits` lit les chapitres dans l'ordre du spine, supprime `<script>`/`<style>` et découpe un chapitre > `MaxChars` avec recouvrement.
- `Get-EpubPhotoCandidates` retourne exactement 1 candidat (la photo 400×300 avec `NearbyTitle` résolu depuis le texte ou l'ancre TOC) et exclut le logo répété 3 fois.
- Les deux fonctions fonctionnent identiquement sur un dossier `.epub/` décompressé ET sur un dossier wrapper `.epub/` contenant un fichier `.epub` interne.
- Sur un fichier zip corrompu, `Get-EpubTextUnits` lève une exception explicite (`[System.IO.InvalidDataException]`) pour que l'orchestrateur puisse le déplacer dans `archive/errors/`.

- [ ] **Step 2: Lancer le test pour vérifier l'échec (RED)**

Run: `HOME=/tmp/pwsh-home pwsh -NoProfile -File pipeline/tests/Invoke-PipelineTests.ps1 -Filter EpubReader`
Expected: FAIL car `EpubReader.psm1` n'existe pas encore.

- [ ] **Step 3: Implémenter `pipeline/modules/EpubReader.psm1`**

Points clés :
- Charger `[System.IO.Compression.ZipFile]` (`Add-Type -AssemblyName System.IO.Compression.FileSystem`).
- Résolution uniforme zip / dossier décompressé / dossier wrapper contenant un `.epub` imbriqué.
- Parsing XML tolérant aux namespaces via XPath `//*[local-name()='rootfile']`, `//*[local-name()='item']`, `//*[local-name()='itemref']`, `//*[local-name()='navPoint']`.
- Conversion HTML → texte propre (suppression `<script>`, `<style>`, `<head>`, `<nav>`, sauts de ligne sur balises bloc, `[System.Net.WebUtility]::HtmlDecode`).
- Filtrage photos identique à la logique validée : fréquence `> 2` écartée, noms `cover|logo|icon|banner|author|...` écartés, classes décoratives `imaget|imaged|imagedd|imageh|icon|logo` écartées, ratio `[0.32, 3.2]`, dimensions parsées en pur .NET/PowerShell (`Get-ImageDimensions`).

- [ ] **Step 4: Lancer les tests et vérifier le passage (GREEN)**

Run: `HOME=/tmp/pwsh-home pwsh -NoProfile -File pipeline/tests/Invoke-PipelineTests.ps1 -Filter EpubReader`
Expected: PASS (tous les tests `EpubReader` verts).

- [ ] **Step 5: Commit**

```bash
git add pipeline/modules/EpubReader.psm1 pipeline/tests/EpubReader.Tests.ps1
git commit -m "feat(pipeline): add EpubReader module for zipped and unpacked EPUBs"
```

---

### Task 4: `OllamaExtractor.psm1` (Modèle, Smart PDF Pairing & Extraction JSON Tolérante)

**Files:**
- Create: `pipeline/modules/OllamaExtractor.psm1`
- Test: `pipeline/tests/OllamaExtractor.Tests.ps1`

**Interfaces:**
- Consumes: `RecipeStore.psm1` (`ConvertTo-RecipeSlug`, `ConvertTo-NormalizedRecipe`, `$ValidCategories`, `$ValidIllustrations`).
- Produces (`OllamaExtractor.psm1`):
  - `Select-OllamaModel ([string]$BaseUrl = 'http://127.0.0.1:11434', [string]$PreferredModel = '', [scriptblock]$HttpGet = $null) -> [string]`
  - `Test-LikelyRecipeText ([string]$Text) -> [bool]`
  - `Test-HasIngredientsBlock ([string]$Text) -> [bool]`
  - `Test-ShouldPairPdfPages ([string]$CurrentText, [string]$NextText, [int]$MaxCombinedChars = 3200) -> [bool]`
  - `Build-ExtractionPrompt ([string]$Text, [string]$SourceName, [string]$NotebookTag) -> [string]`
  - `ConvertFrom-LenientOllamaJson ([string]$RawText) -> [object]`
  - `Invoke-OllamaExtract ([string]$Text, [string]$SourceName, [string]$NotebookTag, [string]$Model, [string]$BaseUrl = 'http://127.0.0.1:11434', [int]$TimeoutSec = 240, [int]$Retries = 2, [scriptblock]$HttpPost = $null) -> [object[]]` (retourne les recettes normalisées 16 clés ; distingue erreur de connexion/timeout `[System.Net.Http.HttpRequestException]` ou `[System.TimeoutException]` d'une erreur JSON irrécupérable `[System.FormatException]`).

- [ ] **Step 1: Écrire les tests en échec dans `pipeline/tests/OllamaExtractor.Tests.ps1`**

Tests à écrire :
- `Select-OllamaModel` choisit `qwen2.5:7b` avant `qwen2.5-coder:7b`, `llama3.1:8b` et ignore `nomic-embed-text`.
- `Test-LikelyRecipeText` rejette une page de sommaire à points de conduite (`Velouté ...... 12`) et accepte une page d'ingrédients/préparation.
- `Test-ShouldPairPdfPages` retourne `$false` quand la page suivante commence une nouvelle recette (bloc ingrédients présent), et `$true` quand la page suivante poursuit uniquement la préparation (`<= 3200` car.).
- `ConvertFrom-LenientOllamaJson` parse du JSON entouré de ```json ... ```, du JSON avec prose avant/après, et sauve les objets recettes complets d'un flux tronqué `{"recipes":[{"title":"A",...},{"title":"Tronc`.
- `Invoke-OllamaExtract` avec stub `$HttpPost` : retourne des recettes normalisées 16 clés, retente sur erreur transitoire et propage l'exception de connexion si toutes les tentatives échouent (garantissant la non-avancée du checkpoint).

- [ ] **Step 2: Lancer le test pour vérifier l'échec (RED)**

Run: `HOME=/tmp/pwsh-home pwsh -NoProfile -File pipeline/tests/Invoke-PipelineTests.ps1 -Filter OllamaExtractor`
Expected: FAIL car `OllamaExtractor.psm1` n'existe pas encore.

- [ ] **Step 3: Implémenter `pipeline/modules/OllamaExtractor.psm1`**

Reprendre fidèlement :
- Ordre de sélection de modèles : `qwen2.5:7b`, `qwen2.5:14b`, `qwen2.5:`, `qwen3`, `llama3.1`, `llama3`, `mistral`, `gemma` (en excluant `embed` et `coder` par défaut).
- Prompt français strict 16 clés avec règle de traduction intégrale, conversion unités US → métrique français et adaptation Thermomix TM6 (`Adapté TM6`).
- Sauvetage de JSON tronqué par parcours d'accolades équilibrées (en respectant les chaînes `"..."` et échappements `\"`) après `"recipes"\s*:\s*\[`.
- Options Ollama : `stream = $false`, `format = 'json'`, `options = @{ temperature = 0.1; num_ctx = 4096; num_predict = 2048 }`.

- [ ] **Step 4: Lancer les tests et vérifier le passage (GREEN)**

Run: `HOME=/tmp/pwsh-home pwsh -NoProfile -File pipeline/tests/Invoke-PipelineTests.ps1 -Filter OllamaExtractor`
Expected: PASS (tous les tests `OllamaExtractor` verts).

- [ ] **Step 5: Commit**

```bash
git add pipeline/modules/OllamaExtractor.psm1 pipeline/tests/OllamaExtractor.Tests.ps1
git commit -m "feat(pipeline): add OllamaExtractor module with smart PDF pairing and JSON salvage"
```

---

### Task 5: `PhotoExtractor.psm1` (Matching Bilingue 1-to-1, `cwebp` & Manifeste)

**Files:**
- Create: `pipeline/modules/PhotoExtractor.psm1`
- Test: `pipeline/tests/PhotoExtractor.Tests.ps1`

**Interfaces:**
- Consumes: `RecipeStore.psm1` (`ConvertTo-RecipeSlug`, `Read-RecipeDatabase`), `EpubReader.psm1` (`Get-ImageDimensions`, `Get-EpubPhotoCandidates`), binaire `pdf_helper extract-photos`, `/opt/homebrew/bin/cwebp`.
- Produces (`PhotoExtractor.psm1`):
  - `Get-PhotoKind ([int]$Width, [int]$Height) -> [string]` (`'full'` si `$Width -ge 320 -and $Height -ge 220`, sinon `'thumb'`)
  - `Resolve-PhotoRecipeMatches ([object[]]$Candidates, [object[]]$Recipes, [double]$MinScore = 0.48) -> [hashtable]` (`@{ "<recipeId>" = $candidate }`)
  - `Save-OptimizedPhoto ([byte[]]$ImageBytes, [string]$PhotosDir, [string]$RecipeId, [int]$MaxWidth = 640, [int]$Quality = 80, [switch]$Overwrite) -> [pscustomobject]@{ File; Width; Height; Kind }`
  - `Read-PhotoManifest ([string]$PhotosDir) -> [hashtable]`
  - `Save-PhotoManifestAtomic ([string]$PhotosDir, [hashtable]$Manifest) -> [void]`
  - `Invoke-BookPhotoExtraction ([string]$BookPath, [string]$SourceName, [string]$RecipesPath, [string]$PhotosDir, [string]$PdfHelperPath, [switch]$Overwrite) -> [pscustomobject]@{ Candidates; Matched; Saved; Skipped }` (lecture seule stricte sur `$RecipesPath`).

- [ ] **Step 1: Écrire les tests en échec dans `pipeline/tests/PhotoExtractor.Tests.ps1`**

Tests à écrire :
- `Get-PhotoKind 640 480` → `'full'`, `Get-PhotoKind 240 180` → `'thumb'`.
- `Resolve-PhotoRecipeMatches` associe en 1-to-1 un candidat anglais `"Creamy Garlic Salmon"` à la recette française `"Saumon crémeux à l'ail"`, rejette un faux positif hors sujet `"Gâteau au chocolat"`, et n'assigne jamais deux recettes au même candidat ni deux candidats à la même recette.
- `Save-OptimizedPhoto` convertit un PNG de test en WebP via `cwebp` (avec redimensionnement si `> 640px`), puis `Save-PhotoManifestAtomic` + `Read-PhotoManifest` font un aller-retour exact `{ file, kind, w, h }` sans jamais modifier le hash SHA-256 de `thermoketo_recipes.json`.

- [ ] **Step 2: Lancer le test pour vérifier l'échec (RED)**

Run: `HOME=/tmp/pwsh-home pwsh -NoProfile -File pipeline/tests/Invoke-PipelineTests.ps1 -Filter PhotoExtractor`
Expected: FAIL car `PhotoExtractor.psm1` n'existe pas encore.

- [ ] **Step 3: Implémenter `pipeline/modules/PhotoExtractor.psm1`**

Reprendre fidèlement :
- Dictionnaire culinaire bilingue `_EN_TO_FR_FOOD` + stopwords + pondération `0.72 * titleScore + 0.28 * ingScore` (ou `1.25` sur slug exact) + affectation gloutonne 1-to-1 triée par score décroissant (`minScore = 0.48`).
- `Save-OptimizedPhoto` : recherche `cwebp` (`Get-Command cwebp` puis `/opt/homebrew/bin/cwebp`), écriture via fichier `.tmp` puis `[System.IO.File]::Move(..., $true)`, fallback PNG/JPG si `cwebp` indisponible.
- `Invoke-BookPhotoExtraction` : filtre les recettes par `ConvertTo-RecipeSlug($rec.source) -eq ConvertTo-RecipeSlug($SourceName)`, appelle `Get-EpubPhotoCandidates` pour EPUB ou `pdf_helper extract-photos` pour PDF, sauvegarde les photos appariées et met à jour `photos/manifest.json` atomiquement.

- [ ] **Step 4: Lancer les tests et vérifier le passage (GREEN)**

Run: `HOME=/tmp/pwsh-home pwsh -NoProfile -File pipeline/tests/Invoke-PipelineTests.ps1 -Filter PhotoExtractor`
Expected: PASS (tous les tests `PhotoExtractor` verts).

- [ ] **Step 5: Commit**

```bash
git add pipeline/modules/PhotoExtractor.psm1 pipeline/tests/PhotoExtractor.Tests.ps1
git commit -m "feat(pipeline): add PhotoExtractor module with bilingual matching and cwebp"
```

---

### Task 6: `GoogleDriveSync.psm1` (Drive REST v3, OAuth Loopback & Diff SHA-1)

**Files:**
- Create: `pipeline/modules/GoogleDriveSync.psm1`
- Test: `pipeline/tests/GoogleDriveSync.Tests.ps1`

**Interfaces:**
- Consumes: `RecipeStore.psm1` (`Invoke-WithRecipesLock`), `gdrive_credentials.json`, `.gdrive_token.json`.
- Produces (`GoogleDriveSync.psm1`):
  - `Get-FileSha1Hex ([string]$Path) -> [string]`
  - `Get-EnrichedPhotoManifest ([string]$PhotosDir) -> [hashtable]` (chaque entrée valide enrichie de `sha1`)
  - `Get-PhotoUploadDiff ([hashtable]$LocalManifest, [hashtable]$RemoteManifest) -> [string[]]`
  - `New-GoogleDriveClient ([string]$CredentialsPath, [string]$TokenPath, [switch]$InteractiveAuth) -> [pscustomobject]` (expose les méthodes script `EnsureFolder($name, $parentId)`, `ListFiles($folderId)`, `DownloadBytes($fileId)`, `UploadFile($folderId, $name, $contentType, [byte[]]$content, $existingId)`)
  - `Invoke-GoogleDriveAuth ([string]$CredentialsPath, [string]$TokenPath) -> [bool]` (flux OAuth loopback `[System.Net.HttpListener]` interactif appelé par `-AuthDrive`)
  - `Sync-ThermoKetoToDrive ([string]$RecipesPath, [string]$PhotosDir, $DriveClient, [switch]$DryRun) -> [pscustomobject]@{ RecipesCount; RecipesUploaded; PhotosTotal; PhotosUploaded; ManifestUploaded; DryRun }`

- [ ] **Step 1: Écrire les tests en échec dans `pipeline/tests/GoogleDriveSync.Tests.ps1`**

Tests à écrire :
- `Get-EnrichedPhotoManifest` calcule le `sha1` exact pour chaque photo existante et ignore les entrées dont le fichier est manquant.
- `Get-PhotoUploadDiff` ne retourne que les photos absentes côté distant ou dont le `sha1` a changé.
- `Sync-ThermoKetoToDrive` avec un `$DriveClient` factice (in-memory) :
  - Premier sync : crée `ThermoKeto` + `photos`, uploade `recipes-base.json`, les nouvelles WebP et `photos-manifest.json`.
  - Deuxième sync sans changement : `RecipesUploaded = $false`, `PhotosUploaded = 0`, `ManifestUploaded = $false`.
  - `-DryRun` : calcule les diffs sans appeler `UploadFile`.
  - Vérifie qu'aucun appel ne lit/modifie/supprime `recipes-changes.json` ni `user-photos/`.
- Mode non interactif (Review Focus #4) : `New-GoogleDriveClient -InteractiveAuth:$false` avec un token absent lève une erreur explicite mentionnant `-AuthDrive` sans tenter d'ouvrir de navigateur.

- [ ] **Step 2: Lancer le test pour vérifier l'échec (RED)**

Run: `HOME=/tmp/pwsh-home pwsh -NoProfile -File pipeline/tests/Invoke-PipelineTests.ps1 -Filter GoogleDriveSync`
Expected: FAIL car `GoogleDriveSync.psm1` n'existe pas encore.

- [ ] **Step 3: Implémenter `pipeline/modules/GoogleDriveSync.psm1`**

Points clés :
- Réutilise exactement le schéma JSON existant de `gdrive_credentials.json` (`installed.client_id`, `installed.client_secret`) et `.gdrive_token.json` (`access_token`, `refresh_token`, `expires_at` epoch Unix secondes).
- Rafraîchit automatiquement `access_token` via `POST https://oauth2.googleapis.com/token` quand `expires_at - 60 < now`, sauvegarde atomiquement `.gdrive_token.json`.
- Upload multipart (`POST https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart`) pour les nouveaux fichiers et `PATCH .../{id}?uploadType=media` pour les mises à jour (via `[System.Net.Http.HttpClient]` pour gérer proprement les octets binaires WebP + multipart sans altération d'encodage).
- Lecture de `thermoketo_recipes.json` protégée par `Invoke-WithRecipesLock`.

- [ ] **Step 4: Lancer les tests et vérifier le passage (GREEN)**

Run: `HOME=/tmp/pwsh-home pwsh -NoProfile -File pipeline/tests/Invoke-PipelineTests.ps1 -Filter GoogleDriveSync`
Expected: PASS (tous les tests `GoogleDriveSync` verts).

- [ ] **Step 5: Commit**

```bash
git add pipeline/modules/GoogleDriveSync.psm1 pipeline/tests/GoogleDriveSync.Tests.ps1
git commit -m "feat(pipeline): add GoogleDriveSync PowerShell REST v3 module"
```

---

### Task 7: `DashboardServer.psm1` & Dashboard HTML Temps Réel

**Files:**
- Create: `pipeline/modules/DashboardServer.psm1`
- Create: `pipeline/dashboard/index.html`
- Test: `pipeline/tests/DashboardServer.Tests.ps1`

**Interfaces:**
- Consumes: `RecipeStore.psm1` (`Read-RecipeDatabase`), `PhotoExtractor.psm1` (`Read-PhotoManifest`).
- Produces (`DashboardServer.psm1`):
  - `New-PipelineStatusState ([bool]$WatchMode, [string]$OllamaModel = '') -> [hashtable]`
  - `Add-PipelineStatusLog ([hashtable]$Status, [string]$Level, [string]$Message) -> [void]` (borne `logs` aux 60 dernières entrées)
  - `Add-PipelineHistoryEntry ([hashtable]$Status, [hashtable]$Entry) -> [void]` (borne `history` aux 30 dernières entrées)
  - `Save-PipelineStatusAtomic ([string]$StatusPath, [hashtable]$Status) -> [void]`
  - `Start-DashboardServer ([int]$Port, [string]$DashboardHtmlPath, [string]$StatusPath) -> [pscustomobject]@{ Runspace; PowerShell; AsyncResult; Url; StopSignal }`
  - `Stop-DashboardServer ($ServerHandle) -> [void]`

- [ ] **Step 1: Écrire les tests en échec dans `pipeline/tests/DashboardServer.Tests.ps1`**

Tests à écrire :
- `New-PipelineStatusState` + `Add-PipelineStatusLog` (75 ajouts → ne garde que les 60 derniers) + `Add-PipelineHistoryEntry` (40 ajouts → ne garde que les 30 derniers) + `Save-PipelineStatusAtomic` produit un JSON valide avec tous les champs attendus (`state`, `watchMode`, `startedAtUtc`, `updatedAtUtc`, `ollamaModel`, `currentJob`, `queue`, `totals`, `history`, `logs`).
- `pipeline/dashboard/index.html` existe, ne contient aucun CDN (`http://` ou `https://` dans `<script src>`/`<link href>`), contient le pied de page `ThermoKeto — Pipeline local`, ne contient ni `Arnaud B.` ni `GPL`, et son bloc `<script>` ne contient ni `?.` ni `??` et passe `jsc` (ES2019).
- `Start-DashboardServer` sur un port éphémère libre sert `GET /` (200, `text/html`) et `GET /status.json` (200, `application/json`, `Cache-Control: no-store`), puis `Stop-DashboardServer` libère proprement le Runspace et le port.

- [ ] **Step 2: Lancer le test pour vérifier l'échec (RED)**

Run: `HOME=/tmp/pwsh-home pwsh -NoProfile -File pipeline/tests/Invoke-PipelineTests.ps1 -Filter DashboardServer`
Expected: FAIL car `DashboardServer.psm1` et `pipeline/dashboard/index.html` n'existent pas encore.

- [ ] **Step 3: Implémenter `pipeline/modules/DashboardServer.psm1` et `pipeline/dashboard/index.html`**

Points clés :
- `Start-DashboardServer` lance un `[runspacefactory]::CreateRunspace()` dédié contenant un `[System.Net.HttpListener]` écoutant `http://127.0.0.1:$Port/` (boucle `GetContextAsync()` annulable via un `[System.Threading.CancellationTokenSource]` partagé ou `listener.Stop()`). Si le port est indisponible, journalise un avertissement sans faire échouer le pipeline.
- `pipeline/dashboard/index.html` :
  - Palette *Verrière Botanique* clair/sombre (`prefers-color-scheme`), typo système élégante, responsive desktop/mobile.
  - Bandeau d'état (`En veille`, `Traitement en cours`, `Erreur`, `Arrêté`) + lien `Ouvrir ThermoKeto` (`http://localhost:5088`).
  - Carte du livre en cours : nom, étape (`OCR` / `Extraction` / `Photos` / `Google Drive` / `Archivage`), barre de progression fluide, unité `X / Y`, pages OCR, vitesse (`unités/h`), recettes extraites.
  - Cartes KPI : recettes totales + répartition par les 6 catégories, photos extraites, file d'attente `import/`, livres archivés, erreurs, indicateur `drivePendingSync`.
  - Liste de la file d'attente, tableau des 30 derniers livres archivés et journal temps réel filtrable/coloré (`info`/`success`/`warn`/`error`).
  - Script vanilla ES2019 strict (`fetch('/status.json', { cache: 'no-store' })` toutes les 2 s, `DOMContentLoaded`, échappement XSS via `textContent`). Pied de page : `ThermoKeto — Pipeline local`.

- [ ] **Step 4: Lancer les tests + vérifier ES2019 via `jsc` (GREEN)**

Run: `HOME=/tmp/pwsh-home pwsh -NoProfile -File pipeline/tests/Invoke-PipelineTests.ps1 -Filter DashboardServer`
Expected: PASS (note : le test `HttpListener` sur `127.0.0.1` pourra nécessiter `BypassSandbox: true` si le sandbox macOS bloque `bind` sur loopback ; vérifier en sandbox d'abord selon nos règles).

- [ ] **Step 5: Commit**

```bash
git add pipeline/modules/DashboardServer.psm1 pipeline/dashboard/index.html pipeline/tests/DashboardServer.Tests.ps1
git commit -m "feat(pipeline): add real-time HTML dashboard and HttpListener server"
```

---

### Task 8: Orchestrateur `Invoke-ThermoKetoPipeline.ps1`, Modèle `launchd` & Tests de Flux Bout-en-Bout

**Files:**
- Create: `pipeline/Invoke-ThermoKetoPipeline.ps1`
- Create: `pipeline/com.thermoketo.pipeline.plist.template`
- Test: `pipeline/tests/PipelineFlow.Tests.ps1`

**Interfaces:**
- Consumes: tous les modules `RecipeStore`, `EpubReader`, `OllamaExtractor`, `PhotoExtractor`, `GoogleDriveSync`, `DashboardServer` + binaire `pdf_helper`.
- Produces (`pipeline/Invoke-ThermoKetoPipeline.ps1`):
  - Paramètres CLI :
    - `[switch]$Once` (défaut si ni `-Once` ni `-Watch` spécifié)
    - `[switch]$Watch`
    - `[int]$Port = 8780`
    - `[switch]$NoDashboard`
    - `[switch]$NoDrive`
    - `[switch]$NoPhotos`
    - `[switch]$ForceReprocess`
    - `[switch]$AuthDrive`
    - `[switch]$DryRun`
    - `[string]$Model = ''`
    - `[string]$OllamaUrl = 'http://127.0.0.1:11434'`
    - `[int]$TimeoutSec = 360`
    - `[string]$ImportDir`, `[string]$ArchiveDir`, `[string]$RecipesPath`, `[string]$PhotosDir`, `[string]$CheckpointPath`, `[string]$StatusPath`, `[string]$PdfHelperPath`, `[string]$CredentialsPath`, `[string]$TokenPath` (tous avec défauts relatifs à la racine du dépôt)
  - Fonctions testables exposées quand chargé en dot-source (ou sous `pipeline/modules/PipelineRunner.psm1` si plus propre pour les tests — garder le point d'entrée ultra-fin appelant `Invoke-PipelineRun`) :
    - `Get-ImportQueue ([string]$ImportDir) -> [object[]]` (`FullPath`, `RelPath`, `SubBucket`, `NotebookTag`, `SourceName`, `Kind`)
    - `Test-PathStable ([string]$Path, [int]$WaitMs = 1500) -> [bool]`
    - `Move-ToArchive ([string]$SourcePath, [string]$ImportDir, [string]$ArchiveDir, [switch]$IsError, [string]$ErrorMessage = '') -> [string]`
    - `Invoke-PipelineSingleFile ($Item, [hashtable]$Context) -> [pscustomobject]`

- [ ] **Step 1: Écrire les tests d'intégration en échec dans `pipeline/tests/PipelineFlow.Tests.ps1`**

Scénarios couverts (avec stubs injectables pour Ollama, `pdf_helper`, PhotoExtractor et DriveClient) :
1. **Flux nominal + interruption simulée + reprise sans doublon** : dépose un EPUB synthétique de 2 chapitres dans `import/keto/Livre.epub`. Premier passage : le stub Ollama échoue sur l'unité 1 (erreur connexion) → le livre reste dans `import/keto/`, `pipeline_checkpoint.json` garde `stage = 'extracting'` et `lastUnitIndex = 0`, 1 recette déjà persistée. Deuxième passage : reprend directement à l'unité 1 (ne rappelle PAS Ollama sur l'unité 0), ajoute la 2e recette sans doublon, appelle Photos + Drive, déplace le livre dans `archive/keto/Livre.epub` et écrit `pipeline_status.json` avec `history` à jour.
2. **Redépôt idempotent & `-ForceReprocess` (Review Focus #5)** : redépose le même EPUB dans `import/keto/Livre.epub` → 0 appel Ollama, archivé sous nom horodaté (`archive/keto/Livre_*.epub`) sans écraser l'archive existante. Avec `-ForceReprocess`, Ollama est bien rappelé.
3. **Fichier corrompu** : dépose `import/tmx/broken.epub` (octets invalides) → déplacé vers `archive/errors/broken.epub` accompagné de `archive/errors/broken.epub.error.txt` ; le fichier suivant dans la file est traité normalement.
4. **Résilience non bloquante Google Drive & Photos (Review Focus #4)** : si le stub Drive échoue (erreur réseau ou token manquant), le livre est quand même archivé dans `archive/`, `checkpoint.drivePendingSync` passe à `$true`, et un avertissement est logué dans `pipeline_status.json`.
5. **Dossier `.epub/` décompressé (Review Focus #2)** : dépose un dossier `import/keto/Unpacked.epub/` → détecté, stable, extrait et archivé entier dans `archive/keto/Unpacked.epub/`.

- [ ] **Step 2: Lancer le test pour vérifier l'échec (RED)**

Run: `HOME=/tmp/pwsh-home pwsh -NoProfile -File pipeline/tests/Invoke-PipelineTests.ps1 -Filter PipelineFlow`
Expected: FAIL car `pipeline/Invoke-ThermoKetoPipeline.ps1` n'existe pas encore.

- [ ] **Step 3: Implémenter `pipeline/Invoke-ThermoKetoPipeline.ps1` et `pipeline/com.thermoketo.pipeline.plist.template`**

Points clés :
- Si `-AuthDrive` est passé : exécute `Invoke-GoogleDriveAuth` puis quitte proprement (exit 0).
- Création automatique de `import/`, `import/keto/`, `import/tmx/`, `archive/`, `archive/keto/`, `archive/tmx/`, `archive/errors/` au démarrage.
- Ignorer `.DS_Store`, `*.tmp`, `*.part`, `*.crdownload` et fichiers cachés `.*`.
- Gestion propre de `Ctrl+C` (`[Console]::TreatControlCAsInput` ou gestionnaire `[Console]::add_CancelKeyPress`) : termine proprement la sauvegarde en cours, stoppe le `FileSystemWatcher` et `Stop-DashboardServer`, écrit `state = 'stopped'`.
- En mode `-Watch` : `FileSystemWatcher` sur `import/` (`IncludeSubdirectories = $true`, `Created` + `Renamed`) + balayage toutes les 5 s ; si Ollama échoue, backoff `15 s → 30 s → 60 s` en gardant le dashboard HTTP actif ; si `drivePendingSync` est `$true` et qu'aucun fichier n'est en cours, retente la synchro Drive avec espacement (ex. toutes les 60 s).
- `com.thermoketo.pipeline.plist.template` : modèle `launchd` propre avec `/usr/local/bin/pwsh -NoProfile -File ... -Watch` et logs dans `~/Library/Logs/thermoketo-pipeline.log`.

- [ ] **Step 4: Lancer l'intégralité de la suite de tests PowerShell (GREEN)**

Run: `HOME=/tmp/pwsh-home pwsh -NoProfile -File pipeline/tests/Invoke-PipelineTests.ps1`
Expected: 100 % des suites (`RecipeStore`, `PdfHelper`, `EpubReader`, `OllamaExtractor`, `PhotoExtractor`, `GoogleDriveSync`, `DashboardServer`, `PipelineFlow`) PASS, exit 0.

- [ ] **Step 5: Commit**

```bash
git add pipeline/Invoke-ThermoKetoPipeline.ps1 pipeline/com.thermoketo.pipeline.plist.template pipeline/tests/PipelineFlow.Tests.ps1
git commit -m "feat(pipeline): add unified PowerShell orchestrator, watch mode, and launchd template"
```

---

### Task 9: Basculement, Migration Checkpoint, Suppression Totale de Python & Vérification Complète

**Files:**
- Delete: `extract_recipes.py`, `extract_photos.py`, `translate_recipes.py`, `adapt_thermomix.py`, `deduplicate_recipes.py`, `serve_thermoketo.py`, `sync_google_drive.py`, `requirements.txt`, `tests/` (tous les `test_*.py`), `.venv/`, `__pycache__/`, `.pytest_cache/`, `ocr_pdf.swift`, `scan_pdf_photos.swift`, `ocr_pdf`, `scan_pdf_photos`, `needs_ocr.log`, `tmx_pdfs/`
- Modify: `README.md`
- Modify: `.gitignore` (retirer les anciennes entrées Python/ocr_pdf/scan_pdf_photos/tmx_pdfs/extraction_checkpoint/needs_ocr désormais obsolètes)

**Interfaces:**
- Consumes: `Import-LegacyCheckpoint`, `pdf_helper`, `pipeline/Invoke-ThermoKetoPipeline.ps1`, `blazor/ThermoKeto.slnx`.
- Produces: dépôt 100 % sans Python (`.NET 11 Blazor + PowerShell 7.6 + Swift PDFKit/Vision`), checkpoint migré vers `pipeline_checkpoint.json`, `README.md` à jour.

- [ ] **Step 1: Supprimer tous les fichiers Python et helpers obsolètes dans la branche de travail + mettre à jour `.gitignore` et `README.md`**

- Supprimer via `git rm` tous les fichiers Python suivis (`*.py`, `requirements.txt`, `tests/`, `ocr_pdf.swift`, `scan_pdf_photos.swift`).
- Mettre à jour `README.md` : architecture 100 % `.NET 11 Blazor + PowerShell 7.6 + Swift`, instructions de dépôt `import/` → `archive/`, lancement `-Once` / `-Watch` / `-AuthDrive`, accès dashboard `http://127.0.0.1:8780/`, tests `pwsh -NoProfile -File pipeline/tests/Invoke-PipelineTests.ps1` et `dotnet test blazor/ThermoKeto.slnx`.
- Vérifier qu'aucun fichier `.py` ne reste dans le dépôt (`git ls-files '*.py'` vide).

- [ ] **Step 2: Vérification complète sur la branche (tests PowerShell + Swift live + ES2019 `jsc` + Blazor `.NET 11`)**

Run:
1. Compilation propre `swiftc -O` de `pipeline/pdf_helper.swift` → `pdf_helper` + vérification live `pdf_helper info` & `pdf_helper extract-text` sur 1 PDF texte + 1 PDF scanné multi-colonnes (*La France Gourmande* p. 12).
2. Suite complète PowerShell : `HOME=/tmp/pwsh-home pwsh -NoProfile -File pipeline/tests/Invoke-PipelineTests.ps1` → 100 % PASS.
3. Contrôle ES2019 `jsc` sur le script extrait de `pipeline/dashboard/index.html` → `OK`.
4. Tests Blazor `.NET 11` : `dotnet test blazor/ThermoKeto.slnx --disable-build-servers` → 76/76 PASS.
5. Vérification zéro Python : `git ls-files '*.py' 'requirements.txt'` retourne vide.

- [ ] **Step 3: Commit de nettoyage Python & documentation**

```bash
git add -A
git commit -m "chore: remove Python scripts and switch project to PowerShell 7.6 + Swift pipeline"
```

- [ ] **Step 4: Basculement sur la racine `/Users/arnaud/Documents/Dev/TMX` (lors de l'intégration finale)**

Au moment du merge vers `main` (via `finishing-a-development-branch`) :
1. Arrêter les deux anciens daemons Python (`task-1955` et `task-1329`) pour figer proprement `thermoketo_recipes.json` et `extraction_checkpoint.json`.
2. Migrer `extraction_checkpoint.json` → `pipeline_checkpoint.json` via `Import-LegacyCheckpoint`.
3. Nettoyer les fichiers locaux non suivis obsolètes (`.venv/`, `__pycache__/`, `.pytest_cache/`, `ocr_pdf`, `scan_pdf_photos`, `needs_ocr.log`, `tmx_pdfs/`, `extraction_checkpoint.json` une fois migré) sans jamais toucher à `thermoketo_recipes.json`, `photos/`, `gdrive_credentials.json`, `.gdrive_token.json` ni `/Users/arnaud/Documents/Livres/`.
4. Compiler `./pdf_helper` à la racine et créer `import/{keto,tmx}` et `archive/{keto,tmx,errors}`.
5. Lancer un contrôle `-Once -DryRun` + vérifications complètes sur `main`.
