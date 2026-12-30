# ThermoKeto

Plateforme de recettes **Thermomix TM6 & cétogènes**, **100 % en français**, hors-ligne et sans Python :
- **PWA Blazor WebAssembly `.NET 11` + Radzen** (`blazor/`) avec stockage local IndexedDB et synchronisation Google Drive (macOS, iPhone/iPad « Sur l'écran d'accueil », GitHub Pages).
- **Pipeline unifié PowerShell 7.6 + Swift natif macOS** (`pipeline/`) piloté par dépôt `import/` → `archive/`, avec OCR Apple Vision multi-colonnes (XY-Cut), extraction Ollama (`qwen2.5:7b`), extraction photos WebP (`cwebp`), synchro incrémentale Google Drive et dashboard HTML temps réel.

---

## Structure du projet

```text
.
├── blazor/                          # PWA .NET 11 Blazor WebAssembly + Radzen + IndexedDB + Google Drive
├── pipeline/
│   ├── Invoke-ThermoKetoPipeline.ps1 # Orchestrateur CLI (-Once | -Watch, -Port 8780, -AuthDrive, -ForceReprocess)
│   ├── pdf_helper.swift             # Helper natif macOS : PDFKit texte + Apple Vision XY-Cut OCR + photos PDF
│   ├── com.thermoketo.pipeline.plist.template # Modèle launchd optionnel
│   ├── modules/                     # 6 modules PowerShell 7.6 (RecipeStore, EpubReader, OllamaExtractor, PhotoExtractor, GoogleDriveSync, DashboardServer)
│   ├── dashboard/index.html         # Dashboard HTML temps réel Verrière Botanique (0 CDN, ES2019)
│   └── tests/                       # Suite autonome de tests PowerShell (0 dépendance externe)
├── import/                          # Boîte de dépôt : import/, import/keto/, import/tmx/ (ignorée par Git)
├── archive/                         # Livres traités & archive/errors/ (ignorée par Git)
├── thermoketo_recipes.json          # Base maître JSON 16 clés (append-only, dédupliquée)
├── photos/                          # Photos WebP + photos/manifest.json (ignorées par Git)
├── pdf_helper                       # Binaire Swift arm64 compilé (ignoré par Git)
└── LICENSE                          # Licence GNU GPL v3.0
```

---

## Installation locale (macOS Apple Silicon)

### 1. Prérequis
- **PowerShell 7.6+** (`/usr/local/bin/pwsh`)
- **`.NET 11 SDK`** (`dotnet`) pour la PWA Blazor
- **`cwebp`** (`/opt/homebrew/bin/cwebp`) pour l'optimisation WebP des photos
- **Ollama** local avec `qwen2.5:7b` :
```bash
ollama serve
ollama pull qwen2.5:7b
```

### 2. Compiler le helper PDF / Apple Vision natif
```bash
swiftc -O pipeline/pdf_helper.swift -o pdf_helper
```

---

## Utiliser le pipeline (`import/` → `archive/`)

Déposez vos livres `.pdf` ou `.epub` (ou dossiers `.epub/` Apple Books) dans :
- `import/keto/` → tag `Notebook Keto` → archivé dans `archive/keto/`
- `import/tmx/` ou `import/` → tag `Notebook TMX` → archivé dans `archive/tmx/` (ou `archive/`)

```bash
# 1. Connecter Google Drive une première fois (si .gdrive_token.json absent)
pwsh -NoProfile -File pipeline/Invoke-ThermoKetoPipeline.ps1 -AuthDrive

# 2. Traitement ponctuel des fichiers présents dans import/
pwsh -NoProfile -File pipeline/Invoke-ThermoKetoPipeline.ps1 -Once

# 3. Mode surveillance automatique + dashboard temps réel (http://127.0.0.1:8780/)
pwsh -NoProfile -File pipeline/Invoke-ThermoKetoPipeline.ps1 -Watch -Port 8780

# Options utiles
pwsh -NoProfile -File pipeline/Invoke-ThermoKetoPipeline.ps1 -Once -DryRun
pwsh -NoProfile -File pipeline/Invoke-ThermoKetoPipeline.ps1 -Once -ForceReprocess
pwsh -NoProfile -File pipeline/Invoke-ThermoKetoPipeline.ps1 -Once -NoDrive -NoPhotos
```

En cas d'interruption (`Ctrl+C`, redémarrage ou arrêt d'Ollama), le livre reste dans `import/` et `pipeline_checkpoint.json` reprend exactement à l'unité/étape suivante sans dupliquer aucune recette. Les fichiers corrompus ou illisibles sont déplacés dans `archive/errors/` avec un rapport `.error.txt`.

---

## Lancer la PWA Blazor localement

```bash
dotnet run --project blazor/ThermoKeto.Web/ThermoKeto.Web.csproj --urls http://0.0.0.0:5088
```
Ouvrez ensuite `http://localhost:5088/` dans Safari ou Chrome.

---

## Tests

```bash
# Suite complète du pipeline PowerShell + Swift
pwsh -NoProfile -File pipeline/tests/Invoke-PipelineTests.ps1

# Suite complète de la PWA Blazor .NET 11
dotnet test blazor/ThermoKeto.slnx
```

---

## Licence

© 2026 Arnaud B. — Distribué sous **Licence GNU GPL-3.0**. Voir [LICENSE](LICENSE).
