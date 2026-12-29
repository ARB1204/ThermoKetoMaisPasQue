import io
import json
from pathlib import Path

import extract_recipes as er
import serve_thermoketo as st


def _sample_recipes() -> list[dict]:
    return [
        er.normalize_recipe(
            {
                "title": "Velouté de courgettes",
                "category": "Soupes & Potages",
                "isKeto": True,
                "isVaroma": False,
                "illustration": "soupe",
                "servings": 4,
                "prepTimeMin": 10,
                "cookTimeMin": 15,
                "restTimeMin": 0,
                "difficulty": "Facile",
                "nutrition": {"calories": 180, "netCarbsG": 4, "fatG": 14, "proteinG": 5},
                "ingredients": [{"section": "Principal", "name": "Courgettes", "qty": 500, "unit": "g"}],
                "steps": [{"instruction": "Cuire 15 min / 100°C / vitesse 1.", "timeSec": 900, "temp": "100°C", "speed": "1", "reverse": False}],
            },
            source="Livre Test",
            notebook_tag="Notebook TMX",
        ),
        er.normalize_recipe(
            {
                "title": "Saumon au Varoma",
                "category": "Poissons & Varoma",
                "isKeto": True,
                "isVaroma": True,
                "illustration": "poisson",
                "servings": 2,
                "prepTimeMin": 5,
                "cookTimeMin": 20,
                "restTimeMin": 0,
                "difficulty": "Facile",
                "nutrition": {"calories": 340, "netCarbsG": 2, "fatG": 22, "proteinG": 32},
                "ingredients": [{"section": "Principal", "name": "Saumon", "qty": 400, "unit": "g"}],
                "steps": [{"instruction": "Cuire au Varoma 20 min.", "timeSec": 1200, "temp": "Varoma", "speed": "1", "reverse": False}],
            },
            source="Livre Test",
            notebook_tag="Notebook TMX",
        ),
    ]


def _setup_fixture(tmp_path: Path):
    recipes_path = tmp_path / "thermoketo_recipes.json"
    recipes_path.write_text(json.dumps(_sample_recipes(), ensure_ascii=False, indent=2), encoding="utf-8")
    photos_dir = tmp_path / "photos"
    photos_dir.mkdir()
    (photos_dir / "saumon-au-varoma.webp").write_bytes(b"WEBP")
    (photos_dir / "manifest.json").write_text(
        json.dumps({"saumon-au-varoma": {"file": "saumon-au-varoma.webp", "kind": "full", "w": 500, "h": 340}}),
        encoding="utf-8",
    )
    return recipes_path, photos_dir


def _invoke_handler(recipes_path: Path, photos_dir: Path, method: str, path: str, body: dict | None = None):
    raw_body = json.dumps(body, ensure_ascii=False).encode("utf-8") if body is not None else b""
    handler = st.ThermoKetoHandler.__new__(st.ThermoKetoHandler)
    handler.recipes_path = recipes_path
    handler.photos_dir = photos_dir
    handler.path = path
    handler.headers = {"Content-Length": str(len(raw_body))}
    handler.rfile = io.BytesIO(raw_body)
    handler.wfile = io.BytesIO()
    captured: dict = {}

    def fake_send_json(status, payload):
        captured["status"] = status
        captured["payload"] = payload

    handler._send_json = fake_send_json
    getattr(handler, f"do_{method}")()
    return captured["status"], captured["payload"]


def test_put_recipe_updates_json_preserving_id_and_schema(tmp_path: Path):
    recipes_path, photos_dir = _setup_fixture(tmp_path)
    updated_payload = {
        "title": "Velouté de courgettes au parmesan",
        "category": "Soupes & Potages",
        "source": "Livre Test",
        "isKeto": True,
        "isVaroma": False,
        "servings": 6,
        "prepTimeMin": 12,
        "cookTimeMin": 18,
        "restTimeMin": 0,
        "difficulty": "Moyen",
        "nutrition": {"calories": 220, "netCarbsG": 4.5, "fatG": 17, "proteinG": 9},
        "ingredients": [
            {"section": "Principal", "name": "Courgettes", "qty": 600, "unit": "g"},
            {"section": "Principal", "name": "Parmesan râpé", "qty": 50, "unit": "g"},
        ],
        "steps": [
            {"instruction": "Cuire 18 min / 100°C / vitesse 1.", "timeSec": 1080, "temp": "100°C", "speed": "1", "reverse": False},
            {"instruction": "Ajouter le parmesan et mixer 30 sec / vitesse 8.", "timeSec": 30, "temp": "", "speed": "8", "reverse": False},
        ],
    }

    status, body = _invoke_handler(recipes_path, photos_dir, "PUT", "/api/recipes/veloute-de-courgettes", updated_payload)
    assert status == 200
    assert body["ok"] is True
    saved_rec = body["recipe"]
    assert saved_rec["id"] == "veloute-de-courgettes"
    assert saved_rec["title"] == "Velouté de courgettes au parmesan"
    assert saved_rec["servings"] == 6
    assert er.validate_recipe(saved_rec) == []

    disk_recipes = json.loads(recipes_path.read_text(encoding="utf-8"))
    assert len(disk_recipes) == 2
    assert disk_recipes[0]["title"] == "Velouté de courgettes au parmesan"
    assert len(disk_recipes[0]["ingredients"]) == 2


def test_delete_recipe_removes_entry_and_prunes_photo_manifest(tmp_path: Path):
    recipes_path, photos_dir = _setup_fixture(tmp_path)

    status, body = _invoke_handler(recipes_path, photos_dir, "DELETE", "/api/recipes/saumon-au-varoma")
    assert status == 200
    assert body["ok"] is True

    disk_recipes = json.loads(recipes_path.read_text(encoding="utf-8"))
    assert [r["id"] for r in disk_recipes] == ["veloute-de-courgettes"]

    manifest = json.loads((photos_dir / "manifest.json").read_text(encoding="utf-8"))
    assert "saumon-au-varoma" not in manifest

    # Deleting again returns 404
    status2, _body2 = _invoke_handler(recipes_path, photos_dir, "DELETE", "/api/recipes/saumon-au-varoma")
    assert status2 == 404


def test_put_invalid_recipe_returns_400(tmp_path: Path):
    recipes_path, photos_dir = _setup_fixture(tmp_path)
    status, body = _invoke_handler(
        recipes_path,
        photos_dir,
        "PUT",
        "/api/recipes/veloute-de-courgettes",
        {"title": "", "ingredients": [], "steps": []},
    )
    assert status == 400
    assert body["ok"] is False
