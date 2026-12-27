#!/usr/bin/env python3
"""ThermoKeto — Thermomix TM6 recipe adaptation pipeline for non-Thermomix Keto recipes.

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

TM6_TAG = "Adapté TM6"


def sanitize_tm6_step(step: dict[str, Any]) -> dict[str, Any]:
    """Enforce mechanical Thermomix TM6 safety bounds on a single step."""
    cleaned = {
        "instruction": str(step.get("instruction") or "").strip(),
        "timeSec": er._to_int(step.get("timeSec", 0), default=0, minimum=0),
        "temp": str(step.get("temp") or "").strip(),
        "speed": str(step.get("speed") if step.get("speed") is not None else "").strip(),
        "reverse": er._to_bool(step.get("reverse", False), default=False),
    }

    temp_low = cleaned["temp"].lower()
    if temp_low:
        if "varoma" in temp_low:
            cleaned["temp"] = "Varoma"
        else:
            m_temp = re.search(r"(\d+(?:[.,]\d+)?)", temp_low)
            if m_temp:
                deg = float(m_temp.group(1).replace(",", "."))
                # Convert accidental Fahrenheit to Celsius first if >= 250
                if "f" in temp_low and deg >= 200:
                    deg = (deg - 32.0) * 5.0 / 9.0
                # TM6 manual bowl max is 120°C; higher temperatures belong to oven/airfryer/grill
                if deg > 120.0:
                    cleaned["temp"] = ""
                    cleaned["speed"] = ""
                    cleaned["reverse"] = False
                elif deg < 37.0:
                    cleaned["temp"] = ""
                else:
                    cleaned["temp"] = f"{int(round(deg))}°C"
            else:
                cleaned["temp"] = ""

    # Butterfly whisk (fouet) safety cap: max speed 4 on TM6
    instr_low = er.slugify(cleaned["instruction"])
    if "fouet" in instr_low and cleaned["speed"]:
        m_spd = re.search(r"(\d+(?:[.,]\d+)?)", cleaned["speed"])
        if m_spd:
            spd_val = float(m_spd.group(1).replace(",", "."))
            if spd_val > 4.0:
                cleaned["speed"] = "4"

    # Oven/grill/pan step with no TM6 bowl action should not carry fake speeds
    if not cleaned["temp"] and cleaned["speed"] and any(
        k in instr_low for k in ("enfourner", "au-four", "prechauffer-le-four", "refrigerateur", "laisser-reposer")
    ) and "bol" not in instr_low:
        cleaned["speed"] = ""
        cleaned["reverse"] = False

    return cleaned


def needs_tm6_adaptation(recipe: dict[str, Any]) -> bool:
    """Return True if a Notebook Keto recipe has no Thermomix bowl settings and hasn't been adapted yet."""
    tags_low = {str(t).strip().lower() for t in (recipe.get("tags") or [])}
    if TM6_TAG.lower() in tags_low:
        return False
    if "notebook tmx" in tags_low:
        return False
    steps = recipe.get("steps") or []
    has_any_dial = any(bool(str(s.get("temp") or "").strip() or str(s.get("speed") or "").strip()) for s in steps)
    return not has_any_dial


def _build_tm6_adaptation_prompt(recipe: dict[str, Any]) -> str:
    compact = {
        "title": recipe["title"],
        "servings": recipe["servings"],
        "ingredients": recipe["ingredients"],
        "steps": recipe["steps"],
    }
    return (
        "Tu es un chef conseiller expert **Thermomix TM6** et cuisine cétogène.\n"
        "Adapte intelligemment les étapes de cette recette pour le **Thermomix TM6** en français naturel.\n"
        "Règles mécaniques strictes du Thermomix TM6 :\n"
        "1. Réponds UNIQUEMENT en JSON valide de la forme : {\"steps\": [{\"instruction\": \"...\", \"timeSec\": 60, \"temp\": \"100°C\", \"speed\": \"2\", \"reverse\": false}]}.\n"
        "2. Températures bol TM6 autorisées : \"37°C\" à \"120°C\", \"Varoma\", ou \"\" (si sans chauffe ou étape hors bol).\n"
        "3. Vitesses bol TM6 autorisées : \"cuillère\", \"0.5\" à \"10\", \"Épi\" (pétrissage), \"Turbo\", ou \"\" (étape hors bol).\n"
        "4. Sécurité mécanique OBLIGATOIRE :\n"
        "   - Utilise \"reverse\": true (sens inverse) avec vitesse \"cuillère\" ou \"1\" dès que tu mijotes/mélanges des morceaux de viande, volaille, poisson ou légumes entiers pour ne pas les hacher.\n"
        "   - Si une étape utilise le **fouet** (blancs en neige, chantilly, sauce hollandaise/émulsion), la vitesse ne doit JAMAIS dépasser \"4\".\n"
        "   - Utilise le bol TM6 pour tout ce qui s'y fait mieux : hacher (5 sec / vit. 5), rissoler oignons/légumes (120°C / vit. 1), soupes/veloutés (100°C puis mixer vit. 8–10), cuisson vapeur (Varoma / vit. 1), sauces/mayonnaises/pestos/houmous, pâtes (Épi ou vit. 4–5), mijotés (98°C–100°C / sens inverse).\n"
        "   - Pour les étapes qui restent au four, à la poêle, au gril ou au réfrigérateur (ex: enfourner à 180°C, griller un steak, reposer au frais), garde temp=\"\", speed=\"\", reverse=false et indique clairement la température du four dans le texte de l'instruction.\n"
        "5. Rédige 100 % en français idiomatique, concis et pratique pour cuisiner.\n\n"
        f"Recette à adapter au TM6 :\n{json.dumps(compact, ensure_ascii=False)}\n"
    )


def adapt_recipe_to_tm6(
    recipe: dict[str, Any],
    model: str,
    base_url: str = er.DEFAULT_OLLAMA_URL,
    timeout_sec: int = 180,
) -> dict[str, Any]:
    """Adapt a recipe's steps for Thermomix TM6 via local Ollama and enforce TM6 safety guards."""
    url = f"{base_url.rstrip('/')}/api/generate"
    body = json.dumps({
        "model": model,
        "prompt": _build_tm6_adaptation_prompt(recipe),
        "stream": False,
        "format": "json",
        "options": {"temperature": 0.15, "num_ctx": 4096, "num_predict": 1600},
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
    if not isinstance(parsed, dict) or not isinstance(parsed.get("steps"), list) or not parsed["steps"]:
        raise ValueError("Réponse TM6 sans liste d'étapes valide")

    new_steps: list[dict[str, Any]] = []
    for st in parsed["steps"]:
        if not isinstance(st, dict) or not str(st.get("instruction") or "").strip():
            continue
        new_steps.append(sanitize_tm6_step(st))

    if not new_steps:
        raise ValueError("Aucune étape exploitable après nettoyage TM6")

    candidate = json.loads(json.dumps(recipe))
    candidate["steps"] = new_steps

    uses_varoma = any(s["temp"] == "Varoma" or "varoma" in s["instruction"].lower() for s in new_steps)
    candidate["isVaroma"] = bool(candidate.get("isVaroma", False)) or uses_varoma

    tags = list(candidate.get("tags") or [])
    low_tags = {t.lower() for t in tags}
    if TM6_TAG.lower() not in low_tags:
        tags.append(TM6_TAG)
    if candidate["isVaroma"] and "varoma" not in low_tags:
        tags.append("Varoma")
    candidate["tags"] = tags

    errs = er.validate_recipe(candidate)
    if errs:
        raise ValueError(f"Recette adaptée TM6 invalide : {errs}")
    return candidate


def run_adapt(argv: list[str] | None = None) -> int:
    repo_root = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(description="ThermoKeto — Adaptation Thermomix TM6 des recettes Keto.")
    parser.add_argument("--recipes", type=Path, default=repo_root / "thermoketo_recipes.json")
    parser.add_argument("--limit", type=int, default=None, help="Nombre maximal de recettes à adapter sur cette exécution")
    parser.add_argument("--model", default=None, help="Modèle Ollama à utiliser")
    parser.add_argument("--ollama-url", default=er.DEFAULT_OLLAMA_URL)
    parser.add_argument("--timeout", type=int, default=180)
    parser.add_argument("--verbose", action="store_true")
    args = parser.parse_args(argv)

    recipes = er.load_recipes(args.recipes)
    if not recipes:
        print("[ThermoKeto-TM6] Base vide.")
        return 0

    pending = [i for i, r in enumerate(recipes) if needs_tm6_adaptation(r)]
    print(f"[ThermoKeto-TM6] {len(pending)} recette(s) Keto sans réglages TM6 à adapter sur {len(recipes)}.")
    if not pending:
        return 0

    try:
        model = er.select_ollama_model(args.ollama_url, preferred_model=args.model)
    except RuntimeError as exc:
        print(f"[ThermoKeto-TM6] Erreur Ollama : {exc}", file=sys.stderr)
        return 1

    print(f"[ThermoKeto-TM6] Adaptation TM6 via Ollama ({model})...")

    stop_requested = False
    prev_sigint = signal.getsignal(signal.SIGINT)
    prev_sigterm = signal.getsignal(signal.SIGTERM)

    def _handle_stop(_signum: int, _frame: Any) -> None:
        nonlocal stop_requested
        stop_requested = True
        print("\n[ThermoKeto-TM6] Arrêt demandé — sauvegarde de la recette en cours...", file=sys.stderr)

    signal.signal(signal.SIGINT, _handle_stop)
    signal.signal(signal.SIGTERM, _handle_stop)

    adapted = 0
    targets = pending[: args.limit] if args.limit is not None else pending

    try:
        for pos, idx in enumerate(targets, 1):
            if stop_requested:
                break
            rec = recipes[idx]
            try:
                updated = adapt_recipe_to_tm6(rec, model=model, base_url=args.ollama_url, timeout_sec=args.timeout)
                recipes[idx] = updated
                er._atomic_write_json(args.recipes, recipes)
                adapted += 1
                if args.verbose:
                    dials = sum(1 for s in updated["steps"] if s["temp"] or s["speed"])
                    print(f"  [{pos}/{len(targets)}] {updated['title']} -> {len(updated['steps'])} étapes ({dials} réglages TM6)")
            except Exception as exc:
                print(f"  [{pos}/{len(targets)}] Ignoré ({rec['title']}) : {exc}", file=sys.stderr)
                time.sleep(0.5)
    finally:
        signal.signal(signal.SIGINT, prev_sigint)
        signal.signal(signal.SIGTERM, prev_sigterm)

    print(f"[ThermoKeto-TM6] Terminé : {adapted}/{len(targets)} recette(s) adaptées au Thermomix TM6.")
    return 130 if stop_requested else 0


if __name__ == "__main__":
    sys.exit(run_adapt())
