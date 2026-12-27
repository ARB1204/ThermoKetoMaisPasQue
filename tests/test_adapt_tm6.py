import io
import json
from pathlib import Path
from unittest.mock import MagicMock, patch

import adapt_thermomix as at
import extract_recipes as er


def _mock_http_response(payload: dict) -> MagicMock:
    raw = json.dumps(payload).encode("utf-8")
    cm = MagicMock()
    cm.__enter__.return_value = io.BytesIO(raw)
    cm.__exit__.return_value = False
    return cm


def test_needs_tm6_adaptation_targets_only_unadapted_non_tmx_recipes():
    keto_no_tmx = er.normalize_recipe(
        {
            "title": "Sauce hollandaise maison",
            "category": "Autres",
            "ingredients": [{"section": "Principal", "name": "Beurre", "qty": 100, "unit": "g"}],
            "steps": [{"instruction": "Fouetter au bain-marie 3 minutes.", "timeSec": 180, "temp": "", "speed": "", "reverse": False}],
        },
        source="50 Nuances de gras",
        notebook_tag="Notebook Keto",
    )
    keto_already_tmx = er.normalize_recipe(
        {
            "title": "Velouté keto",
            "category": "Soupes & Potages",
            "ingredients": [{"section": "Principal", "name": "Brocoli", "qty": 400, "unit": "g"}],
            "steps": [{"instruction": "Cuire dans le bol.", "timeSec": 900, "temp": "100°C", "speed": "1", "reverse": False}],
        },
        source="50 Nuances de gras",
        notebook_tag="Notebook Keto",
    )
    tmx_native = er.normalize_recipe(
        {
            "title": "Salade fraîche",
            "category": "Autres",
            "ingredients": [{"section": "Principal", "name": "Laitue", "qty": 200, "unit": "g"}],
            "steps": [{"instruction": "Servir frais.", "timeSec": 0, "temp": "", "speed": "", "reverse": False}],
        },
        source="1200 recettes pour thermomix",
        notebook_tag="Notebook TMX",
    )
    assert at.needs_tm6_adaptation(keto_no_tmx) is True
    assert at.needs_tm6_adaptation(keto_already_tmx) is False
    assert at.needs_tm6_adaptation(tmx_native) is False


def test_sanitize_tm6_step_enforces_max_temp_and_butterfly_whisk_limit():
    # Oven temperature (180°C) must NOT be placed on TM6 bowl dial
    oven_step = {"instruction": "Enfourner 25 min à 180°C.", "timeSec": 1500, "temp": "180°C", "speed": "1", "reverse": False}
    clean_oven = at.sanitize_tm6_step(oven_step)
    assert clean_oven["temp"] == ""
    assert clean_oven["speed"] == ""
    assert clean_oven["reverse"] is False

    # Butterfly whisk (fouet) must be clamped to speed <= 4
    whisk_step = {"instruction": "Insérer le fouet et monter les blancs.", "timeSec": 180, "temp": "37°C", "speed": "6", "reverse": False}
    clean_whisk = at.sanitize_tm6_step(whisk_step)
    assert clean_whisk["speed"] == "4"
    assert clean_whisk["temp"] == "37°C"

    # Valid TM6 120°C and Varoma remain intact
    saute_step = {"instruction": "Faire revenir les oignons.", "timeSec": 300, "temp": "120°C", "speed": "1", "reverse": True}
    assert at.sanitize_tm6_step(saute_step) == saute_step


def test_run_adapt_updates_steps_adds_tm6_tag_and_preserves_id(tmp_path: Path):
    db = tmp_path / "thermoketo_recipes.json"
    rec = er.normalize_recipe(
        {
            "title": "Sauce hollandaise cétogène",
            "category": "Autres",
            "isKeto": True,
            "isVaroma": False,
            "ingredients": [
                {"section": "Principal", "name": "Jaunes d'œufs", "qty": 2, "unit": "pièces"},
                {"section": "Principal", "name": "Beurre froid", "qty": 100, "unit": "g"},
            ],
            "steps": [{"instruction": "Fouetter au bain-marie 3 minutes.", "timeSec": 180, "temp": "", "speed": "", "reverse": False}],
        },
        source="50 Nuances de gras",
        notebook_tag="Notebook Keto",
    )
    er.append_recipes_atomic(db, [rec])

    ollama_reply = {
        "response": json.dumps({
            "steps": [
                {"instruction": "Insérer le fouet, mettre les jaunes d'œufs, l'eau et le beurre dans le bol et émulsionner.", "timeSec": 240, "temp": "70°C", "speed": "4", "reverse": False},
            ]
        })
    }

    with patch("adapt_thermomix.er.select_ollama_model", return_value="llama3.1:8b"), patch(
        "adapt_thermomix.urllib.request.urlopen", return_value=_mock_http_response(ollama_reply)
    ):
        rc = at.run_adapt(["--recipes", str(db)])

    assert rc == 0
    saved = er.load_recipes(db)
    assert len(saved) == 1
    assert saved[0]["id"] == rec["id"]
    assert saved[0]["steps"][0]["temp"] == "70°C"
    assert saved[0]["steps"][0]["speed"] == "4"
    assert "Adapté TM6" in saved[0]["tags"]
    assert er.validate_recipe(saved[0]) == []
