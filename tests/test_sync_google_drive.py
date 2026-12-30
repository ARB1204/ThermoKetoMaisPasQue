"""Tests for sync_google_drive.py — Mac-to-Google-Drive incremental uploader."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path

from sync_google_drive import (
    build_enriched_photo_manifest,
    compute_photo_upload_diff,
    sync_to_drive,
)


class FakeDriveClient:
    def __init__(self) -> None:
        self.folders: dict[tuple[str, str | None], str] = {}
        self.files: dict[tuple[str, str], dict] = {}
        self.uploads: list[tuple[str, str, str]] = []

    def ensure_folder(self, name: str, parent_id: str | None = None) -> str:
        key = (name, parent_id)
        if key not in self.folders:
            self.folders[key] = f"folder:{parent_id or 'root'}/{name}"
        return self.folders[key]

    def list_files(self, folder_id: str) -> dict[str, dict]:
        return {
            name: info
            for (fid, name), info in self.files.items()
            if fid == folder_id
        }

    def download_bytes(self, file_id: str) -> bytes:
        for info in self.files.values():
            if info["id"] == file_id:
                return info["content"]
        raise KeyError(file_id)

    def upload_file(
        self,
        folder_id: str,
        name: str,
        content_type: str,
        content: bytes,
        existing_id: str | None = None,
    ) -> dict:
        self.uploads.append((folder_id, name, content_type))
        file_id = existing_id or f"id:{folder_id}/{name}"
        info = {
            "id": file_id,
            "name": name,
            "md5Checksum": hashlib.md5(content).hexdigest(),
            "content": content,
        }
        self.files[(folder_id, name)] = info
        return info


def test_build_enriched_photo_manifest_adds_sha1(tmp_path: Path):
    photos_dir = tmp_path / "photos"
    photos_dir.mkdir()
    img_bytes = b"RIFFfakewebpdata"
    (photos_dir / "soupe.webp").write_bytes(img_bytes)
    manifest_path = photos_dir / "manifest.json"
    manifest_path.write_text(
        json.dumps(
            {
                "soupe": {"file": "soupe.webp", "kind": "full", "w": 600, "h": 800},
                "manquante": {"file": "manquante.webp", "kind": "thumb", "w": 120, "h": 90},
            }
        ),
        encoding="utf-8",
    )

    enriched = build_enriched_photo_manifest(manifest_path, photos_dir)

    assert "soupe" in enriched
    assert "manquante" not in enriched
    assert enriched["soupe"]["sha1"] == hashlib.sha1(img_bytes).hexdigest()


def test_compute_photo_upload_diff_skips_unchanged_sha1():
    local = {
        "r1": {"file": "r1.webp", "sha1": "aaa"},
        "r2": {"file": "r2.webp", "sha1": "bbb-new"},
        "r3": {"file": "r3.webp", "sha1": "ccc"},
    }
    remote = {
        "r1": {"file": "r1.webp", "sha1": "aaa"},
        "r2": {"file": "r2.webp", "sha1": "bbb-old"},
    }

    diff = compute_photo_upload_diff(local, remote)

    assert diff == ["r2", "r3"]


def test_sync_to_drive_uploads_only_base_and_changed_photos_and_never_touches_user_files(tmp_path: Path):
    recipes_path = tmp_path / "thermoketo_recipes.json"
    recipes_path.write_text(json.dumps([{"id": "r1", "title": "Soupe"}]), encoding="utf-8")

    photos_dir = tmp_path / "photos"
    photos_dir.mkdir()
    (photos_dir / "r1.webp").write_bytes(b"img-v1")
    (photos_dir / "r2.webp").write_bytes(b"img-r2")
    (photos_dir / "manifest.json").write_text(
        json.dumps(
            {
                "r1": {"file": "r1.webp", "kind": "full", "w": 600, "h": 800},
                "r2": {"file": "r2.webp", "kind": "thumb", "w": 120, "h": 90},
            }
        ),
        encoding="utf-8",
    )

    drive = FakeDriveClient()
    root_id = drive.ensure_folder("ThermoKeto")
    # Pre-seed user files that Mac CLI must NEVER modify
    drive.files[(root_id, "recipes-changes.json")] = {
        "id": "user-changes",
        "name": "recipes-changes.json",
        "content": b'{"upserts":{}}',
    }

    summary1 = sync_to_drive(recipes_path, photos_dir, drive, dry_run=False)
    assert summary1.recipes_uploaded is True
    assert summary1.photos_uploaded == 2
    assert summary1.manifest_uploaded is True
    uploaded_names = [u[1] for u in drive.uploads]
    assert "recipes-changes.json" not in uploaded_names
    assert all("user-photos" not in u[0] for u in drive.uploads)

    # Second run without changes must skip everything
    drive.uploads.clear()
    summary2 = sync_to_drive(recipes_path, photos_dir, drive, dry_run=False)
    assert summary2.recipes_uploaded is False
    assert summary2.photos_uploaded == 0
    assert summary2.manifest_uploaded is False
    assert drive.uploads == []


def test_sync_to_drive_dry_run_makes_zero_uploads(tmp_path: Path):
    recipes_path = tmp_path / "thermoketo_recipes.json"
    recipes_path.write_text(json.dumps([{"id": "r1", "title": "Soupe"}]), encoding="utf-8")
    photos_dir = tmp_path / "photos"
    photos_dir.mkdir()
    (photos_dir / "r1.webp").write_bytes(b"img-v1")
    (photos_dir / "manifest.json").write_text(
        json.dumps({"r1": {"file": "r1.webp", "kind": "full", "w": 600, "h": 800}}),
        encoding="utf-8",
    )

    drive = FakeDriveClient()
    summary = sync_to_drive(recipes_path, photos_dir, drive, dry_run=True)

    assert summary.dry_run is True
    assert summary.recipes_uploaded is True
    assert summary.photos_uploaded == 1
    assert drive.uploads == []
