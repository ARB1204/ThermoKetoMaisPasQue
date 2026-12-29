import json
import struct
import zipfile
import zlib
from pathlib import Path
from unittest.mock import MagicMock, patch

import extract_photos as ep


def _make_png(width: int, height: int, rgb: tuple[int, int, int] = (160, 90, 70)) -> bytes:
    """Create a valid uncompressed-friendly PNG of exact width x height using only stdlib."""
    def _chunk(tag: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    # Build varied scanlines so compressed size is realistic (> 12 KB for large test photos)
    row_bytes = bytearray()
    for y in range(height):
        row_bytes.append(0)
        for x in range(width):
            row_bytes.append((rgb[0] + x * 7 + y * 3) & 0xFF)
            row_bytes.append((rgb[1] + x * 5 + y * 11) & 0xFF)
            row_bytes.append((rgb[2] + x * 13 + y * 2) & 0xFF)
    idat = zlib.compress(bytes(row_bytes), level=1)
    return b"\x89PNG\r\n\x1a\n" + _chunk(b"IHDR", ihdr) + _chunk(b"IDAT", idat) + _chunk(b"IEND", b"")


def test_parse_image_dimensions_reads_png_and_jpeg_headers():
    png_bytes = _make_png(480, 320)
    assert ep.parse_image_dimensions(png_bytes) == (480, 320)

    # Minimal valid JPEG SOF0 header (640 x 420)
    sof0_payload = struct.pack(">BHHB", 8, 420, 640, 3) + b"\x01\x11\x00\x02\x11\x00\x03\x11\x00"
    jpeg_bytes = b"\xff\xd8\xff\xc0" + struct.pack(">H", len(sof0_payload) + 2) + sof0_payload + b"\xff\xd9"
    assert ep.parse_image_dimensions(jpeg_bytes) == (640, 420)
    assert ep.parse_image_dimensions(b"not an image") == (0, 0)


def test_classify_photo_kind_distinguishes_full_and_low_res_thumb():
    assert ep.classify_photo_kind(640, 480) == "full"
    assert ep.classify_photo_kind(320, 220) == "full"
    assert ep.classify_photo_kind(262, 177) == "thumb"
    assert ep.classify_photo_kind(200, 135) == "thumb"
    assert ep.classify_photo_kind(120, 90) == "thumb"


def test_extract_epub_photo_candidates_skips_repeated_icons_and_small_images(tmp_path: Path):
    epub_path = tmp_path / "Livre Keto Test.epub"
    dish_a = _make_png(480, 320, (190, 80, 60))
    dish_b = _make_png(500, 340, (60, 140, 90))
    dish_thumb = _make_png(200, 135, (140, 110, 60))
    tiny_bullet = _make_png(50, 65, (100, 100, 100))
    icon_img = _make_png(320, 240, (20, 20, 20))
    cover_img = _make_png(500, 700, (10, 40, 80))

    with zipfile.ZipFile(epub_path, "w") as zf:
        zf.writestr(
            "META-INF/container.xml",
            '<?xml version="1.0"?><container><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>',
        )
        zf.writestr(
            "OEBPS/content.opf",
            '<package><manifest>'
            '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>'
            '<item id="c0" href="cover.xhtml" media-type="application/xhtml+xml"/>'
            '<item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/>'
            '<item id="c2" href="ch2.xhtml" media-type="application/xhtml+xml"/>'
            '<item id="c3" href="ch3.xhtml" media-type="application/xhtml+xml"/>'
            '</manifest><spine><itemref idref="c0"/><itemref idref="c1"/><itemref idref="c2"/><itemref idref="c3"/></spine></package>',
        )
        zf.writestr(
            "OEBPS/toc.ncx",
            '<ncx><navMap>'
            '<navPoint id="n1"><navLabel><text>Mayonnaise maison</text></navLabel><content src="ch2.xhtml#rec-mayo"/></navPoint>'
            '</navMap></ncx>',
        )
        zf.writestr("OEBPS/cover.xhtml", '<html><body><img src="images/cover.png"/></body></html>')
        zf.writestr(
            "OEBPS/ch1.xhtml",
            '<html><body>'
            '<h2>1. Oeufs au four à l\'avocat</h2>'
            '<img src="images/icon.png"/><img src="images/icon.png"/><img src="images/icon.png"/>'
            '<img src="images/tiny.png"/>'
            '<p><img src="images/avocat.png"/></p>'
            '<p>Ingrédients : 1 avocat, 2 oeufs, sel, poivre.</p>'
            '</body></html>',
        )
        zf.writestr(
            "OEBPS/ch2.xhtml",
            '<html><body>'
            '<p class="imaged"><img src="images/icon.png"/></p>'
            '<p class="imageh" id="rec-mayo"><img src="images/banner.png"/></p>'
            '<p class="image"><img src="images/mayo.png"/></p>'
            '<p>Tu as besoin de 1 jaune d\'oeuf, 20 g de moutarde, 100 ml d\'huile de noisette.</p>'
            '</body></html>',
        )
        zf.writestr(
            "OEBPS/ch3.xhtml",
            '<html><body>'
            '<h2>3. Salade de chèvre chaud</h2>'
            '<p><img src="images/salade_thumb.png"/></p>'
            '<p>Ingrédients : 100 g fromage de chèvre, 150 g salade verte, noix.</p>'
            '</body></html>',
        )
        zf.writestr("OEBPS/images/cover.png", cover_img)
        zf.writestr("OEBPS/images/icon.png", icon_img)
        zf.writestr("OEBPS/images/tiny.png", tiny_bullet)
        zf.writestr("OEBPS/images/banner.png", _make_png(520, 220, (240, 200, 60)))
        zf.writestr("OEBPS/images/avocat.png", dish_a)
        zf.writestr("OEBPS/images/mayo.png", dish_b)
        zf.writestr("OEBPS/images/salade_thumb.png", dish_thumb)

    candidates = ep.extract_epub_photo_candidates(epub_path, source_name="Livre Keto Test")
    members = [c.member_name for c in candidates]
    assert len(candidates) == 3
    assert any("avocat.png" in m for m in members)
    assert any("mayo.png" in m for m in members)
    assert any("salade_thumb.png" in m for m in members)
    assert not any("cover.png" in m or "icon.png" in m or "tiny.png" in m or "banner.png" in m for m in members)

    avocat_c = next(c for c in candidates if "avocat.png" in c.member_name)
    mayo_c = next(c for c in candidates if "mayo.png" in c.member_name)
    thumb_c = next(c for c in candidates if "salade_thumb.png" in c.member_name)
    assert "avocat" in avocat_c.nearby_title.lower()
    assert "mayonnaise" in mayo_c.nearby_title.lower()
    assert ep.classify_photo_kind(avocat_c.width, avocat_c.height) == "full"
    assert ep.classify_photo_kind(thumb_c.width, thumb_c.height) == "thumb"


def test_match_candidates_to_recipes_assigns_1_to_1_and_rejects_mismatches():
    recipes = [
        {
            "id": "oeufs-au-four-a-l-avocat",
            "title": "Œufs au four à l'avocat",
            "source": "Livre Keto Test",
            "ingredients": [
                {"section": "Principal", "name": "Avocat", "qty": 1, "unit": "pièce"},
                {"section": "Principal", "name": "Œufs", "qty": 2, "unit": "pièces"},
            ],
        },
        {
            "id": "mayonnaise-maison",
            "title": "Mayonnaise maison",
            "source": "Livre Keto Test",
            "ingredients": [
                {"section": "Principal", "name": "Jaune d'œuf", "qty": 1, "unit": "pièce"},
                {"section": "Principal", "name": "Moutarde", "qty": 20, "unit": "g"},
                {"section": "Principal", "name": "Huile de noisette", "qty": 100, "unit": "ml"},
            ],
        },
        {
            "id": "tarte-au-citron-meringuee",
            "title": "Tarte au citron meringuée",
            "source": "Livre Keto Test",
            "ingredients": [
                {"section": "Principal", "name": "Citrons jaunes", "qty": 3, "unit": "pièces"},
                {"section": "Principal", "name": "Beurre", "qty": 100, "unit": "g"},
            ],
        },
    ]
    cands = [
        ep.PhotoCandidate(
            source_name="Livre Keto Test",
            member_name="avocat.png",
            image_bytes=b"img-avocat",
            width=480,
            height=320,
            nearby_title="2. Oeufs au four à l'avocat",
            nearby_text="Portions: 2 Ingrédients: 1 avocat coupé en deux, 2 oeufs, sel.",
        ),
        ep.PhotoCandidate(
            source_name="Livre Keto Test",
            member_name="mayo.png",
            image_bytes=b"img-mayo",
            width=500,
            height=340,
            nearby_title="Mayonnaise maison",
            nearby_text="Tu as besoin de 1 jaune d'oeuf, 20 g de moutarde, 100 ml d'huile de noisette.",
        ),
        ep.PhotoCandidate(
            source_name="Livre Keto Test",
            member_name="intro_graph.png",
            image_bytes=b"img-graph",
            width=500,
            height=340,
            nearby_title="Chapitre 1 : Les principes de la cétose",
            nearby_text="Pourcentage de macros journaliers pour démarrer l'alimentation cétogène.",
        ),
    ]

    matches = ep.match_candidates_to_recipes(cands, recipes)
    assert set(matches.keys()) == {"oeufs-au-four-a-l-avocat", "mayonnaise-maison"}
    assert matches["oeufs-au-four-a-l-avocat"].member_name == "avocat.png"
    assert matches["mayonnaise-maison"].member_name == "mayo.png"
    assert "tarte-au-citron-meringuee" not in matches


def test_extract_pdf_fullpage_photo_candidates_skips_thumbnails_and_pairs_adjacent_recipe(tmp_path: Path):
    fake_pdf = tmp_path / "La France Gourmande.pdf"
    fake_pdf.write_bytes(b"%PDF-1.4\n")

    big_img_bytes = _make_png(600, 720, (180, 110, 60))
    tiny_img_bytes = _make_png(180, 120, (90, 90, 90))

    class FakeXObj(dict):
        def __init__(self, width, height, data, flt="/DCTDecode"):
            super().__init__({"/Subtype": "/Image", "/Width": width, "/Height": height, "/Filter": flt})
            self._data = data

        def get_object(self):
            return self

        def get_data(self):
            return self._data

    def _make_page(text: str, xobjs: dict):
        p = MagicMock()
        p.extract_text.return_value = text
        p.get.side_effect = lambda key, default=None: {"/XObject": xobjs} if key == "/Resources" else default
        return p

    page_full_photo = _make_page("  15  ", {"/Im0": FakeXObj(600, 720, big_img_bytes, flt="/FlateDecode")})
    page_recipe = _make_page(
        "Cannelés bordelais\nPour 12 gros cannelés\n500 g de lait entier\n2 œufs\n220 g de sucre\n120 g de farine\n"
        "Mettre dans le bol et mixer 20 sec / vitesse 5. Enfourner 1 h.",
        {"/ImTiny": FakeXObj(180, 120, tiny_img_bytes, flt="/DCTDecode")},
    )
    mock_reader = MagicMock()
    mock_reader.is_encrypted = False
    mock_reader.pages = [page_full_photo, page_recipe]

    # When rendering a full-page photo via pdf_page_renderer, return valid image bytes
    with (
        patch("extract_photos.PdfReader", return_value=mock_reader),
        patch("extract_photos._extract_pdf_xobj_image_bytes", return_value=big_img_bytes),
    ):
        cands = ep.extract_pdf_fullpage_photo_candidates(fake_pdf, source_name="La France Gourmande")

    assert len(cands) == 1
    assert cands[0].width == 600 and cands[0].height == 720
    assert "cannelés" in cands[0].nearby_title.lower()


def test_extract_pdf_photo_candidates_extracts_inline_thumbnails_and_skips_repeated_logos(tmp_path: Path):
    fake_pdf = tmp_path / "1200 recettes pour thermomix.pdf"
    fake_pdf.write_bytes(b"%PDF-1.4\n")

    logo_bytes = b"\xff\xd8\xff\xe0" + (b"LOGO" * 600) + b"\xff\xd9"
    thumb1_bytes = b"\xff\xd8\xff\xe0" + (b"FLAM" * 900) + b"\xff\xd9"
    thumb2_bytes = b"\xff\xd8\xff\xe0" + (b"FLAN" * 800) + b"\xff\xd9"

    class FakeXObj(dict):
        def __init__(self, width, height, data, flt="/DCTDecode"):
            super().__init__({"/Subtype": "/Image", "/Width": width, "/Height": height, "/Filter": flt})
            self._data = data

        def get_object(self):
            return self

        def get_data(self):
            return self._data

    def _make_page(text: str, xobjs: dict):
        p = MagicMock()
        p.extract_text.return_value = text
        p.get.side_effect = lambda key, default=None: {"/XObject": xobjs} if key == "/Resources" else default
        return p

    p1 = _make_page(
        "2.27 Flammekueche\nIngrédients\n500 g pâte à pain\n200 g crème fraîche\n200 g lardons\nPréparation\nEnfourner 10 min à 240°C.",
        {"/R9": FakeXObj(140, 105, logo_bytes), "/R424": FakeXObj(262, 177, thumb1_bytes)},
    )
    p2 = _make_page(
        "2.28 Flan minute au roquefort\nIngrédients\n150 g farine\n3 œufs\n500 ml lait\nPréparation\nMixer 1 min 30 vitesse 5.",
        {"/R9": FakeXObj(140, 105, logo_bytes), "/R432": FakeXObj(170, 162, thumb2_bytes)},
    )
    p3 = _make_page(
        "2.29 Soupe de courgettes\nIngrédients\n500 g courgettes\n300 g eau\nPréparation\nCuire 15 min / 100°C.",
        {"/R9": FakeXObj(140, 105, logo_bytes)},
    )
    mock_reader = MagicMock()
    mock_reader.is_encrypted = False
    mock_reader.pages = [p1, p2, p3]

    with patch("extract_photos.PdfReader", return_value=mock_reader):
        cands = ep.extract_pdf_photo_candidates(fake_pdf, source_name="1200 recettes pour thermomix")

    assert len(cands) == 2
    titles = [c.nearby_title.lower() for c in cands]
    assert any("flammekueche" in t for t in titles)
    assert any("flan minute au roquefort" in t for t in titles)
    assert all(ep.classify_photo_kind(c.width, c.height) == "thumb" for c in cands)


def test_run_photo_pipeline_writes_webp_and_manifest_without_modifying_recipes_json(tmp_path: Path):
    root = tmp_path / "tmx_pdfs"
    (root / "keto").mkdir(parents=True)
    epub_path = root / "keto" / "Livre Keto Test.epub"
    dish_png = _make_png(480, 320, (170, 90, 50))
    with zipfile.ZipFile(epub_path, "w") as zf:
        zf.writestr(
            "META-INF/container.xml",
            '<?xml version="1.0"?><container><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>',
        )
        zf.writestr(
            "OEBPS/content.opf",
            '<package><manifest><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest>'
            '<spine><itemref idref="c1"/></spine></package>',
        )
        zf.writestr(
            "OEBPS/ch1.xhtml",
            '<html><body><h2>Omelette aux épinards</h2><img src="images/omelette.png"/>'
            '<p>Ingrédients : 3 œufs, 100 g épinards, 20 g beurre.</p></body></html>',
        )
        zf.writestr("OEBPS/images/omelette.png", dish_png)

    recipes_path = tmp_path / "thermoketo_recipes.json"
    original_recipes = [
        {
            "id": "omelette-aux-epinards",
            "title": "Omelette aux épinards",
            "source": "Livre Keto Test",
            "ingredients": [
                {"section": "Principal", "name": "Œufs", "qty": 3, "unit": "pièces"},
                {"section": "Principal", "name": "Épinards", "qty": 100, "unit": "g"},
            ],
        }
    ]
    recipes_bytes = json.dumps(original_recipes, ensure_ascii=False).encode("utf-8")
    recipes_path.write_bytes(recipes_bytes)

    photos_dir = tmp_path / "photos"
    rc = ep.run_photo_pipeline([
        "--root", str(root),
        "--recipes", str(recipes_path),
        "--photos-dir", str(photos_dir),
    ])
    assert rc == 0
    # thermoketo_recipes.json must remain byte-for-byte untouched
    assert recipes_path.read_bytes() == recipes_bytes

    manifest_path = photos_dir / "manifest.json"
    assert manifest_path.is_file()
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    assert "omelette-aux-epinards" in manifest
    entry = manifest["omelette-aux-epinards"]
    assert isinstance(entry, dict)
    assert entry["kind"] == "full"
    assert entry["w"] == 480 and entry["h"] == 320
    photo_file = photos_dir / entry["file"]
    assert photo_file.is_file()
    assert photo_file.stat().st_size > 100


def test_extract_vorwerk_photo_pointer_parses_next_and_prev_captions():
    assert ep.extract_vorwerk_photo_pointer("12 • 13\nFoie gras de canard >") == ("next", "Foie gras de canard")
    assert ep.extract_vorwerk_photo_pointer("< Sauce bordelaise\n14 • 15") == ("prev", "Sauce bordelaise")
    assert ep.extract_vorwerk_photo_pointer("Recette classique sans flèche") is None


def test_extract_scanned_pdf_photo_candidates_handles_vorwerk_spread_quad_cards_and_mixed_crop(tmp_path: Path):
    fake_pdf = tmp_path / "Livre Scanne.pdf"
    fake_pdf.write_bytes(b"%PDF-1.4\n")
    fake_bin = tmp_path / "scan_pdf_photos"
    fake_bin.write_text("#!/bin/sh\n", encoding="utf-8")

    img_full = _make_png(600, 720, (190, 90, 60))
    img_q1 = _make_png(420, 480, (200, 70, 50))
    img_q2 = _make_png(420, 480, (170, 110, 90))
    img_crop = _make_png(460, 320, (80, 150, 70))

    def fake_run(cmd, capture_output, text, timeout):
        out_dir = Path(cmd[3])
        out_dir.mkdir(parents=True, exist_ok=True)
        p2_full = out_dir / "p2_full.png"
        p3_q1 = out_dir / "p3_q1.png"
        p3_q2 = out_dir / "p3_q2.png"
        p4_crop = out_dir / "p4_crop.png"
        p2_full.write_bytes(img_full)
        p3_q1.write_bytes(img_q1)
        p3_q2.write_bytes(img_q2)
        p4_crop.write_bytes(img_crop)

        payload = {
            "pages": {
                "1": {
                    "kind": "text_only",
                    "text": "Foie gras de canard\n1 foie gras de canard\n4 c. à soupe de Cognac\nCuire 12 min / Varoma / vitesse 2.\nFoie gras de canard >",
                    "crops": [],
                },
                "2": {
                    "kind": "full_photo",
                    "text": "",
                    "crops": [{"file": p2_full.name, "w": 600, "h": 720, "title": ""}],
                },
                "3": {
                    "kind": "quad_cards",
                    "text": "Gazpacho\nCharlottes aux deux saumons",
                    "crops": [
                        {"file": p3_q1.name, "w": 420, "h": 480, "title": "Gazpacho"},
                        {"file": p3_q2.name, "w": 420, "h": 480, "title": "Charlottes aux deux saumons"},
                    ],
                },
                "4": {
                    "kind": "mixed_photo",
                    "text": "Velouté de courgettes\nIngrédients\n500 g courgettes\n400 g eau\nCuire 15 min / 100°C.",
                    "crops": [{"file": p4_crop.name, "w": 460, "h": 320, "title": ""}],
                },
            },
            "errors": {},
        }
        return MagicMock(returncode=0, stdout=json.dumps(payload), stderr="")

    mock_reader = MagicMock()
    mock_reader.is_encrypted = False
    mock_reader.pages = [MagicMock() for _ in range(4)]

    with (
        patch("extract_photos.PdfReader", return_value=mock_reader),
        patch("extract_photos.subprocess.run", side_effect=fake_run),
    ):
        cands = ep.extract_scanned_pdf_photo_candidates(
            fake_pdf,
            source_name="Livre Scanne",
            scan_bin=fake_bin,
        )

    assert len(cands) == 4
    titles = [c.nearby_title.lower() for c in cands]
    assert any("foie gras de canard" in t for t in titles)
    assert any("gazpacho" in t for t in titles)
    assert any("charlottes aux deux saumons" in t for t in titles)
    assert any("velouté de courgettes" in t for t in titles)


def test_scan_pdf_photos_binary_exists_and_fails_cleanly_on_missing_file():
    import subprocess

    repo_root = Path(__file__).resolve().parent.parent
    scan_bin = repo_root / "scan_pdf_photos"
    gitignore = (repo_root / ".gitignore").read_text(encoding="utf-8")
    assert "scan_pdf_photos" in gitignore
    assert scan_bin.is_file(), "Compiled scan_pdf_photos binary must exist"
    proc = subprocess.run([str(scan_bin), "/nonexistent/missing.pdf", "1", "/tmp"], capture_output=True, text=True, timeout=10)
    assert proc.returncode != 0


def test_run_photo_pipeline_file_filter_targets_only_matching_book(tmp_path: Path):
    root = tmp_path / "tmx_pdfs"
    (root / "keto").mkdir(parents=True)
    dish_png = _make_png(480, 320, (170, 90, 50))
    for fname, title, img_name in (
        ("Livre A.epub", "Omelette aux épinards", "a.png"),
        ("Livre B.epub", "Saumon au beurre", "b.png"),
    ):
        with zipfile.ZipFile(root / "keto" / fname, "w") as zf:
            zf.writestr(
                "META-INF/container.xml",
                '<?xml version="1.0"?><container><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>',
            )
            zf.writestr(
                "OEBPS/content.opf",
                '<package><manifest><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest>'
                '<spine><itemref idref="c1"/></spine></package>',
            )
            zf.writestr(
                "OEBPS/ch1.xhtml",
                f'<html><body><h2>{title}</h2><img src="images/{img_name}"/><p>Ingrédients : 3 œufs, 100 g beurre.</p></body></html>',
            )
            zf.writestr(f"OEBPS/images/{img_name}", dish_png)

    recipes_path = tmp_path / "recipes.json"
    recipes_path.write_text(
        json.dumps([
            {"id": "omelette-aux-epinards", "title": "Omelette aux épinards", "source": "Livre A", "ingredients": [{"name": "Œufs"}]},
            {"id": "saumon-au-beurre", "title": "Saumon au beurre", "source": "Livre B", "ingredients": [{"name": "Saumon"}]},
        ], ensure_ascii=False),
        encoding="utf-8",
    )
    photos_dir = tmp_path / "photos"

    rc = ep.run_photo_pipeline([
        "--root", str(root),
        "--recipes", str(recipes_path),
        "--photos-dir", str(photos_dir),
        "--file", "keto/Livre A.epub",
    ])
    assert rc == 0
    manifest = json.loads((photos_dir / "manifest.json").read_text(encoding="utf-8"))
    assert "omelette-aux-epinards" in manifest
    assert "saumon-au-beurre" not in manifest
