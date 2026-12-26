#!/usr/bin/env python3
"""ThermoKeto — Iterative local recipe extraction pipeline (PDF + Apple Vision OCR + EPUB + Ollama).

Copyright (c) 2026 Arnaud B.
Licensed under GNU General Public License v3.0 (GPL-3.0).
"""

from __future__ import annotations

import datetime as dt
import json
import os
import re
import shutil
import unicodedata
from pathlib import Path
from typing import Any

# ---------------------------------------------------------------------------
# Strict JSON Schema Constants
# ---------------------------------------------------------------------------

VALID_CATEGORIES: tuple[str, ...] = (
    "Soupes & Potages",
    "Poissons & Varoma",
    "Plats Cétogènes",
    "Gâteaux & Desserts Classiques",
    "Pains & Pâtes",
    "Autres",
)

VALID_ILLUSTRATIONS: tuple[str, ...] = (
    "plat",
    "soupe",
    "poisson",
    "cake",
    "chocolat",
    "millefeuille",
    "pain",
    "beurre",
)

VALID_DIFFICULTIES: tuple[str, ...] = (
    "Facile",
    "Moyen",
    "Difficile",
)

REQUIRED_RECIPE_KEYS: tuple[str, ...] = (
    "id",
    "title",
    "category",
    "tags",
    "source",
    "isKeto",
    "isVaroma",
    "illustration",
    "servings",
    "prepTimeMin",
    "cookTimeMin",
    "restTimeMin",
    "difficulty",
    "nutrition",
    "ingredients",
    "steps",
)

NUTRITION_KEYS: tuple[str, ...] = (
    "calories",
    "netCarbsG",
    "fatG",
    "proteinG",
)

# ---------------------------------------------------------------------------
# Slugification & Coercion Helpers
# ---------------------------------------------------------------------------


def slugify(text: str) -> str:
    """Convert any French/Unicode title into an ASCII lowercase hyphenated slug."""
    if not text:
        return ""
    s = str(text)
    s = s.replace("œ", "oe").replace("Œ", "oe").replace("æ", "ae").replace("Æ", "ae")
    s = unicodedata.normalize("NFKD", s)
    s = "".join(ch for ch in s if not unicodedata.combining(ch))
    s = s.lower()
    s = re.sub(r"[^a-z0-9]+", "-", s)
    s = re.sub(r"-{2,}", "-", s).strip("-")
    return s


def _to_number(value: Any) -> int | float:
    """Convert numeric or string values to int (if whole) or rounded float >= 0."""
    val = parse_quantity(value)
    if val < 0:
        val = 0
    if isinstance(val, float) and val.is_integer():
        return int(val)
    return round(val, 2) if isinstance(val, float) else val


def parse_quantity(raw: Any) -> int | float:
    """Parse numeric quantities including fractions ('1/2', '1 1/2'), French decimals ('12,5'), and unit suffixes ('150 g')."""
    if raw is None or isinstance(raw, bool):
        return 0
    if isinstance(raw, int):
        return max(0, raw)
    if isinstance(raw, float):
        if raw != raw:  # NaN
            return 0
        val = max(0.0, raw)
        return int(val) if val.is_integer() else round(val, 2)

    s = str(raw).strip().replace("\u00a0", " ")
    if not s:
        return 0

    # Replace Unicode vulgar fractions
    unicode_fracs = {
        "½": "1/2",
        "¼": "1/4",
        "¾": "3/4",
        "⅓": "1/3",
        "⅔": "2/3",
        "⅛": "1/8",
    }
    for uf, repl in unicode_fracs.items():
        if uf in s:
            s = s.replace(uf, f" {repl} ").strip()

    # Mixed fraction: "1 1/2"
    m_mixed = re.match(r"^\s*(\d+)\s+(\d+)\s*/\s*(\d+)", s)
    if m_mixed:
        whole, num, den = int(m_mixed.group(1)), int(m_mixed.group(2)), int(m_mixed.group(3))
        if den != 0:
            val = whole + num / den
            return int(val) if val.is_integer() else round(val, 2)

    # Simple fraction: "1/2"
    m_frac = re.match(r"^\s*(\d+)\s*/\s*(\d+)", s)
    if m_frac:
        num, den = int(m_frac.group(1)), int(m_frac.group(2))
        if den != 0:
            val = num / den
            return int(val) if val.is_integer() else round(val, 2)

    # Leading decimal/integer (comma or dot): "12,5" or "150 g"
    m_num = re.search(r"(\d+(?:[.,]\d+)?)", s)
    if m_num:
        num_str = m_num.group(1).replace(",", ".")
        try:
            val = float(num_str)
            return int(val) if val.is_integer() else round(val, 2)
        except ValueError:
            return 0

    return 0


def _to_bool(raw: Any, default: bool = False) -> bool:
    if isinstance(raw, bool):
        return raw
    if isinstance(raw, (int, float)):
        return bool(raw)
    if isinstance(raw, str):
        low = raw.strip().lower()
        if low in {"true", "oui", "yes", "1", "vrai"}:
            return True
        if low in {"false", "non", "no", "0", "faux", ""}:
            return False
    return default


def _to_int(raw: Any, default: int = 0, minimum: int = 0) -> int:
    val = parse_quantity(raw)
    if val == 0 and raw not in (0, 0.0, "0"):
        return max(minimum, default)
    return max(minimum, int(round(val)))


def _infer_category(raw_cat: Any, title: str, is_keto: bool, is_varoma: bool) -> str:
    if isinstance(raw_cat, str) and raw_cat.strip() in VALID_CATEGORIES:
        return raw_cat.strip()

    probe = slugify(f"{raw_cat or ''} {title}")
    if any(k in probe for k in ("soupe", "potage", "veloute", "bouillon", "creme-de", "gaspacho", "minestrone")):
        return "Soupes & Potages"
    if any(k in probe for k in ("poisson", "saumon", "cabillaud", "thon", "crevette", "moule", "varoma", "vapeur", "dorade", "truite", "bar-")):
        return "Poissons & Varoma"
    if any(k in probe for k in ("gateau", "dessert", "cake", "tarte", "mousse", "creme-brulee", "fondant", "brownie", "cookie", "muffin", "millefeuille", "chocolat", "flan", "clafoutis", "sorbet", "glace", "biscuit", "cheesecake", "tiramisu")):
        return "Gâteaux & Desserts Classiques"
    if any(k in probe for k in ("pain", "brioche", "pate-", "pates", "pizza", "focaccia", "baguette", "wrap", "tortilla", "naan", "crackers", "blini", "crepe")):
        return "Pains & Pâtes"
    if is_varoma:
        return "Poissons & Varoma"
    if is_keto:
        return "Plats Cétogènes"
    return "Autres"


def _infer_illustration(raw_illus: Any, category: str, title: str) -> str:
    if isinstance(raw_illus, str) and raw_illus.strip().lower() in VALID_ILLUSTRATIONS:
        return raw_illus.strip().lower()

    probe = slugify(title)
    if any(k in probe for k in ("chocolat", "cacao", "brownie", "fondant", "truffe")):
        return "chocolat"
    if any(k in probe for k in ("millefeuille", "tarte", "pate-feuilletee", "napoleon", "galette")):
        return "millefeuille"
    if any(k in probe for k in ("beurre", "ghee", "sauce-beurre", "mayonnaise", "bearnaise", "hollandaise", "fat-bomb")):
        return "beurre"
    if category == "Soupes & Potages":
        return "soupe"
    if category == "Poissons & Varoma":
        return "poisson"
    if category == "Gâteaux & Desserts Classiques":
        return "cake"
    if category == "Pains & Pâtes":
        return "pain"
    return "plat"


def _normalize_difficulty(raw_diff: Any) -> str:
    if isinstance(raw_diff, str):
        cleaned = raw_diff.strip()
        if cleaned in VALID_DIFFICULTIES:
            return cleaned
        low = slugify(cleaned)
        if "difficile" in low or "expert" in low or "avance" in low:
            return "Difficile"
        if "moyen" in low or "intermediaire" in low:
            return "Moyen"
    return "Facile"


# ---------------------------------------------------------------------------
# Strict Schema Normalization & Validation
# ---------------------------------------------------------------------------


def normalize_recipe(raw: Any, source: str, notebook_tag: str) -> dict[str, Any] | None:
    """Normalize raw LLM output into a strictly schema-compliant recipe dict, or return None."""
    if not isinstance(raw, dict):
        return None

    title = str(raw.get("title") or "").strip()
    if not title or len(title) < 2:
        return None

    raw_ingredients = raw.get("ingredients")
    if not isinstance(raw_ingredients, list) or not raw_ingredients:
        return None

    ingredients: list[dict[str, Any]] = []
    for item in raw_ingredients:
        if isinstance(item, str) and item.strip():
            ingredients.append({"section": "Principal", "name": item.strip(), "qty": 0, "unit": ""})
            continue
        if not isinstance(item, dict):
            continue
        name = str(item.get("name") or "").strip()
        if not name:
            continue
        section = str(item.get("section") or "Principal").strip() or "Principal"
        qty = _to_number(item.get("qty", 0))
        unit = str(item.get("unit") or "").strip()
        ingredients.append({"section": section, "name": name, "qty": qty, "unit": unit})

    if not ingredients:
        return None

    raw_steps = raw.get("steps")
    if not isinstance(raw_steps, list) or not raw_steps:
        return None

    steps: list[dict[str, Any]] = []
    for st in raw_steps:
        if isinstance(st, str) and st.strip():
            steps.append({"instruction": st.strip(), "timeSec": 0, "temp": "", "speed": "", "reverse": False})
            continue
        if not isinstance(st, dict):
            continue
        instruction = str(st.get("instruction") or "").strip()
        if not instruction:
            continue
        time_sec = _to_int(st.get("timeSec", 0), default=0, minimum=0)
        temp = str(st.get("temp") or "").strip()
        speed = str(st.get("speed") if st.get("speed") is not None else "").strip()
        reverse = _to_bool(st.get("reverse", False), default=False)
        steps.append({
            "instruction": instruction,
            "timeSec": time_sec,
            "temp": temp,
            "speed": speed,
            "reverse": reverse,
        })

    if not steps:
        return None

    is_keto = _to_bool(raw.get("isKeto"), default=(notebook_tag == "Notebook Keto"))
    has_varoma_step = any("varoma" in (s["temp"].lower() + " " + s["instruction"].lower()) for s in steps)
    is_varoma = _to_bool(raw.get("isVaroma"), default=has_varoma_step) or has_varoma_step

    category = _infer_category(raw.get("category"), title, is_keto, is_varoma)
    illustration = _infer_illustration(raw.get("illustration"), category, title)
    difficulty = _normalize_difficulty(raw.get("difficulty"))

    rec_id = slugify(str(raw.get("id") or "")) or slugify(title)
    if not rec_id:
        return None

    raw_nutr = raw.get("nutrition") if isinstance(raw.get("nutrition"), dict) else {}
    nutrition = {
        "calories": _to_number(raw_nutr.get("calories", 0)),
        "netCarbsG": _to_number(raw_nutr.get("netCarbsG", 0)),
        "fatG": _to_number(raw_nutr.get("fatG", 0)),
        "proteinG": _to_number(raw_nutr.get("proteinG", 0)),
    }

    raw_tags = raw.get("tags") if isinstance(raw.get("tags"), list) else []
    tags: list[str] = []
    seen_tags: set[str] = set()

    def _add_tag(t: str) -> None:
        cleaned = str(t).strip()
        if not cleaned:
            return
        key = cleaned.lower()
        if key not in seen_tags:
            seen_tags.add(key)
            tags.append(cleaned)

    for t in raw_tags:
        if isinstance(t, str):
            _add_tag(t)
    if is_keto:
        _add_tag("Cétogène")
    if is_varoma:
        _add_tag("Varoma")
    if category == "Gâteaux & Desserts Classiques":
        _add_tag("Desserts")
    if notebook_tag:
        _add_tag(notebook_tag)

    recipe: dict[str, Any] = {
        "id": rec_id,
        "title": title,
        "category": category,
        "tags": tags,
        "source": str(source or raw.get("source") or "Inconnu").strip(),
        "isKeto": is_keto,
        "isVaroma": is_varoma,
        "illustration": illustration,
        "servings": _to_int(raw.get("servings", 4), default=4, minimum=1),
        "prepTimeMin": _to_int(raw.get("prepTimeMin", 0), default=0, minimum=0),
        "cookTimeMin": _to_int(raw.get("cookTimeMin", 0), default=0, minimum=0),
        "restTimeMin": _to_int(raw.get("restTimeMin", 0), default=0, minimum=0),
        "difficulty": difficulty,
        "nutrition": nutrition,
        "ingredients": ingredients,
        "steps": steps,
    }

    if validate_recipe(recipe):
        return None
    return recipe


def validate_recipe(recipe: Any) -> list[str]:
    """Return a list of schema violations for a recipe dict (empty list = strictly valid)."""
    errors: list[str] = []
    if not isinstance(recipe, dict):
        return ["recipe must be a dict"]

    if set(recipe.keys()) != set(REQUIRED_RECIPE_KEYS):
        missing = set(REQUIRED_RECIPE_KEYS) - set(recipe.keys())
        extra = set(recipe.keys()) - set(REQUIRED_RECIPE_KEYS)
        if missing:
            errors.append(f"missing keys: {sorted(missing)}")
        if extra:
            errors.append(f"extra keys: {sorted(extra)}")
        return errors

    if not isinstance(recipe["id"], str) or not re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+)*", recipe["id"]):
        errors.append("id must be an ASCII lowercase slug")
    if not isinstance(recipe["title"], str) or not recipe["title"].strip():
        errors.append("title must be a non-empty string")
    if recipe["category"] not in VALID_CATEGORIES:
        errors.append(f"invalid category: {recipe['category']}")
    if not isinstance(recipe["tags"], list) or not all(isinstance(t, str) and t.strip() for t in recipe["tags"]):
        errors.append("tags must be a list of non-empty strings")
    if not isinstance(recipe["source"], str) or not recipe["source"].strip():
        errors.append("source must be a non-empty string")
    if not isinstance(recipe["isKeto"], bool):
        errors.append("isKeto must be a bool")
    if not isinstance(recipe["isVaroma"], bool):
        errors.append("isVaroma must be a bool")
    if recipe["illustration"] not in VALID_ILLUSTRATIONS:
        errors.append(f"invalid illustration: {recipe['illustration']}")
    if not isinstance(recipe["servings"], int) or isinstance(recipe["servings"], bool) or recipe["servings"] < 1:
        errors.append("servings must be int >= 1")
    for k in ("prepTimeMin", "cookTimeMin", "restTimeMin"):
        v = recipe[k]
        if not isinstance(v, int) or isinstance(v, bool) or v < 0:
            errors.append(f"{k} must be int >= 0")
    if recipe["difficulty"] not in VALID_DIFFICULTIES:
        errors.append(f"invalid difficulty: {recipe['difficulty']}")

    nutr = recipe["nutrition"]
    if not isinstance(nutr, dict) or set(nutr.keys()) != set(NUTRITION_KEYS):
        errors.append("nutrition must contain exact keys calories, netCarbsG, fatG, proteinG")
    else:
        for nk in NUTRITION_KEYS:
            nv = nutr[nk]
            if not isinstance(nv, (int, float)) or isinstance(nv, bool) or nv < 0:
                errors.append(f"nutrition.{nk} must be number >= 0")

    ings = recipe["ingredients"]
    if not isinstance(ings, list) or not ings:
        errors.append("ingredients must be a non-empty list")
    else:
        for idx, ing in enumerate(ings):
            if not isinstance(ing, dict) or set(ing.keys()) != {"section", "name", "qty", "unit"}:
                errors.append(f"ingredients[{idx}] invalid keys")
                continue
            if not isinstance(ing["section"], str) or not ing["section"].strip():
                errors.append(f"ingredients[{idx}].section must be non-empty string")
            if not isinstance(ing["name"], str) or not ing["name"].strip():
                errors.append(f"ingredients[{idx}].name must be non-empty string")
            if not isinstance(ing["qty"], (int, float)) or isinstance(ing["qty"], bool) or ing["qty"] < 0:
                errors.append(f"ingredients[{idx}].qty must be number >= 0")
            if not isinstance(ing["unit"], str):
                errors.append(f"ingredients[{idx}].unit must be string")

    steps = recipe["steps"]
    if not isinstance(steps, list) or not steps:
        errors.append("steps must be a non-empty list")
    else:
        for idx, st in enumerate(steps):
            if not isinstance(st, dict) or set(st.keys()) != {"instruction", "timeSec", "temp", "speed", "reverse"}:
                errors.append(f"steps[{idx}] invalid keys")
                continue
            if not isinstance(st["instruction"], str) or not st["instruction"].strip():
                errors.append(f"steps[{idx}].instruction must be non-empty string")
            if not isinstance(st["timeSec"], int) or isinstance(st["timeSec"], bool) or st["timeSec"] < 0:
                errors.append(f"steps[{idx}].timeSec must be int >= 0")
            if not isinstance(st["temp"], str):
                errors.append(f"steps[{idx}].temp must be string")
            if not isinstance(st["speed"], str):
                errors.append(f"steps[{idx}].speed must be string")
            if not isinstance(st["reverse"], bool):
                errors.append(f"steps[{idx}].reverse must be bool")

    return errors


# ---------------------------------------------------------------------------
# Atomic Persistence (Recipes DB, Checkpoint, OCR Log)
# ---------------------------------------------------------------------------


def _atomic_write_json(path: Path, payload: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = path.with_name(path.name + ".tmp")
    with open(tmp_path, "w", encoding="utf-8") as fh:
        json.dump(payload, fh, ensure_ascii=False, indent=2)
        fh.write("\n")
        fh.flush()
        os.fsync(fh.fileno())
    os.replace(tmp_path, path)


def load_recipes(path: Path) -> list[dict[str, Any]]:
    if not path.exists():
        return []
    raw_text = path.read_text(encoding="utf-8").strip()
    if not raw_text:
        return []
    data = json.loads(raw_text)
    if not isinstance(data, list):
        raise ValueError(f"{path} must contain a JSON array")
    return data


def append_recipes_atomic(path: Path, new_recipes: list[dict[str, Any]]) -> tuple[int, int]:
    """Append strictly valid recipes in append-only mode, deduplicating by `id`."""
    existing = load_recipes(path)
    seen_ids = {str(r.get("id", "")) for r in existing if isinstance(r, dict)}

    added = 0
    skipped = 0
    for rec in new_recipes:
        if validate_recipe(rec):
            skipped += 1
            continue
        if rec["id"] in seen_ids:
            skipped += 1
            continue
        seen_ids.add(rec["id"])
        existing.append(rec)
        added += 1

    if added > 0 or not path.exists():
        _atomic_write_json(path, existing)
    return added, skipped


def load_checkpoint(path: Path) -> dict[str, Any]:
    if not path.exists():
        return {}
    raw_text = path.read_text(encoding="utf-8").strip()
    if not raw_text:
        return {}
    try:
        data = json.loads(raw_text)
        if isinstance(data, dict):
            return data
    except json.JSONDecodeError:
        pass

    ts = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    backup = path.with_name(f"{path.name}.corrupt.{ts}")
    shutil.copy2(path, backup)
    return {}


def save_checkpoint_atomic(path: Path, data: dict[str, Any]) -> None:
    _atomic_write_json(path, data)


def log_ocr_event(log_path: Path, rel_path: str, page_num: int, status: str, detail: str = "") -> None:
    log_path.parent.mkdir(parents=True, exist_ok=True)
    ts = dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds")
    suffix = f" | {detail}" if detail else ""
    line = f"{ts} | {rel_path} | page={page_num} | {status}{suffix}\n"
    with open(log_path, "a", encoding="utf-8") as fh:
        fh.write(line)
