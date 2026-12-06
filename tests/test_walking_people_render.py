"""Exercise live deferred person meshes, not the synchronous visual default."""
import os
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
GODOT = os.environ.get('GODOT', '/home/ubuntu/tools/godot/Godot_v4.7.2-stable_linux.x86_64')


def test_advancing_person_meshes_and_cold_restart(tmp_path):
    if not Path(GODOT).exists():
        pytest.skip('Godot executable not installed; set GODOT')
    env = {**os.environ, 'XDG_DATA_HOME': str(tmp_path)}
    env.pop('DISPLAY', None)
    env.pop('WAYLAND_DISPLAY', None)
    result = subprocess.run([GODOT, '--headless', '--path', str(ROOT / 'godot'),
                             '--script', 'res://tests/person_build_stall.gd'],
                            capture_output=True, text=True, timeout=40, env=env)
    output = result.stdout + result.stderr
    assert result.returncode == 0 and 'Person build stall: ok' in output, output
    assert 'SCRIPT ERROR' not in output and 'leaked' not in output, output
