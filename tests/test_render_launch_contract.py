"""Launch paths name Forward+ / Vulkan explicitly; no GLES/Compatibility fallback."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LAUNCHERS = ["Makefile", "tools/run-windows.ps1", ".claude/skills/godot-shot/shot.sh", "tools/visual_test.py"]


def test_forward_plus_vulkan_and_removed_flags():
    project = (ROOT / "godot/project.godot").read_text(encoding="utf-8")
    assert 'renderer/rendering_method="forward_plus"' in project
    assert 'rendering_device/driver.windows="vulkan"' in project
    for name in LAUNCHERS:
        text = (ROOT / name).read_text(encoding="utf-8")
        assert not re.search(r"opengl3|gl_compatibility|\bcompatibility\b", text, re.I), name
        assert "forward_plus" in text and "vulkan" in text, name
    startup = (ROOT / "godot/startup.gd").read_text(encoding="utf-8")
    assert "get_video_adapter_name" in startup and "Unsupported device" in startup
    assert "RENDERER_ARGS" in (ROOT / "tools/visual_quality_audit.py").read_text(encoding="utf-8")


def test_removed_make_target_rejects_before_launch():
    import subprocess
    result = subprocess.run(["make", "run-2d"], cwd=ROOT, capture_output=True, text=True, timeout=10)
    assert result.returncode != 0
    assert "make run" in result.stdout + result.stderr


def test_removed_visual_view_rejected_before_server(tmp_path):
    import importlib.util
    spec = importlib.util.spec_from_file_location("visual_test", ROOT / "tools/visual_test.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    import pytest
    with pytest.raises(ValueError, match="3D"):
        module.run_one({"id": "legacy", "view": "2d"}, "2026-06-20T15:00", tmp_path)


def test_removed_game_flags_exit_before_server_launch(tmp_path):
    import os
    import subprocess
    godot = Path("/home/ubuntu/tools/godot/Godot_v4.7.2-stable_linux.x86_64")
    if not godot.exists():
        import pytest
        pytest.skip("Linux headless Godot not installed")
    for args in [["--outdoor-2d"], ["--buildings", "2d"], ["--buildings=2d"]]:
        result = subprocess.run([str(godot), "--headless", "--path", str(ROOT / "godot"), "--", *args],
                                capture_output=True, text=True, timeout=30,
                                env=dict(os.environ, XDG_DATA_HOME=str(tmp_path)))
        assert result.returncode == 2, result.stdout + result.stderr
        assert "Unsupported option" in result.stdout + result.stderr
        assert "make run" in result.stdout + result.stderr
        assert "cities from the simulation" not in result.stdout + result.stderr


def test_world_renderer_has_no_canvas_composite():
    renderer = (ROOT / "godot/buildings_3d.gd").read_text(encoding="utf-8")
    for legacy in ["SubViewport.new()", "Sprite2D.new()", "make_shadow_ground", "_shadow_view"]:
        assert legacy not in renderer
    assert not (ROOT / "godot/shadow_ground.gdshader").exists()


def test_no_legacy_world_activation():
    chunk = (ROOT / "godot/map_chunk.gd").read_text(encoding="utf-8")
    assert not re.search(r"static (?:var|func) (?:outdoor_3d|buildings_3d|default_3d|wants_3d)\b", chunk)
    for path in (ROOT / "godot").rglob("*.gd"):
        assert not re.search(r"\b(?:MapChunk|MapChunkScript|Chunk)\.(?:outdoor_3d|buildings_3d|default_3d|wants_3d)\b",
                             path.read_text(encoding="utf-8")), path
        assert not re.search(r"\b(?:B3|Buildings3D)\.(?:opaque|use_shaded)\b",
                             path.read_text(encoding="utf-8")), path
    assert not (ROOT / "godot/night_layer.gd").exists()
    renderer = (ROOT / "godot/buildings_3d.gd").read_text(encoding="utf-8")
    assert not re.search(r"static var opaque\b", renderer)
    assert "static func use_shaded(" not in renderer
    wildlife = (ROOT / "godot/wildlife.gd").read_text(encoding="utf-8")
    assert "func _draw_animal(" not in wildlife
    detail = (ROOT / "godot/chunk_detail.gd").read_text(encoding="utf-8")
    assert "func draw_areas(" not in detail
    holiday = (ROOT / "godot/holiday_layer.gd").read_text(encoding="utf-8")
    assert "func _draw_flag(" not in holiday
    assert "decorations = Node2D.new()" not in holiday
    weather = (ROOT / "godot/weather_layer.gd").read_text(encoding="utf-8")
    assert "_ripple_points" not in weather
    assert "ripples = Node2D.new()" not in weather
    entities = (ROOT / "godot/entity_layer.gd").read_text(encoding="utf-8")
    assert "func _trailer_body(" not in entities
    assert "node.draw.connect(_draw_trail" not in entities
    for fallback in ["func _car_body_2d(", "func _draw_people(", "func _train_car("]:
        assert fallback not in entities
    assert "func _draw()" not in entities
    for allocation in ["_people = Node2D.new()", "_cars = Node2D.new()", "_trains = Node2D.new()", "_ferries = Node2D.new()"]:
        assert allocation not in entities
