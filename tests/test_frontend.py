import re
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
INDEX = ROOT / "index.html"
SW = ROOT / "sw.js"
JSC_BIN = Path("/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc")


def _check_js_syntax(js_code: str) -> None:
    with tempfile.NamedTemporaryFile("w", suffix=".js", encoding="utf-8", delete=False) as tmp:
        tmp.write(js_code)
        tmp_path = tmp.name
    try:
        proc = subprocess.run(
            [str(JSC_BIN), "-e", f"checkSyntax({tmp_path!r});"],
            capture_output=True,
            text=True,
            timeout=15,
        )
        assert proc.returncode == 0, proc.stderr or proc.stdout
    finally:
        Path(tmp_path).unlink(missing_ok=True)


def test_index_html_and_sw_js_syntax_and_es2019_safety():
    html = INDEX.read_text(encoding="utf-8")
    scripts = re.findall(r"<script[^>]*>(.*?)</script>", html, flags=re.S)
    assert scripts, "index.html must contain inline script"
    combined_js = "\n".join(scripts)
    sw_js = SW.read_text(encoding="utf-8")

    for name, src in (("index.html", combined_js), ("sw.js", sw_js)):
        assert "?." not in src, f"Optional chaining (?.) forbidden in {name} for Smart TV ES2019 compatibility"
        assert "??" not in src, f"Nullish coalescing (??) forbidden in {name} for Smart TV ES2019 compatibility"
        _check_js_syntax(src)


def test_index_html_has_required_pwa_schema_security_and_copyright():
    html = INDEX.read_text(encoding="utf-8")
    for token in [
        'lang="fr"',
        "viewport-fit=cover",
        "apple-mobile-web-app-capable",
        "black-translucent",
        "icons/apple-touch-icon.png",
        "./manifest.webmanifest",
        "./sw.js",
        "./thermoketo_recipes.json",
        "Soupes & Potages",
        "Poissons & Varoma",
        "Plats Cétogènes",
        "Gâteaux & Desserts Classiques",
        "Pains & Pâtes",
        "Autres",
        "escapeHtml",
        "wakeLock",
        "AudioContext",
    ]:
        assert token in html, f"Missing required token: {token}"
    assert "Licence GNU GPL-3.0" not in html
    assert "Arnaud B." not in html
    for illus in ["plat", "soupe", "poisson", "cake", "chocolat", "millefeuille", "pain", "beurre"]:
        assert illus in html, f"Missing illustration handler: {illus}"
    assert "https://cdn" not in html and "fonts.googleapis" not in html


def test_index_html_coerces_and_escapes_active_servings():
    html = INDEX.read_text(encoding="utf-8")
    assert "Math.max(1, parseInt(found.servings, 10) || 4)" in html
    assert "escapeHtml(String(state.activeServings))" in html


def test_index_html_minor_ux_hardening_and_mobile_filters():
    html = INDEX.read_text(encoding="utf-8")
    # 1. Prototype-safe ILLUS_BG lookup
    assert "Object.prototype.hasOwnProperty.call(ILLUS_BG" in html
    # 2. Manual JSON import only shows loaded toast when setRecipesData succeeds
    assert "if (setRecipesData(parsed))" in html
    # 3. Dedicated empty Favorites state returning to recipes
    assert "Aucun favori enregistré" in html
    assert "Explorer les recettes" in html
    # 4. Mobile filter drawer exposing Max Carbs, Source Book, and Sort on iPhone
    assert 'id="btnMobileFilters"' in html
    assert 'id="mobileFilterPanel"' in html
    assert 'id="mobileFilterCarbs"' in html
    assert 'id="mobileFilterSource"' in html
    assert 'id="mobileSortSelect"' in html


def test_index_html_displays_total_and_per_category_recipe_counters():
    html = INDEX.read_text(encoding="utf-8")
    assert 'id="statsSummaryBar"' in html
    assert "recettes disponibles" in html
    assert "data-stat-cat=" in html


def test_verriere_botanique_theme_category_icons_and_stylized_svgs():
    html = INDEX.read_text(encoding="utf-8")
    assert "#822F50" in html
    assert "#F8F5F1" in html
    assert "getCategoryIconSvg" in html
    assert "resolveDishImageKey" in html
    for key in [
        "plat", "soupe", "poisson", "crevettes", "viande", "porc", "volaille",
        "oeufs", "legumes", "salade", "fromage", "burger", "pizza",
        "cake", "chocolat", "millefeuille", "pain", "beurre", "boisson",
    ]:
        assert f"case '{key}':" in html, f"Missing stylized SVG illustration: {key}"


def test_resolve_dish_image_key_never_assigns_fish_to_meat_poultry_or_veg():
    """Execute the real JS resolveDishImageKey() in JSC against tricky recipes + all 19 dish types."""
    import json

    html = INDEX.read_text(encoding="utf-8")
    m_norm = re.search(r"(function normalizeText\(str\)\s*\{.*?\n    \})", html, flags=re.S)
    m_has = re.search(r"(function hasAnyWord\(text, words\)\s*\{.*?\n    \})", html, flags=re.S)
    m_res = re.search(r"(function resolveDishImageKey\(recipe\)\s*\{.*?\n    \})", html, flags=re.S)
    assert m_norm and m_has and m_res

    cases = [
        {"title": "Ailes de poulet grillées", "category": "Plats Cétogènes", "illustration": "poisson", "ingredients": [{"name": "Ailes de poulet"}]},
        {"title": "Magrets de canard cuites", "category": "Plats Cétogènes", "illustration": "poisson", "ingredients": [{"name": "Magrets de canard"}]},
        {"title": "Sauté de porc cuit au four", "category": "Poissons & Varoma", "illustration": "poisson", "ingredients": [{"name": "Porc"}]},
        {"title": "Boulettes de viande", "category": "Poissons & Varoma", "illustration": "poisson", "ingredients": [{"name": "Boeuf haché"}]},
        {"title": "Frites de Courgettes", "category": "Poissons & Varoma", "illustration": "poisson", "ingredients": [{"name": "Courgettes"}]},
        {"title": "Asparagus Eggs Benedict", "category": "Poissons & Varoma", "illustration": "poisson", "ingredients": [{"name": "Oeufs"}]},
        {"title": "Crevettes aux poireaux", "category": "Poissons & Varoma", "illustration": "poisson", "ingredients": [{"name": "Crevettes"}]},
        {"title": "Cabillaud au citron", "category": "Plats Cétogènes", "illustration": "plat", "ingredients": [{"name": "Cabillaud"}]},
        {"title": "Quiche Lorraine", "category": "Gâteaux & Desserts Classiques", "illustration": "cake", "ingredients": [{"name": "Oeufs"}, {"name": "Lardons"}]},
        {"title": "Burger Monsieur Keto", "category": "Plats Cétogènes", "illustration": "plat", "ingredients": [{"name": "Boeuf"}]},
        {"title": "Pizza Calliope", "category": "Pains & Pâtes", "illustration": "pain", "ingredients": [{"name": "Farine"}]},
        {"title": "Salade César avocat", "category": "Plats Cétogènes", "illustration": "plat", "ingredients": [{"name": "Laitue"}]},
        {"title": "Vin de framboise", "category": "Autres", "illustration": "plat", "ingredients": [{"name": "Framboises"}]},
    ]
    expected = [
        "volaille", "viande", "porc", "viande", "legumes", "oeufs",
        "crevettes", "poisson", "fromage", "burger", "pizza", "salade", "boisson",
    ]

    harness = (
        m_norm.group(1) + "\n" + m_has.group(1) + "\n" + m_res.group(1) + "\n"
        + f"var cases = {json.dumps(cases, ensure_ascii=False)};\n"
        + "print(JSON.stringify(cases.map(resolveDishImageKey)));\n"
    )
    with tempfile.NamedTemporaryFile("w", suffix=".js", encoding="utf-8", delete=False) as tmp:
        tmp.write(harness)
        tmp_path = tmp.name
    try:
        proc = subprocess.run([str(JSC_BIN), tmp_path], capture_output=True, text=True, timeout=15)
        assert proc.returncode == 0, proc.stderr or proc.stdout
        got = json.loads(proc.stdout.strip())
    finally:
        Path(tmp_path).unlink(missing_ok=True)
    assert got == expected, f"Mismatch: got={got} expected={expected}"


def test_index_html_has_progressive_rendering_and_search_preindex():
    html = INDEX.read_text(encoding="utf-8")
    assert "PAGE_SIZE = 48" in html
    assert "buildSearchIndex" in html
    assert 'id="btnLoadMore"' in html
    assert "IntersectionObserver" in html
    assert "searchDebounceTimer" in html


def test_index_html_supports_recipe_photos_with_svg_fallback_and_gitignore():
    html = INDEX.read_text(encoding="utf-8")
    sw = SW.read_text(encoding="utf-8")
    gitignore = (ROOT / ".gitignore").read_text(encoding="utf-8")

    assert "./photos/manifest.json" in html
    assert "photoManifest" in html
    assert "getRecipePhotoEntry" in html
    assert "card-photo" in html
    assert "detail-photo" in html
    assert "has-thumb" in html
    assert "card-thumb-wrap" in html
    assert "detail-thumb-side" in html
    assert 'loading="lazy"' in html
    assert 'id="filterPhoto"' in html
    assert "onlyWithPhoto" in html
    assert 'data-pill="photo"' in html
    assert "thermoketo-pwa-v13" in sw
    assert "photos/" in gitignore


def test_index_html_has_recipe_edit_and_delete_ui_with_api_and_offline_fallback():
    html = INDEX.read_text(encoding="utf-8")
    sw = SW.read_text(encoding="utf-8")

    for token in [
        'id="btnEditRecipe"',
        'id="btnDeleteRecipe"',
        'id="editModal"',
        'id="editRecipeForm"',
        'id="deleteConfirmModal"',
        'id="btnConfirmDelete"',
        "./api/recipes/",
        "thermoketo_overrides_v1",
        "thermoketo_deleted_v1",
    ]:
        assert token in html, f"Missing recipe edit/delete token in index.html: {token}"
    assert "/api/" in sw
