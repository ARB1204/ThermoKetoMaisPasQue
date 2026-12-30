import json
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OCR_BIN = ROOT / "ocr_pdf"
SAMPLE_PDF = ROOT / "tmx_pdfs/tmx/Les Soupes en 4 Saisons.pdf"


def test_ocr_binary_exists_and_extracts_real_pdf_page():
    assert OCR_BIN.exists(), "ocr_pdf binary must be compiled"
    proc = subprocess.run(
        [str(OCR_BIN), str(SAMPLE_PDF), "1"],
        capture_output=True,
        text=True,
        timeout=60,
    )
    assert proc.returncode == 0, proc.stderr
    payload = json.loads(proc.stdout)
    assert "pages" in payload and "1" in payload["pages"]
    assert len(payload["pages"]["1"].strip()) >= 10


def test_ocr_binary_supports_range_and_reports_out_of_range_page_in_errors():
    proc = subprocess.run(
        [str(OCR_BIN), str(SAMPLE_PDF), "1,99999"],
        capture_output=True,
        text=True,
        timeout=60,
    )
    assert proc.returncode == 0, proc.stderr
    payload = json.loads(proc.stdout)
    assert "1" in payload["pages"]
    assert "99999" in payload["errors"]


def test_ocr_binary_fails_cleanly_on_missing_file():
    proc = subprocess.run(
        [str(OCR_BIN), "/nonexistent/file.pdf", "1"],
        capture_output=True,
        text=True,
        timeout=30,
    )
    assert proc.returncode != 0
    assert proc.stderr.strip() != ""


def test_ocr_swift_uses_strict_weak_ordering_for_line_sorting():
    src = (ROOT / "ocr_pdf.swift").read_text(encoding="utf-8")
    assert "if abs(ay - by) >" not in src, "Non-transitive comparator violates Swift strict weak ordering"


def test_ocr_swift_handles_rotated_pdf_pages():
    src = (ROOT / "ocr_pdf.swift").read_text(encoding="utf-8")
    assert "page.rotation" in src
    assert "page.transform(for: .mediaBox)" in src


def test_ocr_swift_implements_multicolumn_xy_cut_ordering():
    src = (ROOT / "ocr_pdf.swift").read_text(encoding="utf-8")
    assert "func orderRegions(" in src
    assert "findVerticalGutter(" in src
    assert "findHorizontalSplits(" in src
