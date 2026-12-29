#!/usr/bin/env python3
"""ThermoKeto — Phase 1 Photo Extraction & Recipe Matching Pipeline.

Extracts real dish photos from EPUB books and full-page PDF photo spreads,
matches them 1-to-1 against recipes in thermoketo_recipes.json (strictly READ-ONLY),
optimizes them to WebP under photos/<recipe-id>.webp, and writes photos/manifest.json.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import posixpath
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import urllib.parse
import xml.etree.ElementTree as ET
import zipfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from pypdf import PdfReader

import extract_recipes as er


@dataclass
class PhotoCandidate:
    source_name: str
    member_name: str
    image_bytes: bytes
    width: int
    height: int
    nearby_title: str
    nearby_text: str


# ---------------------------------------------------------------------------
# Pure-Python Image Dimension Parser (Zero External Dependencies)
# ---------------------------------------------------------------------------


def classify_photo_kind(width: int, height: int) -> str:
    """Return 'full' for crisp full-bleed photos (>= 320x220), else 'thumb' for compact low-res thumbnails."""
    return "full" if (width >= 320 and height >= 220) else "thumb"


def parse_image_dimensions(data: bytes) -> tuple[int, int]:
    """Return (width, height) from PNG, JPEG, GIF, or WebP headers, or (0, 0) if unrecognized."""
    if not data or len(data) < 12:
        return (0, 0)

    # PNG
    if len(data) >= 24 and data[:8] == b"\x89PNG\r\n\x1a\n" and data[12:16] == b"IHDR":
        w, h = struct.unpack(">II", data[16:24])
        return (int(w), int(h))

    # GIF
    if data[:6] in (b"GIF87a", b"GIF89a"):
        w, h = struct.unpack("<HH", data[6:10])
        return (int(w), int(h))

    # WebP
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        chunk = data[12:16]
        if chunk == b"VP8X" and len(data) >= 30:
            w = 1 + int.from_bytes(data[24:27], "little")
            h = 1 + int.from_bytes(data[27:30], "little")
            return (w, h)
        if chunk == b"VP8 " and len(data) >= 30 and data[23:26] == b"\x9d\x01\x2a":
            w, h = struct.unpack("<HH", data[26:30])
            return (w & 0x3FFF, h & 0x3FFF)
        if chunk == b"VP8L" and len(data) >= 25:
            bits = struct.unpack("<I", data[21:25])[0]
            return ((bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1)

    # JPEG
    if data[:2] == b"\xff\xd8":
        i = 2
        n = len(data)
        while i + 4 <= n:
            if data[i] != 0xFF:
                i += 1
                continue
            while i < n and data[i] == 0xFF:
                i += 1
            if i >= n:
                break
            marker = data[i]
            i += 1
            if marker in (0xD8, 0xD9, 0x01) or (0xD0 <= marker <= 0xD7):
                continue
            if i + 2 > n:
                break
            seg_len = struct.unpack(">H", data[i : i + 2])[0]
            if seg_len < 2 or i + seg_len > n:
                break
            if marker in (0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF):
                if seg_len >= 7:
                    h, w = struct.unpack(">HH", data[i + 3 : i + 7])
                    return (int(w), int(h))
                break
            i += seg_len

    return (0, 0)


# ---------------------------------------------------------------------------
# EPUB Photo Extraction
# ---------------------------------------------------------------------------

_IMG_TAG_RE = re.compile(r"<img\b[^>]*>", re.IGNORECASE)
_SRC_ATTR_RE = re.compile(r"""\bsrc\s*=\s*["']([^"']+)["']""", re.IGNORECASE)
_ALT_ATTR_RE = re.compile(r"""\balt\s*=\s*["']([^"']+)["']""", re.IGNORECASE)
_SKIP_IMG_NAME_RE = re.compile(
    r"(?:^|/)(?:cover|titlepg|titlepage|logo|icon|banner|colophon|publisher|author|check|tip|warning|remember|technicalstuff|dollr|ad\d+|backcover|frontcover)\b",
    re.IGNORECASE,
)
_NOISE_LINE_RE = re.compile(
    r"^(?:calories?|lipides?|glucides?|prot[eé]ines?|fibres?|cholest[eé]rol|sodium|sucres?|nutrition|valeurs?\s+nutrit|"
    r"environ\s+\d+\s*k?cal|macros?\b|"
    r"rendement|portions?|dur[eé]e|pr[eé]paration|temps\s+de|cuisson|repos|pour\s+\d|chapitre\s+\d|chapter\s+\d|"
    r"figure\s+\d|http|www\.|tous\s+droits)",
    re.IGNORECASE,
)
_NON_RECIPE_CONTEXT_RE = re.compile(
    r"(?:pack\s+keto\s+vip|avant\s+de\s+commencer|principes?\s+de\s+la\s+c[eé]tose|table\s+des\s+mati[eè]res|"
    r"sommaire|t[eé]l[eé]chargez|advertisement\s+page|standard\s+keto\s+diet\s+percentages|in\s+this\s+chapter)",
    re.IGNORECASE,
)


def _extract_toc_anchor_titles(read_member: Any, member_list: list[str]) -> dict[str, str]:
    """Map 'basename#anchor' -> human title from toc.ncx and HTML TOC pages."""
    anchors: dict[str, str] = {}

    # 1. NCX TOC
    for name in member_list:
        if not name.lower().endswith(".ncx"):
            continue
        try:
            root = ET.fromstring(read_member(name))
        except Exception:
            continue
        for nav in root.iter():
            if not nav.tag.endswith("navPoint"):
                continue
            label_text = ""
            src = ""
            for child in nav.iter():
                if child.tag.endswith("text") and child.text and not label_text:
                    label_text = child.text.strip()
                elif child.tag.endswith("content") and child.attrib.get("src") and not src:
                    src = urllib.parse.unquote(child.attrib["src"].strip())
            if label_text and "#" in src:
                href_file, frag = src.split("#", 1)
                key = f"{posixpath.basename(href_file).lower()}#{frag}"
                anchors[key] = label_text

    # 2. HTML TOC links (<a href="10_ch002.xhtml#level-09">Mayonnaise</a>)
    link_re = re.compile(r"""<a\b[^>]*href\s*=\s*["']([^"'#]+#[^"']+)["'][^>]*>(.*?)</a>""", re.IGNORECASE | re.S)
    for name in member_list:
        low = name.lower()
        if not low.endswith((".xhtml", ".html", ".htm")):
            continue
        if "toc" not in posixpath.basename(low) and "nav" not in posixpath.basename(low):
            continue
        try:
            raw = read_member(name).decode("utf-8", errors="replace")
        except Exception:
            continue
        for href, inner in link_re.findall(raw):
            label = re.sub(r"<[^>]+>", " ", inner)
            label = re.sub(r"\s+", " ", label).strip()
            if not label or len(label) > 120:
                continue
            href_u = urllib.parse.unquote(href)
            href_file, frag = href_u.split("#", 1)
            key = f"{posixpath.basename(href_file).lower()}#{frag}"
            anchors.setdefault(key, label)

    return anchors


def _pick_nearby_title(before_text: str, after_text: str, alt_text: str = "") -> str:
    """Choose the best recipe title line near an EPUB image."""
    before_lines = [ln.strip() for ln in before_text.splitlines() if ln.strip()]
    for ln in reversed(before_lines[-6:]):
        clean = re.sub(r"^\d+[\.\)\-:\s]+", "", ln).strip()
        if 3 <= len(clean) <= 95 and not _NOISE_LINE_RE.match(clean):
            # Skip trailing nutritional sentences ending with numbers/units
            if re.search(r";\s*(?:lipides|glucides|prot[eé]ines|calories|sodium)", clean, re.IGNORECASE):
                continue
            return clean

    after_lines = [ln.strip() for ln in after_text.splitlines() if ln.strip()]
    for ln in after_lines[:4]:
        clean = re.sub(r"^\d+[\.\)\-:\s]+", "", ln).strip()
        if 3 <= len(clean) <= 95 and not _NOISE_LINE_RE.match(clean):
            if not clean.lower().startswith(("ingrédients", "ingredients", "tu as besoin")):
                return clean

    if alt_text and alt_text.lower() not in ("image", "photo", "illustration", "img"):
        return alt_text.strip()
    return ""


def _resolve_epub_member(base_doc: str, raw_src: str, member_lookup: dict[str, str], lower_lookup: dict[str, str]) -> str | None:
    src = urllib.parse.unquote(raw_src.split("#", 1)[0].split("?", 1)[0]).strip()
    if not src or src.startswith(("http://", "https://", "data:")):
        return None
    doc_dir = posixpath.dirname(base_doc)
    joined = posixpath.normpath(posixpath.join(doc_dir, src)) if doc_dir else posixpath.normpath(src)
    joined = joined.lstrip("/")
    if joined in member_lookup:
        return member_lookup[joined]
    low = joined.lower()
    if low in lower_lookup:
        return lower_lookup[low]
    # Fallback by basename if unique
    base = posixpath.basename(low)
    matches = [orig for k, orig in lower_lookup.items() if posixpath.basename(k) == base]
    return matches[0] if len(matches) == 1 else None


def extract_epub_photo_candidates(
    epub_path: Path,
    source_name: str,
    min_width: int = 100,
    min_height: int = 80,
    min_bytes: int = 1500,
) -> list[PhotoCandidate]:
    """Extract genuine dish photo candidates from an EPUB (filtering out logos, icons, and small thumbnails)."""
    if epub_path.is_dir():
        nested_epubs = sorted(p for p in epub_path.iterdir() if p.is_file() and p.suffix.lower() == ".epub")
        if nested_epubs and not (epub_path / "META-INF" / "container.xml").is_file():
            return extract_epub_photo_candidates(
                nested_epubs[0],
                source_name=source_name,
                min_width=min_width,
                min_height=min_height,
                min_bytes=min_bytes,
            )

    zf: zipfile.ZipFile | None = None
    try:
        if epub_path.is_dir():
            member_list = sorted(p.relative_to(epub_path).as_posix() for p in epub_path.rglob("*") if p.is_file())
            read_member = lambda rel: (epub_path / rel).read_bytes()
        else:
            zf = zipfile.ZipFile(epub_path, "r")
            member_list = zf.namelist()
            read_member = lambda rel: zf.read(rel)

        member_lookup = {n: n for n in member_list}
        lower_lookup = {n.lower(): n for n in member_list}
        spine_paths = er._parse_opf_spine(read_member, member_list)
        anchor_titles = _extract_toc_anchor_titles(read_member, member_list)

        # Pass 1: Read spine XHTML docs & count image frequency across whole book
        spine_docs: list[tuple[str, str]] = []
        img_freq: dict[str, int] = {}
        for sp in spine_paths:
            member = member_lookup.get(sp) or lower_lookup.get(sp.lower())
            if not member:
                continue
            try:
                raw = read_member(member).decode("utf-8", errors="replace")
            except Exception:
                continue
            spine_docs.append((member, raw))
            for m_img in _IMG_TAG_RE.finditer(raw):
                m_src = _SRC_ATTR_RE.search(m_img.group(0))
                if not m_src:
                    continue
                resolved = _resolve_epub_member(member, m_src.group(1), member_lookup, lower_lookup)
                if resolved:
                    img_freq[resolved] = img_freq.get(resolved, 0) + 1

        # Pass 2: Extract unique dish-like image candidates with surrounding title/text context
        candidates: list[PhotoCandidate] = []
        seen_members: set[str] = set()
        enclosing_tag_re = re.compile(r"<(?:p|div|figure|section|h[1-6])\b([^>]*)>\s*$", re.IGNORECASE)
        id_attr_re = re.compile(r"""\bid\s*=\s*["']([^"']+)["']""", re.IGNORECASE)
        class_attr_re = re.compile(r"""\bclass\s*=\s*["']([^"']+)["']""", re.IGNORECASE)

        for doc_member, raw in spine_docs:
            doc_base = posixpath.basename(doc_member).lower()
            if "cover" in doc_base or "toc" in doc_base or "ad." in doc_base:
                continue

            for m_img in _IMG_TAG_RE.finditer(raw):
                tag_str = m_img.group(0)
                m_src = _SRC_ATTR_RE.search(tag_str)
                if not m_src:
                    continue
                resolved = _resolve_epub_member(doc_member, m_src.group(1), member_lookup, lower_lookup)
                if not resolved or resolved in seen_members:
                    continue
                if img_freq.get(resolved, 0) > 2:
                    continue
                if _SKIP_IMG_NAME_RE.search(resolved):
                    continue

                # Check enclosing tag class/id (skip decorative title banners 'imaget'/'imageh' & cost icons 'imaged'/'imagedd')
                prefix_slice = raw[max(0, m_img.start() - 160) : m_img.start()]
                enclosing_attrs = ""
                m_enc = enclosing_tag_re.search(prefix_slice)
                if m_enc:
                    enclosing_attrs = m_enc.group(1)
                    m_cls = class_attr_re.search(enclosing_attrs)
                    if m_cls and any(c in ("imaget", "imaged", "imagedd", "imageh", "icon", "logo") for c in m_cls.group(1).lower().split()):
                        continue

                try:
                    img_bytes = read_member(resolved)
                except Exception:
                    continue
                if len(img_bytes) < min_bytes:
                    continue
                w, h = parse_image_dimensions(img_bytes)
                if w < min_width or h < min_height:
                    continue
                ratio = w / float(h)
                if ratio > 3.2 or ratio < 0.32:
                    continue

                # Look up TOC anchor title from img id, enclosing element id, or nearest preceding id in raw HTML
                anchor_title = ""
                for attr_src in (tag_str, enclosing_attrs):
                    m_id = id_attr_re.search(attr_src)
                    if m_id:
                        akey = f"{doc_base}#{m_id.group(1)}"
                        if akey in anchor_titles:
                            anchor_title = anchor_titles[akey]
                            break

                before_raw = raw[max(0, m_img.start() - 1200) : m_img.start()]
                if not anchor_title:
                    anchor_search_raw = raw[max(0, m_img.start() - 4000) : m_img.start()]
                    for prev_id in reversed(id_attr_re.findall(anchor_search_raw)):
                        akey = f"{doc_base}#{prev_id}"
                        if akey in anchor_titles:
                            anchor_title = anchor_titles[akey]
                            break
                after_raw = raw[m_img.end() : min(len(raw), m_img.end() + 1400)]
                before_txt = er._html_to_text(before_raw.encode("utf-8"))
                after_txt = er._html_to_text(after_raw.encode("utf-8"))

                m_alt = _ALT_ATTR_RE.search(tag_str)
                alt_txt = m_alt.group(1) if m_alt else ""
                nearby_title = anchor_title or _pick_nearby_title(before_txt, after_txt, alt_txt)
                nearby_text = f"{before_txt[-350:]}\n{after_txt[:1100]}".strip()

                if _NON_RECIPE_CONTEXT_RE.search(f"{nearby_title}\n{nearby_text[:400]}"):
                    continue

                seen_members.add(resolved)
                candidates.append(
                    PhotoCandidate(
                        source_name=source_name,
                        member_name=resolved,
                        image_bytes=img_bytes,
                        width=w,
                        height=h,
                        nearby_title=nearby_title,
                        nearby_text=nearby_text,
                    )
                )
        return candidates
    except (zipfile.BadZipFile, OSError, KeyError, ET.ParseError):
        return []
    finally:
        if zf is not None:
            zf.close()


# ---------------------------------------------------------------------------
# PDF Full-Page Dish Photo Extraction (Phase 1 — Full-Page Spreads Only)
# ---------------------------------------------------------------------------


def _extract_pdf_xobj_image_bytes(xobj: Any) -> bytes | None:
    """Return directly usable JPEG/JP2 bytes from a PDF image XObject without requiring Pillow."""
    flt = xobj.get("/Filter")
    if isinstance(flt, list):
        flt_names = [str(x) for x in flt]
    elif flt is not None:
        flt_names = [str(flt)]
    else:
        flt_names = []

    if "/DCTDecode" in flt_names:
        try:
            raw = xobj.get_data()
            if raw and raw[:2] == b"\xff\xd8":
                return bytes(raw)
        except Exception:
            return None
    return None


def _page_image_xobjects(page: Any) -> list[tuple[str, Any, int, int]]:
    res = page.get("/Resources")
    if res is None:
        return []
    if hasattr(res, "get_object"):
        res = res.get_object()
    xobjs = res.get("/XObject") if isinstance(res, dict) else None
    if xobjs is None:
        return []
    if hasattr(xobjs, "get_object"):
        xobjs = xobjs.get_object()
    if not isinstance(xobjs, dict):
        return []

    found: list[tuple[str, Any, int, int]] = []
    for key, ref in xobjs.items():
        try:
            obj = ref.get_object() if hasattr(ref, "get_object") else ref
            if obj.get("/Subtype") == "/Image":
                w = int(obj.get("/Width") or 0)
                h = int(obj.get("/Height") or 0)
                found.append((str(key), obj, w, h))
        except Exception:
            continue
    return found


def extract_pdf_fullpage_photo_candidates(
    pdf_path: Path,
    source_name: str,
    min_width: int = 400,
    min_height: int = 400,
) -> list[PhotoCandidate]:
    """Extract only full-page dish photos (low text, single large image) paired with adjacent recipe text pages."""
    return extract_pdf_photo_candidates(
        pdf_path,
        source_name=source_name,
        min_full_width=min_width,
        min_full_height=min_height,
        include_inline_thumbs=False,
    )


def extract_pdf_photo_candidates(
    pdf_path: Path,
    source_name: str,
    min_full_width: int = 400,
    min_full_height: int = 400,
    min_thumb_width: int = 80,
    min_thumb_height: int = 70,
    min_thumb_bytes: int = 1500,
    include_inline_thumbs: bool = True,
) -> list[PhotoCandidate]:
    """Extract full-page dish photos AND unique inline recipe thumbnails from PDFs (skipping repeated logos)."""
    try:
        reader = PdfReader(str(pdf_path))
        if getattr(reader, "is_encrypted", False):
            reader.decrypt("")
        total_pages = len(reader.pages)
    except Exception:
        return []

    if total_pages == 0:
        return []

    page_texts: list[str] = []
    page_imgs: list[list[tuple[str, Any, int, int, bytes | None, str]]] = []
    sig_freq: dict[tuple[int, int, str], int] = {}

    for idx in range(total_pages):
        page = reader.pages[idx]
        try:
            txt = (page.extract_text() or "").strip()
        except Exception:
            txt = ""
        page_texts.append(txt)

        imgs_raw = _page_image_xobjects(page)
        enriched: list[tuple[str, Any, int, int, bytes | None, str]] = []
        for k, obj, w, h in imgs_raw:
            if w < min_thumb_width or h < min_thumb_height:
                continue
            img_bytes = _extract_pdf_xobj_image_bytes(obj)
            if not img_bytes:
                continue
            digest = hashlib.sha1(img_bytes[:2048]).hexdigest()[:12]
            sig = (w, h, digest)
            sig_freq[sig] = sig_freq.get(sig, 0) + 1
            enriched.append((k, obj, w, h, img_bytes, digest))
        page_imgs.append(enriched)

    candidates: list[PhotoCandidate] = []
    for idx in range(total_pages):
        txt = page_texts[idx]
        imgs = page_imgs[idx]
        if not imgs:
            continue

        # Case 1: Full-page dish photo opposite a recipe page
        if len(txt) < 90:
            large_imgs = [
                item for item in imgs
                if item[2] >= min_full_width and item[3] >= min_full_height and 0.45 <= (item[2] / float(item[3])) <= 2.2
            ]
            if len(large_imgs) == 1:
                key, _xobj, w, h, img_bytes, _digest = large_imgs[0]
                adj_text = ""
                for neighbor in (idx + 1, idx - 1):
                    if 0 <= neighbor < total_pages and er.is_likely_recipe_text(page_texts[neighbor]):
                        adj_text = page_texts[neighbor]
                        break
                if adj_text and img_bytes:
                    nearby_title = _pick_nearby_title("", adj_text)
                    candidates.append(
                        PhotoCandidate(
                            source_name=source_name,
                            member_name=f"page-{idx + 1}-{key.lstrip('/')}",
                            image_bytes=img_bytes,
                            width=w,
                            height=h,
                            nearby_title=nearby_title,
                            nearby_text=adj_text[:1200],
                        )
                    )
            continue

        # Case 2: Inline embedded dish thumbnail on a recipe text page (ignoring repeated logos/headers)
        if include_inline_thumbs and (er.is_likely_recipe_text(txt) or er._has_ingredients_block(txt)):
            unique_imgs = [
                item for item in imgs
                if item[4] is not None
                and len(item[4]) >= min_thumb_bytes
                and sig_freq.get((item[2], item[3], item[5]), 0) <= 2
                and 0.38 <= (item[2] / float(item[3])) <= 2.8
            ]
            if not unique_imgs:
                continue
            # Pick the largest unique dish image on the page
            key, _xobj, w, h, img_bytes, _digest = max(unique_imgs, key=lambda it: it[2] * it[3])
            nearby_title = _pick_nearby_title("", txt)
            candidates.append(
                PhotoCandidate(
                    source_name=source_name,
                    member_name=f"page-{idx + 1}-{key.lstrip('/')}",
                    image_bytes=img_bytes,
                    width=w,
                    height=h,
                    nearby_title=nearby_title,
                    nearby_text=txt[:1200],
                )
            )

    return candidates


# ---------------------------------------------------------------------------
# Phase 2: Scanned PDF Photo Extraction (Apple Vision + Vorwerk Pointers)
# ---------------------------------------------------------------------------

_VORWERK_NEXT_RE = re.compile(r"^(?:\d+\s*[•·\-]\s*\d+\s+)?(.{3,95}?)\s*[>›»]\s*$")
_VORWERK_PREV_RE = re.compile(r"^\s*[<‹«]\s*(.{3,95}?)(?:\s+\d+\s*[•·\-]\s*\d+)?\s*$")


def extract_vorwerk_photo_pointer(text: str) -> tuple[str, str] | None:
    """Detect Vorwerk footer/header captions like 'Foie gras de canard >' or '< Sauce bordelaise'."""
    if not text:
        return None
    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
    if not lines:
        return None
    edge_lines = list(reversed(lines[-5:])) + lines[:3]
    for ln in edge_lines:
        m_next = _VORWERK_NEXT_RE.match(ln)
        if m_next:
            title = m_next.group(1).strip(" •·-")
            if len(title) >= 3 and not _NOISE_LINE_RE.match(title):
                return ("next", title)
        m_prev = _VORWERK_PREV_RE.match(ln)
        if m_prev:
            title = m_prev.group(1).strip(" •·-")
            if len(title) >= 3 and not _NOISE_LINE_RE.match(title):
                return ("prev", title)
    return None


def extract_scanned_pdf_photo_candidates(
    pdf_path: Path,
    source_name: str,
    scan_bin: Path,
    batch_size: int = 12,
    max_pages: int | None = None,
    dpi: int = 150,
) -> list[PhotoCandidate]:
    """Use native Apple Vision scan_pdf_photos binary to detect & crop dish photos from scanned PDFs."""
    if not scan_bin.is_file():
        return []
    try:
        reader = PdfReader(str(pdf_path))
        if getattr(reader, "is_encrypted", False):
            reader.decrypt("")
        total_pages = len(reader.pages)
    except Exception:
        return []
    if total_pages == 0:
        return []

    limit_pages = total_pages if max_pages is None else min(total_pages, max_pages)
    pages_data: dict[int, dict[str, Any]] = {}

    with tempfile.TemporaryDirectory(prefix="tk_scan_photos_") as tmp_dir_str:
        tmp_dir = Path(tmp_dir_str)
        for start_p in range(1, limit_pages + 1, batch_size):
            end_p = min(limit_pages, start_p + batch_size - 1)
            spec = f"{start_p}-{end_p}" if end_p > start_p else str(start_p)
            try:
                proc = subprocess.run(
                    [str(scan_bin), str(pdf_path), spec, str(tmp_dir), "--dpi", str(dpi)],
                    capture_output=True,
                    text=True,
                    timeout=max(60, 20 * (end_p - start_p + 1)),
                )
            except Exception:
                continue
            if proc.returncode != 0 or not proc.stdout.strip():
                continue
            try:
                payload = json.loads(proc.stdout)
            except json.JSONDecodeError:
                continue
            for p_str, p_info in (payload.get("pages") or {}).items():
                try:
                    pages_data[int(p_str)] = p_info
                except ValueError:
                    continue

        pointers: dict[int, tuple[str, str]] = {}
        for pnum, info in pages_data.items():
            ptr = extract_vorwerk_photo_pointer(str(info.get("text") or ""))
            if ptr:
                pointers[pnum] = ptr

        candidates: list[PhotoCandidate] = []
        for pnum in sorted(pages_data.keys()):
            info = pages_data[pnum]
            kind = str(info.get("kind") or "text_only")
            text = str(info.get("text") or "")
            crops = info.get("crops") or []
            if not crops or kind == "text_only":
                continue

            if kind == "quad_cards":
                for crop in crops:
                    cpath = tmp_dir / str(crop.get("file") or "")
                    if not cpath.is_file():
                        continue
                    cbytes = cpath.read_bytes()
                    w = int(crop.get("w") or 0)
                    h = int(crop.get("h") or 0)
                    if w <= 0 or h <= 0:
                        w, h = parse_image_dimensions(cbytes)
                    ctitle = str(crop.get("title") or "").strip()
                    if not ctitle:
                        continue
                    candidates.append(
                        PhotoCandidate(
                            source_name=source_name,
                            member_name=f"scan-{cpath.name}",
                            image_bytes=cbytes,
                            width=w,
                            height=h,
                            nearby_title=ctitle,
                            nearby_text=ctitle,
                        )
                    )
            elif kind == "full_photo":
                crop = crops[0]
                cpath = tmp_dir / str(crop.get("file") or "")
                if not cpath.is_file():
                    continue
                cbytes = cpath.read_bytes()
                w = int(crop.get("w") or 0)
                h = int(crop.get("h") or 0)
                if w <= 0 or h <= 0:
                    w, h = parse_image_dimensions(cbytes)

                # Prefer explicit Vorwerk pointer on previous/next page, else adjacent recipe text
                nearby_title = ""
                nearby_text = ""
                if (pnum - 1) in pointers and pointers[pnum - 1][0] == "next":
                    nearby_title = pointers[pnum - 1][1]
                    nearby_text = str(pages_data.get(pnum - 1, {}).get("text") or "")[:1200]
                elif (pnum + 1) in pointers and pointers[pnum + 1][0] == "prev":
                    nearby_title = pointers[pnum + 1][1]
                    nearby_text = str(pages_data.get(pnum + 1, {}).get("text") or "")[:1200]
                else:
                    for neighbor in (pnum - 1, pnum + 1):
                        ntext = str(pages_data.get(neighbor, {}).get("text") or "")
                        if ntext and (er.is_likely_recipe_text(ntext) or er._has_ingredients_block(ntext)):
                            nearby_title = _pick_nearby_title("", ntext)
                            nearby_text = ntext[:1200]
                            break

                if nearby_title or nearby_text:
                    candidates.append(
                        PhotoCandidate(
                            source_name=source_name,
                            member_name=f"scan-{cpath.name}",
                            image_bytes=cbytes,
                            width=w,
                            height=h,
                            nearby_title=nearby_title,
                            nearby_text=nearby_text,
                        )
                    )
            elif kind == "mixed_photo":
                crop = crops[0]
                cpath = tmp_dir / str(crop.get("file") or "")
                if not cpath.is_file():
                    continue
                if not (er.is_likely_recipe_text(text) or er._has_ingredients_block(text)):
                    continue
                cbytes = cpath.read_bytes()
                w = int(crop.get("w") or 0)
                h = int(crop.get("h") or 0)
                if w <= 0 or h <= 0:
                    w, h = parse_image_dimensions(cbytes)
                nearby_title = _pick_nearby_title("", text)
                candidates.append(
                    PhotoCandidate(
                        source_name=source_name,
                        member_name=f"scan-{cpath.name}",
                        image_bytes=cbytes,
                        width=w,
                        height=h,
                        nearby_title=nearby_title,
                        nearby_text=text[:1200],
                    )
                )

        return candidates


# ---------------------------------------------------------------------------
# Strict 1-to-1 Recipe Matching (Bilingual FR/EN Culinary Support)
# ---------------------------------------------------------------------------

_STOP_WORDS = {
    "de", "du", "des", "la", "le", "les", "un", "une", "au", "aux", "a", "en", "et", "ou", "avec", "sans",
    "sur", "sous", "pour", "par", "dans", "mon", "ma", "mes", "son", "sa", "ses", "facile", "rapide",
    "maison", "keto", "cetogene", "cetogenes", "recette", "recettes", "thermomix", "minute", "classique",
    "the", "and", "with", "for", "from", "easy", "quick", "style", "low", "carb", "recipe",
    "sel", "poivre", "eau", "huile", "selon", "gout", "pincee", "cuillere", "soupe", "cafe",
}

_EN_TO_FR_FOOD = {
    "avocado": "avocat", "egg": "oeuf", "eggs": "oeuf", "spinach": "epinard", "chicken": "poulet",
    "salmon": "saumon", "shrimp": "crevette", "prawn": "crevette", "beef": "boeuf", "pork": "porc",
    "cheese": "fromage", "broccoli": "brocoli", "cauliflower": "choufleur", "zucchini": "courgette",
    "mushroom": "champignon", "chocolate": "chocolat", "lemon": "citron", "lime": "citron",
    "strawberry": "fraise", "blueberry": "myrtille", "raspberry": "framboise", "coconut": "coco",
    "almond": "amande", "butter": "beurre", "cream": "creme", "garlic": "ail", "onion": "oignon",
    "soup": "soupe", "salad": "salade", "cake": "gateau", "bread": "pain", "waffle": "gaufre",
    "asparagus": "asperge", "cabbage": "chou", "mustard": "moutarde", "tuna": "thon", "lamb": "agneau",
    "duck": "canard", "turkey": "dinde", "veal": "veau", "ham": "jambon", "sausage": "saucisse",
    "tomato": "tomate", "pepper": "poivron", "cucumber": "concombre", "celery": "celeri",
    "pumpkin": "potiron", "squash": "courge", "walnut": "noix", "peanut": "arachide",
    "cinnamon": "cannelle", "vanilla": "vanille", "coffee": "cafe", "shake": "frappe",
    "stew": "ragout", "meatball": "boulette", "wing": "aile", "rib": "cote", "baked": "four",
    "roasted": "roti", "grilled": "grille", "fried": "frit", "stuffed": "farci", "creamy": "cremeux",
    "casserole": "gratin", "dip": "trempette", "pie": "tarte", "tart": "tarte", "mousse": "mousse",
}


def _tokenize_culinary(text: str) -> set[str]:
    slug = er.slugify(text).replace("chou-fleur", "choufleur")
    raw_tokens = [t for t in slug.split("-") if len(t) >= 3 and not t.isdigit()]
    tokens: set[str] = set()
    for tok in raw_tokens:
        base = tok[:-1] if len(tok) >= 5 and tok.endswith(("s", "x")) else tok
        if base in _STOP_WORDS or tok in _STOP_WORDS:
            continue
        mapped = _EN_TO_FR_FOOD.get(tok) or _EN_TO_FR_FOOD.get(base) or base
        tokens.add(mapped)
    return tokens


def _score_precomputed(
    c_title_slug: str,
    c_title_toks: set[str],
    c_all_toks: set[str],
    r_title_slug: str,
    r_title_toks: set[str],
    r_ing_toks: set[str],
) -> float:
    """Compute similarity score in [0, 1.5] from pre-tokenized candidate and recipe fields."""
    if r_title_slug and c_title_slug and (
        r_title_slug == c_title_slug or (len(r_title_slug) >= 10 and r_title_slug in c_title_slug)
    ):
        return 1.25

    title_score = 0.0
    if r_title_toks and c_title_toks:
        inter = len(r_title_toks & c_title_toks)
        if inter > 0:
            recall = inter / len(r_title_toks)
            precision = inter / len(c_title_toks)
            title_score = (2.0 * recall * precision) / (recall + precision)
    elif r_title_toks and c_all_toks:
        inter_all = len(r_title_toks & c_all_toks)
        title_score = 0.65 * (inter_all / len(r_title_toks))

    ing_score = 0.0
    if r_ing_toks and c_all_toks:
        ing_inter = len(r_ing_toks & c_all_toks)
        ing_score = min(1.0, ing_inter / min(len(r_ing_toks), 6))

    if c_title_toks:
        if title_score == 0.0 and ing_score < 0.70:
            return 0.0
        return 0.72 * title_score + 0.28 * ing_score

    return 0.80 * ing_score if ing_score >= 0.65 else 0.0


def match_candidates_to_recipes(
    candidates: list[PhotoCandidate],
    recipes: list[dict[str, Any]],
    min_score: float = 0.48,
) -> dict[str, PhotoCandidate]:
    """Perform fast, strict greedy 1-to-1 matching between candidates and recipes."""
    pre_cands = [
        (
            ci,
            cand,
            er.slugify(cand.nearby_title),
            _tokenize_culinary(cand.nearby_title),
            _tokenize_culinary(f"{cand.nearby_title} {cand.nearby_text}"),
        )
        for ci, cand in enumerate(candidates)
    ]
    pre_recipes: list[tuple[str, str, set[str], set[str]]] = []
    for rec in recipes:
        rid = str(rec.get("id") or "")
        if not rid:
            continue
        r_title = str(rec.get("title") or "")
        r_ing_toks: set[str] = set()
        for ing in rec.get("ingredients") or []:
            if isinstance(ing, dict) and ing.get("name"):
                r_ing_toks.update(_tokenize_culinary(str(ing["name"])))
        pre_recipes.append((rid, er.slugify(r_title), _tokenize_culinary(r_title), r_ing_toks))

    scored_pairs: list[tuple[float, int, str, PhotoCandidate]] = []
    for ci, cand, c_slug, c_title_toks, c_all_toks in pre_cands:
        for rid, r_slug, r_title_toks, r_ing_toks in pre_recipes:
            sc = _score_precomputed(c_slug, c_title_toks, c_all_toks, r_slug, r_title_toks, r_ing_toks)
            if sc >= min_score:
                scored_pairs.append((sc, ci, rid, cand))

    scored_pairs.sort(key=lambda item: item[0], reverse=True)
    assigned_recipes: dict[str, PhotoCandidate] = {}
    used_candidates: set[int] = set()

    for _sc, ci, rid, cand in scored_pairs:
        if rid in assigned_recipes or ci in used_candidates:
            continue
        assigned_recipes[rid] = cand
        used_candidates.add(ci)

    return assigned_recipes


# ---------------------------------------------------------------------------
# WebP Optimization & Atomic Manifest Writer
# ---------------------------------------------------------------------------


def save_optimized_photo(
    image_bytes: bytes,
    photos_dir: Path,
    recipe_id: str,
    max_width: int = 640,
    quality: int = 80,
    overwrite: bool = False,
) -> str:
    """Save image_bytes as an optimized WebP (or fallback JPEG/PNG) under photos_dir and return filename."""
    photos_dir.mkdir(parents=True, exist_ok=True)
    cwebp_bin = shutil.which("cwebp") or ("/opt/homebrew/bin/cwebp" if Path("/opt/homebrew/bin/cwebp").exists() else None)
    w, _h = parse_image_dimensions(image_bytes)

    if cwebp_bin:
        filename = f"{recipe_id}.webp"
        dest = photos_dir / filename
        if dest.exists() and not overwrite:
            return filename
        suffix = ".png" if image_bytes[:8] == b"\x89PNG\r\n\x1a\n" else ".jpg"
        with tempfile.NamedTemporaryFile(suffix=suffix, delete=False) as src_tmp:
            src_tmp.write(image_bytes)
            src_path = Path(src_tmp.name)
        tmp_out = photos_dir / f".{recipe_id}.webp.tmp"
        try:
            cmd = [cwebp_bin, "-quiet", "-q", str(quality)]
            if w > max_width:
                cmd.extend(["-resize", str(max_width), "0"])
            cmd.extend([str(src_path), "-o", str(tmp_out)])
            proc = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
            if proc.returncode == 0 and tmp_out.is_file() and tmp_out.stat().st_size > 0:
                os.replace(tmp_out, dest)
                return filename
        finally:
            src_path.unlink(missing_ok=True)
            tmp_out.unlink(missing_ok=True)

    # Fallback: preserve original format atomically
    ext = ".png" if image_bytes[:8] == b"\x89PNG\r\n\x1a\n" else ".jpg"
    filename = f"{recipe_id}{ext}"
    dest = photos_dir / filename
    if not dest.exists() or overwrite:
        tmp_out = photos_dir / f".{filename}.tmp"
        tmp_out.write_bytes(image_bytes)
        os.replace(tmp_out, dest)
    return filename


def _save_manifest_atomic(manifest_path: Path, manifest: dict[str, dict[str, Any]]) -> None:
    manifest_path.parent.mkdir(parents=True, exist_ok=True)
    tmp = manifest_path.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(dict(sorted(manifest.items())), ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    os.replace(tmp, manifest_path)


def _load_existing_manifest(manifest_path: Path, photos_dir: Path) -> dict[str, dict[str, Any]]:
    if not manifest_path.is_file():
        return {}
    try:
        loaded = json.loads(manifest_path.read_text(encoding="utf-8"))
    except Exception:
        return {}
    if not isinstance(loaded, dict):
        return {}
    clean: dict[str, dict[str, Any]] = {}
    for k, v in loaded.items():
        if isinstance(v, str) and (photos_dir / v).is_file():
            w, h = parse_image_dimensions((photos_dir / v).read_bytes())
            clean[str(k)] = {"file": v, "kind": classify_photo_kind(w, h), "w": w, "h": h}
        elif isinstance(v, dict) and v.get("file") and (photos_dir / str(v["file"])).is_file():
            fname = str(v["file"])
            w = int(v.get("w") or 0)
            h = int(v.get("h") or 0)
            kind = str(v.get("kind") or classify_photo_kind(w, h))
            clean[str(k)] = {"file": fname, "kind": kind, "w": w, "h": h}
    return clean


# ---------------------------------------------------------------------------
# CLI Pipeline (Strictly Read-Only on thermoketo_recipes.json)
# ---------------------------------------------------------------------------


def run_photo_pipeline(argv: list[str] | None = None) -> int:
    repo_root = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(
        description="ThermoKeto Phase 1 — Extraction des photos EPUB et PDF plein cadre vers photos/ (lecture seule sur thermoketo_recipes.json)."
    )
    parser.add_argument("--root", type=Path, default=repo_root / "tmx_pdfs", help="Dossier racine des sources")
    parser.add_argument("--recipes", type=Path, default=repo_root / "thermoketo_recipes.json", help="Base JSON des recettes (lecture seule)")
    parser.add_argument("--checkpoint", type=Path, default=repo_root / "extraction_checkpoint.json", help="Checkpoint d'extraction (lecture seule, pour borner les PDF scannés en cours)")
    parser.add_argument("--photos-dir", type=Path, default=repo_root / "photos", help="Dossier de sortie des photos optimisées")
    parser.add_argument("--scan-bin", type=Path, default=repo_root / "scan_pdf_photos", help="Chemin du binaire Apple Vision scan_pdf_photos")
    parser.add_argument("--no-scanned", action="store_true", help="Désactiver la détection photo Apple Vision sur les PDF scannés")
    parser.add_argument("--source", choices=("all", "tmx", "keto"), default="all", help="Filtrer par bibliothèque")
    parser.add_argument("--file", dest="file_filter", default=None, help="Filtrer par sous-chaîne dans le chemin relatif du livre")
    parser.add_argument("--max-width", type=int, default=640, help="Largeur max WebP en pixels (défaut: 640)")
    parser.add_argument("--quality", type=int, default=80, help="Qualité WebP (défaut: 80)")
    parser.add_argument("--min-score", type=float, default=0.48, help="Score minimal d'association (défaut: 0.48)")
    parser.add_argument("--overwrite", action="store_true", help="Réécrire les photos déjà extraites")
    args = parser.parse_args(argv)

    if not args.recipes.is_file():
        print(f"[ThermoKeto Photos] Fichier recettes introuvable : {args.recipes}", file=sys.stderr)
        return 1

    recipes: list[dict[str, Any]] = json.loads(args.recipes.read_text(encoding="utf-8"))
    by_source: dict[str, list[dict[str, Any]]] = {}
    for rec in recipes:
        src_key = er.slugify(str(rec.get("source") or ""))
        if src_key:
            by_source.setdefault(src_key, []).append(rec)

    raw_files = er.discover_source_files(args.root, source_filter=args.source, name_filter=args.file_filter)
    unique_files = raw_files if args.file_filter else er.deduplicate_source_files(raw_files)[0]

    checkpoint: dict[str, Any] = {}
    if args.checkpoint.is_file():
        try:
            loaded_cp = json.loads(args.checkpoint.read_text(encoding="utf-8"))
            if isinstance(loaded_cp, dict):
                checkpoint = loaded_cp
        except Exception:
            checkpoint = {}

    manifest_path = args.photos_dir / "manifest.json"
    manifest = _load_existing_manifest(manifest_path, args.photos_dir)

    total_candidates = 0
    total_matched = 0

    for sf in unique_files:
        src_key = er.slugify(sf.source_name)
        book_recipes = by_source.get(src_key, [])
        if not book_recipes:
            continue

        if sf.kind in ("epub_file", "epub_dir"):
            candidates = extract_epub_photo_candidates(sf.abs_path, source_name=sf.source_name)
        else:
            candidates = extract_pdf_photo_candidates(sf.abs_path, source_name=sf.source_name)
            if not candidates and not args.no_scanned and args.scan_bin.is_file():
                cp_entry = checkpoint.get(sf.rel_path) or {}
                max_p: int | None = None
                if cp_entry.get("status") == "in_progress":
                    # Bound Vision scan to pages already extracted (+2 lookahead for opposite photo page)
                    max_p = int(cp_entry.get("last_unit_index", 0)) + 3
                candidates = extract_scanned_pdf_photo_candidates(
                    sf.abs_path,
                    source_name=sf.source_name,
                    scan_bin=args.scan_bin,
                    max_pages=max_p,
                )

        total_candidates += len(candidates)
        if not candidates:
            continue

        matches = match_candidates_to_recipes(candidates, book_recipes, min_score=args.min_score)
        full_here = 0
        thumb_here = 0
        for rid, cand in matches.items():
            fname = save_optimized_photo(
                cand.image_bytes,
                photos_dir=args.photos_dir,
                recipe_id=rid,
                max_width=args.max_width,
                quality=args.quality,
                overwrite=args.overwrite,
            )
            kind = classify_photo_kind(cand.width, cand.height)
            manifest[rid] = {"file": fname, "kind": kind, "w": cand.width, "h": cand.height}
            total_matched += 1
            if kind == "full":
                full_here += 1
            else:
                thumb_here += 1

        print(
            f"  [{sf.kind:9s}] {sf.source_name[:52]:52s} : {len(candidates):4d} candidates -> "
            f"{len(matches):3d} associées ({full_here} HD, {thumb_here} vignettes)"
        )

    _save_manifest_atomic(manifest_path, manifest)
    full_total = sum(1 for v in manifest.values() if v.get("kind") == "full")
    thumb_total = sum(1 for v in manifest.values() if v.get("kind") != "full")
    total_bytes = sum(
        (args.photos_dir / str(v["file"])).stat().st_size
        for v in manifest.values()
        if (args.photos_dir / str(v["file"])).is_file()
    )
    print(
        f"\n[ThermoKeto Photos] Terminé : {len(manifest)} photo(s) active(s) dans {args.photos_dir.name}/ "
        f"({full_total} HD + {thumb_total} vignettes, {total_bytes / (1024 * 1024):.1f} Mo)."
    )
    return 0


if __name__ == "__main__":
    sys.exit(run_photo_pipeline())
