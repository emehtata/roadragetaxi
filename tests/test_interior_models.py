"""Selected Cozy Home source scenes retain exact CC0 provenance and complete originals."""
import hashlib
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / "godot/assets/interiors/cozy_home"
SELECTED = {"bed", "sofa", "wardrobe", "bookshelf", "toilet"}


def test_selected_interiors_have_exact_source_and_cc0():
    assert {path.name for path in ASSETS.iterdir() if path.is_dir()} == SELECTED
    for slug in SELECTED:
        folder = ASSETS / slug
        provenance = json.loads((folder / "source.json").read_text())
        manifest = json.loads((folder / "manifest.json").read_text())
        original = folder / provenance["download_filename"]
        assert provenance["sha256"] == hashlib.sha256(original.read_bytes()).hexdigest()
        assert provenance["license"] == manifest["extras"]["license"] == "CC0-1.0"
        assert manifest["extras"]["set"] == "Cozy Home Kit"
        assert provenance["download_url"] == f"https://grab3d.com/dl/{slug}/{slug}.glb"
        assert "CC0" in (folder / "LICENSE.txt").read_text()
        assert provenance["triangles"] == manifest["triangles"]


def test_selected_sources_are_referenced_and_credited():
    source = (ROOT / "godot/home_furniture_3d.gd").read_text()
    sources = (ROOT / "godot/assets/interiors/SOURCES.md").read_text()
    for slug in SELECTED:
        assert f'"{slug}"' in source
        assert slug in sources
    i18n = (ROOT / "godot/i18n.gd").read_text()
    assert i18n.count('"credits_cozy_home":') == 3
    assert 'T.text("credits_cozy_home", language)' in (ROOT / "godot/startup.gd").read_text()
