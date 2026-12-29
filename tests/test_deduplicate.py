import json
from pathlib import Path

import deduplicate_recipes as dr


def _rec(
    rid: str,
    title: str,
    source: str,
    ingredients: list[str],
    steps: list[str] | None = None,
    calories: int = 250,
    tags: list[str] | None = None,
) -> dict:
    return {
        "id": rid,
        "title": title,
        "category": "Plats Cétogènes",
        "tags": tags or ["Notebook TMX"],
        "source": source,
        "isKeto": True,
        "isVaroma": False,
        "illustration": "plat",
        "servings": 4,
        "prepTimeMin": 10,
        "cookTimeMin": 20,
        "restTimeMin": 0,
        "difficulty": "Facile",
        "nutrition": {"calories": calories, "netCarbsG": 4, "fatG": 18, "proteinG": 15},
        "ingredients": [{"section": "Principal", "name": n, "qty": 100, "unit": "g"} for n in ingredients],
        "steps": [
            {"instruction": s, "timeSec": 60, "temp": "100°C", "speed": "2", "reverse": False}
            for s in (steps or ["Cuire 10 min / 100°C / vitesse 2."])
        ],
    }


def test_canonical_recipe_title_key_normalizes_plurals_articles_accents_and_saint():
    assert dr.canonical_recipe_title_key("Amuse-bouche aux courgettes et saumon fumé") == dr.canonical_recipe_title_key(
        "Amuse-bouches aux courgettes et saumon fumé"
    )
    assert dr.canonical_recipe_title_key("Bôeuf-carottes") == dr.canonical_recipe_title_key("Bœuf aux carottes")
    assert dr.canonical_recipe_title_key("Tartes fines de St Jacques") == dr.canonical_recipe_title_key(
        "Tartes fines de Saint-Jacques"
    )
    assert dr.canonical_recipe_title_key("Le duo avocat saumon") == dr.canonical_recipe_title_key("Duo avocat saumon")


def test_deduplicate_recipes_merges_real_duplicates_keeps_richest_and_preserves_distinct_dishes():
    recipes = [
        # 1. Stub vs complete copy with same canonical title
        _rec("crepes-de-chou-fleur", "Crêpes de chou-fleur", "Keto Cookbook", ["Chou-fleur"], ["Mixer."], calories=0),
        _rec(
            "cauliflower-pancakes",
            "Crêpes de chou-fleur",
            "Keto Cookbook",
            ["Chou-fleur", "Œufs", "Fromage râpé", "Farine d'amande", "Beurre", "Sel"],
            ["Mixer le chou-fleur.", "Ajouter les œufs et le fromage.", "Cuire 4 min à la poêle."],
            calories=280,
        ),
        # 2. Plural vs singular same book
        _rec(
            "amuse-bouche-aux-courgettes",
            "Amuse-bouche aux courgettes",
            "1200 recettes",
            ["Courgettes", "Saumon fumé", "Fromage frais", "Aneth"],
            ["Couper les courgettes.", "Garnir de fromage et saumon."],
        ),
        _rec(
            "amuse-bouches-aux-courgettes",
            "Amuse-bouches aux courgettes",
            "1200 recettes",
            ["Courgettes", "Saumon fumé", "Fromage frais"],
            ["Garnir."],
        ),
        # 3. Typo in title + identical ingredients (same book)
        _rec(
            "quiche-sans-pete",
            "Quiche sans pête",
            "1200 recettes",
            ["Œufs", "Crème fraîche", "Lardons", "Gruyère râpé", "Farine"],
            ["Mixer."],
        ),
        _rec(
            "quiche-sans-pate",
            "Quiche sans pâte",
            "1200 recettes",
            ["Œufs", "Crème fraîche", "Lardons", "Gruyère râpé", "Farine"],
            ["Mixer 20 sec / vitesse 5.", "Enfourner 35 min à 180°C."],
        ),
        # 4. Subset title + same ingredients (same book)
        _rec(
            "noix-de-saint-jacques-aux-poireaux",
            "Noix de Saint Jacques aux poireaux",
            "1200 recettes",
            ["Noix de Saint-Jacques", "Poireaux", "Beurre", "Crème fraîche", "Vin blanc"],
            ["Émincer les poireaux.", "Cuire au Varoma 15 min."],
        ),
        _rec(
            "st-jacques-aux-poireaux",
            "St Jacques aux poireaux",
            "1200 recettes",
            ["Noix de Saint-Jacques", "Poireaux", "Beurre", "Crème fraîche"],
            ["Cuire 15 min."],
        ),
        # 5. FALSE POSITIVES that MUST stay separate!
        _rec("tarte-au-chocolat", "Tarte au chocolat", "50 Nuances", ["Chocolat noir", "Crème fraîche", "Beurre", "Œufs"]),
        _rec("gateau-au-chocolat", "Gâteau au chocolat", "50 Nuances", ["Chocolat noir", "Crème fraîche", "Beurre", "Œufs"]),
        _rec("sauce-alfredo", "Sauce Alfredo", "Keto Cookbook", ["Beurre", "Crème fraîche", "Sel", "Poivre"]),
        _rec("sauce-bearnaise", "Sauce Béarnaise", "Keto Cookbook", ["Beurre", "Crème fraîche", "Sel", "Poivre"]),
        _rec("pudding-au-chia", "Pudding au Chia", "Keto Cookbook", ["Graines de chia", "Lait d'amande", "Vanille", "Érythritol"]),
        _rec("pudding-aux-framboises", "Pudding aux Framboises", "Keto Cookbook", ["Graines de chia", "Lait d'amande", "Framboises", "Érythritol"]),
    ]

    kept, merged_log = dr.deduplicate_recipes(recipes)
    kept_ids = {r["id"] for r in kept}

    assert len(merged_log) == 4
    assert len(kept) == 10
    # Richest copies kept
    assert "cauliflower-pancakes" in kept_ids and "crepes-de-chou-fleur" not in kept_ids
    assert "amuse-bouche-aux-courgettes" in kept_ids and "amuse-bouches-aux-courgettes" not in kept_ids
    assert "quiche-sans-pate" in kept_ids and "quiche-sans-pete" not in kept_ids
    assert "noix-de-saint-jacques-aux-poireaux" in kept_ids and "st-jacques-aux-poireaux" not in kept_ids
    # Distinct dishes preserved
    assert {"tarte-au-chocolat", "gateau-au-chocolat", "sauce-alfredo", "sauce-bearnaise", "pudding-au-chia", "pudding-aux-framboises"}.issubset(kept_ids)


def test_run_deduplicate_rewrites_json_atomically_and_migrates_photo_manifest(tmp_path: Path):
    recipes_path = tmp_path / "thermoketo_recipes.json"
    photos_dir = tmp_path / "photos"
    photos_dir.mkdir()
    loser_photo = photos_dir / "frites-de-courgette.webp"
    loser_photo.write_bytes(b"WEBP-DATA")
    manifest_path = photos_dir / "manifest.json"
    manifest_path.write_text(
        json.dumps({"frites-de-courgette": {"file": "frites-de-courgette.webp", "kind": "full", "w": 500, "h": 340}}),
        encoding="utf-8",
    )

    recipes = [
        _rec(
            "frites-de-courgettes",
            "Frites de Courgettes",
            "Keto Cookbook",
            ["Courgettes", "Parmesan", "Œufs", "Huile d'olive", "Ail", "Paprika"],
            ["Couper en bâtonnets.", "Enrober d'œuf et parmesan.", "Cuire 20 min à 200°C."],
        ),
        _rec(
            "frites-de-courgette",
            "Frites de courgette",
            "Keto Cookbook",
            ["Courgettes", "Parmesan", "Œufs"],
            ["Cuire au four."],
        ),
    ]
    recipes_path.write_text(json.dumps(recipes, ensure_ascii=False), encoding="utf-8")

    rc = dr.run_deduplicate(["--recipes", str(recipes_path), "--photos-dir", str(photos_dir)])
    assert rc == 0

    cleaned = json.loads(recipes_path.read_text(encoding="utf-8"))
    assert len(cleaned) == 1
    assert cleaned[0]["id"] == "frites-de-courgettes"

    # Photo from the removed duplicate must be preserved on the surviving recipe ID
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    assert "frites-de-courgettes" in manifest
    assert "frites-de-courgette" not in manifest
    assert (photos_dir / manifest["frites-de-courgettes"]["file"]).is_file()
