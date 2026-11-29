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
