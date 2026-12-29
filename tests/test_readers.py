import json
from pathlib import Path
from unittest.mock import MagicMock, patch

import extract_recipes as er

ROOT = Path(__file__).resolve().parent.parent
TMX_PDFS = ROOT / "tmx_pdfs"


def test_discover_source_files_finds_pdfs_uppercase_pdf_and_both_epub_kinds():
    all_files = er.discover_source_files(TMX_PDFS, source_filter="all")
    assert len(all_files) >= 140
    rel_paths = [f.rel_path for f in all_files]
    assert any(p.endswith("Thermomix et vous 25.PDF") for p in rel_paths)
    assert any(f.kind == "epub_file" for f in all_files)
    assert any("Challenge" in p and p.endswith(".epub") for p in rel_paths)
    assert not any(p.lower().endswith((".xlsx", ".rtf", ".ds_store", ".nfo")) for p in rel_paths)

    keto_files = er.discover_source_files(TMX_PDFS, source_filter="keto")
    assert len(keto_files) == 10
    assert all(f.notebook_tag == "Notebook Keto" for f in keto_files)

    tmx_files = er.discover_source_files(TMX_PDFS, source_filter="tmx")
    assert len(tmx_files) >= 130
    assert all(f.notebook_tag == "Notebook TMX" for f in tmx_files)


def test_extract_epub_units_zip_nested_and_unpacked_dir(tmp_path: Path):
    keto_files = er.discover_source_files(TMX_PDFS, source_filter="keto")
    zip_epub = next(f for f in keto_files if f.kind == "epub_file" and "50 Nuances" in f.source_name)
    nested_epub = next(f for f in keto_files if "Challenge" in f.rel_path)

    zip_units = er.extract_epub_units(zip_epub.abs_path, max_chars=3800)
    assert len(zip_units) >= 5
    assert all(len(u.text) <= 4500 for u in zip_units)
    assert any("gras" in u.text.lower() or "recette" in u.text.lower() or "beurre" in u.text.lower() for u in zip_units)

    nested_units = er.extract_epub_units(nested_epub.abs_path, max_chars=3800)
    assert len(nested_units) >= 5
    assert any(len(u.text.strip()) > 100 for u in nested_units)

    # Also verify genuine unpacked Apple Books .epub directory bundle
    unpacked = tmp_path / "keto" / "AppleBooks.epub"
    (unpacked / "META-INF").mkdir(parents=True)
    (unpacked / "META-INF" / "container.xml").write_text(
        '<?xml version="1.0"?><container><rootfiles><rootfile full-path="content.opf"/></rootfiles></container>',
        encoding="utf-8",
    )
    (unpacked / "content.opf").write_text(
        '<package><manifest><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest>'
        '<spine><itemref idref="c1"/></spine></package>',
        encoding="utf-8",
    )
    (unpacked / "ch1.xhtml").write_text(
        "<html><body><h1>Omelette Keto</h1><p>Ingrédients : 3 oeufs, 20 g de beurre, sel et poivre.</p></body></html>",
        encoding="utf-8",
    )
    discovered = er.discover_source_files(tmp_path, source_filter="keto")
    assert len(discovered) == 1 and discovered[0].kind == "epub_dir"
    unpacked_units = er.extract_epub_units(discovered[0].abs_path)
    assert len(unpacked_units) == 1
    assert "Omelette Keto" in unpacked_units[0].text


def test_needs_ocr_heuristic():
    assert er.needs_ocr_heuristic("") is True
    assert er.needs_ocr_heuristic("   \n 12  \n ") is True
    assert er.needs_ocr_heuristic("\x00\x01\x02\x03\x04\x05" * 20) is True
    normal = "Velouté de courgettes au fromage frais. Ingrédients : 500 g de courgettes, 100 g de crème fraîche, 1 gousse d'ail. Mettre dans le bol et mixer 10 sec / vitesse 5."
    assert er.needs_ocr_heuristic(normal) is False


def test_extract_pdf_units_triggers_ocr_and_logs_needs_ocr(tmp_path: Path):
    fake_pdf = tmp_path / "scanned.pdf"
    fake_pdf.write_bytes(b"%PDF-1.4\n")
    ocr_log = tmp_path / "needs_ocr.log"
    fake_ocr_bin = tmp_path / "ocr_pdf"
    fake_ocr_bin.write_text("#!/bin/sh\n", encoding="utf-8")

    mock_page = MagicMock()
    mock_page.extract_text.return_value = "  12 "
    mock_reader = MagicMock()
    mock_reader.pages = [mock_page]

    ocr_stdout = json.dumps({
        "pages": {"1": "Velouté de courgettes\nIngrédients : 500 g de courgettes, 200 g d'eau.\nCuire 15 min / 100°C / vitesse 2."},
        "errors": {},
    })
    mock_proc = MagicMock(returncode=0, stdout=ocr_stdout, stderr="")

    with patch("extract_recipes.PdfReader", return_value=mock_reader), patch("extract_recipes.subprocess.run", return_value=mock_proc):
        units = er.extract_pdf_units(
            fake_pdf,
            rel_path="tmx/scanned.pdf",
            ocr_bin=fake_ocr_bin,
            enable_ocr=True,
            ocr_log_path=ocr_log,
        )
    assert len(units) == 1
    assert units[0].used_ocr is True
    assert "Velouté de courgettes" in units[0].text
    log_text = ocr_log.read_text(encoding="utf-8")
    assert "tmx/scanned.pdf" in log_text and "OCR_OK" in log_text

    # Verify --no-ocr logs SKIPPED_NO_OCR
    ocr_log2 = tmp_path / "needs_ocr_disabled.log"
    with patch("extract_recipes.PdfReader", return_value=mock_reader):
        units2 = er.extract_pdf_units(
            fake_pdf,
            rel_path="tmx/scanned.pdf",
            ocr_bin=fake_ocr_bin,
            enable_ocr=False,
            ocr_log_path=ocr_log2,
        )
    assert len(units2) == 1
    assert units2[0].used_ocr is False
    assert "SKIPPED_NO_OCR" in ocr_log2.read_text(encoding="utf-8")


def test_extract_pdf_units_handles_corrupted_pdf_gracefully(tmp_path: Path):
    bad_pdf = tmp_path / "corrupt.pdf"
    bad_pdf.write_bytes(b"NOT A REAL PDF AT ALL")
    ocr_log = tmp_path / "needs_ocr.log"

    units = er.extract_pdf_units(
        bad_pdf,
        rel_path="tmx/corrupt.pdf",
        ocr_bin=None,
        enable_ocr=True,
        ocr_log_path=ocr_log,
    )
    assert units == []
    assert "PDF_ERROR" in ocr_log.read_text(encoding="utf-8")


def test_is_likely_recipe_text():
    assert er.is_likely_recipe_text("") is False
    assert er.is_likely_recipe_text("Table des matières\nSoupes .... 12\nPoissons .... 34\nDesserts .... 56") is False
    recipe_text = (
        "Velouté de brocolis au cheddar\n"
        "Ingrédients (4 personnes) :\n"
        "- 500 g de brocolis\n"
        "- 150 g de cheddar râpé\n"
        "- 400 g de bouillon de légumes\n"
        "Préparation : 10 min | Cuisson : 15 min\n"
        "1. Mettre les brocolis et le bouillon dans le bol, cuire 15 min / 100°C / vitesse 1.\n"
        "2. Ajouter le cheddar et mixer 30 sec / vitesse 8.\n"
    )
    assert er.is_likely_recipe_text(recipe_text) is True


def test_extract_epub_units_handles_corrupt_epub_and_percent_encoded_href(tmp_path: Path):
    import zipfile

    bad_epub = tmp_path / "corrupt.epub"
    bad_epub.write_bytes(b"NOT A ZIP ARCHIVE")
    assert er.extract_epub_units(bad_epub) == []

    encoded_epub = tmp_path / "encoded.epub"
    with zipfile.ZipFile(encoded_epub, "w") as zf:
        zf.writestr(
            "META-INF/container.xml",
            '<?xml version="1.0"?><container><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>',
        )
        zf.writestr(
            "OEBPS/content.opf",
            '<package><manifest><item id="c1" href="chapitre%201%20%C3%A9t%C3%A9.xhtml#top" media-type="application/xhtml+xml"/></manifest>'
            '<spine><itemref idref="c1"/></spine></package>',
        )
        zf.writestr(
            "OEBPS/chapitre 1 été.xhtml",
            "<html><body><h1>Soupe d'été</h1><p>Ingrédients : 500 g de tomates, sel.</p></body></html>",
        )
    units = er.extract_epub_units(encoded_epub)
    assert len(units) == 1
    assert "Soupe d'été" in units[0].text


def test_discover_source_files_prioritizes_keto_then_french_tmx_before_spanish_and_indexes():
    files = er.discover_source_files(TMX_PDFS, source_filter="all")
    rels = [f.rel_path for f in files]

    idx_last_keto = max(i for i, f in enumerate(files) if f.notebook_tag == "Notebook Keto")
    idx_first_tmx = min(i for i, f in enumerate(files) if f.notebook_tag == "Notebook TMX")
    assert idx_last_keto < idx_first_tmx

    idx_fr_book = next(i for i, p in enumerate(rels) if "Les Soupes en 4 Saisons.pdf" in p)
    idx_fr_mag = next(i for i, p in enumerate(rels) if "Thermomix et vous 01.pdf" in p)
    idx_es_book = next(i for i, p in enumerate(rels) if "1062 Recetas" in p)
    idx_index = next(i for i, p in enumerate(rels) if "INDEX LIVRES TM31" in p)

    assert idx_last_keto < idx_fr_book < idx_fr_mag < idx_es_book < idx_index


def test_deduplicate_source_files_removes_tmx_editions_and_keeps_best_copy():
    raw_files = er.discover_source_files(TMX_PDFS, source_filter="all")
    kept, skipped = er.deduplicate_source_files(raw_files)

    assert len(skipped) >= 28
    assert len(kept) + len(skipped) == len(raw_files)

    # All 10 Keto books must be preserved (no false positives)
    keto_kept = [f for f in kept if f.notebook_tag == "Notebook Keto"]
    assert len(keto_kept) == 10

    kept_rels = [f.rel_path for f in kept]
    # La France Gourmande: must keep the native text-layer 2005 copy (11 MB), not the 56 MB scan
    assert "tmx/Thermomix - 2005 - TM 31 - La France Gourmande.pdf" in kept_rels
    assert "tmx/La France gourmande .pdf" not in kept_rels

    # Aux gouts du monde: must keep the 82 MB copy, not the 543 MB duplicate
    assert "tmx/Thermomix - 2010 - TM 31 - Aux goûts du monde.pdf" in kept_rels
    assert "tmx/Aux gouts du monde.pdf" not in kept_rels

    # A table avec Thermomix: must skip the encrypted DependencyError copy
    assert "tmx/A table avec Thermomix.pdf" not in kept_rels
    assert "tmx/Thermomix - 2008 - TM 31 - A table avec Thermomix.pdf" in kept_rels

    # Compilation n°1 à 40 skipped when individual issues are present
    assert not any("n°1 à 40" in p for p in kept_rels)

    # 1200 recettes and Les Sauces deduplicated to 1 each
    assert sum(1 for p in kept_rels if "1200 recettes" in p.lower()) == 1
    assert sum(1 for p in kept_rels if "les sauces" in p.lower()) == 1


def test_should_pair_next_pdf_page_skips_pairing_for_self_contained_recipes():
    flammekueche = (
        "2.27 Flammekueche\n"
        "Ingrédients\n"
        "500 g pâte à pain\n"
        "200 g crème fraîche\n"
        "400 g fromage blanc\n"
        "200 g lardons fumés\n"
        "Préparation\n"
        "Préchauffer le four à 240°C. Faire dorer les lardons, étaler la pâte et enfourner 5 min."
    )
    flan_roquefort = (
        "2.28 Flan minute au roquefort\n"
        "Ingrédients\n"
        "150 g de farine\n"
        "3 œufs\n"
        "500 ml de lait\n"
        "Préparation\n"
        "Dans le bol, verser les ingrédients et mixer 1 min 30 / vitesse 5. Cuire 35 min au four à 210°C."
    )
    chapter_intro = (
        "Auvergne\n"
        "Célèbre pour ses monts et ses volcans sereins, l'Auvergne l'est aussi pour ses fromages "
        "car cette région est considérée comme le plus grand plateau de fromages de France."
    )

    assert er.should_pair_next_pdf_page(flammekueche, flan_roquefort) is False
    assert er.should_pair_next_pdf_page(flammekueche, chapter_intro) is False
    assert er.should_pair_next_pdf_page(flammekueche, "   12  ") is False


def test_should_pair_next_pdf_page_pairs_split_and_continuation_pages():
    couscous_page_1 = (
        "5.6 Couscous de viande aux légumes\n"
        "Ingrédients\n"
        "500 g d'agneau coupé en morceaux\n"
        "3 carottes en tronçons\n"
        "1 courgette en tronçons\n"
        "100 g de raisins secs\n"
        "Préparation\n"
        "Mettre l'oignon et les épices dans le bol et mixer 5 sec / vitesse 5. "
        + ("Bien remuer et laisser mijoter doucement avec l'huile d'olive et les aromates. " * 15)
    )
    couscous_page_2 = (
        "Rajouter les courgettes au bout de 10 min de cuisson.\n"
        "Au bout de 15 min, mettre la semoule dans le Varoma et cuire 15 min / Varoma / vitesse 1.\n"
        "Servir bien chaud."
    )
    short_tail = (
        "Tous droits réservés – Recettes Thermomix 161/1244\n"
        "Goûtez et si la cuisson n'est pas suffisante, remettre 5 à 10 min à 100°C."
    )
    ingredients_only = (
        "Velouté de brocolis\n"
        "Ingrédients (4 personnes)\n"
        "500 g de brocolis\n"
        "400 g de bouillon\n"
        "100 g de crème fraîche\n"
        "Sel et poivre"
    )
    prep_only = (
        "Préparation\n"
        "1. Mettre les brocolis et le bouillon dans le bol.\n"
        "2. Cuire 15 min / 100°C / vitesse 1.\n"
        "3. Ajouter la crème et mixer 30 sec / vitesse 8."
    )

    assert len(couscous_page_1) > 1200
    assert er.should_pair_next_pdf_page(couscous_page_1, couscous_page_2) is True
    assert er.should_pair_next_pdf_page(couscous_page_1, short_tail) is True
    assert er.should_pair_next_pdf_page(ingredients_only, prep_only) is True
    assert er.should_pair_next_pdf_page(couscous_page_1, couscous_page_2, max_combined_chars=500) is False


def test_run_pipeline_does_not_pair_complete_consecutive_pdf_pages_and_skips_merged_continuation(tmp_path: Path):
    root = tmp_path / "tmx_pdfs"
    (root / "tmx").mkdir(parents=True)
    fake_pdf = root / "tmx" / "Livre Test.pdf"
    fake_pdf.write_bytes(b"%PDF-1.4\n")

    units = [
        er.TextUnit(
            index=0, total=4, label="page 1",
            text=(
                "Recette A\nIngrédients\n200 g crème\n100 g fromage\n2 œufs\n"
                "Préparation\nMettre dans le bol et mixer 20 sec / vitesse 5. Cuire 10 min / 100°C."
            ),
        ),
        er.TextUnit(
            index=1, total=4, label="page 2",
            text=(
                "Recette B\nIngrédients\n500 g courgettes\n300 g bouillon\n50 g beurre\n"
                "Préparation\nMettre dans le bol et cuire 15 min / 100°C / vitesse 1. Mixer 30 sec / vitesse 8."
            ),
        ),
        er.TextUnit(
            index=2, total=4, label="page 3",
            text=(
                "Recette C\nIngrédients\n600 g poulet\n200 g champignons\n150 ml crème\n"
                "Préparation\nFaire revenir le poulet 5 min / 120°C / sens inverse / vitesse cuillère."
            ),
        ),
        er.TextUnit(
            index=3, total=4, label="page 4",
            text=(
                "Ajouter ensuite les champignons et la crème dans le bol.\n"
                "Cuire 15 min / 100°C / sens inverse / vitesse 1 et servir bien chaud."
            ),
        ),
    ]

    sent_excerpts: list[str] = []

    def fake_extract(text, source_name, notebook_tag, model, base_url, timeout_sec):
        sent_excerpts.append(text)
        title = f"Recette {len(sent_excerpts)}"
        return [
            er.normalize_recipe(
                {
                    "title": title,
                    "ingredients": [{"section": "Principal", "name": "Beurre", "qty": 50, "unit": "g"}],
                    "steps": [{"instruction": "Cuire 10 min / 100°C / vitesse 1.", "timeSec": 600, "temp": "100°C", "speed": "1", "reverse": False}],
                },
                source=source_name,
                notebook_tag=notebook_tag,
            )
        ]

    with (
        patch("extract_recipes.select_ollama_model", return_value="llama3.1:8b"),
        patch("extract_recipes.extract_pdf_units", return_value=units),
        patch("extract_recipes.call_ollama_extract", side_effect=fake_extract),
    ):
        rc = er.run_pipeline([
            "--root", str(root),
            "--recipes", str(tmp_path / "recipes.json"),
            "--checkpoint", str(tmp_path / "ckpt.json"),
            "--ocr-log", str(tmp_path / "ocr.log"),
            "--no-ocr",
            "--include-duplicates",
        ])

    assert rc == 0
    # Exactly 3 Ollama calls: Page 1 alone, Page 2 alone, Page 3+4 merged (Page 4 not sent standalone)
    assert len(sent_excerpts) == 3
    assert "Recette A" in sent_excerpts[0] and "Recette B" not in sent_excerpts[0]
    assert "Recette B" in sent_excerpts[1] and "Recette C" not in sent_excerpts[1]
    assert "Recette C" in sent_excerpts[2] and "Ajouter ensuite les champignons" in sent_excerpts[2]
