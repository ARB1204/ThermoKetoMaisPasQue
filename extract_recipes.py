#!/usr/bin/env python3
"""ThermoKeto — Iterative local recipe extraction pipeline (PDF + Apple Vision OCR + EPUB + Ollama).

Copyright (c) 2026 Arnaud B.
Licensed under GNU General Public License v3.0 (GPL-3.0).
"""

from __future__ import annotations

import argparse
import contextlib
import datetime as dt
import fcntl
import json
import math
import os
import posixpath
import re
import shutil
import signal
import subprocess
import sys
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
import zipfile
from dataclasses import dataclass
from html.parser import HTMLParser
from pathlib import Path
from typing import Any

from pypdf import PdfReader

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
        if not math.isfinite(raw):
            return 0
        val = max(0.0, raw)
        return int(val) if val.is_integer() else round(val, 2)

    s = str(raw).strip().replace("\u00a0", " ")
    if not s or s.startswith("-"):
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

    # Leading decimal/integer (comma or dot), rejecting negative values
    m_num = re.search(r"(-?\d+(?:[.,]\d+)?)", s)
    if m_num:
        num_str = m_num.group(1).replace(",", ".")
        try:
            val = float(num_str)
            if not math.isfinite(val) or val < 0:
                return 0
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


def _infer_illustration(raw_illus: Any, category: str, title: str, ingredients: list[dict[str, Any]] | None = None) -> str:
    probe_title = slugify(title)
    ing_probe = slugify(" ".join(str(i.get("name", "")) for i in (ingredients or [])[:5]))
    fish_kw = ("saumon", "cabillaud", "truite", "thon", "sardine", "hareng", "dorade", "sole", "poisson", "crevette", "gambas", "moule", "colin", "merlu", "sashimi")
    meat_kw = ("poulet", "dinde", "canard", "magret", "porc", "bacon", "jambon", "saucisse", "boeuf", "agneau", "agnneau", "veau", "viande", "steak", "burger", "boulette")

    # Never assign fish illustration to a meat/poultry/pork dish when no fish is present
    has_fish = any(k in probe_title or k in ing_probe for k in fish_kw)
    has_meat = any(k in probe_title for k in meat_kw)

    if any(k in probe_title for k in ("soupe", "potage", "veloute", "bouillon", "bisque", "gaspacho")):
        return "soupe"
    if any(k in probe_title for k in ("chocolat", "cacao", "brownie", "fondant", "truffe")):
        return "chocolat"
    if any(k in probe_title for k in ("millefeuille", "pate-feuilletee", "napoleon", "galette")):
        return "millefeuille"
    if any(k in probe_title for k in ("beurre", "ghee", "mayonnaise", "bearnaise", "hollandaise", "sauce", "pesto", "houmous", "hummus")):
        return "beurre"
    if has_fish and not has_meat:
        return "poisson"
    if has_meat:
        return "plat"

    if isinstance(raw_illus, str) and raw_illus.strip().lower() in VALID_ILLUSTRATIONS:
        cand = raw_illus.strip().lower()
        if cand == "poisson" and not has_fish:
            return "plat"
        return cand

    if category == "Soupes & Potages":
        return "soupe"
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


def _normalize_unit_and_qty(qty: int | float, unit: str) -> tuple[int | float, str]:
    """Convert US imperial cooking units to natural French metric/culinary units."""
    u_raw = str(unit or "").strip()
    u = u_raw.lower().rstrip(".")
    if not u:
        return qty, ""

    def _round5(val: float) -> int:
        if val < 15:
            return max(1, int(round(val)))
        return max(5, int(round(val / 5.0) * 5))

    if u in ("lb", "lbs", "pound", "pounds"):
        return (_round5(float(qty) * 453.6) if qty else 0), "g"
    if u in ("fl oz", "fl. oz", "fluid ounce", "fluid ounces"):
        return (_round5(float(qty) * 29.57) if qty else 0), "ml"
    if u in ("oz", "ounce", "ounces"):
        return (_round5(float(qty) * 28.35) if qty else 0), "g"
    if u in ("cup", "cups", "c"):
        return (_round5(float(qty) * 240.0) if qty else 0), "ml"
    if u in ("tbsp", "tbs", "tablespoon", "tablespoons", "cs", "c.s", "c. à s"):
        return qty, "c. à soupe"
    if u in ("tsp", "teaspoon", "teaspoons", "cc", "c.c", "c. à c"):
        return qty, "c. à café"
    if u in ("clove", "cloves"):
        return qty, ("gousses" if qty and qty > 1 else "gousse")
    if u in ("slice", "slices"):
        return qty, ("tranches" if qty and qty > 1 else "tranche")
    if u in ("pinch", "pinches"):
        return qty, ("pincées" if qty and qty > 1 else "pincée")
    if u in ("can", "cans"):
        return qty, ("boîtes" if qty and qty > 1 else "boîte")
    if u in ("bunch", "bunches"):
        return qty, ("bottes" if qty and qty > 1 else "botte")
    if u in ("stalk", "stalks"):
        return qty, ("branches" if qty and qty > 1 else "branche")
    if u in ("sprig", "sprigs"):
        return qty, ("brins" if qty and qty > 1 else "brin")
    if u in ("piece", "pieces", "unit", "units", "whole"):
        return qty, ("pièces" if qty and qty > 1 else "pièce")
    return qty, u_raw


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
        qty, unit = _normalize_unit_and_qty(qty, unit)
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
        # TM6 safety bounds: bowl max 120°C / Varoma (higher temps belong to oven, not bowl dials)
        if temp and "varoma" not in temp.lower():
            m_t = re.search(r"(\d+(?:[.,]\d+)?)", temp)
            if m_t and float(m_t.group(1).replace(",", ".")) > 120.0:
                temp = ""
                speed = ""
                reverse = False
        if "fouet" in slugify(instruction) and speed:
            m_s = re.search(r"(\d+(?:[.,]\d+)?)", speed)
            if m_s and float(m_s.group(1).replace(",", ".")) > 4.0:
                speed = "4"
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
    illustration = _infer_illustration(raw.get("illustration"), category, title, ingredients)
    difficulty = _normalize_difficulty(raw.get("difficulty"))

    rec_id = slugify(title) or slugify(str(raw.get("id") or ""))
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
            low_t = t.strip().lower()
            if low_t == "varoma" and not is_varoma:
                continue
            if low_t == "desserts" and category != "Gâteaux & Desserts Classiques":
                continue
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


_RECIPE_TITLE_STOPWORDS = {
    "de", "du", "des", "la", "le", "les", "un", "une", "au", "aux", "a", "l", "d",
    "et", "avec", "en", "pour", "sur", "sans", "ou", "aux", "facile", "rapide",
}


def canonical_recipe_title_key(title: str) -> str:
    """Normalize a recipe title for deduplication (accents, articles, singular/plural, St/Saint)."""
    slug = slugify(title)
    toks: list[str] = []
    for tok in slug.split("-"):
        if not tok or tok in _RECIPE_TITLE_STOPWORDS:
            continue
        if tok == "st":
            tok = "saint"
        elif tok == "ste":
            tok = "sainte"
        elif len(tok) >= 4 and tok.endswith(("s", "x")):
            tok = tok[:-1]
        toks.append(tok)
    return "-".join(toks) or slug


@contextlib.contextmanager
def recipes_file_lock(recipes_path: Path):
    """Acquire an exclusive advisory lock guarding concurrent readers/writers of thermoketo_recipes.json."""
    recipes_path.parent.mkdir(parents=True, exist_ok=True)
    lock_path = recipes_path.with_name(f".{recipes_path.name}.lock")
    with open(lock_path, "a+", encoding="utf-8") as lock_fh:
        fcntl.flock(lock_fh.fileno(), fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(lock_fh.fileno(), fcntl.LOCK_UN)


def append_recipes_atomic(path: Path, new_recipes: list[dict[str, Any]]) -> tuple[int, int]:
    """Append strictly valid recipes in append-only mode, deduplicating by `id` and same-source canonical title."""
    with recipes_file_lock(path):
        existing = load_recipes(path)
        seen_ids = {str(r.get("id", "")) for r in existing if isinstance(r, dict)}
        seen_source_titles = {
            (slugify(str(r.get("source", ""))), canonical_recipe_title_key(str(r.get("title", ""))))
            for r in existing
            if isinstance(r, dict) and r.get("title")
        }

        added = 0
        skipped = 0
        for rec in new_recipes:
            if validate_recipe(rec):
                skipped += 1
                continue
            st_key = (slugify(str(rec.get("source", ""))), canonical_recipe_title_key(str(rec.get("title", ""))))
            if rec["id"] in seen_ids or (st_key[1] and st_key in seen_source_titles):
                skipped += 1
                continue
            seen_ids.add(rec["id"])
            if st_key[1]:
                seen_source_titles.add(st_key)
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


# ---------------------------------------------------------------------------
# Document Discovery & Readers (PDF + Apple Vision OCR + EPUB)
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class SourceFile:
    abs_path: Path
    rel_path: str
    source_name: str
    notebook_tag: str
    kind: str  # "pdf" | "epub_file" | "epub_dir"


@dataclass
class TextUnit:
    index: int
    total: int
    label: str
    text: str
    used_ocr: bool = False


_SPANISH_TMX_MARKERS = (
    "recetas", "a todo vapor", "adelgazar", "arroces", "cocina ", "cocinar ",
    "cuida tu salud", "dietas especiales", "imprescindible", "abuela", "simplemente espectacular",
)
_INDEX_MANUAL_MARKERS = (
    "index livres", "index recettes", "index tm31", "index des recettes",
)
_OLDER_OR_DUP_TMX_MARKERS = (
    "1976 - vm 2200", "1982 - tm 3300", "3300 ", "n°1 à 40", "n°1 a 40",
    "livre de 1200", "equilibres_et_saveurs", "ma cuisine 100 facons",
)


def _source_priority_key(sf: SourceFile) -> tuple[int, str]:
    """Order: 0=Keto, 1=French TMX books, 2=French TMX magazines, 3=Older/dup FR TMX, 4=Spanish TMX, 5=Indexes/manuals."""
    low = sf.rel_path.lower()
    stem = sf.source_name.lower().strip()
    if sf.notebook_tag == "Notebook Keto":
        return (0, low)
    if stem == "manuel" or any(m in stem for m in _INDEX_MANUAL_MARKERS):
        return (5, low)
    if any(m in stem for m in _SPANISH_TMX_MARKERS):
        return (4, low)
    if any(m in stem for m in _OLDER_OR_DUP_TMX_MARKERS) or "n°1" in stem:
        return (3, low)
    if stem.startswith("thermomix et vous") or stem.startswith("thermomix et moi") or stem.startswith("thermomix magazine"):
        return (2, low)
    return (1, low)


def discover_source_files(
    root_dir: Path,
    source_filter: str = "all",
    name_filter: str | None = None,
) -> list[SourceFile]:
    """Discover all PDFs and EPUBs (both archives and unpacked .epub directories) under tmx_pdfs/."""
    buckets: list[tuple[str, str]] = []
    if source_filter in ("all", "keto"):
        buckets.append(("keto", "Notebook Keto"))
    if source_filter in ("all", "tmx"):
        buckets.append(("tmx", "Notebook TMX"))

    found: list[SourceFile] = []
    needle = name_filter.lower().strip() if name_filter else None

    for sub, tag in buckets:
        base = root_dir / sub
        if not base.exists():
            continue
        for dirpath, dirnames, filenames in os.walk(base, followlinks=True):
            # Sort in-place for deterministic traversal
            dirnames.sort()
            filenames.sort()

            # Detect genuine unpacked Apple Books .epub bundles (with META-INF/container.xml or .opf),
            # while descending into wrapper folders that happen to end with .epub and contain inner .epub files.
            epub_dirs = [
                d for d in dirnames
                if d.lower().endswith(".epub")
                and (
                    (Path(dirpath) / d / "META-INF" / "container.xml").is_file()
                    or any((Path(dirpath) / d).glob("*.opf"))
                )
            ]
            for d in epub_dirs:
                dirnames.remove(d)
                full = Path(dirpath) / d
                rel = f"{sub}/{full.relative_to(base).as_posix()}"
                if needle and needle not in rel.lower():
                    continue
                found.append(
                    SourceFile(
                        abs_path=full,
                        rel_path=rel,
                        source_name=full.stem.strip(),
                        notebook_tag=tag,
                        kind="epub_dir",
                    )
                )

            for fname in filenames:
                if fname.startswith("."):
                    continue
                low = fname.lower()
                if low.endswith(".pdf"):
                    kind = "pdf"
                elif low.endswith(".epub"):
                    kind = "epub_file"
                else:
                    continue
                full = Path(dirpath) / fname
                rel = f"{sub}/{full.relative_to(base).as_posix()}"
                if needle and needle not in rel.lower():
                    continue
                found.append(
                    SourceFile(
                        abs_path=full,
                        rel_path=rel,
                        source_name=full.stem.strip(),
                        notebook_tag=tag,
                        kind=kind,
                    )
                )

    found.sort(key=_source_priority_key)
    return found


def canonical_book_key(sf: SourceFile) -> str:
    """Compute a normalized book identity key to group duplicate editions/scans of the same book."""
    s = slugify(sf.source_name)
    if sf.notebook_tag == "Notebook Keto":
        return f"keto:{s}"

    # Strip leading edition/model prefixes (e.g. "thermomix-2008-tm-31-", "thermomix-3300-", "thermomix-carnet-")
    s = re.sub(r"^thermomix-(?:\d{4}-)?(?:(?:tm|vm)-?)?(?:3300|2200|31|21|5|6)-", "", s)
    s = re.sub(r"^thermomix-carnet-", "", s)
    s = re.sub(r"^livre-de-", "", s)

    # Strip series/collection labels and missing-page annotations
    s = re.sub(r"(?:^|-)les-carnets-thermomix(?=-|$)", "-", s)
    s = re.sub(r"(?:^|-)generations-thermomix(?=-|$)", "-", s)
    s = re.sub(r"(?:^|-)manque-pages-[0-9-]+(?=-|$)", "-", s)
    s = re.sub(r"-50-recettes-saisonnieres-parues-dans-le-magazine-thermomix-et-vous$", "", s)
    s = re.sub(r"^(mille-et-une-pates)-a-pain$", r"\1", s)

    # Strip trailing model / brand suffixes without affecting magazine names ("thermomix-et-vous-01", etc.)
    s = re.sub(r"-(?:tm|vm)-?(?:3300|2200|31|21|5|6)$", "", s)
    s = re.sub(r"-pour-thermomix$", "", s)
    if not re.match(r"^thermomix-(?:et-vous|et-moi|magazine)\b", s):
        s = re.sub(r"^thermomix-", "", s)
        s = re.sub(r"-thermomix$", "", s)

    # Normalize common French numeral variants ("quatre saisons" == "4 saisons")
    s = re.sub(r"(?:^|-)quatre(?=-|$)", lambda m: m.group(0).replace("quatre", "4"), s)
    s = re.sub(r"-{2,}", "-", s).strip("-")
    return f"tmx:{s or slugify(sf.source_name)}"


def _score_book_candidate(sf: SourceFile) -> tuple[int, int, int, int, int]:
    """Score duplicate copies (higher wins): readable > native text layer > no missing pages > page count > smaller file."""
    try:
        file_size = sf.abs_path.stat().st_size
    except OSError:
        file_size = 10**12

    not_missing_pages = 0 if re.search(r"manque\s+pages?", sf.source_name, re.IGNORECASE) else 1
    if sf.kind != "pdf":
        return (1, 1, not_missing_pages, 1, -file_size)

    readable = 0
    has_text_layer = 0
    page_count = 0
    try:
        reader = PdfReader(str(sf.abs_path))
        if getattr(reader, "is_encrypted", False):
            reader.decrypt("")
        page_count = len(reader.pages)
        if page_count > 0:
            readable = 1
            sample_indices = sorted({min(10, page_count - 1), page_count // 2})
            for idx in sample_indices:
                try:
                    txt = reader.pages[idx].extract_text() or ""
                except Exception:
                    txt = ""
                if not needs_ocr_heuristic(txt):
                    has_text_layer = 1
                    break
    except Exception:
        readable = 0
        has_text_layer = 0
        page_count = 0

    return (readable, has_text_layer, not_missing_pages, page_count, -file_size)


def deduplicate_source_files(files: list[SourceFile]) -> tuple[list[SourceFile], list[tuple[SourceFile, str]]]:
    """Remove duplicate book editions/scans and compilations, keeping the best readable copy per book."""
    individual_mag_issues = sum(
        1 for sf in files if re.search(r"thermomix\s+et\s+vous\s+\d{1,2}\b", sf.source_name, re.IGNORECASE)
    )

    groups: dict[str, list[SourceFile]] = {}
    skipped: list[tuple[SourceFile, str]] = []

    for sf in files:
        if individual_mag_issues >= 10 and re.search(
            r"thermomix\s+et\s+vous.*n[°o]?\s*1\s*[àa]\s*40", sf.source_name, re.IGNORECASE
        ):
            skipped.append((sf, f"compilation déjà couverte par {individual_mag_issues} numéros individuels"))
            continue
        key = canonical_book_key(sf)
        groups.setdefault(key, []).append(sf)

    kept: list[SourceFile] = []
    for key, candidates in groups.items():
        if len(candidates) == 1:
            kept.append(candidates[0])
            continue
        scored = sorted(
            ((_score_book_candidate(sf), sf) for sf in candidates),
            key=lambda item: (item[0], item[1].rel_path),
            reverse=True,
        )
        winner_score, winner = scored[0]
        kept.append(winner)
        for loser_score, loser in scored[1:]:
            if loser_score[0] == 0:
                reason = f"doublon illisible/chiffré -> remplacé par {winner.rel_path}"
            elif winner_score[1] > loser_score[1]:
                reason = f"doublon scanné -> version texte conservée ({winner.rel_path})"
            elif winner_score[2] > loser_score[2]:
                reason = f"doublon incomplet -> version complète conservée ({winner.rel_path})"
            elif winner_score[3] > loser_score[3]:
                reason = f"doublon ({loser_score[3]}p vs {winner_score[3]}p) -> {winner.rel_path}"
            else:
                reason = f"doublon -> meilleure copie conservée ({winner.rel_path})"
            skipped.append((loser, reason))

    kept.sort(key=_source_priority_key)
    return kept, skipped


def needs_ocr_heuristic(text: str) -> bool:
    """Return True if a PDF page has too little usable text or excessive garbled control chars."""
    if not text:
        return True
    cleaned = text.strip()
    if not cleaned:
        return True
    alnum_count = sum(1 for ch in cleaned if ch.isalnum())
    if alnum_count < 50:
        return True
    bad_count = sum(1 for ch in cleaned if (ord(ch) < 32 and ch not in "\n\r\t") or ch == "\ufffd")
    if len(cleaned) > 0 and (bad_count / len(cleaned)) > 0.15:
        return True
    return False


_RECIPE_SIGNAL_RE = re.compile(
    r"(ingr[eé]dients?|pr[eé]paration|cuisson|thermomix|varoma|vitesse|\b\d+\s*(?:g|kg|ml|cl|dl|l|min|sec|°c|oz|cup|cups|tbsp|tsp|lb)\b|"
    r"ingredients|directions|instructions|servings|prep time|cook time|ingredientes|preparaci[oó]n|velocidad|temperatura)",
    re.IGNORECASE,
)


def is_likely_recipe_text(text: str) -> bool:
    """Fast local heuristic to skip blank pages, covers, and table-of-contents pages before calling Ollama."""
    if not text:
        return False
    stripped = text.strip()
    if len(stripped) < 120:
        return False
    lines = [ln.strip() for ln in stripped.splitlines() if ln.strip()]
    if not lines:
        return False

    # Reject obvious table-of-contents / index pages (many dotted leaders or trailing page numbers)
    dotted_lines = sum(1 for ln in lines if re.search(r"\.{3,}\s*\d+\s*$", ln))
    if len(lines) >= 3 and (dotted_lines / len(lines)) >= 0.4:
        return False
    first_chunk = slugify(" ".join(lines[:3]))
    if any(k in first_chunk for k in ("table-des-matieres", "sommaire", "index-des-recettes")) and len(stripped) < 1200:
        return False

    matches = _RECIPE_SIGNAL_RE.findall(stripped)
    return len(matches) >= 2


_INGREDIENTS_HEADER_RE = re.compile(r"(?:^|\n)\s*(?:ingr[eé]dients?|ingredients|ingredientes)\b", re.IGNORECASE)
_INGREDIENT_LINE_RE = re.compile(
    r"^\s*(?:[-•*·]\s*)?(?:\d+(?:[.,/]\d+)?|\d+\s*/\s*\d+)\s*"
    r"(?:g|kg|mg|ml|cl|dl|l|c\.?\s*[àa]\s*(?:soupe|caf[eé]|s|c)|cuill[eè]res?|pinc[eé]es?|tranches?|"
    r"gousses?|œufs?|oeufs?|oz|cups?|tbsp|tsp|lbs?|bo[iî]tes?|sachets?|paquets?|brins?|feuilles?|morceaux?|de\b|d['’])",
    re.IGNORECASE,
)
_PREP_HEADER_RE = re.compile(
    r"(?:^|\n)\s*(?:pr[eé]paration|r[eé]alisation|instructions?|directions?|[eé]tapes?|preparaci[oó]n)\b",
    re.IGNORECASE,
)
_COOKING_STEP_CUE_RE = re.compile(
    r"\b(?:mettre|mettez|ajouter|ajoutez|rajouter|rajoutez|mixer|mixez|cuire|cuisson|enfourner|enfournez|"
    r"verser|versez|programmer|programmez|vitesse|varoma|pr[eé]chauffer|pr[eé]chauffez|m[eé]langer|m[eé]langez|"
    r"servir|servez|couper|coupez|[eé]mincer|fouetter|remettre|go[uû]ter|go[uû]tez|laisser|laissez|dorer|"
    r"add|mix|cook|bake|stir|heat|serve|simmer|a[nñ]adir|programar|velocidad|temperatura|cocinar)\b",
    re.IGNORECASE,
)


def _has_ingredients_block(text: str) -> bool:
    if not text:
        return False
    if _INGREDIENTS_HEADER_RE.search(text):
        return True
    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
    ing_lines = sum(1 for ln in lines if len(ln) <= 95 and _INGREDIENT_LINE_RE.match(ln))
    return ing_lines >= 3


def _has_preparation_block(text: str) -> bool:
    if not text:
        return False
    cues = _COOKING_STEP_CUE_RE.findall(text)
    if _PREP_HEADER_RE.search(text) and len(cues) >= 1:
        return True
    return len(cues) >= 2


def should_pair_next_pdf_page(
    current_text: str,
    next_text: str,
    max_combined_chars: int = 3200,
) -> bool:
    """Return True only when next_text looks like a genuine continuation of a recipe started on current_text."""
    cur = (current_text or "").strip()
    nxt = (next_text or "").strip()
    if len(cur) < 30 or len(nxt) < 25:
        return False
    if len(cur) + len(nxt) > max_combined_chars:
        return False
    if not (is_likely_recipe_text(cur) or _has_ingredients_block(cur)):
        return False
    if _has_ingredients_block(nxt):
        return False
    return _has_preparation_block(nxt)


class _HTMLTextExtractor(HTMLParser):
    _BLOCK_TAGS = {
        "p", "div", "br", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6",
        "section", "article", "header", "footer", "blockquote", "dt", "dd",
    }

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self._skip_depth = 0
        self._parts: list[str] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        t = tag.lower()
        if t in ("script", "style", "head", "nav"):
            self._skip_depth += 1
        elif self._skip_depth == 0 and t in self._BLOCK_TAGS:
            self._parts.append("\n")

    def handle_endtag(self, tag: str) -> None:
        t = tag.lower()
        if t in ("script", "style", "head", "nav"):
            self._skip_depth = max(0, self._skip_depth - 1)
        elif self._skip_depth == 0 and t in self._BLOCK_TAGS:
            self._parts.append("\n")

    def handle_data(self, data: str) -> None:
        if self._skip_depth == 0:
            self._parts.append(data)

    def get_text(self) -> str:
        raw = "".join(self._parts)
        lines = [re.sub(r"[ \t]+", " ", ln).strip() for ln in raw.splitlines()]
        compact: list[str] = []
        for ln in lines:
            if ln:
                compact.append(ln)
            elif compact and compact[-1] != "":
                compact.append("")
        return "\n".join(compact).strip()


def _html_to_text(html_bytes: bytes) -> str:
    text = html_bytes.decode("utf-8", errors="replace")
    parser = _HTMLTextExtractor()
    parser.feed(text)
    parser.close()
    return parser.get_text()


def _chunk_text(text: str, max_chars: int = 3800, overlap: int = 300) -> list[str]:
    if len(text) <= max_chars:
        return [text] if text.strip() else []

    paragraphs = [p.strip() for p in text.split("\n\n") if p.strip()]
    chunks: list[str] = []
    current = ""

    for para in paragraphs:
        # Handle single huge paragraph cleanly
        if len(para) > max_chars:
            if current:
                chunks.append(current.strip())
                current = ""
            start = 0
            while start < len(para):
                end = min(len(para), start + max_chars)
                chunks.append(para[start:end].strip())
                if end >= len(para):
                    break
                start = max(start + 1, end - overlap)
            continue

        candidate = f"{current}\n\n{para}" if current else para
        if len(candidate) <= max_chars:
            current = candidate
        else:
            if current:
                chunks.append(current.strip())
                tail = current[-overlap:].strip() if overlap > 0 else ""
                if tail and len(tail) + len(para) + 2 <= max_chars + overlap:
                    current = f"{tail}\n\n{para}"
                else:
                    current = para
            else:
                current = para

    if current.strip():
        chunks.append(current.strip())
    return chunks


def _parse_opf_spine(read_member: Any, member_list: list[str]) -> list[str]:
    """Parse META-INF/container.xml + OPF spine to return ordered XHTML paths."""
    opf_path: str | None = None
    try:
        container_bytes = read_member("META-INF/container.xml")
        root = ET.fromstring(container_bytes)
        for elem in root.iter():
            if elem.tag.endswith("rootfile") and elem.attrib.get("full-path"):
                opf_path = elem.attrib["full-path"]
                break
    except Exception:
        opf_path = None

    if not opf_path:
        for name in member_list:
            if name.lower().endswith(".opf"):
                opf_path = name
                break

    ordered: list[str] = []
    if opf_path:
        try:
            opf_bytes = read_member(opf_path)
            opf_root = ET.fromstring(opf_bytes)
            opf_dir = posixpath.dirname(opf_path)
            manifest: dict[str, tuple[str, str]] = {}
            for elem in opf_root.iter():
                if elem.tag.endswith("item") and elem.attrib.get("id") and elem.attrib.get("href"):
                    raw_href = urllib.parse.unquote(elem.attrib["href"].split("#", 1)[0])
                    href = posixpath.normpath(posixpath.join(opf_dir, raw_href)) if opf_dir else raw_href
                    media_type = elem.attrib.get("media-type", "")
                    manifest[elem.attrib["id"]] = (href, media_type)
            for elem in opf_root.iter():
                if elem.tag.endswith("itemref") and elem.attrib.get("idref"):
                    entry = manifest.get(elem.attrib["idref"])
                    if entry:
                        href, mtype = entry
                        if "html" in mtype.lower() or href.lower().endswith((".xhtml", ".html", ".htm")):
                            ordered.append(href)
        except Exception:
            ordered = []

    if not ordered:
        ordered = sorted(
            n for n in member_list
            if n.lower().endswith((".xhtml", ".html", ".htm")) and not posixpath.basename(n).startswith(".")
        )
    return ordered


def extract_epub_units(epub_path: Path, max_chars: int = 2400) -> list[TextUnit]:
    """Extract ordered text chunks from either a zipped .epub file or an unpacked .epub directory."""
    raw_sections: list[tuple[str, str]] = []

    try:
        if epub_path.is_dir():
            nested_epubs = sorted(p for p in epub_path.iterdir() if p.is_file() and p.suffix.lower() == ".epub")
            if nested_epubs and not (epub_path / "META-INF" / "container.xml").is_file():
                return extract_epub_units(nested_epubs[0], max_chars=max_chars)
            member_list = sorted(
                p.relative_to(epub_path).as_posix()
                for p in epub_path.rglob("*")
                if p.is_file()
            )
            spine_paths = _parse_opf_spine(lambda rel: (epub_path / rel).read_bytes(), member_list)
            for sp in spine_paths:
                target = epub_path / sp
                if not target.is_file():
                    continue
                txt = _html_to_text(target.read_bytes())
                if txt.strip():
                    raw_sections.append((posixpath.basename(sp), txt))
        else:
            with zipfile.ZipFile(epub_path, "r") as zf:
                names = zf.namelist()
                name_lookup = {n: n for n in names}
                spine_paths = _parse_opf_spine(lambda rel: zf.read(rel), names)
                for sp in spine_paths:
                    member = name_lookup.get(sp)
                    if not member:
                        # Fallback case-insensitive match
                        low_sp = sp.lower()
                        member = next((n for n in names if n.lower() == low_sp), None)
                    if not member:
                        continue
                    txt = _html_to_text(zf.read(member))
                    if txt.strip():
                        raw_sections.append((posixpath.basename(member), txt))
    except (zipfile.BadZipFile, OSError, KeyError, ET.ParseError) as exc:
        print(f"[ThermoKeto] EPUB illisible ({epub_path.name}) : {exc}", file=sys.stderr)
        return []

    chunked_items: list[tuple[str, str]] = []
    for sec_label, sec_text in raw_sections:
        chunks = _chunk_text(sec_text, max_chars=max_chars)
        for ci, chunk in enumerate(chunks):
            label = f"{sec_label}#{ci + 1}" if len(chunks) > 1 else sec_label
            chunked_items.append((label, chunk))

    total = len(chunked_items)
    return [
        TextUnit(index=i, total=total, label=label, text=txt, used_ocr=False)
        for i, (label, txt) in enumerate(chunked_items)
    ]


def _run_ocr_batch(ocr_bin: Path, pdf_path: Path, page_nums: list[int]) -> tuple[dict[int, str], dict[int, str]]:
    """Invoke native ocr_pdf binary on a batch of 1-indexed pages."""
    spec = ",".join(str(p) for p in page_nums)
    try:
        proc = subprocess.run(
            [str(ocr_bin), str(pdf_path), spec],
            capture_output=True,
            text=True,
            timeout=max(60, 25 * len(page_nums)),
        )
    except Exception as exc:
        return {}, {p: f"subprocess error: {exc}" for p in page_nums}

    if proc.returncode != 0:
        err = (proc.stderr or proc.stdout or f"exit {proc.returncode}").strip()
        return {}, {p: err for p in page_nums}

    try:
        payload = json.loads(proc.stdout)
    except json.JSONDecodeError as exc:
        return {}, {p: f"invalid OCR JSON: {exc}" for p in page_nums}

    pages_map = {int(k): str(v) for k, v in (payload.get("pages") or {}).items()}
    errors_map = {int(k): str(v) for k, v in (payload.get("errors") or {}).items()}
    return pages_map, errors_map


def extract_pdf_units(
    pdf_path: Path,
    rel_path: str,
    ocr_bin: Path | None,
    enable_ocr: bool,
    ocr_log_path: Path,
    start_index: int = 0,
    max_units: int | None = None,
    ocr_batch_size: int = 8,
) -> list[TextUnit]:
    """Extract per-page text from a PDF, automatically running Apple Vision OCR on scanned pages."""
    try:
        reader = PdfReader(str(pdf_path))
        if getattr(reader, "is_encrypted", False):
            try:
                reader.decrypt("")
            except Exception as exc:
                log_ocr_event(ocr_log_path, rel_path, 0, "PDF_ERROR", f"encrypted: {exc}")
                return []
        total_pages = len(reader.pages)
    except Exception as exc:
        log_ocr_event(ocr_log_path, rel_path, 0, "PDF_ERROR", str(exc)[:200])
        return []

    end_index = total_pages if max_units is None else min(total_pages, start_index + max_units)
    raw_texts: dict[int, str] = {}
    scanned_indices: list[int] = []

    for idx in range(start_index, end_index):
        try:
            txt = reader.pages[idx].extract_text() or ""
        except Exception:
            txt = ""
        raw_texts[idx] = txt
        if needs_ocr_heuristic(txt):
            scanned_indices.append(idx)

    ocr_results: dict[int, str] = {}
    if scanned_indices:
        if not enable_ocr or ocr_bin is None or not ocr_bin.exists():
            reason = "SKIPPED_NO_OCR" if not enable_ocr else "OCR_BIN_MISSING"
            for idx in scanned_indices:
                log_ocr_event(ocr_log_path, rel_path, idx + 1, reason)
        else:
            for b_start in range(0, len(scanned_indices), ocr_batch_size):
                batch_idx = scanned_indices[b_start : b_start + ocr_batch_size]
                batch_pages = [i + 1 for i in batch_idx]
                pages_map, errors_map = _run_ocr_batch(ocr_bin, pdf_path, batch_pages)
                for idx in batch_idx:
                    pnum = idx + 1
                    if pnum in errors_map:
                        log_ocr_event(ocr_log_path, rel_path, pnum, "OCR_ERROR", errors_map[pnum][:200])
                    else:
                        ocr_txt = (pages_map.get(pnum) or "").strip()
                        if len(ocr_txt) >= 30:
                            ocr_results[idx] = ocr_txt
                            log_ocr_event(ocr_log_path, rel_path, pnum, "OCR_OK", f"{len(ocr_txt)} chars")
                        else:
                            log_ocr_event(ocr_log_path, rel_path, pnum, "OCR_EMPTY", f"{len(ocr_txt)} chars")

    units: list[TextUnit] = []
    for idx in range(start_index, end_index):
        if idx in ocr_results:
            units.append(TextUnit(index=idx, total=total_pages, label=f"page {idx + 1}", text=ocr_results[idx], used_ocr=True))
        else:
            units.append(TextUnit(index=idx, total=total_pages, label=f"page {idx + 1}", text=raw_texts[idx], used_ocr=False))
    return units


# ---------------------------------------------------------------------------
# Ollama Local LLM Extraction Client
# ---------------------------------------------------------------------------

DEFAULT_OLLAMA_URL = "http://localhost:11434"
DEFAULT_PREFERRED_MODEL = "qwen2.5:7b"


def select_ollama_model(base_url: str = DEFAULT_OLLAMA_URL, preferred_model: str | None = None) -> str:
    """Query Ollama /api/tags and select the preferred or best locally installed model."""
    url = f"{base_url.rstrip('/')}/api/tags"
    req = urllib.request.Request(url, method="GET")
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            payload = json.loads(resp.read().decode("utf-8"))
    except Exception as exc:
        raise RuntimeError(
            f"Impossible de joindre Ollama sur {base_url} ({exc}). "
            "Lancez 'ollama serve' puis vérifiez vos modèles avec 'ollama list'."
        ) from exc

    models = [str(m.get("name", "")).strip() for m in (payload.get("models") or []) if m.get("name")]
    if not models:
        raise RuntimeError(
            f"Aucun modèle Ollama installé sur {base_url}. "
            "Installez-en un avec : ollama pull qwen2.5:7b"
        )

    if preferred_model:
        if preferred_model in models:
            return preferred_model
        # Match by prefix (e.g. 'qwen2.5:7b' vs 'qwen2.5:7b-instruct')
        for m in models:
            if m.startswith(preferred_model):
                return m
        return preferred_model

    general_models = [m for m in models if "embed" not in m.lower() and "coder" not in m.lower()]
    pool = general_models if general_models else [m for m in models if "embed" not in m.lower()] or models

    for target in (DEFAULT_PREFERRED_MODEL, "qwen2.5:14b", "qwen2.5:", "qwen3", "llama3.1", "llama3", "mistral", "gemma"):
        for m in pool:
            if m == target or m.startswith(target):
                return m
    return pool[0]


def build_extraction_prompt(text: str, source_name: str, notebook_tag: str) -> str:
    """Build strict French JSON extraction prompt for Ollama."""
    categories_str = " | ".join(VALID_CATEGORIES)
    illustrations_str = " | ".join(VALID_ILLUSTRATIONS)
    return (
        "Tu es un assistant culinaire expert Thermomix et alimentation cétogène.\n"
        "Analyse l'extrait de livre ci-dessous et extrais TOUTES les recettes complètes qu'il contient.\n"
        "Règles strictes :\n"
        "1. Réponds UNIQUEMENT en JSON valide de la forme : {\"recipes\": [...]}.\n"
        "2. Si l'extrait ne contient aucune recette complète (ex: introduction, sommaire, théorie, index), réponds {\"recipes\": []}.\n"
        "3. Traduis et rédige 100 % en français idiomatique et naturel (titre, noms d'ingrédients, unités et étapes) même si le livre source est en anglais ou espagnol. INTERDIT de laisser des mots anglais (pas de cup, tbsp, tsp, oz, lb, spinach, zucchini, waffles, bites, baked eggs, chicken, garlic, etc.) ; convertis les unités US en métrique français (g, ml, c. à soupe, c. à café) et °F en °C.\n"
        "4. Si la recette vient d'un livre Keto non-Thermomix, adapte les étapes au **Thermomix TM6** (bol 37°C à 120°C ou Varoma, sens inverse reverse=true à vitesse cuillère/1 pour les morceaux de viande ou légumes, fouet <= vitesse 4, mode Épi pour les pâtes), ajoute \"Adapté TM6\" dans tags, et laisse temp=\"\", speed=\"\", reverse=false pour les étapes au four, à la poêle ou au repos.\n"
        "5. Chaque recette dans \"recipes\" DOIT respecter exactement ce schéma JSON :\n"
        "{\n"
        "  \"id\": \"slug-en-minuscules-sans-accents\",\n"
        "  \"title\": \"Titre en français\",\n"
        f"  \"category\": \"{categories_str}\",\n"
        f"  \"tags\": [\"{notebook_tag}\"],\n"
        f"  \"source\": \"{source_name}\",\n"
        "  \"isKeto\": true,\n"
        "  \"isVaroma\": false,\n"
        f"  \"illustration\": \"{illustrations_str}\",\n"
        "  \"servings\": 4,\n"
        "  \"prepTimeMin\": 10,\n"
        "  \"cookTimeMin\": 20,\n"
        "  \"restTimeMin\": 0,\n"
        "  \"difficulty\": \"Facile | Moyen | Difficile\",\n"
        "  \"nutrition\": {\"calories\": 0, \"netCarbsG\": 0, \"fatG\": 0, \"proteinG\": 0},\n"
        "  \"ingredients\": [{\"section\": \"Principal\", \"name\": \"Nom\", \"qty\": 100, \"unit\": \"g\"}],\n"
        "  \"steps\": [{\"instruction\": \"Action détaillée\", \"timeSec\": 60, \"temp\": \"100°C\", \"speed\": \"2\", \"reverse\": false}]\n"
        "}\n"
        "6. N'invente pas de recette absente du texte. Utilise des nombres (pas de chaînes) pour qty, servings, prepTimeMin, cookTimeMin, restTimeMin, timeSec et nutrition.\n"
        "7. Mets isKeto=false si la recette contient du sucre, miel, farine de blé, pommes de terre, pâtes, riz, lentilles ou pain classique. Choisis une category et une illustration fidèles au plat réel (ex: soupe/velouté -> category=\"Soupes & Potages\", illustration=\"soupe\").\n\n"
        f"Livre source : {source_name} ({notebook_tag})\n"
        "--- DÉBUT EXTRAIT ---\n"
        f"{text[:4800]}\n"
        "--- FIN EXTRAIT ---\n"
    )


class OllamaParseError(RuntimeError):
    """Raised when Ollama responded over HTTP, but its JSON output could not be parsed even after salvage."""


def _salvage_recipes_from_truncated_json(text: str) -> list[dict[str, Any]]:
    """Recover complete recipe objects from a truncated '{"recipes": [{...}, {...' JSON stream."""
    m = re.search(r'"recipes"\s*:\s*\[', text)
    if not m:
        return []
    pos = m.end()
    decoder = json.JSONDecoder()
    salvaged: list[dict[str, Any]] = []
    n = len(text)
    while pos < n:
        while pos < n and text[pos] in " \t\r\n,":
            pos += 1
        if pos >= n or text[pos] != "{":
            break
        try:
            obj, next_pos = decoder.raw_decode(text, pos)
        except json.JSONDecodeError:
            break
        if isinstance(obj, dict):
            salvaged.append(obj)
        pos = next_pos
    return salvaged


def _parse_json_lenient(raw_text: str) -> Any:
    s = raw_text.strip()
    if s.startswith("```"):
        s = re.sub(r"^```(?:json)?\s*", "", s)
        s = re.sub(r"\s*```$", "", s).strip()
    try:
        return json.loads(s)
    except json.JSONDecodeError as first_err:
        start = s.find("{")
        end = s.rfind("}")
        if start != -1 and end > start:
            try:
                return json.loads(s[start : end + 1])
            except json.JSONDecodeError:
                pass
        salvaged = _salvage_recipes_from_truncated_json(s)
        if salvaged:
            return {"recipes": salvaged}
        raise first_err


def call_ollama_extract(
    text: str,
    source_name: str,
    notebook_tag: str,
    model: str,
    base_url: str = DEFAULT_OLLAMA_URL,
    timeout_sec: int = 240,
    retries: int = 2,
) -> list[dict[str, Any]]:
    """Send an excerpt to local Ollama /api/generate and return strictly normalized recipes."""
    url = f"{base_url.rstrip('/')}/api/generate"
    body = json.dumps({
        "model": model,
        "prompt": build_extraction_prompt(text, source_name, notebook_tag),
        "stream": False,
        "format": "json",
        "options": {"temperature": 0.1, "num_ctx": 4096, "num_predict": 2048},
    }).encode("utf-8")

    last_err: Exception | None = None
    parsed: Any = None
    for attempt in range(retries + 1):
        req = urllib.request.Request(
            url,
            data=body,
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=timeout_sec) as resp:
                outer = json.loads(resp.read().decode("utf-8"))
            response_text = str(outer.get("response") or "").strip()
            if not response_text:
                return []
            parsed = _parse_json_lenient(response_text)
            break
        except json.JSONDecodeError as exc:
            last_err = exc
            if attempt < retries:
                time.sleep(1.0)
            else:
                raise OllamaParseError(f"JSON Ollama invalide après {retries + 1} tentatives: {last_err}") from exc
        except Exception as exc:
            last_err = exc
            if attempt < retries:
                time.sleep(min(2.0 * (attempt + 1), 5.0))
            else:
                raise RuntimeError(f"Échec appel Ollama après {retries + 1} tentatives: {last_err}") from exc

    raw_list: list[Any] = []
    if isinstance(parsed, dict):
        if isinstance(parsed.get("recipes"), list):
            raw_list = parsed["recipes"]
        elif "title" in parsed and "ingredients" in parsed:
            raw_list = [parsed]
    elif isinstance(parsed, list):
        raw_list = parsed

    valid: list[dict[str, Any]] = []
    for item in raw_list:
        rec = normalize_recipe(item, source=source_name, notebook_tag=notebook_tag)
        if rec is not None:
            valid.append(rec)
    return valid


# ---------------------------------------------------------------------------
# Resumable CLI Pipeline
# ---------------------------------------------------------------------------


def _file_fingerprint(path: Path) -> str:
    try:
        st = path.stat()
        return f"{st.st_size}:{int(st.st_mtime)}"
    except OSError:
        return "unknown"


def _build_arg_parser() -> argparse.ArgumentParser:
    repo_root = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(
        description="ThermoKeto — Extraction itérative locale de recettes (PDF + Apple Vision OCR + EPUB + Ollama)."
    )
    parser.add_argument("--root", type=Path, default=repo_root / "tmx_pdfs", help="Dossier racine des sources (défaut: tmx_pdfs/)")
    parser.add_argument("--recipes", type=Path, default=repo_root / "thermoketo_recipes.json", help="Base JSON append-only des recettes")
    parser.add_argument("--checkpoint", type=Path, default=repo_root / "extraction_checkpoint.json", help="Fichier checkpoint de reprise")
    parser.add_argument("--ocr-log", type=Path, default=repo_root / "needs_ocr.log", help="Journal des pages/PDF nécessitant un OCR")
    parser.add_argument("--ocr-bin", type=Path, default=repo_root / "ocr_pdf", help="Chemin du binaire natif ocr_pdf")
    parser.add_argument("--source", choices=("all", "tmx", "keto"), default="all", help="Filtrer par bibliothèque (all, tmx, keto)")
    parser.add_argument("--file", dest="file_filter", default=None, help="Filtrer par sous-chaîne dans le nom de fichier")
    parser.add_argument("--limit-files", type=int, default=None, help="Nombre maximal de fichiers à traiter sur cette exécution")
    parser.add_argument("--max-units", type=int, default=None, help="Nombre maximal de pages/chapitres à traiter au total sur cette exécution")
    parser.add_argument("--model", default=None, help="Modèle Ollama à utiliser (défaut: auto qwen2.5:7b ou premier disponible)")
    parser.add_argument("--ollama-url", default=DEFAULT_OLLAMA_URL, help="URL du serveur Ollama local")
    parser.add_argument("--timeout", type=int, default=240, help="Timeout en secondes par appel Ollama (défaut: 240)")
    parser.add_argument("--no-ocr", action="store_true", help="Désactiver l'OCR natif (journalise seulement dans needs_ocr.log)")
    parser.add_argument("--no-photos", action="store_true", help="Désactiver l'extraction photo automatique à la fin de chaque livre")
    parser.add_argument("--photos-dir", type=Path, default=repo_root / "photos", help="Dossier de sortie des photos de recettes")
    parser.add_argument("--include-duplicates", action="store_true", help="Inclure les éditions/scans en doublon (par défaut automatiquement ignorés)")
    parser.add_argument("--reprocess", action="store_true", help="Retraiter les fichiers déjà marqués completed (en gardant l'append-only)")
    parser.add_argument("--dry-run", action="store_true", help="Lister et analyser les sources sans appeler Ollama ni modifier les fichiers")
    parser.add_argument("--verbose", action="store_true", help="Afficher le détail page par page")
    return parser


def run_photos_for_book(
    sf: SourceFile,
    root_dir: Path,
    recipes_path: Path,
    checkpoint_path: Path,
    photos_dir: Path,
) -> bool:
    """Invoke extract_photos.py for a single just-completed book without ever failing recipe extraction."""
    script_path = Path(__file__).resolve().parent / "extract_photos.py"
    if not script_path.is_file() or not recipes_path.is_file():
        return False
    cmd = [
        sys.executable,
        str(script_path),
        "--root", str(root_dir),
        "--recipes", str(recipes_path),
        "--checkpoint", str(checkpoint_path),
        "--photos-dir", str(photos_dir),
        "--file", sf.rel_path,
    ]
    print(f"[ThermoKeto] Extraction automatique des photos pour {sf.rel_path}...")
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=600)
        if proc.stdout.strip():
            for line in proc.stdout.strip().splitlines():
                print(f"  {line}")
        if proc.returncode != 0:
            err = (proc.stderr or f"exit {proc.returncode}").strip()
            print(f"[ThermoKeto] Avertissement extract_photos.py ({sf.rel_path}) : {err}", file=sys.stderr)
            return False
        return True
    except Exception as exc:
        print(f"[ThermoKeto] Avertissement extract_photos.py ({sf.rel_path}) : {exc}", file=sys.stderr)
        return False


def run_pipeline(argv: list[str] | None = None) -> int:
    parser = _build_arg_parser()
    args = parser.parse_args(argv)

    raw_files = discover_source_files(args.root, source_filter=args.source, name_filter=args.file_filter)
    skipped_dups: list[tuple[SourceFile, str]] = []
    if args.include_duplicates:
        files = raw_files
    else:
        files, skipped_dups = deduplicate_source_files(raw_files)

    if args.limit_files is not None:
        files = files[: max(0, args.limit_files)]

    dup_msg = f" ({len(skipped_dups)} doublon(s) ignoré(s))" if skipped_dups else ""
    print(f"[ThermoKeto] {len(files)} livre(s) unique(s) à traiter sur {len(raw_files)} découvert(s){dup_msg} (source={args.source}).")
    if not files:
        return 0

    checkpoint = load_checkpoint(args.checkpoint)

    if args.dry_run:
        for sf in files:
            cp_entry = checkpoint.get(sf.rel_path) or {}
            status = cp_entry.get("status", "pending")
            print(f"  - [{sf.kind:9s}] [{status:11s}] {sf.rel_path} ({sf.notebook_tag})")
        if skipped_dups:
            print(f"\n[ThermoKeto] {len(skipped_dups)} doublon(s) automatiquement écarté(s) :")
            for sf, reason in skipped_dups:
                print(f"  - [SKIP DUP] {sf.rel_path} ({reason})")
        return 0

    try:
        model = select_ollama_model(args.ollama_url, preferred_model=args.model)
    except RuntimeError as exc:
        print(f"[ThermoKeto] Erreur : {exc}", file=sys.stderr)
        return 1

    print(f"[ThermoKeto] Modèle Ollama actif : {model} | OCR natif : {'OFF' if args.no_ocr else 'ON'}")

    stop_requested = False
    prev_sigint = signal.getsignal(signal.SIGINT)
    prev_sigterm = signal.getsignal(signal.SIGTERM)

    def _handle_stop(signum: int, _frame: Any) -> None:
        nonlocal stop_requested
        stop_requested = True
        print("\n[ThermoKeto] Arrêt demandé — sauvegarde propre de l'unité en cours...", file=sys.stderr)

    signal.signal(signal.SIGINT, _handle_stop)
    signal.signal(signal.SIGTERM, _handle_stop)

    units_processed_total = 0
    recipes_added_total = 0
    ollama_aborted = False
    consecutive_ollama_errors = 0
    pdf_chunk_size = 8

    try:
        for sf in files:
            if stop_requested or ollama_aborted:
                break
            if args.max_units is not None and units_processed_total >= args.max_units:
                break

            cp_entry = checkpoint.get(sf.rel_path) or {}
            if not args.reprocess and cp_entry.get("status") == "completed":
                if args.verbose:
                    print(f"[SKIP] Déjà terminé : {sf.rel_path}")
                continue

            start_idx = 0 if args.reprocess else int(cp_entry.get("last_unit_index", -1)) + 1
            remaining_budget = None if args.max_units is None else max(0, args.max_units - units_processed_total)
            if remaining_budget == 0:
                break

            print(f"\n[LIVRE] {sf.rel_path} ({sf.kind}, reprise à l'unité {start_idx})")

            ocr_pages: list[int] = list(cp_entry.get("ocr_pages") or [])
            file_recipes = int(cp_entry.get("recipes_extracted", 0))
            consumed_continuation_index: int | None = None

            all_epub_units: list[TextUnit] = []
            if sf.kind != "pdf":
                all_epub_units = extract_epub_units(sf.abs_path)
                unit_batches: list[tuple[list[TextUnit], int]] = []
                remaining_epub = [u for u in all_epub_units if u.index >= start_idx]
                if remaining_epub:
                    unit_batches.append((remaining_epub, len(remaining_epub)))
            else:
                unit_batches = []

            def _process_batch(units_batch: list[TextUnit], process_count: int) -> bool:
                """Process up to process_count items from units_batch. Returns False to stop file."""
                nonlocal units_processed_total, recipes_added_total, consecutive_ollama_errors, ollama_aborted, file_recipes, consumed_continuation_index
                total_units = units_batch[0].total
                for pos in range(min(process_count, len(units_batch))):
                    unit = units_batch[pos]
                    if stop_requested or ollama_aborted:
                        return False
                    if args.max_units is not None and units_processed_total >= args.max_units:
                        return False

                    if unit.used_ocr and (unit.index + 1) not in ocr_pages:
                        ocr_pages.append(unit.index + 1)

                    if sf.kind == "pdf" and consumed_continuation_index == unit.index:
                        consumed_continuation_index = None
                        if args.verbose:
                            print(f"  [{unit.label}/{total_units}] Ignoré (suite déjà fusionnée avec la page précédente)")
                    else:
                        excerpt = unit.text
                        paired_next_index: int | None = None
                        if sf.kind == "pdf" and pos + 1 < len(units_batch):
                            nxt = units_batch[pos + 1]
                            if should_pair_next_pdf_page(unit.text, nxt.text):
                                excerpt = f"{excerpt}\n\n--- SUITE PAGE SUIVANTE ---\n\n{nxt.text}"
                                paired_next_index = nxt.index

                        if is_likely_recipe_text(excerpt):
                            try:
                                extracted = call_ollama_extract(
                                    text=excerpt,
                                    source_name=sf.source_name,
                                    notebook_tag=sf.notebook_tag,
                                    model=model,
                                    base_url=args.ollama_url,
                                    timeout_sec=args.timeout,
                                )
                                consecutive_ollama_errors = 0
                                if paired_next_index is not None:
                                    consumed_continuation_index = paired_next_index
                                if extracted:
                                    added_here, dup_here = append_recipes_atomic(args.recipes, extracted)
                                    file_recipes += added_here
                                    recipes_added_total += added_here
                                    if args.verbose or added_here > 0:
                                        titles = ", ".join(r["title"] for r in extracted[:3])
                                        print(f"  [{unit.label}/{total_units}] +{added_here} recette(s) ({dup_here} doublon(s)) : {titles}")
                            except OllamaParseError as exc:
                                consecutive_ollama_errors = 0
                                print(f"  [{unit.label}/{total_units}] JSON non exploitable ignoré : {exc}", file=sys.stderr)
                            except Exception as exc:
                                consecutive_ollama_errors += 1
                                print(f"  [{unit.label}/{total_units}] Erreur Ollama : {exc}", file=sys.stderr)
                                # Do NOT advance checkpoint past a failed transport unit; abort cleanly to prevent data loss
                                ollama_aborted = True
                                return False
                        elif args.verbose:
                            print(f"  [{unit.label}/{total_units}] Ignoré (hors recette)")

                    units_processed_total += 1
                    is_done = unit.index >= total_units - 1
                    checkpoint[sf.rel_path] = {
                        "status": "completed" if is_done else "in_progress",
                        "fingerprint": _file_fingerprint(sf.abs_path),
                        "total_units": total_units,
                        "last_unit_index": unit.index,
                        "ocr_pages": sorted(set(ocr_pages)),
                        "recipes_extracted": file_recipes,
                        "updated_at": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
                    }
                    save_checkpoint_atomic(args.checkpoint, checkpoint)
                return True

            if sf.kind == "pdf":
                cursor = start_idx
                saw_any = False
                while not stop_requested and not ollama_aborted:
                    rem = None if args.max_units is None else max(0, args.max_units - units_processed_total)
                    if rem == 0:
                        break
                    step_count = pdf_chunk_size if rem is None else min(pdf_chunk_size, rem)
                    # Fetch +1 lookahead page for 2-page sliding window without OCRing the entire PDF eagerly
                    batch = extract_pdf_units(
                        sf.abs_path,
                        rel_path=sf.rel_path,
                        ocr_bin=args.ocr_bin,
                        enable_ocr=not args.no_ocr,
                        ocr_log_path=args.ocr_log,
                        start_index=cursor,
                        max_units=step_count + 1,
                    )
                    if not batch:
                        if not saw_any:
                            checkpoint[sf.rel_path] = {
                                "status": "error",
                                "fingerprint": _file_fingerprint(sf.abs_path),
                                "total_units": cp_entry.get("total_units", 0),
                                "last_unit_index": cp_entry.get("last_unit_index", -1),
                                "ocr_pages": sorted(set(ocr_pages)),
                                "recipes_extracted": file_recipes,
                                "updated_at": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
                            }
                            save_checkpoint_atomic(args.checkpoint, checkpoint)
                        break
                    saw_any = True
                    to_process = min(step_count, len(batch))
                    keep_going = _process_batch(batch, to_process)
                    if not keep_going:
                        break
                    last_done = batch[to_process - 1].index
                    if last_done >= batch[0].total - 1:
                        break
                    cursor = last_done + 1
            else:
                if not unit_batches:
                    epub_status = "completed" if (all_epub_units and start_idx >= len(all_epub_units)) else "error"
                    checkpoint[sf.rel_path] = {
                        "status": epub_status,
                        "fingerprint": _file_fingerprint(sf.abs_path),
                        "total_units": cp_entry.get("total_units", 0),
                        "last_unit_index": cp_entry.get("last_unit_index", -1),
                        "ocr_pages": sorted(set(ocr_pages)),
                        "recipes_extracted": file_recipes,
                        "updated_at": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
                    }
                    save_checkpoint_atomic(args.checkpoint, checkpoint)
                    continue
                for batch, count in unit_batches:
                    if not _process_batch(batch, count):
                        break

            final_cp = checkpoint.get(sf.rel_path) or {}
            if (
                not args.no_photos
                and not stop_requested
                and not ollama_aborted
                and final_cp.get("status") == "completed"
                and int(final_cp.get("recipes_extracted", 0)) > 0
            ):
                run_photos_for_book(sf, args.root, args.recipes, args.checkpoint, args.photos_dir)
    finally:
        signal.signal(signal.SIGINT, prev_sigint)
        signal.signal(signal.SIGTERM, prev_sigterm)

    if ollama_aborted:
        print(
            f"\n[ThermoKeto] Arrêté sur erreur Ollama (checkpoint préservé) : "
            f"{units_processed_total} unité(s) traitée(s), +{recipes_added_total} nouvelle(s) recette(s).",
            file=sys.stderr,
        )
        return 2

    print(
        f"\n[ThermoKeto] Terminé ({'interrompu proprement' if stop_requested else 'OK'}) : "
        f"{units_processed_total} unité(s) traitée(s), +{recipes_added_total} nouvelle(s) recette(s)."
    )
    return 130 if stop_requested else 0


if __name__ == "__main__":
    sys.exit(run_pipeline())
