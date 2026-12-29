#!/usr/bin/env python3
"""ThermoKeto — Deduplicate near-duplicate recipes in thermoketo_recipes.json.

Merges exact canonical-title duplicates (plurals, articles, accents, St/Saint, old EN vs FR slugs)
and same-source typo/abbreviated duplicates confirmed by high ingredient overlap, always keeping
the richest/cleanest copy and migrating any associated photo in photos/manifest.json.
"""

from __future__ import annotations

import argparse
import difflib
import json
import os
import shutil
import sys
from pathlib import Path
from typing import Any

import extract_recipes as er

canonical_recipe_title_key = er.canonical_recipe_title_key

_ING_STOPWORDS = {
    "de", "du", "des", "la", "le", "les", "un", "une", "au", "aux", "et", "en", "pour",
    "sel", "poivre", "eau", "frais", "fraiche", "moulu", "hache", "rape", "coupe",
    "gros", "petit", "petite", "moyen", "moyenne", "environ", "selon", "gout", "pincee",
}

_GENERIC_DISH_WORDS = {
    "sauce", "soupe", "potage", "veloute", "creme", "salade", "tarte", "quiche", "gratin",
    "gateau", "cake", "mousse", "pudding", "puree", "frittata", "poulet", "porc", "boeuf",
    "saumon", "poisson", "legume", "pain", "plat", "recette", "broth", "bouillon",
}


def _ingredient_tokens(recipe: dict[str, Any]) -> set[str]:
    toks: set[str] = set()
    for ing in recipe.get("ingredients") or []:
        if not isinstance(ing, dict):
            continue
        name = str(ing.get("name") or "")
        for t in er.slugify(name).split("-"):
            if len(t) < 4 or t in _ING_STOPWORDS or t.isdigit():
                continue
            if t.endswith(("s", "x")):
                t = t[:-1]
            if t not in _ING_STOPWORDS:
                toks.add(t)
    return toks


def _jaccard(a: set[str], b: set[str]) -> float:
    if not a or not b:
        return 0.0
    return len(a & b) / float(len(a | b))


def _are_duplicate_recipes(
    r1: dict[str, Any],
    c1: str,
    t1: set[str],
    i1: set[str],
    s1: str,
    r2: dict[str, Any],
    c2: str,
    t2: set[str],
    i2: set[str],
    s2: str,
) -> str | None:
    """Return merge reason string if r1 and r2 are duplicates, else None."""
    if not c1 or not c2:
        return None

    same_source = bool(s1 and s1 == s2)
    ing_j = _jaccard(i1, i2)
    n_ing1 = len(r1.get("ingredients") or [])
    n_ing2 = len(r2.get("ingredients") or [])

    # Rule 1: Identical canonical title (singular/plural, accents, articles, St/Saint)
    if c1 == c2:
        if same_source:
            return "même titre normalisé (même livre)"
        if ing_j >= 0.50 or min(n_ing1, n_ing2) <= 2:
            return f"même titre normalisé (ingrédients {ing_j:.0%})"
        return None

    # Rule 2: Same source + high ingredient overlap + strong fuzzy or subset title match
    if not same_source:
        return None
    if len(i1) < 3 or len(i2) < 3 or ing_j < 0.75:
        return None

    # Sequence ratio catches typos & minor phrasing variants ("quiche-sans-pete" vs "quiche-sans-pate")
    seq_ratio = difflib.SequenceMatcher(None, c1, c2).ratio()
    if seq_ratio >= 0.87 or (seq_ratio >= 0.78 and ing_j >= 0.95 and abs(len(c1) - len(c2)) <= 2 and c1[:2] == c2[:2]):
        return f"titre très proche ({seq_ratio:.0%}) + ingrédients {ing_j:.0%}"

    # Token subset catches abbreviated or parenthesized variants ("tarte-sud" vs "tarte-sud-tomate-moutarde")
    if t1 and t2 and (t1.issubset(t2) or t2.issubset(t1)):
        smaller = t1 if len(t1) <= len(t2) else t2
        distinctive = smaller - _GENERIC_DISH_WORDS
        if len(smaller) >= 2 or (len(smaller) == 1 and len(distinctive) == 1):
            return f"variante abrégée + ingrédients {ing_j:.0%}"

    return None


def _score_recipe_quality(recipe: dict[str, Any], photo_ids: set[str]) -> tuple[int, int, int, int, int, int]:
    """Higher tuple wins when picking the best copy to keep from a duplicate cluster."""
    ings = recipe.get("ingredients") or []
    steps = recipe.get("steps") or []
    completeness = min(len(ings), 20) * 4 + min(len(steps), 15) * 3

    has_tmx_dials = 1 if any(
        isinstance(st, dict) and (st.get("temp") or st.get("speed") or int(st.get("timeSec") or 0) > 0)
        for st in steps
    ) else 0
    has_tm6_tag = 1 if "Adapté TM6" in (recipe.get("tags") or []) else 0
    nutr = recipe.get("nutrition") if isinstance(recipe.get("nutrition"), dict) else {}
    has_calories = 1 if int(nutr.get("calories") or 0) > 0 else 0

    title = str(recipe.get("title") or "")
    rid = str(recipe.get("id") or "")
    clean_fr_id = 1 if rid == er.slugify(title) else 0
    has_photo = 1 if rid in photo_ids else 0
    step_chars = sum(len(str(st.get("instruction") or "")) for st in steps if isinstance(st, dict))

    return (
        completeness,
        has_tmx_dials + has_tm6_tag + has_calories,
        clean_fr_id,
        has_photo,
        step_chars,
        len(title),
    )


def deduplicate_recipes(
    recipes: list[dict[str, Any]],
    photo_ids: set[str] | None = None,
) -> tuple[list[dict[str, Any]], list[dict[str, str]]]:
    """Return (deduplicated_recipes, merge_records) keeping the richest copy per duplicate group."""
    n = len(recipes)
    if n <= 1:
        return list(recipes), []

    photos = photo_ids or set()
    pre = []
    for r in recipes:
        title = str(r.get("title") or "")
        canon = canonical_recipe_title_key(title)
        tset = {t for t in canon.split("-") if t}
        iset = _ingredient_tokens(r)
        src = er.slugify(str(r.get("source") or ""))
        pre.append((r, canon, tset, iset, src))

    parent = list(range(n))

    def find(x: int) -> int:
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    def union(a: int, b: int) -> None:
        ra, rb = find(a), find(b)
        if ra != rb:
            parent[rb] = ra

    pair_reasons: dict[tuple[int, int], str] = {}

    # 1. Check canonical title groups globally (O(N))
    by_canon: dict[str, list[int]] = {}
    for idx, (_r, canon, _t, _i, _s) in enumerate(pre):
        if canon:
            by_canon.setdefault(canon, []).append(idx)

    for idxs in by_canon.values():
        if len(idxs) < 2:
            continue
        for pos_a in range(len(idxs)):
            a = idxs[pos_a]
            for pos_b in range(pos_a + 1, len(idxs)):
                b = idxs[pos_b]
                reason = _are_duplicate_recipes(*pre[a], *pre[b])
                if reason:
                    union(a, b)
                    pair_reasons[(min(a, b), max(a, b))] = reason

    # 2. Check fuzzy / subset duplicates within each source book
    by_src: dict[str, list[int]] = {}
    for idx, (_r, _c, _t, _i, src) in enumerate(pre):
        if src:
            by_src.setdefault(src, []).append(idx)

    for idxs in by_src.values():
        if len(idxs) < 2:
            continue
        for pos_a in range(len(idxs)):
            a = idxs[pos_a]
            if len(pre[a][3]) < 3:
                continue
            for pos_b in range(pos_a + 1, len(idxs)):
                b = idxs[pos_b]
                if find(a) == find(b) or len(pre[b][3]) < 3:
                    continue
                reason = _are_duplicate_recipes(*pre[a], *pre[b])
                if reason:
                    union(a, b)
                    pair_reasons[(min(a, b), max(a, b))] = reason

    # Group clusters and pick the highest-quality recipe per cluster
    clusters: dict[int, list[int]] = {}
    for idx in range(n):
        clusters.setdefault(find(idx), []).append(idx)

    winner_indices: set[int] = set()
    merges: list[dict[str, str]] = []

    for members in clusters.values():
        if len(members) == 1:
            winner_indices.add(members[0])
            continue
        ranked = sorted(
            members,
            key=lambda idx: (_score_recipe_quality(recipes[idx], photos), -idx),
            reverse=True,
        )
        win_idx = ranked[0]
        winner_indices.add(win_idx)
        win_rec = recipes[win_idx]
        for lose_idx in ranked[1:]:
            lose_rec = recipes[lose_idx]
            reason = pair_reasons.get((min(win_idx, lose_idx), max(win_idx, lose_idx)), "doublon fusionné")
            merges.append({
                "kept_id": str(win_rec.get("id") or ""),
                "kept_title": str(win_rec.get("title") or ""),
                "removed_id": str(lose_rec.get("id") or ""),
                "removed_title": str(lose_rec.get("title") or ""),
                "source": str(lose_rec.get("source") or ""),
                "reason": reason,
            })

    kept = [recipes[i] for i in range(n) if i in winner_indices]
    return kept, merges


def _migrate_photo_manifest(photos_dir: Path, merges: list[dict[str, str]]) -> int:
    """Migrate photos from removed duplicate IDs to their surviving winner ID if needed, and prune removed IDs."""
    manifest_path = photos_dir / "manifest.json"
    if not manifest_path.is_file():
        return 0
    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except Exception:
        return 0
    if not isinstance(manifest, dict):
        return 0

    migrated = 0
    changed = False
    for m in merges:
        rem_id = m["removed_id"]
        kept_id = m["kept_id"]
        if rem_id not in manifest:
            continue
        rem_entry = manifest.pop(rem_id)
        changed = True
        if kept_id not in manifest:
            rem_file = rem_entry["file"] if isinstance(rem_entry, dict) else str(rem_entry)
            src_path = photos_dir / rem_file
            if src_path.is_file():
                ext = src_path.suffix or ".webp"
                new_fname = f"{kept_id}{ext}"
                dst_path = photos_dir / new_fname
                if not dst_path.exists():
                    shutil.copy2(src_path, dst_path)
                if isinstance(rem_entry, dict):
                    new_entry = dict(rem_entry)
                    new_entry["file"] = new_fname
                    manifest[kept_id] = new_entry
                else:
                    manifest[kept_id] = new_fname
                migrated += 1

    if changed:
        tmp = manifest_path.with_suffix(".json.tmp")
        tmp.write_text(json.dumps(dict(sorted(manifest.items())), ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        os.replace(tmp, manifest_path)
    return migrated


def run_deduplicate(argv: list[str] | None = None) -> int:
    repo_root = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(description="ThermoKeto — Déduplication des recettes dans thermoketo_recipes.json.")
    parser.add_argument("--recipes", type=Path, default=repo_root / "thermoketo_recipes.json", help="Base JSON des recettes")
    parser.add_argument("--photos-dir", type=Path, default=repo_root / "photos", help="Dossier photos/ (pour migrer manifest.json)")
    parser.add_argument("--dry-run", action="store_true", help="Afficher les doublons détectés sans modifier les fichiers")
    args = parser.parse_args(argv)

    if not args.recipes.is_file():
        print(f"[ThermoKeto Dedup] Fichier introuvable : {args.recipes}", file=sys.stderr)
        return 1

    recipes = er.load_recipes(args.recipes)
    photo_ids: set[str] = set()
    manifest_path = args.photos_dir / "manifest.json"
    if manifest_path.is_file():
        try:
            loaded = json.loads(manifest_path.read_text(encoding="utf-8"))
            if isinstance(loaded, dict):
                photo_ids = set(loaded.keys())
        except Exception:
            pass

    kept, merges = deduplicate_recipes(recipes, photo_ids=photo_ids)
    print(f"[ThermoKeto Dedup] {len(recipes)} recette(s) analysée(s) -> {len(merges)} doublon(s) détecté(s), {len(kept)} recette(s) unique(s).")
    for m in merges:
        print(f"  - SUPPRIMER [{m['removed_id']}] \"{m['removed_title']}\" -> GARDER [{m['kept_id']}] \"{m['kept_title']}\" ({m['reason']})")

    if args.dry_run:
        return 0

    if merges:
        er._atomic_write_json(args.recipes, kept)
        migrated = _migrate_photo_manifest(args.photos_dir, merges)
        print(f"[ThermoKeto Dedup] Base mise à jour : {len(kept)} recettes conservées ({migrated} photo(s) migrée(s)).")
    return 0


if __name__ == "__main__":
    sys.exit(run_deduplicate())
