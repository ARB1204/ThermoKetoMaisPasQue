#!/usr/bin/env python3
"""ThermoKeto — Zero-dependency local HTTP server with recipe Edit (PUT) & Delete (DELETE) persistence.

Serves static PWA assets and exposes:
  - PUT    /api/recipes/<id>  -> validate, normalize (preserving id & 16-key schema), and save to thermoketo_recipes.json
  - DELETE /api/recipes/<id>  -> remove recipe from thermoketo_recipes.json and prune photos/manifest.json

Uses the shared advisory lock (extract_recipes.recipes_file_lock) so edits/deletes never race
with background extraction.
"""

from __future__ import annotations

import argparse
import functools
import json
import os
import sys
import urllib.parse
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

import extract_recipes as er


def _prune_photo_manifest(photos_dir: Path, recipe_id: str) -> None:
    manifest_path = photos_dir / "manifest.json"
    if not manifest_path.is_file():
        return
    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except Exception:
        return
    if not isinstance(manifest, dict) or recipe_id not in manifest:
        return
    manifest.pop(recipe_id, None)
    tmp = manifest_path.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(dict(sorted(manifest.items())), ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    os.replace(tmp, manifest_path)


def update_recipe_on_disk(recipes_path: Path, rid: str, incoming: Any) -> tuple[int, dict[str, Any]]:
    """Validate, normalize (preserving exact id & 16-key schema), and atomically update a recipe."""
    if not isinstance(incoming, dict):
        return 400, {"ok": False, "error": "Objet recette attendu"}

    with er.recipes_file_lock(recipes_path):
        recipes = er.load_recipes(recipes_path)
        target_idx = next((i for i, r in enumerate(recipes) if isinstance(r, dict) and r.get("id") == rid), None)
        if target_idx is None:
            return 404, {"ok": False, "error": "Recette introuvable"}

        prev = recipes[target_idx]
        merged_raw = dict(prev)
        merged_raw.update(incoming)
        merged_raw["id"] = rid
        notebook_tag = "Notebook Keto" if "Notebook Keto" in (prev.get("tags") or []) else "Notebook TMX"
        source_name = str(merged_raw.get("source") or prev.get("source") or "ThermoKeto").strip()

        normalized = er.normalize_recipe(merged_raw, source=source_name, notebook_tag=notebook_tag)
        if normalized is None:
            return 400, {"ok": False, "error": "Titre, au moins 1 ingrédient et 1 étape requis"}

        normalized["id"] = rid
        if "isKeto" in incoming:
            normalized["isKeto"] = bool(incoming["isKeto"])
        if "isVaroma" in incoming:
            normalized["isVaroma"] = bool(incoming["isVaroma"])
        if isinstance(incoming.get("tags"), list) and incoming["tags"]:
            normalized["tags"] = [str(t).strip() for t in incoming["tags"] if str(t).strip()]

        errs = er.validate_recipe(normalized)
        if errs:
            return 400, {"ok": False, "error": "; ".join(errs)}

        recipes[target_idx] = normalized
        er._atomic_write_json(recipes_path, recipes)

    return 200, {"ok": True, "recipe": normalized}


def delete_recipe_on_disk(recipes_path: Path, photos_dir: Path, rid: str) -> tuple[int, dict[str, Any]]:
    """Atomically remove a recipe by id and prune its entry from photos/manifest.json."""
    with er.recipes_file_lock(recipes_path):
        recipes = er.load_recipes(recipes_path)
        kept = [r for r in recipes if not (isinstance(r, dict) and r.get("id") == rid)]
        if len(kept) == len(recipes):
            return 404, {"ok": False, "error": "Recette introuvable"}
        er._atomic_write_json(recipes_path, kept)

    _prune_photo_manifest(photos_dir, rid)
    return 200, {"ok": True, "id": rid}


class ThermoKetoHandler(SimpleHTTPRequestHandler):
    recipes_path: Path
    photos_dir: Path

    def _send_json(self, status: int, payload: dict[str, Any]) -> None:
        raw = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(raw)

    def _parse_recipe_api_id(self) -> str | None:
        parsed = urllib.parse.urlsplit(self.path)
        prefix = "/api/recipes/"
        if not parsed.path.startswith(prefix):
            return None
        rid = urllib.parse.unquote(parsed.path[len(prefix):]).strip("/")
        return rid or None

    def do_PUT(self) -> None:
        rid = self._parse_recipe_api_id()
        if not rid:
            self._send_json(404, {"ok": False, "error": "Endpoint introuvable"})
            return

        try:
            content_len = int(self.headers.get("Content-Length") or "0")
        except ValueError:
            content_len = 0
        if content_len <= 0 or content_len > 2_000_000:
            self._send_json(400, {"ok": False, "error": "Corps JSON invalide"})
            return

        try:
            raw_body = self.rfile.read(content_len)
            incoming = json.loads(raw_body.decode("utf-8"))
        except Exception:
            self._send_json(400, {"ok": False, "error": "JSON mal formé"})
            return

        status, payload = update_recipe_on_disk(self.recipes_path, rid, incoming)
        self._send_json(status, payload)

    def do_DELETE(self) -> None:
        rid = self._parse_recipe_api_id()
        if not rid:
            self._send_json(404, {"ok": False, "error": "Endpoint introuvable"})
            return

        status, payload = delete_recipe_on_disk(self.recipes_path, self.photos_dir, rid)
        self._send_json(status, payload)


def create_server(
    host: str = "0.0.0.0",
    port: int = 8765,
    directory: Path | None = None,
    recipes_path: Path | None = None,
    photos_dir: Path | None = None,
) -> ThreadingHTTPServer:
    root = (directory or Path(__file__).resolve().parent).resolve()
    rec_path = (recipes_path or (root / "thermoketo_recipes.json")).resolve()
    ph_dir = (photos_dir or (root / "photos")).resolve()

    class BoundHandler(ThermoKetoHandler):
        pass

    BoundHandler.recipes_path = rec_path
    BoundHandler.photos_dir = ph_dir
    handler_factory = functools.partial(BoundHandler, directory=str(root))
    return ThreadingHTTPServer((host, port), handler_factory)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="ThermoKeto — Serveur local PWA avec édition et suppression de recettes.")
    parser.add_argument("--bind", default="0.0.0.0", help="Adresse d'écoute (défaut: 0.0.0.0)")
    parser.add_argument("--port", type=int, default=8765, help="Port HTTP (défaut: 8765)")
    args = parser.parse_args(argv)

    server = create_server(host=args.bind, port=args.port)
    print(f"Serving ThermoKeto on http://{args.bind}:{args.port}/ (Edit & Delete API enabled)", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
