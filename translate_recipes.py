#!/usr/bin/env python3
"""ThermoKeto — French translation & metric unit normalization pass for thermoketo_recipes.json.

Copyright (c) 2026 Arnaud B.
Licensed under GNU General Public License v3.0 (GPL-3.0).
"""

from __future__ import annotations

import argparse
import json
import re
import signal
import sys
import time
import urllib.request
from pathlib import Path
from typing import Any

import extract_recipes as er

# Unambiguously English culinary/instruction words (excluding French cognates like 'pour', 'minutes', 'place', 'bacon')
_ENGLISH_DETECT_RE = re.compile(
    r"\b("
    r"the|with|and|from|into|until|then|over|about|each|while|before|after|"
    r"cup|cups|tbsp|tsp|tablespoon|tablespoons|teaspoon|teaspoons|oz|ounce|ounces|lb|lbs|pound|pounds|"
    r"chicken|beef|pork|salmon|shrimp|eggs|butter|cheese|cream|spinach|zucchini|garlic|onion|salt|pepper|"
    r"bake|baked|cook|stir|heat|preheat|oven|skillet|pan|serve|sliced|chopped|minced|melted|whisk|"
    r"add|combine|sprinkle|remove|golden|brown|tender|fresh|ground|dried|coconut|almond|eggplant|"
    r"arugula|lettuce|sausage|turkey|lamb|duck|wings|pancakes|waffles|soup|salad|stew|roast|grilled|"
    r"fried|steamed|wholesome|chunky|monkey|barbecued|smokies|hash|pulled|boats|bites|crust|dip|trail|"
    r"breakfast|lunch|dinner|casserole|patties|zoodles|zoodle|chaffle|noatmeal|cheesy|crispy|creamy|"
    r"spicy|sweet|savory|healthy|easy|quick|low-carb|keto-friendly|skewer|skewers|stuffed|wrapped"
    r")\b",
    re.IGNORECASE,
)

# Quick safe deterministic typo / Franglais fixes applied before any LLM call
_SAFE_TEXT_FIXES: tuple[tuple[re.Pattern[str], str], ...] = (
    (re.compile(r"\bAgnneau\b"), "Agneau"),
    (re.compile(r"\bagnneau\b"), "agneau"),
    (re.compile(r"\bGêteau\b"), "Gâteau"),
    (re.compile(r"\bgêteau\b"), "gâteau"),
    (re.compile(r"\bchêve\b", re.IGNORECASE), "chèvre"),
    (re.compile(r"\bBéurre\b"), "Beurre"),
    (re.compile(r"\bràpé\b"), "râpé"),
    (re.compile(r"\barugule\b", re.IGNORECASE), "roquette"),
    (re.compile(r"\bspinach\b", re.IGNORECASE), "épinards"),
    (re.compile(r"\bzucchini\b", re.IGNORECASE), "courgette"),
    (re.compile(r"\balmond flour\b", re.IGNORECASE), "poudre d'amande"),
    (re.compile(r"\bheavy cream\b", re.IGNORECASE), "crème liquide entière"),
    (re.compile(r"\bcream cheese\b", re.IGNORECASE), "fromage frais"),
    (re.compile(r"\bsea salt\b", re.IGNORECASE), "sel de mer"),
    (re.compile(r"\bblack pepper\b", re.IGNORECASE), "poivre noir"),
    (re.compile(r"\bolive oil\b", re.IGNORECASE), "huile d'olive"),
    (re.compile(r"\bgarlic powder\b", re.IGNORECASE), "ail en poudre"),
    (re.compile(r"\bgarlic\b", re.IGNORECASE), "ail"),
)


def _apply_safe_text_fixes(text: str) -> str:
    out = text
    for pat, repl in _SAFE_TEXT_FIXES:
        out = pat.sub(repl, out)
    # Convert Fahrenheit references like "350°F" or "400 °F" -> Celsius
    def _f_to_c(m: re.Match[str]) -> str:
        f_val = int(m.group(1))
        c_val = int(round(((f_val - 32) * 5.0 / 9.0) / 5.0) * 5)
        return f"{c_val}°C"

    out = re.sub(r"\b(\d{3})\s*°\s*F\b", _f_to_c, out)
    return out


def clean_recipe_deterministic(recipe: dict[str, Any]) -> tuple[dict[str, Any], bool]:
    """Apply instant deterministic French unit conversion, bogus-tag stripping, and typo fixes."""
    updated = json.loads(json.dumps(recipe))
    updated["title"] = _apply_safe_text_fixes(str(updated.get("title", "")))

    for ing in updated.get("ingredients") or []:
        ing["name"] = _apply_safe_text_fixes(str(ing.get("name", "")))
        qty, unit = er._normalize_unit_and_qty(ing.get("qty", 0), str(ing.get("unit", "")))
        ing["qty"] = qty
        ing["unit"] = unit

    for st in updated.get("steps") or []:
        st["instruction"] = _apply_safe_text_fixes(str(st.get("instruction", "")))
        if st.get("temp"):
            st["temp"] = _apply_safe_text_fixes(str(st["temp"]))

    # Strip bogus copied tags
    is_varoma = bool(updated.get("isVaroma", False))
    category = str(updated.get("category", ""))
    cleaned_tags: list[str] = []
    seen: set[str] = set()
    for t in updated.get("tags") or []:
        ts = str(t).strip()
        low = ts.lower()
        if not ts:
            continue
        if low == "varoma" and not is_varoma:
            continue
        if low == "desserts" and category != "Gâteaux & Desserts Classiques":
            continue
        if low not in seen:
            seen.add(low)
            cleaned_tags.append(ts)
    updated["tags"] = cleaned_tags

    # Fix hallucinated fish illustration on meat/poultry/pork dishes
    updated["illustration"] = er._infer_illustration(
        updated.get("illustration"),
        category,
        updated["title"],
        updated.get("ingredients"),
    )

    changed = updated != recipe
    return updated, changed


def needs_french_translation(recipe: dict[str, Any]) -> bool:
    """Return True if a recipe still contains English/Franglais words in title, ingredients, or steps."""
    parts = [str(recipe.get("title") or "")]
    for ing in recipe.get("ingredients") or []:
        parts.append(str(ing.get("section") or ""))
        parts.append(str(ing.get("name") or ""))
        parts.append(str(ing.get("unit") or ""))
    for st in recipe.get("steps") or []:
        parts.append(str(st.get("instruction") or ""))
    blob = " ".join(parts)
    return bool(_ENGLISH_DETECT_RE.search(blob))


def _build_translation_prompt(recipe: dict[str, Any]) -> str:
    compact = {
        "title": recipe["title"],
        "ingredients": recipe["ingredients"],
        "steps": recipe["steps"],
    }
    return (
        "Tu es un traducteur culinaire français expert Thermomix.\n"
        "Traduis intégralement la recette JSON ci-dessous en français idiomatique, naturel et sans AUCUN anglicisme.\n"
        "Règles strictes :\n"
        "1. Réponds UNIQUEMENT avec un objet JSON contenant exactement les 3 clés : \"title\", \"ingredients\", \"steps\".\n"
        "2. Traduis le titre, les sections et noms d'ingrédients, les unités (g, ml, c. à soupe, c. à café, pièce, gousse, pincée) et toutes les instructions en français naturel (ex: Waffles -> Gaufres, Bites -> Bouchées, Boats -> Barquettes, Hash browns -> Galettes dorées, Pulled Pork -> Porc effiloché, Lettuce Wrap -> Wraps de laitue, Baked Eggs -> Œufs cocotte, Pancakes -> Crêpes).\n"
        "3. Conserve exactement le même nombre d'ingrédients et d'étapes, ainsi que les champs numériques (qty, timeSec, temp, speed, reverse).\n"
        "4. Ne laisse aucun mot anglais ni unité impériale (cup, tbsp, tsp, oz, lb, °F).\n\n"
        f"Recette à traduire :\n{json.dumps(compact, ensure_ascii=False)}\n"
    )


def translate_recipe_with_ollama(
    recipe: dict[str, Any],
    model: str,
    base_url: str = er.DEFAULT_OLLAMA_URL,
    timeout_sec: int = 180,
) -> dict[str, Any]:
    """Translate a single recipe's title, ingredients, and steps to idiomatic French via local Ollama."""
    url = f"{base_url.rstrip('/')}/api/generate"
    body = json.dumps({
        "model": model,
        "prompt": _build_translation_prompt(recipe),
        "stream": False,
        "format": "json",
        "options": {"temperature": 0.1, "num_ctx": 4096, "num_predict": 1600},
    }).encode("utf-8")

    req = urllib.request.Request(
        url,
        data=body,
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=timeout_sec) as resp:
        outer = json.loads(resp.read().decode("utf-8"))

    raw_text = str(outer.get("response") or "").strip()
    parsed = er._parse_json_lenient(raw_text)
    if not isinstance(parsed, dict):
        raise ValueError("Réponse Ollama non-objet")

    candidate = json.loads(json.dumps(recipe))
    new_title = str(parsed.get("title") or "").strip()
    if new_title:
        candidate["title"] = new_title

    raw_ings = parsed.get("ingredients")
    if isinstance(raw_ings, list) and raw_ings:
        new_ings: list[dict[str, Any]] = []
        for idx, item in enumerate(raw_ings):
            if not isinstance(item, dict) or not str(item.get("name") or "").strip():
                continue
            orig = recipe["ingredients"][idx] if idx < len(recipe["ingredients"]) else {}
            qty = er._to_number(item.get("qty", orig.get("qty", 0)))
            unit = str(item.get("unit") if item.get("unit") is not None else orig.get("unit", "")).strip()
            qty, unit = er._normalize_unit_and_qty(qty, unit)
            sec = str(item.get("section") or orig.get("section") or "Principal").strip() or "Principal"
            new_ings.append({"section": sec, "name": str(item["name"]).strip(), "qty": qty, "unit": unit})
        if new_ings:
            candidate["ingredients"] = new_ings

    raw_steps = parsed.get("steps")
    if isinstance(raw_steps, list) and raw_steps:
        new_steps: list[dict[str, Any]] = []
        for idx, st in enumerate(raw_steps):
            if not isinstance(st, dict) or not str(st.get("instruction") or "").strip():
                continue
            orig_st = recipe["steps"][idx] if idx < len(recipe["steps"]) else {}
            new_steps.append({
                "instruction": str(st["instruction"]).strip(),
                "timeSec": er._to_int(st.get("timeSec", orig_st.get("timeSec", 0)), default=0, minimum=0),
                "temp": str(st.get("temp") if st.get("temp") is not None else orig_st.get("temp", "")).strip(),
                "speed": str(st.get("speed") if st.get("speed") is not None else orig_st.get("speed", "")).strip(),
                "reverse": er._to_bool(st.get("reverse", orig_st.get("reverse", False)), default=False),
            })
        if new_steps:
            candidate["steps"] = new_steps

    candidate, _ = clean_recipe_deterministic(candidate)
    # Preserve original id so saved favorites never break
    candidate["id"] = recipe["id"]
    errs = er.validate_recipe(candidate)
    if errs:
        raise ValueError(f"Recette traduite invalide : {errs}")
    return candidate


def run_translate(argv: list[str] | None = None) -> int:
    repo_root = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(description="ThermoKeto — Traduction en français des recettes de thermoketo_recipes.json.")
    parser.add_argument("--recipes", type=Path, default=repo_root / "thermoketo_recipes.json")
    parser.add_argument("--deterministic-only", action="store_true", help="Appliquer uniquement les conversions d'unités et corrections rapides (sans Ollama)")
    parser.add_argument("--limit", type=int, default=None, help="Nombre maximal de recettes à traduire via Ollama")
    parser.add_argument("--model", default=None, help="Modèle Ollama à utiliser")
    parser.add_argument("--ollama-url", default=er.DEFAULT_OLLAMA_URL)
    parser.add_argument("--timeout", type=int, default=180)
    parser.add_argument("--verbose", action="store_true")
    args = parser.parse_args(argv)

    recipes = er.load_recipes(args.recipes)
    if not recipes:
        print("[ThermoKeto-FR] Base vide, rien à traduire.")
        return 0

    # Pass 1: instant deterministic cleanup (US units -> metric FR, bogus tags, typos)
    det_changes = 0
    for idx, rec in enumerate(recipes):
        cleaned, changed = clean_recipe_deterministic(rec)
        if changed and not er.validate_recipe(cleaned):
            recipes[idx] = cleaned
            det_changes += 1
    if det_changes > 0:
        er._atomic_write_json(args.recipes, recipes)
    print(f"[ThermoKeto-FR] Nettoyage rapide (unités FR/tags/typos) : {det_changes} recette(s) améliorée(s) sur {len(recipes)}.")

    pending_indices = [i for i, r in enumerate(recipes) if needs_french_translation(r)]
    print(f"[ThermoKeto-FR] {len(pending_indices)} recette(s) contiennent encore de l'anglais/franglais.")

    if args.deterministic_only or not pending_indices:
        return 0

    try:
        model = er.select_ollama_model(args.ollama_url, preferred_model=args.model)
    except RuntimeError as exc:
        print(f"[ThermoKeto-FR] Erreur Ollama : {exc}", file=sys.stderr)
        return 1

    print(f"[ThermoKeto-FR] Traduction via Ollama ({model})...")

    stop_requested = False
    prev_sigint = signal.getsignal(signal.SIGINT)
    prev_sigterm = signal.getsignal(signal.SIGTERM)

    def _handle_stop(_signum: int, _frame: Any) -> None:
        nonlocal stop_requested
        stop_requested = True
        print("\n[ThermoKeto-FR] Arrêt demandé — fin de la recette en cours...", file=sys.stderr)

    signal.signal(signal.SIGINT, _handle_stop)
    signal.signal(signal.SIGTERM, _handle_stop)

    translated_count = 0
    target_indices = pending_indices[: args.limit] if args.limit is not None else pending_indices

    try:
        for pos, idx in enumerate(target_indices, 1):
            if stop_requested:
                break
            rec = recipes[idx]
            old_title = rec["title"]
            try:
                new_rec = translate_recipe_with_ollama(rec, model=model, base_url=args.ollama_url, timeout_sec=args.timeout)
                recipes[idx] = new_rec
                er._atomic_write_json(args.recipes, recipes)
                translated_count += 1
                if args.verbose or new_rec["title"] != old_title:
                    print(f"  [{pos}/{len(target_indices)}] {old_title} -> {new_rec['title']}")
            except Exception as exc:
                print(f"  [{pos}/{len(target_indices)}] Ignoré ({old_title}) : {exc}", file=sys.stderr)
                time.sleep(0.5)
    finally:
        signal.signal(signal.SIGINT, prev_sigint)
        signal.signal(signal.SIGTERM, prev_sigterm)

    print(f"[ThermoKeto-FR] Terminé : {translated_count}/{len(target_indices)} recette(s) traduites en français.")
    return 130 if stop_requested else 0


if __name__ == "__main__":
    sys.exit(run_translate())
