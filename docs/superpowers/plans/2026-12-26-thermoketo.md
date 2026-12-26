# ThermoKeto Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build ThermoKeto — an offline-first, 100% French Apple HIG PWA (macOS, iPhone, Smart TV) for Thermomix & Keto recipes backed by a resumable local extraction pipeline supporting PDF text (`pypdf`), native macOS Apple Vision OCR (`ocr_pdf`), EPUBs (archives and unpacked directories), and local Ollama LLM structuring.

**Architecture:** The project has two decoupled subsystems sharing `thermoketo_recipes.json` as their sole contract: (1) a local macOS extraction pipeline (`extract_recipes.py` + compiled `ocr_pdf.swift` binary) reading symlinked libraries from `tmx_pdfs/` with per-unit atomic checkpointing (`extraction_checkpoint.json`), OCR logging (`needs_ocr.log`), and append-only slug deduplication; and (2) a zero-dependency vanilla HTML/CSS/JS PWA (`index.html`, `manifest.webmanifest`, `sw.js`, `icons/`) served statically with Network-First offline caching.

**Tech Stack:** Python 3 (`.venv`, `pypdf`, stdlib `zipfile`/`xml`/`html.parser`/`urllib`), Swift 6 (`PDFKit` + `Vision` + `AppKit` via `/usr/bin/swiftc`), local Ollama REST API (`http://localhost:11434`), Vanilla HTML5/CSS3/ES2019 JavaScript, Service Worker API, Web Audio API, Screen Wake Lock API, `pytest`, `node --check`.

**Spec:** `docs/superpowers/specs/2026-12-26-thermoketo-design.md`

## Global Constraints

- **Language:** UI, recipe titles, ingredients, steps, tags, categories, and difficulty labels are 100% in French.
- **Zero external web dependencies:** `index.html` and `sw.js` use vanilla HTML/CSS/JS only (no CDN fonts, icons, frameworks, or external images).
- **ES2019 JavaScript compatibility:** Do not use optional chaining (`?.`) or nullish coalescing (`??`) in `index.html` or `sw.js` (Smart TV compatibility).
- **Relative PWA paths:** All URLs in `index.html`, `manifest.webmanifest`, and `sw.js` must be relative (`./index.html`, `./sw.js`, `./thermoketo_recipes.json`, `icons/...`) for GitHub Pages.
- **Strict JSON schema:** Every entry in `thermoketo_recipes.json` must strictly match the 16 fields and exact enum values defined in Spec Section 5:
  - `category`: `"Soupes & Potages" | "Poissons & Varoma" | "Plats Cétogènes" | "Gâteaux & Desserts Classiques" | "Pains & Pâtes" | "Autres"`
  - `illustration`: `"plat" | "soupe" | "poisson" | "cake" | "chocolat" | "millefeuille" | "pain" | "beurre"`
  - `difficulty`: `"Facile" | "Moyen" | "Difficile"`
- **Append-only database:** Existing recipe `id` entries in `thermoketo_recipes.json` are never overwritten or deleted; all JSON writes use atomic `.tmp` + `os.replace`.
- **Git & Copyright (Option A):** `thermoketo_recipes.json` is tracked by Git; `tmx_pdfs/`, `extraction_checkpoint.json`, `needs_ocr.log`, `ocr_pdf`, `.venv/`, `__pycache__/`, `.DS_Store` are gitignored. License is verbatim GNU GPL v3.0 (`LICENSE`), footer and notices use `© 2026 Arnaud B.` and `Licence GNU GPL-3.0`.
- **No disk duplication:** Book libraries are referenced via symlinks `tmx_pdfs/tmx -> /Users/arnaud/Documents/Livres/TMX` and `tmx_pdfs/keto -> /Users/arnaud/Documents/Livres/Keto`.

## Review Focus

1. **Scanned/garbled/corrupted PDFs:** `pypdf` raising `PdfReadError`/`FileNotDecryptedError` or returning `< 50` alphanumeric chars or `> 15%` control/garbage chars — pipeline must invoke Apple Vision OCR on scanned pages, log every OCR attempt in `needs_ocr.log`, and safely skip unreadable PDFs without aborting the run (pinned in Task 4).
2. **Unpacked Apple Books `.epub/` directories & uppercase `.PDF` files:** Discovery and EPUB extraction must handle directory-backed `.epub` bundles (`Régime Cétogène - Challenge...epub`) and `.PDF` files identically to standard files, while ignoring `.xlsx`/`.rtf`/`.DS_Store` (pinned in Task 4).
3. **Malformed LLM outputs & overlapping 2-page recipes:** Ollama returning string quantities (`"100 g"`, `"1/2"`), unknown categories/illustrations, missing fields, or duplicate recipes across sliding windows — normalizer must coerce/repair valid recipes, reject unusable ones safely, and deduplicate by `id` in append-only mode (pinned in Task 3 & Task 5).
4. **Mid-run interruption & atomic checkpoint resume:** Stopping via `SIGINT` or `--max-units` must never leave a truncated JSON file and resuming must skip already-processed units cleanly (pinned in Task 3 & Task 5).
5. **XSS-safe rendering, ES2019 parsing & `file://` resilience in the PWA:** Extracted recipe text containing `<`, `>`, `&`, quotes must never inject HTML into the DOM; JS must parse under ES2019 without `?.`/`??`; opening `index.html` under `file://` must expose a working file-picker loader for `thermoketo_recipes.json` (pinned in Task 7).

---

## File Structure

| File | Responsibility |
|------|----------------|
| `LICENSE` | Verbatim GNU General Public License v3.0 |
| `.gitignore` | Excludes local/machine artifacts (`tmx_pdfs/`, `extraction_checkpoint.json`, `needs_ocr.log`, `ocr_pdf`, `.venv/`, etc.) while keeping `thermoketo_recipes.json` tracked |
| `requirements.txt` | Python dependencies (`pypdf`, `pytest`) |
| `tmx_pdfs/tmx`, `tmx_pdfs/keto` | Local symlinks to `/Users/arnaud/Documents/Livres/TMX` and `/Users/arnaud/Documents/Livres/Keto` |
| `ocr_pdf.swift` / `ocr_pdf` | Native macOS `PDFKit` + Apple Vision (`VNRecognizeTextRequest`) CLI outputting per-page OCR JSON |
| `extract_recipes.py` | Complete resumable pipeline: schema validation/normalization, atomic store & checkpoint, PDF+OCR & EPUB readers, Ollama client, CLI |
| `thermoketo_recipes.json` | Master append-only recipe database (JSON array) |
| `extraction_checkpoint.json` | Per-file, per-unit resumable progress ledger |
| `needs_ocr.log` | Chronological log of scanned PDF pages & OCR outcomes |
| `manifest.webmanifest` | PWA manifest with relative paths |
| `sw.js` | Network-First offline Service Worker (`thermoketo-pwa-v1`) |
| `icons/icon-192.png`, `icons/icon-512.png`, `icons/apple-touch-icon.png` | Generated Apple HIG ThermoKeto PNG icons |
| `index.html` | Self-contained Apple HIG responsive French web app (macOS, iPhone, Smart TV) |
| `tests/test_schema_store.py` | Unit tests for strict schema, slugifier, append-only DB, atomic checkpoint, OCR log |
| `tests/test_ocr_pdf.py` | Real compilation & execution tests for `ocr_pdf` on real PDF pages |
| `tests/test_readers.py` | Tests for file discovery, zipped & unpacked EPUBs, PDF+OCR fallback, corrupted PDF resilience |
| `tests/test_pipeline.py` | Tests for Ollama model selection, prompt/parsing, retries, sliding windows, resume after partial run |
| `README.md` | Usage documentation for the pipeline, OCR tool, and PWA |

---

### Task 1: Project Scaffolding, Git Repo, GPL-3.0 License, Symlinks & Python Environment

**Files:**
- Create: `LICENSE`
- Create: `.gitignore`
- Create: `requirements.txt`
- Create: `thermoketo_recipes.json`
- Create: `extraction_checkpoint.json`
- Create: `needs_ocr.log`
- Create symlinks: `tmx_pdfs/tmx`, `tmx_pdfs/keto`
- Create venv: `.venv/`

**Interfaces:**
- Produces: initialized Git repository on `main`, `.venv/bin/python` with `pypdf` and `pytest`, resolved symlinks `tmx_pdfs/tmx` and `tmx_pdfs/keto`, initial empty JSON files (`[]` and `{}`).

- [ ] **Step 1: Initialize Git repository and create `LICENSE`, `.gitignore`, `requirements.txt`, and initial data files**

Write:
- `LICENSE`: verbatim official GNU General Public License v3.0 text.
- `.gitignore`: ignore `.venv/`, `__pycache__/`, `*.pyc`, `.pytest_cache/`, `.DS_Store`, `ocr_pdf`, `tmx_pdfs/`, `extraction_checkpoint.json`, `needs_ocr.log`, `*.tmp`. Do NOT ignore `thermoketo_recipes.json`.
- `requirements.txt`: `pypdf>=5.0.0` and `pytest>=8.0.0`.
- `thermoketo_recipes.json`: `[]\n`
- `extraction_checkpoint.json`: `{}\n`
- `needs_ocr.log`: empty file.

- [ ] **Step 2: Create `tmx_pdfs/` symlinks and Python `.venv`**

Run:
```bash
mkdir -p tmx_pdfs
ln -sfn /Users/arnaud/Documents/Livres/TMX tmx_pdfs/tmx
ln -sfn /Users/arnaud/Documents/Livres/Keto tmx_pdfs/keto
python3 -m venv .venv
.venv/bin/pip install -r requirements.txt
```
Expected: both symlinks resolve to the source directories; `pypdf` and `pytest` install cleanly.

- [ ] **Step 3: Verify scaffolding & Git tracking rules**

Run:
```bash
.venv/bin/python -c "import pypdf, pytest, pathlib; assert pathlib.Path('tmx_pdfs/tmx').is_dir(); assert pathlib.Path('tmx_pdfs/keto').is_dir(); print('OK', pypdf.__version__)"
git status --short
```
Expected: prints `OK <pypdf-version>`; `git status --short` shows `LICENSE`, `.gitignore`, `requirements.txt`, `thermoketo_recipes.json`, `docs/` and does NOT list `tmx_pdfs/`, `.venv/`, `extraction_checkpoint.json`, or `needs_ocr.log`.

- [ ] **Step 4: Commit scaffolding and design docs**

```bash
git add LICENSE .gitignore requirements.txt thermoketo_recipes.json docs/
git commit -m "chore: initialize ThermoKeto workspace, GPL-3.0 license, and design docs"
```

---

### Task 2: Native macOS Apple Vision OCR Helper (`ocr_pdf.swift` -> `ocr_pdf`)

**Files:**
- Create: `ocr_pdf.swift`
- Build: `ocr_pdf` (arm64 binary)
- Test: `tests/test_ocr_pdf.py`

**Interfaces:**
- Produces: executable CLI `./ocr_pdf <pdf_path> <page_spec> [--dpi 200]`
  - `<page_spec>`: single 1-indexed page (`"3"`), inclusive range (`"1-5"`), or comma list (`"1,3,5-7"`).
  - Exit code `0` on valid PDF open; stdout is UTF-8 JSON: `{"pages": {"<page_num>": "<text>"}, "errors": {"<page_num>": "<error_msg>"}}`.
  - Exit code non-zero with message on stderr if arguments are invalid or PDF cannot be opened.

- [ ] **Step 1: Write failing tests in `tests/test_ocr_pdf.py`**

```python
import json
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OCR_BIN = ROOT / "ocr_pdf"
SAMPLE_PDF = ROOT / "tmx_pdfs/tmx/Les Soupes en 4 Saisons.pdf"

def test_ocr_binary_exists_and_extracts_real_pdf_page():
    assert OCR_BIN.exists(), "ocr_pdf binary must be compiled"
    proc = subprocess.run(
        [str(OCR_BIN), str(SAMPLE_PDF), "1"],
        capture_output=True, text=True, timeout=60,
    )
    assert proc.returncode == 0, proc.stderr
    payload = json.loads(proc.stdout)
    assert "pages" in payload and "1" in payload["pages"]
    assert len(payload["pages"]["1"].strip()) >= 10

def test_ocr_binary_reports_out_of_range_page_in_errors():
    proc = subprocess.run(
        [str(OCR_BIN), str(SAMPLE_PDF), "99999"],
        capture_output=True, text=True, timeout=60,
    )
    assert proc.returncode == 0
    payload = json.loads(proc.stdout)
    assert "99999" in payload["errors"]

def test_ocr_binary_fails_cleanly_on_missing_file():
    proc = subprocess.run(
        [str(OCR_BIN), "/nonexistent/file.pdf", "1"],
        capture_output=True, text=True, timeout=30,
    )
    assert proc.returncode != 0
    assert proc.stderr.strip() != ""
```

- [ ] **Step 2: Run test to verify it fails**

Run: `.venv/bin/pytest tests/test_ocr_pdf.py -v`
Expected: FAIL (`ocr_pdf binary must be compiled`).

- [ ] **Step 3: Implement `ocr_pdf.swift` and compile `ocr_pdf`**

Implement `ocr_pdf.swift` using `Foundation`, `PDFKit`, `Vision`, `AppKit`:
- Parse `<pdf_path>`, `<page_spec>` (supporting `N`, `A-B`, comma-separated combinations), and optional `--dpi <float>` (default `200.0`, clamped `72..300`).
- Load `PDFDocument(url:)`. On failure, write error to stderr and `exit(2)`.
- For each requested 1-indexed page:
  - If `< 1` or `> document.pageCount`, record error in `errors["<n>"]`.
  - Otherwise rasterize `PDFPage` onto an RGB white-background `CGContext` at `dpi / 72.0` scale (capped to max dimension `4096px` to prevent OOM on giant poster pages).
  - Run `VNImageRequestHandler(cgImage:)` with `VNRecognizeTextRequest`: `recognitionLevel = .accurate`, `usesLanguageCorrection = true`, `recognitionLanguages = ["fr-FR", "en-US", "es-ES"]`.
  - Collect top candidates (`topCandidates(1).first?.string`) sorted top-to-bottom (grouping lines within vertical tolerance) and join with `\n`.
- Encode `{"pages": ..., "errors": ...}` with `JSONSerialization` to stdout.

Compile with:
```bash
swiftc -O -framework PDFKit -framework Vision -framework AppKit ocr_pdf.swift -o ocr_pdf
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `.venv/bin/pytest tests/test_ocr_pdf.py -v`
Expected: 3 passed.

- [ ] **Step 5: Commit `ocr_pdf.swift` and tests**

```bash
git add ocr_pdf.swift tests/test_ocr_pdf.py
git commit -m "feat: add native Apple Vision PDF OCR helper"
```

---

### Task 3: Strict JSON Schema Normalizer, Append-Only Recipe Store & Atomic Checkpoint in `extract_recipes.py`

**Files:**
- Create: `extract_recipes.py`
- Test: `tests/test_schema_store.py`

**Interfaces:**
- Produces (in `extract_recipes.py`):
  - Constants: `VALID_CATEGORIES: tuple[str, ...]`, `VALID_ILLUSTRATIONS: tuple[str, ...]`, `VALID_DIFFICULTIES: tuple[str, ...]` (exact values from Spec Section 5).
  - `slugify(text: str) -> str`
  - `parse_quantity(raw: object) -> float` (handles numbers, `"1/2"`, `"1,5"`, `"100 g"`, `None` -> `0`)
  - `normalize_recipe(raw: dict, source: str, notebook_tag: str) -> dict | None` (returns strictly valid recipe dict or `None` if missing title/ingredients/steps)
  - `validate_recipe(recipe: dict) -> list[str]` (returns list of validation error strings; empty means strictly valid)
  - `load_recipes(path: Path) -> list[dict]`
  - `append_recipes_atomic(path: Path, new_recipes: list[dict]) -> tuple[int, int]` (returns `(added_count, skipped_duplicates_count)`)
  - `load_checkpoint(path: Path) -> dict`
  - `save_checkpoint_atomic(path: Path, data: dict) -> None`
  - `log_ocr_event(log_path: Path, rel_path: str, page_num: int, status: str, detail: str = "") -> None`

- [ ] **Step 1: Write failing tests in `tests/test_schema_store.py`**

Include tests covering:
- `test_slugify_french_accents_and_ligatures`: `"Crème brûlée à l'œuf & café!"` -> `"creme-brulee-a-l-oeuf-cafe"`.
- `test_normalize_recipe_enforces_exact_schema_and_coerces_malformed_llm_values`: input with string qty `"1/2"`, comma float `"12,5"`, unknown category `"Entrée"`, unknown illustration `"bol"`, missing `restTimeMin`, `isKeto=True`, `isVaroma=True`, `notebook_tag="Notebook Keto"` -> produces dict with `validate_recipe(rec) == []`, `category in VALID_CATEGORIES`, `illustration in VALID_ILLUSTRATIONS`, tags containing `"Cétogène"`, `"Varoma"`, `"Notebook Keto"`, `qty` as floats `0.5` and `12.5`, exact 16 keys.
- `test_normalize_recipe_rejects_empty_title_or_missing_steps`: returns `None`.
- `test_append_recipes_atomic_is_append_only_and_deduplicates_by_id`: appends new recipe, keeps original recipe unchanged when same `id` is submitted with altered title, returns `(added, skipped)`.
- `test_checkpoint_roundtrip_and_corrupt_recovery`: atomic write/read roundtrip; if file is empty/corrupt JSON, returns `{}` without crashing and backs up corrupt file.
- `test_log_ocr_event_appends_structured_line`: writes ISO timestamp, `rel_path`, page number, and status to `needs_ocr.log`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `.venv/bin/pytest tests/test_schema_store.py -v`
Expected: FAIL (`ModuleNotFoundError: No module named 'extract_recipes'`).

- [ ] **Step 3: Implement core schema, normalization, atomic store, checkpoint, and OCR logger in `extract_recipes.py`**

Implement all functions listed in Interfaces:
- `slugify`: normalize ligatures (`œ`->`oe`, `æ`->`ae`), NFKD strip accents, lowercase, replace non `[a-z0-9]` runs with `-`, trim `-`.
- `normalize_recipe`: coerce numbers (`parse_quantity` supporting fractions like `"1/2"`, `"1 1/2"`, comma decimals, leading numbers in strings), map synonyms/fallback for `category` (e.g. soup -> `Soupes & Potages`, fish/varoma -> `Poissons & Varoma`, dessert/cake -> `Gâteaux & Desserts Classiques`, bread/dough -> `Pains & Pâtes`, keto main -> `Plats Cétogènes`, else `Autres`) and `illustration` (infer from title/category when invalid), ensure exact 16 keys, auto-add `notebook_tag`, `"Cétogène"` if `isKeto`, `"Varoma"` if `isVaroma`, `"Desserts"` if category is `Gâteaux & Desserts Classiques`.
- Atomic writes: write to `path.with_suffix(path.suffix + ".tmp")` with `fsync`, then `os.replace`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `.venv/bin/pytest tests/test_schema_store.py -v`
Expected: all tests in `test_schema_store.py` PASS.

- [ ] **Step 5: Commit**

```bash
git add extract_recipes.py tests/test_schema_store.py
git commit -m "feat: add strict recipe schema validator, append-only store, and atomic checkpoint"
```

---

### Task 4: Document Discovery & Readers (PDF + Auto-OCR + Zipped & Unpacked EPUB) in `extract_recipes.py`

**Files:**
- Modify: `extract_recipes.py`
- Test: `tests/test_readers.py`

**Interfaces:**
- Consumes: `log_ocr_event` from Task 3; `./ocr_pdf` binary from Task 2.
- Produces (in `extract_recipes.py`):
  - `@dataclass class SourceFile(abs_path: Path, rel_path: str, source_name: str, notebook_tag: str, kind: str)` (`kind` in `{"pdf", "epub_file", "epub_dir"}`)
  - `@dataclass class TextUnit(index: int, total: int, label: str, text: str, used_ocr: bool = False)`
  - `discover_source_files(root_dir: Path, source_filter: str = "all", name_filter: str | None = None) -> list[SourceFile]`
  - `needs_ocr_heuristic(text: str) -> bool`
  - `is_likely_recipe_text(text: str) -> bool`
  - `extract_epub_units(epub_path: Path, max_chars: int = 3800) -> list[TextUnit]`
  - `extract_pdf_units(pdf_path: Path, rel_path: str, ocr_bin: Path | None, enable_ocr: bool, ocr_log_path: Path, start_index: int = 0, max_units: int | None = None) -> list[TextUnit]` (or generator yielding `TextUnit`)

- [ ] **Step 1: Write failing tests in `tests/test_readers.py`**

Include tests covering:
- `test_discover_source_files_finds_pdfs_uppercase_pdf_and_both_epub_kinds`: runs on `tmx_pdfs/` and asserts:
  - `len(files) >= 140` (finds TMX PDFs including `Thermomix et vous 25.PDF` and Keto books including both `.epub` files and the unpacked directory `Régime Cétogène - Challenge - Jessica C. Harwell (2018).epub`).
  - No `.xlsx`, `.rtf`, or `.DS_Store` entries returned.
  - `source_filter="keto"` returns only `Notebook Keto` entries (10 books); `source_filter="tmx"` returns only `Notebook TMX` entries.
- `test_extract_epub_units_zip_and_unpacked_dir`: reads both a real zipped `.epub` (`50 Nuances de gras...`) and the real unpacked `.epub/` directory (`Régime Cétogène - Challenge...`) from `tmx_pdfs/keto` and asserts non-empty French text units in spine order, each `<= 4500` chars.
- `test_needs_ocr_heuristic`: returns `True` for empty string, `"   \n 12 "`, and garbled control-char string; returns `False` for normal French recipe paragraph.
- `test_extract_pdf_units_triggers_ocr_and_logs_needs_ocr`: uses a mock `pypdf.PdfReader` returning `""` on page 1, mocks/invokes OCR subprocess returning `"Velouté de courgettes\nIngrédients: 500 g courgettes..."`, asserts `unit.used_ocr is True` and `needs_ocr.log` contains `OCR_OK`. Also tests `enable_ocr=False` logs `SKIPPED_NO_OCR`.
- `test_extract_pdf_units_handles_corrupted_pdf_gracefully`: passes a temp file with invalid PDF bytes, asserts it logs `OCR_ERROR` / warning and returns empty list without raising an uncaught exception.
- `test_is_likely_recipe_text`: returns `False` for `"Table des matières\n1. Soupes ... 12\n2. Plats ... 34"` and empty pages; returns `True` for a page with ingredients/quantities/steps.

- [ ] **Step 2: Run tests to verify they fail**

Run: `.venv/bin/pytest tests/test_readers.py -v`
Expected: FAIL (`ImportError` for new reader symbols).

- [ ] **Step 3: Implement discovery, EPUB reader, PDF+OCR reader, and heuristics in `extract_recipes.py`**

Key details:
- `discover_source_files`: walk `root_dir / "tmx"` (tag `"Notebook TMX"`) and `root_dir / "keto"` (tag `"Notebook Keto"`) following symlinks (`os.walk(..., followlinks=True)`). Treat any directory whose name ends with `.epub` (case-insensitive) as `kind="epub_dir"` and prune descending into it (`dirnames.remove(...)`). Match `.pdf` case-insensitively and `.epub` files. Compute `source_name = path.stem.strip()`.
- `extract_epub_units`: parse `META-INF/container.xml` -> `.opf` manifest + `<spine>` itemrefs (fallback to sorted `.xhtml`/`.html` files if OPF missing). Strip `<script>`/`<style>` via `html.parser.HTMLParser`, preserve block line breaks, chunk large chapters at paragraph boundaries (`max_chars=3800`, 300-char overlap).
- `extract_pdf_units`: open via `pypdf.PdfReader` (catch `PdfReadError`, `FileNotDecryptedError`, `Exception` cleanly). Check `needs_ocr_heuristic(page_text)` (`alnum_count < 50` or `control_ratio > 0.15`). When OCR is needed and `enable_ocr` is true and `ocr_bin` exists, batch contiguous scanned pages (up to 10 pages per `./ocr_pdf` call to avoid reloading huge PDFs) or call per page, log every scanned page to `needs_ocr.log`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `.venv/bin/pytest tests/test_readers.py -v`
Expected: all tests in `test_readers.py` PASS.

- [ ] **Step 5: Commit**

```bash
git add extract_recipes.py tests/test_readers.py
git commit -m "feat: add PDF+OCR and EPUB (zip & directory) readers with discovery"
```

---

### Task 5: Ollama Local Extraction Client, Sliding Windows & Resumable CLI Pipeline in `extract_recipes.py`

**Files:**
- Modify: `extract_recipes.py`
- Test: `tests/test_pipeline.py`

**Interfaces:**
- Consumes: Task 3 (`normalize_recipe`, `append_recipes_atomic`, `load_checkpoint`, `save_checkpoint_atomic`) and Task 4 (`discover_source_files`, `extract_pdf_units`, `extract_epub_units`, `is_likely_recipe_text`).
- Produces (in `extract_recipes.py`):
  - `select_ollama_model(base_url: str, preferred_model: str | None = None) -> str`
  - `build_extraction_prompt(text: str, source_name: str, notebook_tag: str) -> str`
  - `call_ollama_extract(text: str, source_name: str, notebook_tag: str, model: str, base_url: str, timeout_sec: int = 180, retries: int = 2) -> list[dict]`
  - `run_pipeline(argv: list[str] | None = None) -> int`
  - CLI entrypoint `if __name__ == "__main__": sys.exit(run_pipeline())` supporting `--source`, `--file`, `--limit-files`, `--max-units`, `--model`, `--ollama-url`, `--no-ocr`, `--reprocess`, `--dry-run`, `--verbose`.

- [ ] **Step 1: Write failing tests in `tests/test_pipeline.py`**

Include tests covering:
- `test_select_ollama_model_prefers_qwen25_7b_then_fallback`: mocks `/api/tags` returning `["llama3.2:3b", "qwen2.5:7b"]` -> picks `"qwen2.5:7b"`; returning `["mistral:7b"]` -> picks `"mistral:7b"`; explicit `preferred_model="llama3.2:3b"` -> picks `"llama3.2:3b"`; unreachable URL raises `RuntimeError` with clear French guidance.
- `test_call_ollama_extract_parses_normalizes_and_retries`: mocks `/api/generate` failing once then returning valid JSON `{"recipes": [...]}` (with a valid recipe + one broken recipe missing steps) -> returns list of 1 strictly valid recipe passing `validate_recipe`.
- `test_pipeline_resumes_from_checkpoint_without_duplicating_recipes`: creates a temp workspace with a 4-chapter mock EPUB, runs `run_pipeline` with `--max-units 2` and mocked Ollama, verifies checkpoint shows `last_unit_index == 1` (`in_progress`) and `thermoketo_recipes.json` has recipes from units 0–1; then runs `run_pipeline` again without `--max-units`, verifies units 0–1 are NOT re-sent to Ollama, units 2–3 are processed, checkpoint becomes `completed`, and duplicate `id`s across sliding windows are not duplicated.
- `test_pipeline_dry_run_on_real_library`: runs `run_pipeline(["--dry-run", "--source", "keto", "--limit-files", "2"])` and asserts exit code `0` and `thermoketo_recipes.json` untouched.

- [ ] **Step 2: Run tests to verify they fail**

Run: `.venv/bin/pytest tests/test_pipeline.py -v`
Expected: FAIL (`ImportError` for `select_ollama_model` / `call_ollama_extract` / `run_pipeline`).

- [ ] **Step 3: Implement Ollama integration, sliding-window pairing, signal handling, and CLI in `extract_recipes.py`**

Key details:
- Use stdlib `urllib.request` (zero extra dependencies) against `http://localhost:11434/api/tags` and `/api/generate`.
- Prompt instructs Ollama to return ONLY `{"recipes": [...]}` strictly matching the 16-key schema, translate English/Spanish recipes to natural French, adapt non-Thermomix Keto recipes cleanly to Thermomix settings (`timeSec`, `temp`, `speed`, `reverse`) when sensible (or `timeSec: 0, temp: "", speed: "", reverse: false` for non-machine steps like oven/resting), and return `{"recipes": []}` if the excerpt contains no complete recipe.
- For PDFs, feed a 2-page sliding context window (`page[i]` + `page[i+1]` when `page[i]` looks like a recipe and combined length <= 4500 chars) so recipes spanning 2 pages are captured whole; deduplication by `id` automatically prevents duplicates from overlap.
- Register `SIGINT`/`SIGTERM` handler setting a `stop_requested` flag: finishes current unit, flushes `thermoketo_recipes.json` and `extraction_checkpoint.json` atomically, prints clean resume summary, and exits `130`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `.venv/bin/pytest tests/test_pipeline.py -v`
Expected: all tests PASS.

- [ ] **Step 5: Commit**

```bash
git add extract_recipes.py tests/test_pipeline.py
git commit -m "feat: add Ollama local extraction client and resumable CLI pipeline"
```

---

### Task 6: PWA Icons, Manifest & Network-First Offline Service Worker

**Files:**
- Create: `icons/icon-192.png`
- Create: `icons/icon-512.png`
- Create: `icons/apple-touch-icon.png`
- Create: `manifest.webmanifest`
- Create: `sw.js`

**Interfaces:**
- Consumes: `./index.html`, `./thermoketo_recipes.json` (cached relative paths).
- Produces: valid PWA manifest (`manifest.webmanifest`), ES2019 Service Worker (`sw.js`, `CACHE_NAME = 'thermoketo-pwa-v1'`), and 3 crisp PNG icons (`192x192`, `512x512`, `180x180`).

- [ ] **Step 1: Generate crisp Apple-HIG ThermoKeto PNG icons**

Write a one-off Swift CoreGraphics script in scratch (`/Users/arnaud/.gemini/antigravity/brain/0200ac72-a619-4aeb-9957-025214cdf29e/scratch/gen_icons.swift`) to render a clean, refined Apple-HIG icon (emerald-to-deep-pine gradient squircle backdrop, crisp minimalist white Thermomix bowl + steam/keto leaf emblem) at `512x512`, `192x192`, and `180x180` into `icons/icon-512.png`, `icons/icon-192.png`, and `icons/apple-touch-icon.png`.

- [ ] **Step 2: Create `manifest.webmanifest` and `sw.js`**

- `manifest.webmanifest`:
  - `name`: `"ThermoKeto — Recettes Thermomix & Cétogènes"`
  - `short_name`: `"ThermoKeto"`
  - `lang`: `"fr"`
  - `start_url`: `"./index.html"`
  - `scope`: `"./"`
  - `display`: `"standalone"`
  - `background_color`: `"#F5F5F7"`
  - `theme_color`: `"#1F7A5A"`
  - `icons`: `icons/icon-192.png` (`192x192`), `icons/icon-512.png` (`512x512`, `any maskable`).
- `sw.js`:
  - `var CACHE_NAME = 'thermoketo-pwa-v1';`
  - Precache list: `'./'`, `'./index.html'`, `'./manifest.webmanifest'`, `'./thermoketo_recipes.json'`, `'./icons/icon-192.png'`, `'./icons/icon-512.png'`, `'./icons/apple-touch-icon.png'`.
  - **Network-First** fetch handler for same-origin `GET` requests (fetch from network, clone & store in cache on `res && res.status === 200`, fall back to `caches.match(event.request)` when offline).
  - Clean old caches on `activate` and call `self.clients.claim()`.
  - Strict ES2019 syntax (no `?.` or `??`).

- [ ] **Step 3: Verify icons, manifest JSON, and Service Worker syntax**

Run:
```bash
node --check sw.js
.venv/bin/python -c "import json, struct, pathlib; m = json.loads(pathlib.Path('manifest.webmanifest').read_text()); assert m['start_url'] == './index.html'; \
for p, dims in [('icons/icon-192.png',(192,192)), ('icons/icon-512.png',(512,512)), ('icons/apple-touch-icon.png',(180,180))]: \
  b = pathlib.Path(p).read_bytes(); assert b[:8] == b'\x89PNG\r\n\x1a\n'; w,h = struct.unpack('>II', b[16:24]); assert (w,h) == dims, (p,w,h); \
print('PWA assets OK')"
```
Expected: `node --check sw.js` exits 0; Python prints `PWA assets OK`.

- [ ] **Step 4: Commit PWA assets**

```bash
git add icons/ manifest.webmanifest sw.js
git commit -m "feat: add PWA icons, manifest, and Network-First service worker"
```

---

### Task 7: ThermoKeto Apple HIG Responsive Web Application (`index.html`)

**Files:**
- Create: `index.html`
- Test: `tests/test_frontend.py`

**Interfaces:**
- Consumes: `./thermoketo_recipes.json` (16-field strict schema from Spec Section 5), `./manifest.webmanifest`, `./sw.js`, `icons/apple-touch-icon.png`.
- Produces: standalone `index.html` with 0 external runtime dependencies, ES2019-compliant inline JS, Apple HIG light/dark UI, 8 inline SVG illustrations, search/filters, recipe detail + servings scaler, guided cooking mode + Web Audio timer + Wake Lock, favorites & shopping list (`localStorage`), `file://` JSON loader fallback, Smart TV widescreen breakpoint & keyboard/D-pad support.

- [ ] **Step 1: Write verification test `tests/test_frontend.py`**

```python
import re
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
INDEX = ROOT / "index.html"

def test_index_html_js_syntax_and_es2019_safety():
    html = INDEX.read_text(encoding="utf-8")
    scripts = re.findall(r"<script[^>]*>(.*?)</script>", html, flags=re.S)
    assert scripts, "index.html must contain inline script"
    combined_js = "\n".join(scripts)
    assert "?." not in combined_js, "Optional chaining (?.) forbidden for Smart TV ES2019 compatibility"
    assert "??" not in combined_js, "Nullish coalescing (??) forbidden for Smart TV ES2019 compatibility"
    with tempfile.NamedTemporaryFile("w", suffix=".js", delete=False) as tmp:
        tmp.write(combined_js)
        tmp_path = tmp.name
    proc = subprocess.run(["node", "--check", tmp_path], capture_output=True, text=True)
    Path(tmp_path).unlink(missing_ok=True)
    assert proc.returncode == 0, proc.stderr

def test_index_html_has_required_pwa_schema_and_copyright():
    html = INDEX.read_text(encoding="utf-8")
    for token in [
        "viewport-fit=cover",
        "apple-mobile-web-app-capable",
        "icons/apple-touch-icon.png",
        "./manifest.webmanifest",
        "./sw.js",
        "./thermoketo_recipes.json",
        "Soupes & Potages",
        "Poissons & Varoma",
        "Plats Cétogènes",
        "Gâteaux & Desserts Classiques",
        "Pains & Pâtes",
        "Autres",
        "© 2026 Arnaud B.",
        "GNU GPL-3.0",
    ]:
        assert token in html, f"Missing required token: {token}"
    for illus in ["plat", "soupe", "poisson", "cake", "chocolat", "millefeuille", "pain", "beurre"]:
        assert illus in html, f"Missing illustration handler: {illus}"
    assert "https://cdn" not in html and "fonts.googleapis" not in html
```

- [ ] **Step 2: Run test to verify it fails**

Run: `.venv/bin/pytest tests/test_frontend.py -v`
Expected: FAIL (`FileNotFoundError` for `index.html`).

- [ ] **Step 3: Implement `index.html`**

Build `index.html` cleanly with:
- `<head>`: `lang="fr"`, `viewport-fit=cover`, iOS PWA meta tags, `./manifest.webmanifest`, `icons/apple-touch-icon.png`, Apple system font stack, semantic CSS custom properties for Light & Dark modes (`prefers-color-scheme` + `[data-theme="light"|"dark"]`), safe-area paddings, frosted glass headers (`backdrop-filter`), responsive layouts (iPhone + iPad/macOS sidebar + Smart TV `@media (min-width: 820px) and (orientation: landscape)` + `:focus-visible`).
- 8 bespoke inline SVG illustrations (`plat`, `soupe`, `poisson`, `cake`, `chocolat`, `millefeuille`, `pain`, `beurre`).
- All dynamic recipe text safely escaped via `escapeHtml()` or `textContent` (no raw HTML injection from PDF content).
- Features:
  - Accent-insensitive search (`normalizeText`) across title, ingredients, tags, source.
  - Filters: 6 categories, Keto toggle, Varoma toggle, Favorites toggle, Max Net Carbs (`all`, `5`, `10`, `20`), Source book select, Sort (`title`, `time`, `carbs`, `calories`), active filter reset.
  - Views / Navigation: **Recettes**, **Favoris**, **Liste de courses** (bottom tab bar on iPhone, sidebar/header on macOS), theme toggle, Fullscreen button (hidden when `window.navigator.standalone` or `display-mode: standalone`), and « Charger un JSON » button (prominent if `fetch('./thermoketo_recipes.json')` fails under `file://`, also accessible in header/settings).
  - Recipe Detail modal/panel: illustration, badges, timing chips (prépa/cuisson/repos), 4 macro cards, dynamic servings `-`/`+` (1..24) with clean French quantity formatting, sectioned ingredients with check-off + "Ajouter à la liste de courses", Thermomix step cards (`timeSec`, `temp`, `speed`, `reverse` sens inverse icon).
  - Guided Cooking Mode (Mode Cuisine): full-screen step-by-step view, large Thermomix dial badges, interactive countdown timer preloaded from `step.timeSec` (Start/Pause/Reset/+1 min), iOS-safe Web Audio API chime unlocked on first tap, Screen Wake Lock API re-acquired on `visibilitychange`, keyboard/remote controls (`ArrowLeft`, `ArrowRight`, `Space`, `Enter`, `Escape`, `GoBack`).
  - Shopping List (`localStorage`): merged ingredients by normalized name+unit, check-off, manual add input, clear checked / clear all.
  - Register `./sw.js` cleanly on load when `'serviceWorker' in navigator` and protocol is `http:`/`https:`.
  - Footer: `© 2026 Arnaud B. · Licence GNU GPL-3.0`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `.venv/bin/pytest tests/test_frontend.py -v`
Expected: PASS (valid ES2019 JS, zero `?.`/`??`, all required PWA/schema/copyright tokens present).

- [ ] **Step 5: Commit `index.html` and tests**

```bash
git add index.html tests/test_frontend.py
git commit -m "feat: add ThermoKeto Apple HIG offline PWA web application"
```

---

### Task 8: Real End-to-End Verification, Initial Real Recipe Extraction & Documentation

**Files:**
- Create: `README.md`
- Update: `thermoketo_recipes.json` (populated via real local `extract_recipes.py` run on an initial sample batch if Ollama is active)

**Interfaces:**
- Verifies all subsystems end-to-end (Python unit tests, real Apple Vision OCR, real Ollama extraction if available, live HTTP server + browser UI verification on macOS & iPhone viewports).

- [ ] **Step 1: Write `README.md`**

Document concisely in French:
- Présentation de ThermoKeto & structure du workspace
- Compilation de `ocr_pdf.swift` et environnement Python `.venv`
- Lancement d'Ollama (`ollama serve`, `ollama pull qwen2.5:7b`)
- Exemples de commandes `extract_recipes.py` (test rapide `--limit-files 2`, extraction Keto `--source keto`, extraction TMX complète résumable, reprise après `Ctrl+C`, `--dry-run`, `--no-ocr`)
- Lancement local (`python3 -m http.server 8080`) et installation PWA iPhone / GitHub Pages
- Licence `GNU GPL-3.0` (`© 2026 Arnaud B.`).

- [ ] **Step 2: Run full test suite & verify real OCR + real extraction smoke test**

Run:
```bash
.venv/bin/pytest -v
node --check sw.js
```
Check local Ollama availability (`http://localhost:11434/api/tags`) and, if running with a model installed, run a real bounded extraction smoke test (e.g. 1 Keto EPUB + 1 TMX PDF including a scanned page test) via `extract_recipes.py` and verify every extracted recipe in `thermoketo_recipes.json` passes `validate_recipe()`.

- [ ] **Step 3: Live browser verification (macOS & iPhone viewports)**

Start a local static HTTP server (`python3 -m http.server`) in `/Users/arnaud/Documents/Dev/TMX`, verify in browser:
- Page loads cleanly with 0 console errors and renders recipes from `./thermoketo_recipes.json`.
- Search, category/Keto/Varoma filters, recipe detail, servings scaler, cooking mode + timer, favorites, shopping list, and light/dark toggle all work cleanly on both desktop and mobile viewports.
- Stop the temporary HTTP server cleanly after verification.

- [ ] **Step 4: Final commit**

```bash
git add README.md thermoketo_recipes.json
git commit -m "docs: add README and initial verified recipe dataset"
```
