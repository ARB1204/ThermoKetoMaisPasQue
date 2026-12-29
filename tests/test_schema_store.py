import json
from pathlib import Path

import extract_recipes as er


def test_slugify_french_accents_and_ligatures():
    assert er.slugify("Crème brûlée à l'œuf & café!") == "creme-brulee-a-l-oeuf-cafe"
    assert er.slugify("  Gâteau Cœur d'Été — 100% Keto  ") == "gateau-coeur-d-ete-100-keto"
    assert er.slugify("Cæsar Salad") == "caesar-salad"


def test_parse_quantity_handles_fractions_commas_and_units():
    assert er.parse_quantity(100) == 100
    assert er.parse_quantity("1/2") == 0.5
    assert er.parse_quantity("1 1/2") == 1.5
    assert er.parse_quantity("12,5") == 12.5
    assert er.parse_quantity("150 g") == 150.0
    assert er.parse_quantity(None) == 0
    assert er.parse_quantity("une pincée") == 0
    assert er.parse_quantity(float("inf")) == 0
    assert er.parse_quantity(float("-inf")) == 0
    assert er.parse_quantity("-5") == 0
    assert er.parse_quantity("-12,5 g") == 0
    assert er.parse_quantity("-1/2") == 0


def test_normalize_recipe_enforces_exact_schema_and_coerces_malformed_llm_values():
    raw = {
        "title": "Velouté de courgettes au fromage frais",
        "category": "Potage cétogène",
        "tags": ["Rapide"],
        "isKeto": True,
        "isVaroma": True,
        "illustration": "bol-vert",
        "servings": "4 personnes",
        "prepTimeMin": "10 min",
        "cookTimeMin": 20,
        "difficulty": "très facile",
        "nutrition": {"calories": "240 kcal", "netCarbsG": "4,5", "fatG": 18, "proteinG": 9},
        "ingredients": [
            {"name": "Courgettes", "qty": "500 g", "unit": "g"},
            {"section": "Garniture", "name": "Crème fraîche", "qty": "1/2", "unit": "c. à soupe"},
            {"section": "Principal", "name": "Beurre", "qty": "12,5", "unit": "g"},
        ],
        "steps": [
            {"instruction": "Mettre les courgettes dans le bol et mixer.", "timeSec": "30", "temp": "", "speed": 5, "reverse": False},
            {"instruction": "Cuire à la vapeur Varoma.", "timeSec": 1200, "temp": "Varoma", "speed": "1", "reverse": "true"},
        ],
    }

    rec = er.normalize_recipe(raw, source="Les Soupes en 4 Saisons", notebook_tag="Notebook Keto")
    assert rec is not None
    assert er.validate_recipe(rec) == []
    assert set(rec.keys()) == {
        "id", "title", "category", "tags", "source", "isKeto", "isVaroma",
        "illustration", "servings", "prepTimeMin", "cookTimeMin", "restTimeMin",
        "difficulty", "nutrition", "ingredients", "steps",
    }
    assert rec["id"] == "veloute-de-courgettes-au-fromage-frais"
    assert rec["category"] == "Soupes & Potages"
    assert rec["illustration"] == "soupe"
    assert rec["difficulty"] == "Facile"
    assert rec["servings"] == 4
    assert rec["restTimeMin"] == 0
    assert rec["nutrition"] == {"calories": 240, "netCarbsG": 4.5, "fatG": 18, "proteinG": 9}
    assert rec["ingredients"][0]["section"] == "Principal"
    assert rec["ingredients"][1]["qty"] == 0.5
    assert rec["ingredients"][2]["qty"] == 12.5
    assert rec["steps"][1]["reverse"] is True
    assert "Cétogène" in rec["tags"]
    assert "Varoma" in rec["tags"]
    assert "Notebook Keto" in rec["tags"]


def test_normalize_recipe_rejects_missing_title_ingredients_or_steps():
    assert er.normalize_recipe({"title": "", "ingredients": [{"name": "Sel"}], "steps": [{"instruction": "Mélanger"}]}, "Src", "Notebook TMX") is None
    assert er.normalize_recipe({"title": "Test", "ingredients": [], "steps": [{"instruction": "Mélanger"}]}, "Src", "Notebook TMX") is None
    assert er.normalize_recipe({"title": "Test", "ingredients": [{"name": "Sel"}], "steps": []}, "Src", "Notebook TMX") is None


def test_append_recipes_atomic_is_append_only_and_deduplicates_by_id(tmp_path: Path):
    db = tmp_path / "thermoketo_recipes.json"
    r1 = er.normalize_recipe(
        {
            "title": "Saumon Varoma",
            "category": "Poissons & Varoma",
            "isKeto": True,
            "isVaroma": True,
            "illustration": "poisson",
            "ingredients": [{"name": "Saumon", "qty": 400, "unit": "g"}],
            "steps": [{"instruction": "Cuire au Varoma", "timeSec": 900, "temp": "Varoma", "speed": "1", "reverse": False}],
        },
        source="Livre A",
        notebook_tag="Notebook TMX",
    )
    r1_dup = dict(r1)
    r1_dup["source"] = "Livre B (ne doit pas écraser)"
    r2 = er.normalize_recipe(
        {
            "title": "Pain nuage keto",
            "category": "Pains & Pâtes",
            "isKeto": True,
            "isVaroma": False,
            "illustration": "pain",
            "ingredients": [{"name": "Oeufs", "qty": 3, "unit": "pièces"}],
            "steps": [{"instruction": "Monter les blancs", "timeSec": 180, "temp": "", "speed": "4", "reverse": False}],
        },
        source="Livre Keto",
        notebook_tag="Notebook Keto",
    )

    added1, skipped1 = er.append_recipes_atomic(db, [r1])
    assert (added1, skipped1) == (1, 0)

    added2, skipped2 = er.append_recipes_atomic(db, [r1_dup, r2])
    assert (added2, skipped2) == (1, 1)

    stored = er.load_recipes(db)
    assert len(stored) == 2
    assert stored[0]["source"] == "Livre A"
    assert stored[1]["id"] == "pain-nuage-keto"


def test_append_recipes_atomic_skips_canonical_plural_and_article_duplicates(tmp_path: Path):
    db = tmp_path / "thermoketo_recipes.json"
    r1 = er.normalize_recipe(
        {
            "title": "Amuse-bouche aux courgettes et saumon fumé",
            "ingredients": [{"name": "Courgettes", "qty": 200, "unit": "g"}],
            "steps": [{"instruction": "Cuire 5 min", "timeSec": 300, "temp": "100°C", "speed": "1", "reverse": False}],
        },
        source="1200 recettes",
        notebook_tag="Notebook TMX",
    )
    r2 = er.normalize_recipe(
        {
            "title": "Amuse-bouches aux courgettes et saumon fumé",
            "ingredients": [{"name": "Courgettes", "qty": 200, "unit": "g"}],
            "steps": [{"instruction": "Cuire 5 min", "timeSec": 300, "temp": "100°C", "speed": "1", "reverse": False}],
        },
        source="1200 recettes",
        notebook_tag="Notebook TMX",
    )
    assert er.append_recipes_atomic(db, [r1]) == (1, 0)
    assert er.append_recipes_atomic(db, [r2]) == (0, 1)
    assert len(er.load_recipes(db)) == 1


def test_checkpoint_roundtrip_and_corrupt_recovery(tmp_path: Path):
    cp = tmp_path / "extraction_checkpoint.json"
    data = {"keto/book.epub": {"status": "in_progress", "last_unit_index": 3, "total_units": 10}}
    er.save_checkpoint_atomic(cp, data)
    assert er.load_checkpoint(cp) == data

    cp.write_text("{corrupt json", encoding="utf-8")
    recovered = er.load_checkpoint(cp)
    assert recovered == {}
    assert list(tmp_path.glob("extraction_checkpoint.json.corrupt.*"))


def test_log_ocr_event_appends_structured_line(tmp_path: Path):
    log_file = tmp_path / "needs_ocr.log"
    er.log_ocr_event(log_file, "tmx/Livre.pdf", 12, "OCR_OK", "420 chars")
    content = log_file.read_text(encoding="utf-8")
    assert "tmx/Livre.pdf" in content
    assert "page=12" in content
    assert "OCR_OK" in content
    assert "420 chars" in content


def test_normalize_recipe_derives_id_from_french_title_not_drifting_llm_id():
    rec = er.normalize_recipe(
        {
            "id": "drifting-llm-slug-v2",
            "title": "Velouté de courgettes",
            "ingredients": [{"section": "Principal", "name": "Courgettes", "qty": 500, "unit": "g"}],
            "steps": [{"instruction": "Cuire 15 min", "timeSec": 900, "temp": "100°C", "speed": "2", "reverse": False}],
        },
        source="Livre",
        notebook_tag="Notebook TMX",
    )
    assert rec is not None
    assert rec["id"] == "veloute-de-courgettes"


def test_infer_illustration_never_keeps_poisson_for_meat_dishes():
    rec = er.normalize_recipe(
        {
            "title": "Ailes de poulet grillées",
            "category": "Plats Cétogènes",
            "illustration": "poisson",
            "ingredients": [{"section": "Principal", "name": "Ailes de poulet", "qty": 500, "unit": "g"}],
            "steps": [{"instruction": "Griller au four", "timeSec": 1200, "temp": "", "speed": "", "reverse": False}],
        },
        source="Livre Keto",
        notebook_tag="Notebook Keto",
    )
    assert rec is not None
    assert rec["illustration"] == "plat"


def test_normalize_recipe_converts_us_units_and_strips_bogus_tags():
    rec = er.normalize_recipe(
        {
            "title": "Poulet rôti aux herbes",
            "category": "Plats Cétogènes",
            "tags": ["Cétogène", "Varoma", "Desserts"],
            "isKeto": True,
            "isVaroma": False,
            "ingredients": [
                {"section": "Principal", "name": "Poulet", "qty": 1, "unit": "lb"},
                {"section": "Principal", "name": "Beurre", "qty": 2, "unit": "oz"},
                {"section": "Principal", "name": "Huile d'olive", "qty": 2, "unit": "tablespoons"},
                {"section": "Principal", "name": "Sel", "qty": 1, "unit": "teaspoon"},
                {"section": "Principal", "name": "Bouillon", "qty": 1, "unit": "cup"},
            ],
            "steps": [{"instruction": "Cuire au four 25 min.", "timeSec": 1500, "temp": "", "speed": "", "reverse": False}],
        },
        source="Keto Cookbook",
        notebook_tag="Notebook Keto",
    )
    assert rec is not None
    assert "Varoma" not in rec["tags"]
    assert "Desserts" not in rec["tags"]
    units_and_qty = [(i["qty"], i["unit"]) for i in rec["ingredients"]]
    assert units_and_qty[0] == (455, "g")
    assert units_and_qty[1] == (55, "g")
    assert units_and_qty[2] == (2, "c. à soupe")
    assert units_and_qty[3] == (1, "c. à café")
    assert units_and_qty[4] == (240, "ml")
