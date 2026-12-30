#!/usr/bin/env python3
"""Synchronisation incrémentale Mac → Google Drive (ThermoKeto/) sans dépendance externe.

Met à jour uniquement les fichiers possédés par le pipeline Mac :
- ThermoKeto/recipes-base.json (copie de thermoketo_recipes.json lue sous verrou partagé)
- ThermoKeto/photos-manifest.json (enrichi avec le sha1 de chaque image locale)
- ThermoKeto/photos/<id>.webp (uniquement les photos nouvelles ou modifiées)

Ne touche JAMAIS à recipes-changes.json ni à user-photos/ (propriété exclusive de la PWA).
"""

from __future__ import annotations

import argparse
import dataclasses
import hashlib
import http.server
import json
import secrets
import time
import urllib.error
import urllib.parse
import urllib.request
import webbrowser
from pathlib import Path
from typing import Protocol

from extract_recipes import recipes_file_lock

ROOT_FOLDER_NAME = "ThermoKeto"
PHOTOS_FOLDER_NAME = "photos"
BASE_RECIPES_FILE = "recipes-base.json"
PHOTO_MANIFEST_FILE = "photos-manifest.json"
DRIVE_FILE_SCOPE = "https://www.googleapis.com/auth/drive.file"


@dataclasses.dataclass
class SyncSummary:
    recipes_count: int
    recipes_uploaded: bool
    photos_total: int
    photos_uploaded: int
    manifest_uploaded: bool
    dry_run: bool


class DriveClientProtocol(Protocol):
    def ensure_folder(self, name: str, parent_id: str | None = None) -> str: ...
    def list_files(self, folder_id: str) -> dict[str, dict]: ...
    def download_bytes(self, file_id: str) -> bytes: ...
    def upload_file(
        self,
        folder_id: str,
        name: str,
        content_type: str,
        content: bytes,
        existing_id: str | None = None,
    ) -> dict: ...


def sha1_file(path: Path) -> str:
    h = hashlib.sha1()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def build_enriched_photo_manifest(manifest_path: Path, photos_dir: Path) -> dict[str, dict]:
    if not manifest_path.exists():
        return {}

    raw = json.loads(manifest_path.read_text(encoding="utf-8"))
    if not isinstance(raw, dict):
        return {}

    enriched: dict[str, dict] = {}
    for recipe_id, entry in sorted(raw.items()):
        if not isinstance(entry, dict):
            continue
        file_name = str(entry.get("file", "")).strip()
        if not file_name:
            continue
        photo_path = photos_dir / file_name
        if not photo_path.is_file():
            continue
        item = dict(entry)
        item["sha1"] = sha1_file(photo_path)
        enriched[recipe_id] = item
    return enriched


def compute_photo_upload_diff(local_manifest: dict[str, dict], remote_manifest: dict[str, dict]) -> list[str]:
    to_upload: list[str] = []
    for recipe_id, local_entry in sorted(local_manifest.items()):
        remote_entry = remote_manifest.get(recipe_id)
        if not isinstance(remote_entry, dict) or remote_entry.get("sha1") != local_entry.get("sha1"):
            to_upload.append(recipe_id)
    return to_upload


def sync_to_drive(
    recipes_path: Path,
    photos_dir: Path,
    drive_client: DriveClientProtocol,
    dry_run: bool = False,
) -> SyncSummary:
    with recipes_file_lock(recipes_path):
        recipes_bytes = recipes_path.read_bytes()
    recipes_data = json.loads(recipes_bytes.decode("utf-8"))
    recipes_count = len(recipes_data) if isinstance(recipes_data, list) else 0
    local_recipes_md5 = hashlib.md5(recipes_bytes).hexdigest()

    root_folder_id = drive_client.ensure_folder(ROOT_FOLDER_NAME)
    root_files = drive_client.list_files(root_folder_id)

    remote_base = root_files.get(BASE_RECIPES_FILE)
    recipes_changed = (remote_base is None) or (remote_base.get("md5Checksum") != local_recipes_md5)
    if recipes_changed and not dry_run:
        drive_client.upload_file(
            root_folder_id,
            BASE_RECIPES_FILE,
            "application/json",
            recipes_bytes,
            existing_id=remote_base["id"] if remote_base else None,
        )

    local_manifest = build_enriched_photo_manifest(photos_dir / "manifest.json", photos_dir)
    remote_manifest_info = root_files.get(PHOTO_MANIFEST_FILE)
    remote_manifest: dict[str, dict] = {}
    if remote_manifest_info is not None:
        try:
            remote_manifest = json.loads(drive_client.download_bytes(remote_manifest_info["id"]).decode("utf-8"))
        except Exception:
            remote_manifest = {}

    diff_ids = compute_photo_upload_diff(local_manifest, remote_manifest)
    if diff_ids and not dry_run:
        photos_folder_id = drive_client.ensure_folder(PHOTOS_FOLDER_NAME, parent_id=root_folder_id)
        existing_photos = drive_client.list_files(photos_folder_id)
        for recipe_id in diff_ids:
            file_name = local_manifest[recipe_id]["file"]
            photo_bytes = (photos_dir / file_name).read_bytes()
            existing = existing_photos.get(file_name)
            drive_client.upload_file(
                photos_folder_id,
                file_name,
                "image/webp",
                photo_bytes,
                existing_id=existing["id"] if existing else None,
            )

    manifest_bytes = json.dumps(local_manifest, ensure_ascii=False, indent=2, sort_keys=True).encode("utf-8")
    manifest_md5 = hashlib.md5(manifest_bytes).hexdigest()
    manifest_changed = (remote_manifest_info is None) or (remote_manifest_info.get("md5Checksum") != manifest_md5)
    if manifest_changed and not dry_run:
        drive_client.upload_file(
            root_folder_id,
            PHOTO_MANIFEST_FILE,
            "application/json",
            manifest_bytes,
            existing_id=remote_manifest_info["id"] if remote_manifest_info else None,
        )

    return SyncSummary(
        recipes_count=recipes_count,
        recipes_uploaded=recipes_changed,
        photos_total=len(local_manifest),
        photos_uploaded=len(diff_ids),
        manifest_uploaded=manifest_changed,
        dry_run=dry_run,
    )


class StdlibGoogleDriveClient:
    """Client Google Drive REST v3 + OAuth 2.0 desktop loopback en bibliothèque standard Python."""

    FILES_API = "https://www.googleapis.com/drive/v3/files"
    UPLOAD_API = "https://www.googleapis.com/upload/drive/v3/files"
    TOKEN_URL = "https://oauth2.googleapis.com/token"
    AUTH_URL = "https://accounts.google.com/o/oauth2/v2/auth"

    def __init__(self, credentials_path: Path, token_path: Path) -> None:
        self.credentials_path = credentials_path
        self.token_path = token_path
        self._access_token: str | None = None
        self._expires_at: float = 0.0

    def _load_client_config(self) -> tuple[str, str]:
        raw = json.loads(self.credentials_path.read_text(encoding="utf-8"))
        cfg = raw.get("installed") or raw.get("web") or raw
        return cfg["client_id"], cfg.get("client_secret", "")

    def _get_token(self) -> str:
        if self._access_token and time.time() < self._expires_at - 60:
            return self._access_token

        client_id, client_secret = self._load_client_config()
        if self.token_path.exists():
            saved = json.loads(self.token_path.read_text(encoding="utf-8"))
            if saved.get("access_token") and time.time() < float(saved.get("expires_at", 0)) - 60:
                self._access_token = saved["access_token"]
                self._expires_at = float(saved["expires_at"])
                return self._access_token
            if saved.get("refresh_token"):
                refreshed = self._exchange_token(
                    {
                        "client_id": client_id,
                        "client_secret": client_secret,
                        "refresh_token": saved["refresh_token"],
                        "grant_type": "refresh_token",
                    }
                )
                saved["access_token"] = refreshed["access_token"]
                saved["expires_at"] = time.time() + int(refreshed.get("expires_in", 3500))
                self.token_path.write_text(json.dumps(saved, indent=2), encoding="utf-8")
                self._access_token = saved["access_token"]
                self._expires_at = saved["expires_at"]
                return self._access_token

        token_data = self._run_desktop_oauth_flow(client_id, client_secret)
        token_data["expires_at"] = time.time() + int(token_data.get("expires_in", 3500))
        self.token_path.write_text(json.dumps(token_data, indent=2), encoding="utf-8")
        self._access_token = token_data["access_token"]
        self._expires_at = token_data["expires_at"]
        return self._access_token

    def _run_desktop_oauth_flow(self, client_id: str, client_secret: str) -> dict:
        state = secrets.token_urlsafe(16)
        captured: dict[str, str] = {}

        class CallbackHandler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):  # noqa: N802
                parsed = urllib.parse.urlparse(self.path)
                params = urllib.parse.parse_qs(parsed.query)
                if params.get("state", [""])[0] == state and "code" in params:
                    captured["code"] = params["code"][0]
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.end_headers()
                self.wfile.write(b"<h1>ThermoKeto connecte a Google Drive ! Vous pouvez fermer cet onglet.</h1>")

            def log_message(self, format, *args):  # noqa: A002
                return

        server = http.server.HTTPServer(("127.0.0.1", 0), CallbackHandler)
        redirect_uri = f"http://127.0.0.1:{server.server_port}/"
        auth_query = urllib.parse.urlencode(
            {
                "client_id": client_id,
                "redirect_uri": redirect_uri,
                "response_type": "code",
                "scope": DRIVE_FILE_SCOPE,
                "access_type": "offline",
                "prompt": "consent",
                "state": state,
            }
        )
        url = f"{self.AUTH_URL}?{auth_query}"
        print(f"Ouverture du navigateur pour autoriser Google Drive...\n{url}")
        webbrowser.open(url)
        server.handle_request()
        server.server_close()

        if "code" not in captured:
            raise RuntimeError("Autorisation OAuth annulée ou invalide.")

        return self._exchange_token(
            {
                "code": captured["code"],
                "client_id": client_id,
                "client_secret": client_secret,
                "redirect_uri": redirect_uri,
                "grant_type": "authorization_code",
            }
        )

    def _exchange_token(self, form: dict[str, str]) -> dict:
        data = urllib.parse.urlencode(form).encode("utf-8")
        req = urllib.request.Request(
            self.TOKEN_URL,
            data=data,
            headers={"Content-Type": "application/x-www-form-urlencoded"},
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=30) as resp:
            return json.loads(resp.read().decode("utf-8"))

    def _request(self, method: str, url: str, body: bytes | None = None, content_type: str | None = None) -> bytes:
        headers = {"Authorization": f"Bearer {self._get_token()}"}
        if content_type:
            headers["Content-Type"] = content_type
        req = urllib.request.Request(url, data=body, headers=headers, method=method)
        with urllib.request.urlopen(req, timeout=60) as resp:
            return resp.read()

    def ensure_folder(self, name: str, parent_id: str | None = None) -> str:
        escaped = name.replace("'", "\\'")
        parent_clause = f"'{parent_id}' in parents" if parent_id else "'root' in parents"
        q = f"mimeType='application/vnd.google-apps.folder' and name='{escaped}' and {parent_clause} and trashed=false"
        url = f"{self.FILES_API}?q={urllib.parse.quote(q)}&fields=files(id,name)&pageSize=5"
        data = json.loads(self._request("GET", url).decode("utf-8"))
        files = data.get("files") or []
        if files:
            return files[0]["id"]

        meta: dict[str, object] = {"name": name, "mimeType": "application/vnd.google-apps.folder"}
        if parent_id:
            meta["parents"] = [parent_id]
        created = json.loads(
            self._request("POST", f"{self.FILES_API}?fields=id,name", json.dumps(meta).encode("utf-8"), "application/json").decode("utf-8")
        )
        return created["id"]

    def list_files(self, folder_id: str) -> dict[str, dict]:
        result: dict[str, dict] = {}
        page_token: str | None = None
        while True:
            q = f"'{folder_id}' in parents and trashed=false"
            url = f"{self.FILES_API}?q={urllib.parse.quote(q)}&fields=nextPageToken,files(id,name,md5Checksum,modifiedTime)&pageSize=1000"
            if page_token:
                url += f"&pageToken={urllib.parse.quote(page_token)}"
            data = json.loads(self._request("GET", url).decode("utf-8"))
            for item in data.get("files") or []:
                result[item["name"]] = item
            page_token = data.get("nextPageToken")
            if not page_token:
                break
        return result

    def download_bytes(self, file_id: str) -> bytes:
        return self._request("GET", f"{self.FILES_API}/{urllib.parse.quote(file_id)}?alt=media")

    def upload_file(
        self,
        folder_id: str,
        name: str,
        content_type: str,
        content: bytes,
        existing_id: str | None = None,
    ) -> dict:
        if existing_id:
            url = f"{self.UPLOAD_API}/{urllib.parse.quote(existing_id)}?uploadType=media&fields=id,name,md5Checksum"
            return json.loads(self._request("PATCH", url, content, content_type).decode("utf-8"))

        boundary = f"thermoketo_{secrets.token_hex(8)}"
        meta = json.dumps({"name": name, "parents": [folder_id]}).encode("utf-8")
        body = (
            f"--{boundary}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".encode("utf-8")
            + meta
            + f"\r\n--{boundary}\r\nContent-Type: {content_type}\r\n\r\n".encode("utf-8")
            + content
            + f"\r\n--{boundary}--\r\n".encode("utf-8")
        )
        url = f"{self.UPLOAD_API}?uploadType=multipart&fields=id,name,md5Checksum"
        return json.loads(self._request("POST", url, body, f"multipart/related; boundary={boundary}").decode("utf-8"))


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Synchronise thermoketo_recipes.json et photos/ vers Google Drive.")
    parser.add_argument("--recipes", type=Path, default=Path("thermoketo_recipes.json"))
    parser.add_argument("--photos", type=Path, default=Path("photos"))
    parser.add_argument("--credentials", type=Path, default=Path("gdrive_credentials.json"))
    parser.add_argument("--token", type=Path, default=Path(".gdrive_token.json"))
    parser.add_argument("--dry-run", action="store_true", help="Affiche ce qui serait envoyé sans rien modifier.")
    args = parser.parse_args(argv)

    if not args.credentials.exists():
        print(
            f"[ThermoKeto] Fichier d'identifiants introuvable : {args.credentials}\n"
            "Téléchargez votre JSON OAuth 'Application de bureau' depuis Google Cloud Console "
            "et enregistrez-le sous gdrive_credentials.json (ignoré par Git)."
        )
        return 1

    client = StdlibGoogleDriveClient(args.credentials, args.token)
    summary = sync_to_drive(args.recipes, args.photos, client, dry_run=args.dry_run)
    prefix = "[DRY-RUN] " if summary.dry_run else ""
    print(
        f"{prefix}[ThermoKeto → Google Drive] {summary.recipes_count} recettes "
        f"(base envoyée : {'oui' if summary.recipes_uploaded else 'non'}), "
        f"{summary.photos_uploaded}/{summary.photos_total} photo(s) envoyée(s), "
        f"manifeste envoyé : {'oui' if summary.manifest_uploaded else 'non'}."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
