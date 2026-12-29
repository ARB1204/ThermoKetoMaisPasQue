import io
import json
import zipfile
from pathlib import Path
from unittest.mock import MagicMock, patch
from urllib.error import URLError

import pytest

import extract_recipes as er


def _mock_http_response(payload: dict) -> MagicMock:
    raw = json.dumps(payload).encode("utf-8")
    cm = MagicMock()
    cm.__enter__.return_value = io.BytesIO(raw)
    cm.__exit__.return_value = False
    return cm


def _make_test_epub(epub_path: Path, chapters: list[tuple[str, str]]) -> None:
    epub_path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(epub_path, "w") as zf:
        zf.writestr(
            "META-INF/container.xml",
            '<?xml version="1.0"?><container><rootfiles><rootfile full-path="content.opf"/></rootfiles></container>',
        )
        manifest_items = "\n".join(
            f'<item id="c{i}" href="ch{i}.xhtml" media-type="application/xhtml+xml"/>'
            for i in range(len(chapters))
        )
        spine_items = "\n".join(f'<itemref idref="c{i}"/>' for i in range(len(chapters)))
        zf.writestr(
            "content.opf",
            f"<package><manifest>{manifest_items}</manifest><spine>{spine_items}</spine></package>",
        )
        for i, (title, body) in enumerate(chapters):
            zf.writestr(f"ch{i}.xhtml", f"<html><body><h1>{title}</h1><p>{body}</p></body></html>")


def test_select_ollama_model_prefers_qwen25_7b_then_fallback():
    with patch("extract_recipes.urllib.request.urlopen", return_value=_mock_http_response({
        "models": [{"name": "llama3.2:3b"}, {"name": "qwen2.5:7b"}]
    })):
        assert er.select_ollama_model("http://localhost:11434") == "qwen2.5:7b"

    with patch("extract_recipes.urllib.request.urlopen", return_value=_mock_http_response({
        "models": [{"name": "qwen2.5-coder:7b"}, {"name": "nomic-embed-text:latest"}, {"name": "llama3.1:8b"}]
    })):
        assert er.select_ollama_model("http://localhost:11434") == "llama3.1:8b"

    with patch("extract_recipes.urllib.request.urlopen", return_value=_mock_http_response({
        "models": [{"name": "mistral:7b"}]
    })):
        assert er.select_ollama_model("http://localhost:11434") == "mistral:7b"

    with patch("extract_recipes.urllib.request.urlopen", return_value=_mock_http_response({
        "models": [{"name": "llama3.2:3b"}, {"name": "qwen2.5:7b"}]
    })):
        assert er.select_ollama_model("http://localhost:11434", preferred_model="llama3.2:3b") == "llama3.2:3b"

    with patch("extract_recipes.urllib.request.urlopen", side_effect=URLError("connection refused")):
        with pytest.raises(RuntimeError, match="Ollama"):
            er.select_ollama_model("http://localhost:11434")


def test_call_ollama_extract_parses_normalizes_and_retries():
    good_payload = {
        "response": json.dumps({
            "recipes": [
                {
                    "title": "Velouté de chou-fleur keto",
                    "category": "Soupes & Potages",
                    "isKeto": True,
                    "isVaroma": False,
                    "illustration": "soupe",
                    "servings": 4,
                    "prepTimeMin": 10,
                    "cookTimeMin": 18,
                    "restTimeMin": 0,
                    "difficulty": "Facile",
                    "nutrition": {"calories": 210, "netCarbsG": 5, "fatG": 16, "proteinG": 7},
                    "ingredients": [{"section": "Principal", "name": "Chou-fleur", "qty": 600, "unit": "g"}],
                    "steps": [{"instruction": "Cuire au bol", "timeSec": 1080, "temp": "100°C", "speed": "1", "reverse": False}],
                },
                {
                    "title": "Recette incomplète sans étapes",
                    "ingredients": [{"name": "Sel", "qty": 1, "unit": "pincée"}],
                    "steps": [],
                },
            ]
        })
    }

    side_effects = [URLError("temporary timeout"), _mock_http_response(good_payload)]
    with patch("extract_recipes.urllib.request.urlopen", side_effect=side_effects):
        recipes = er.call_ollama_extract(
            text="Ingrédients : 600 g chou-fleur. Cuire 18 min / 100°C / vitesse 1.",
            source_name="Livre Keto",
            notebook_tag="Notebook Keto",
            model="qwen2.5:7b",
            base_url="http://localhost:11434",
            retries=2,
        )

    assert len(recipes) == 1
    assert recipes[0]["id"] == "veloute-de-chou-fleur-keto"
    assert er.validate_recipe(recipes[0]) == []


def test_pipeline_resumes_from_checkpoint_without_duplicating_recipes(tmp_path: Path):
    pdfs_root = tmp_path / "tmx_pdfs"
    epub = pdfs_root / "keto" / "MiniKeto.epub"
    chapters = [
        (f"Recette Keto {i}", f"Ingrédients (4 personnes) : 300 g de poulet, 50 g de beurre, 100 ml de crème. Préparation : 10 min. Cuisson : 15 min / 100°C / vitesse 1. Étape {i}.")
        for i in range(4)
    ]
    _make_test_epub(epub, chapters)

    recipes_db = tmp_path / "thermoketo_recipes.json"
    checkpoint = tmp_path / "extraction_checkpoint.json"
    ocr_log = tmp_path / "needs_ocr.log"

    called_texts: list[str] = []

    def fake_extract(text, source_name, notebook_tag, model, base_url, **kwargs):
        called_texts.append(text)
        idx = next((i for i in range(4) if f"Recette Keto {i}" in text), 0)
        # Emit recipe idx + intentionally duplicate recipe 0 on chapter 2 to verify deduplication
        out = [
            er.normalize_recipe(
                {
                    "title": f"Recette Keto {idx}",
                    "category": "Plats Cétogènes",
                    "isKeto": True,
                    "isVaroma": False,
                    "illustration": "plat",
                    "ingredients": [{"section": "Principal", "name": "Poulet", "qty": 300, "unit": "g"}],
                    "steps": [{"instruction": "Cuire", "timeSec": 900, "temp": "100°C", "speed": "1", "reverse": False}],
                },
                source=source_name,
                notebook_tag=notebook_tag,
            )
        ]
        if idx == 2:
            out.append(
                er.normalize_recipe(
                    {
                        "title": "Recette Keto 0",
                        "category": "Plats Cétogènes",
                        "isKeto": True,
                        "isVaroma": False,
                        "illustration": "plat",
                        "ingredients": [{"section": "Principal", "name": "Autre", "qty": 100, "unit": "g"}],
                        "steps": [{"instruction": "Cuire", "timeSec": 60, "temp": "100°C", "speed": "1", "reverse": False}],
                    },
                    source=source_name,
                    notebook_tag=notebook_tag,
                )
            )
        return out

    base_args = [
        "--root", str(pdfs_root),
        "--recipes", str(recipes_db),
        "--checkpoint", str(checkpoint),
        "--ocr-log", str(ocr_log),
        "--model", "qwen2.5:7b",
    ]

    with patch("extract_recipes.select_ollama_model", return_value="qwen2.5:7b"), patch(
        "extract_recipes.call_ollama_extract", side_effect=fake_extract
    ):
        rc1 = er.run_pipeline(base_args + ["--max-units", "2"])
        assert rc1 == 0
        cp1 = er.load_checkpoint(checkpoint)
        assert cp1["keto/MiniKeto.epub"]["status"] == "in_progress"
        assert cp1["keto/MiniKeto.epub"]["last_unit_index"] == 1
        assert len(er.load_recipes(recipes_db)) == 2
        assert len(called_texts) == 2

        # Resume without --max-units: units 0 and 1 must be skipped!
        rc2 = er.run_pipeline(base_args)
        assert rc2 == 0
        cp2 = er.load_checkpoint(checkpoint)
        assert cp2["keto/MiniKeto.epub"]["status"] == "completed"
        assert cp2["keto/MiniKeto.epub"]["last_unit_index"] == 3
        assert len(called_texts) == 4  # only 2 more calls
        final_recipes = er.load_recipes(recipes_db)
        assert [r["id"] for r in final_recipes] == [
            "recette-keto-0",
            "recette-keto-1",
            "recette-keto-2",
            "recette-keto-3",
        ]
        # Original recipe 0 preserved (append-only)
        assert final_recipes[0]["ingredients"][0]["name"] == "Poulet"


def test_pipeline_dry_run_on_real_library(tmp_path: Path):
    recipes_db = tmp_path / "recipes.json"
    checkpoint = tmp_path / "cp.json"
    rc = er.run_pipeline([
        "--dry-run",
        "--source", "keto",
        "--limit-files", "2",
        "--recipes", str(recipes_db),
        "--checkpoint", str(checkpoint),
    ])
    assert rc == 0
    assert not recipes_db.exists()


def test_pipeline_does_not_advance_checkpoint_on_ollama_failure(tmp_path: Path):
    pdfs_root = tmp_path / "tmx_pdfs"
    epub = pdfs_root / "keto" / "FailKeto.epub"
    chapters = [
        (
            f"Plat {i}",
            f"Ingrédients (4 personnes) : 300 g de poulet, 50 g de beurre, 100 ml de crème fraîche entière. "
            f"Préparation : 10 min. Cuisson : 15 min / 100°C / vitesse 1. Étape détaillée {i}.",
        )
        for i in range(4)
    ]
    _make_test_epub(epub, chapters)

    recipes_db = tmp_path / "recipes.json"
    checkpoint = tmp_path / "cp.json"
    ocr_log = tmp_path / "needs_ocr.log"

    calls = {"n": 0}

    def flaky_extract(text, source_name, notebook_tag, model, base_url, **kwargs):
        calls["n"] += 1
        if calls["n"] == 1:
            return [
                er.normalize_recipe(
                    {
                        "title": "Plat 0",
                        "ingredients": [{"section": "Principal", "name": "Poulet", "qty": 300, "unit": "g"}],
                        "steps": [{"instruction": "Cuire", "timeSec": 900, "temp": "100°C", "speed": "1", "reverse": False}],
                    },
                    source=source_name,
                    notebook_tag=notebook_tag,
                )
            ]
        raise RuntimeError("Connection refused to Ollama")

    with patch("extract_recipes.select_ollama_model", return_value="qwen2.5:7b"), patch(
        "extract_recipes.call_ollama_extract", side_effect=flaky_extract
    ):
        rc = er.run_pipeline([
            "--root", str(pdfs_root),
            "--recipes", str(recipes_db),
            "--checkpoint", str(checkpoint),
            "--ocr-log", str(ocr_log),
        ])

    assert calls["n"] == 2
    assert rc != 0
    cp = er.load_checkpoint(checkpoint)
    assert cp["keto/FailKeto.epub"]["status"] == "in_progress"
    assert cp["keto/FailKeto.epub"]["last_unit_index"] == 0


def test_pipeline_processes_pdf_in_bounded_chunks(tmp_path: Path):
    pdfs_root = tmp_path / "tmx_pdfs"
    pdf_path = pdfs_root / "tmx" / "BigScanned.pdf"
    pdf_path.parent.mkdir(parents=True, exist_ok=True)
    pdf_path.write_bytes(b"%PDF-1.4\n")

    recipes_db = tmp_path / "recipes.json"
    checkpoint = tmp_path / "cp.json"
    ocr_log = tmp_path / "needs_ocr.log"

    observed_max_units: list[int | None] = []

    def fake_pdf_units(pdf_path, rel_path, ocr_bin, enable_ocr, ocr_log_path, start_index=0, max_units=None, **kwargs):
        observed_max_units.append(max_units)
        total = 20
        if start_index >= total:
            return []
        end = total if max_units is None else min(total, start_index + max_units)
        return [
            er.TextUnit(index=i, total=total, label=f"page {i + 1}", text="Page blanche", used_ocr=False)
            for i in range(start_index, end)
        ]

    with patch("extract_recipes.select_ollama_model", return_value="qwen2.5:7b"), patch(
        "extract_recipes.extract_pdf_units", side_effect=fake_pdf_units
    ):
        rc = er.run_pipeline([
            "--root", str(pdfs_root),
            "--recipes", str(recipes_db),
            "--checkpoint", str(checkpoint),
            "--ocr-log", str(ocr_log),
        ])

    assert rc == 0
    assert len(observed_max_units) >= 2, "Large PDF must be extracted in multiple bounded chunks, not all at once"
    assert all(m is not None and m <= 12 for m in observed_max_units)


def test_pipeline_does_not_pair_blank_photo_page_with_next_recipe_page(tmp_path: Path):
    pdfs_root = tmp_path / "tmx_pdfs"
    pdf_path = pdfs_root / "tmx" / "PhotoThenRecipe.pdf"
    pdf_path.parent.mkdir(parents=True, exist_ok=True)
    pdf_path.write_bytes(b"%PDF-1.4\n")

    recipes_db = tmp_path / "recipes.json"
    checkpoint = tmp_path / "cp.json"
    ocr_log = tmp_path / "needs_ocr.log"

    recipe_text = (
        "Velouté de courgettes au fromage frais\n"
        "Ingrédients (4 personnes) : 500 g de courgettes, 100 g de crème fraîche, 20 g de beurre.\n"
        "Préparation : 10 min. Cuisson : 15 min / 100°C / vitesse 2."
    )

    def fake_pdf_units(pdf_path, rel_path, ocr_bin, enable_ocr, ocr_log_path, start_index=0, max_units=None, **kwargs):
        all_units = [
            er.TextUnit(index=0, total=2, label="page 1", text="  12 ", used_ocr=False),
            er.TextUnit(index=1, total=2, label="page 2", text=recipe_text, used_ocr=False),
        ]
        return all_units[start_index : (None if max_units is None else start_index + max_units)]

    calls: list[str] = []

    def fake_ollama(text, source_name, notebook_tag, model, base_url, **kwargs):
        calls.append(text)
        return []

    with patch("extract_recipes.select_ollama_model", return_value="qwen2.5:7b"), patch(
        "extract_recipes.extract_pdf_units", side_effect=fake_pdf_units
    ), patch("extract_recipes.call_ollama_extract", side_effect=fake_ollama):
        rc = er.run_pipeline([
            "--root", str(pdfs_root),
            "--recipes", str(recipes_db),
            "--checkpoint", str(checkpoint),
            "--ocr-log", str(ocr_log),
        ])

    assert rc == 0
    assert len(calls) == 1, f"Expected 1 Ollama call (page 2 only), got {len(calls)}"


def test_pipeline_marks_resumed_unreadable_epub_as_error_not_completed(tmp_path: Path):
    pdfs_root = tmp_path / "tmx_pdfs"
    epub = pdfs_root / "keto" / "BrokenLater.epub"
    epub.parent.mkdir(parents=True, exist_ok=True)
    epub.write_bytes(b"CORRUPTED EPUB BYTES")

    recipes_db = tmp_path / "recipes.json"
    checkpoint = tmp_path / "cp.json"
    ocr_log = tmp_path / "needs_ocr.log"

    # Simulate previously in-progress checkpoint at unit 1
    er.save_checkpoint_atomic(checkpoint, {
        "keto/BrokenLater.epub": {
            "status": "in_progress",
            "total_units": 5,
            "last_unit_index": 1,
            "ocr_pages": [],
            "recipes_extracted": 1,
        }
    })

    with patch("extract_recipes.select_ollama_model", return_value="qwen2.5:7b"):
        rc = er.run_pipeline([
            "--root", str(pdfs_root),
            "--recipes", str(recipes_db),
            "--checkpoint", str(checkpoint),
            "--ocr-log", str(ocr_log),
        ])

    assert rc == 0
    cp = er.load_checkpoint(checkpoint)
    assert cp["keto/BrokenLater.epub"]["status"] == "error"


def test_parse_json_lenient_salvages_complete_recipes_from_truncated_json():
    truncated = (
        '{"recipes": ['
        '{"title": "Soupe A", "ingredients": [{"section": "Principal", "name": "Eau", "qty": 500, "unit": "g"}], '
        '"steps": [{"instruction": "Chauffer", "timeSec": 60, "temp": "100°C", "speed": "1", "reverse": false}]},'
        '{"title": "Soupe B tronquée", "ingredients": [{"section": "Principal", "name": "Caro'
    )
    salvaged = er._parse_json_lenient(truncated)
    assert isinstance(salvaged, dict)
    assert len(salvaged["recipes"]) == 1
    assert salvaged["recipes"][0]["title"] == "Soupe A"


def test_pipeline_skips_unparseable_unit_without_aborting_whole_run(tmp_path: Path):
    pdfs_root = tmp_path / "tmx_pdfs"
    epub = pdfs_root / "keto" / "TwoChaps.epub"
    chapters = [
        (
            f"Recette {i}",
            f"Ingrédients (4 personnes) : 300 g de poulet, 50 g de beurre, 100 ml de crème fraîche entière. "
            f"Préparation : 10 min. Cuisson : 15 min / 100°C / vitesse 1. Étape détaillée {i}.",
        )
        for i in range(2)
    ]
    _make_test_epub(epub, chapters)

    recipes_db = tmp_path / "recipes.json"
    checkpoint = tmp_path / "cp.json"
    ocr_log = tmp_path / "needs_ocr.log"

    calls = {"n": 0}

    def mixed_extract(text, source_name, notebook_tag, model, base_url, **kwargs):
        calls["n"] += 1
        if calls["n"] == 1:
            raise er.OllamaParseError("Truncated invalid JSON on chapter 0")
        return [
            er.normalize_recipe(
                {
                    "title": "Recette 1",
                    "ingredients": [{"section": "Principal", "name": "Poulet", "qty": 300, "unit": "g"}],
                    "steps": [{"instruction": "Cuire", "timeSec": 900, "temp": "100°C", "speed": "1", "reverse": False}],
                },
                source=source_name,
                notebook_tag=notebook_tag,
            )
        ]

    with patch("extract_recipes.select_ollama_model", return_value="llama3.1:8b"), patch(
        "extract_recipes.call_ollama_extract", side_effect=mixed_extract
    ):
        rc = er.run_pipeline([
            "--root", str(pdfs_root),
            "--recipes", str(recipes_db),
            "--checkpoint", str(checkpoint),
            "--ocr-log", str(ocr_log),
        ])

    assert rc == 0
    assert calls["n"] == 2
    saved = er.load_recipes(recipes_db)
    assert len(saved) == 1 and saved[0]["id"] == "recette-1"


def test_pipeline_triggers_extract_photos_only_when_book_completes(tmp_path: Path):
    pdfs_root = tmp_path / "tmx_pdfs"
    epub = pdfs_root / "keto" / "AutoPhotoBook.epub"
    chapters = [
        (
            f"Plat {i}",
            f"Ingrédients (4 personnes) : 300 g de poulet, 50 g de beurre, 100 ml de crème fraîche entière. "
            f"Préparation : 10 min. Cuisson : 15 min / 100°C / vitesse 1. Étape détaillée {i}.",
        )
        for i in range(2)
    ]
    _make_test_epub(epub, chapters)

    recipes_db = tmp_path / "recipes.json"
    checkpoint = tmp_path / "cp.json"
    ocr_log = tmp_path / "needs_ocr.log"

    def fake_extract(text, source_name, notebook_tag, model, base_url, **kwargs):
        return [
            er.normalize_recipe(
                {
                    "title": f"Recette {len(text)}",
                    "ingredients": [{"section": "Principal", "name": "Poulet", "qty": 300, "unit": "g"}],
                    "steps": [{"instruction": "Cuire", "timeSec": 900, "temp": "100°C", "speed": "1", "reverse": False}],
                },
                source=source_name,
                notebook_tag=notebook_tag,
            )
        ]

    # Run 1: stop mid-book (--max-units 1) -> must NOT trigger photo extraction yet
    with (
        patch("extract_recipes.select_ollama_model", return_value="llama3.1:8b"),
        patch("extract_recipes.call_ollama_extract", side_effect=fake_extract),
        patch("extract_recipes.run_photos_for_book") as mock_photos,
    ):
        rc1 = er.run_pipeline([
            "--root", str(pdfs_root),
            "--recipes", str(recipes_db),
            "--checkpoint", str(checkpoint),
            "--ocr-log", str(ocr_log),
            "--max-units", "1",
        ])
    assert rc1 == 0
    assert mock_photos.call_count == 0

    # Run 2: finish the book -> MUST trigger run_photos_for_book exactly once for this book
    with (
        patch("extract_recipes.select_ollama_model", return_value="llama3.1:8b"),
        patch("extract_recipes.call_ollama_extract", side_effect=fake_extract),
        patch("extract_recipes.run_photos_for_book") as mock_photos,
    ):
        rc2 = er.run_pipeline([
            "--root", str(pdfs_root),
            "--recipes", str(recipes_db),
            "--checkpoint", str(checkpoint),
            "--ocr-log", str(ocr_log),
        ])
    assert rc2 == 0
    assert mock_photos.call_count == 1
    called_sf = mock_photos.call_args.args[0]
    assert called_sf.rel_path == "keto/AutoPhotoBook.epub"

    # Run 3: --reprocess with --no-photos -> must NOT trigger photo extraction
    with (
        patch("extract_recipes.select_ollama_model", return_value="llama3.1:8b"),
        patch("extract_recipes.call_ollama_extract", side_effect=fake_extract),
        patch("extract_recipes.run_photos_for_book") as mock_photos,
    ):
        rc3 = er.run_pipeline([
            "--root", str(pdfs_root),
            "--recipes", str(recipes_db),
            "--checkpoint", str(checkpoint),
            "--ocr-log", str(ocr_log),
            "--reprocess",
            "--no-photos",
        ])
    assert rc3 == 0
    assert mock_photos.call_count == 0
