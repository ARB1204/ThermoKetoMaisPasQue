import io
import json
from pathlib import Path
from unittest.mock import MagicMock, patch

import extract_recipes as er
import translate_recipes as tr


def _mock_http_response(payload: dict) -> MagicMock:
    raw = json.dumps(payload).encode("utf-8")
    cm = MagicMock()
    cm.__enter__.return_value = io.BytesIO(raw)
    cm.__exit__.return_value = False
    return cm


def test_needs_french_translation_detects_english_and_skips_clean_french():
    french_rec = er.normalize_recipe(
        {
            "title": "Velouté de courgettes au fromage frais",
            "category": "Soupes & Potages",
            "ingredients": [{"section": "Principal", "name": "Courgettes", "qty": 500, "unit": "g"}],
            "steps": [{"instruction": "Mettre dans le bol et cuire 15 minutes à 100°C.", "timeSec": 900, "temp": "100°C", "speed": "2", "reverse": False}],
        },
        source="Livre FR",
        notebook_tag="Notebook TMX",
    )
    english_rec = er.normalize_recipe(
        {
            "title": "Cheesy Egg and Sausage Breakfast Casserole",
            "category": "Plats Cétogènes",
            "ingredients": [{"section": "Principal", "name": "Spinach and garlic", "qty": 200, "unit": "g"}],
            "steps": [{"instruction": "Bake in the oven until golden brown.", "timeSec": 1200, "temp": "", "speed": "", "reverse": False}],
        },
        source="Keto Cookbook",
        notebook_tag="Notebook Keto",
    )
    assert tr.needs_french_translation(french_rec) is False
    assert tr.needs_french_translation(english_rec) is True


def test_translate_database_translates_only_english_recipes_and_preserves_id(tmp_path: Path):
    db = tmp_path / "thermoketo_recipes.json"
    en_rec = er.normalize_recipe(
        {
            "title": "Cabbage Hash Brown",
            "category": "Plats Cétogènes",
            "isKeto": True,
            "isVaroma": False,
            "ingredients": [{"section": "Principal", "name": "Green cabbage", "qty": 300, "unit": "g"}],
            "steps": [{"instruction": "Cook in butter until golden brown.", "timeSec": 600, "temp": "", "speed": "", "reverse": False}],
        },
        source="Keto Cookbook for Dummies",
        notebook_tag="Notebook Keto",
    )
    fr_rec = er.normalize_recipe(
        {
            "title": "Velouté de tomate rapide",
            "category": "Soupes & Potages",
            "isKeto": False,
            "isVaroma": False,
            "ingredients": [{"section": "Principal", "name": "Tomates mûres", "qty": 800, "unit": "g"}],
            "steps": [{"instruction": "Cuire 10 minutes à 100°C.", "timeSec": 600, "temp": "100°C", "speed": "2", "reverse": False}],
        },
        source="1200 recettes pour thermomix",
        notebook_tag="Notebook TMX",
    )
    er.append_recipes_atomic(db, [en_rec, fr_rec])

    ollama_reply = {
        "response": json.dumps({
            "title": "Galettes dorées au chou vert",
            "ingredients": [{"section": "Principal", "name": "Chou vert émincé", "qty": 300, "unit": "g"}],
            "steps": [{"instruction": "Faire revenir dans le beurre jusqu'à ce que ce soit bien doré.", "timeSec": 600, "temp": "", "speed": "", "reverse": False}],
        })
    }

    with patch("translate_recipes.er.select_ollama_model", return_value="llama3.1:8b"), patch(
        "translate_recipes.urllib.request.urlopen", return_value=_mock_http_response(ollama_reply)
    ) as mock_open:
        rc = tr.run_translate(["--recipes", str(db)])

    assert rc == 0
    assert mock_open.call_count == 1  # only the English recipe sent to Ollama
    updated = er.load_recipes(db)
    assert len(updated) == 2
    assert updated[0]["id"] == en_rec["id"]  # preserved id
    assert updated[0]["title"] == "Galettes dorées au chou vert"
    assert updated[0]["ingredients"][0]["name"] == "Chou vert émincé"
    assert er.validate_recipe(updated[0]) == []
    assert updated[1]["title"] == "Velouté de tomate rapide"
