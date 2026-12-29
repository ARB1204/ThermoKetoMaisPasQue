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


def test_extract_epub_photo_candidates_skips_repeated_icons_and_small_images(tmp_path: Path):
    epub_path = tmp_path / "Livre Keto Test.epub"
    dish_a = _make_png(480, 320, (190, 80, 60))
    dish_b = _make_png(500, 340, (60, 140, 90))
    tiny_thumb = _make_png(120, 90, (100, 100, 100))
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
            '</manifest><spine><itemref idref="c0"/><itemref idref="c1"/><itemref idref="c2"/></spine></package>',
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
        zf.writestr("OEBPS/images/cover.png", cover_img)
        zf.writestr("OEBPS/images/icon.png", icon_img)
        zf.writestr("OEBPS/images/tiny.png", tiny_thumb)
        zf.writestr("OEBPS/images/banner.png", _make_png(520, 220, (240, 200, 60)))
        zf.writestr("OEBPS/images/avocat.png", dish_a)
        zf.writestr("OEBPS/images/mayo.png", dish_b)

    candidates = ep.extract_epub_photo_candidates(epub_path, source_name="Livre Keto Test")
    members = [c.member_name for c in candidates]
    assert len(candidates) == 2
    assert any("avocat.png" in m for m in members)
    assert any("mayo.png" in m for m in members)
    assert not any("cover.png" in m or "icon.png" in m or "tiny.png" in m or "banner.png" in m for m in members)

    avocat_c = next(c for c in candidates if "avocat.png" in c.member_name)
    mayo_c = next(c for c in candidates if "mayo.png" in c.member_name)
    assert "avocat" in avocat_c.nearby_title.lower()
    assert "mayonnaise" in mayo_c.nearby_title.lower()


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
    photo_file = photos_dir / manifest["omelette-aux-epinards"]
    assert photo_file.is_file()
    assert photo_file.stat().st_size > 100
