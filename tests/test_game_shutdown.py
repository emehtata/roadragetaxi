"""A quit regression must observe process exit, not merely a printed success."""
import os
import queue
import shutil
import subprocess
import sys
import threading
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
GODOT = os.environ.get('GODOT', shutil.which('godot') or '/home/ubuntu/tools/godot/Godot_v4.7.2-stable_linux.x86_64')


def run_fixture(mode, tmp_path, extra_env=None):
    if not Path(GODOT).exists():
        pytest.skip('Godot executable not installed; set GODOT')
    env = {**os.environ, 'XDG_DATA_HOME': str(tmp_path), **(extra_env or {})}
    env.pop('DISPLAY', None)
    env.pop('WAYLAND_DISPLAY', None)
    proc = subprocess.Popen([GODOT, '--headless', '--path', str(ROOT / 'godot'),
                             '--script', 'res://tests/shutdown.gd', '--', mode],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=env)
    lines = []
    output = queue.Queue()

    def read_output():
        for line in proc.stdout:
            lines.append(line)
            output.put(line)
        output.put(None)

    reader = threading.Thread(target=read_output, daemon=True)
    reader.start()
    try:
        while True:
            try:
                line = output.get(timeout=30)
            except queue.Empty:
                pytest.fail('Godot did not reach quit request:\n' + ''.join(lines))
            assert line is not None, ''.join(lines)
            if 'FINAL_QUIT_STARTED' in line:
                break
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            pytest.fail('Godot hung after quit request:\n' + ''.join(lines))
        reader.join(timeout=1)
        assert proc.returncode == 0, ''.join(lines)
        assert 'SCRIPT ERROR' not in ''.join(lines), ''.join(lines)
        assert 'FAIL:' not in ''.join(lines), ''.join(lines)
    finally:
        if proc.poll() is None:
            proc.kill()
        proc.wait(timeout=5)
        reader.join(timeout=1)


@pytest.mark.parametrize('mode', ['menu', 'running', 'paused', 'save', 'window', 'restart'])
def test_quit_exits_with_active_workers(mode, tmp_path):
    run_fixture(mode, tmp_path)


@pytest.mark.parametrize('owned', [False, True])
def test_server_cleanup_respects_ownership(owned, tmp_path):
    server = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(60)'])
    status = tmp_path / 'startup.json'
    status.write_text('{}')
    temporary = status.with_suffix('.json.tmp')
    temporary.write_text('{}')
    try:
        run_fixture('owned' if owned else 'external', tmp_path,
                    {'RRT_SHUTDOWN_SERVER_PID': str(server.pid),
                     'RRT_SHUTDOWN_STATUS_PATH': str(status)})
        assert not status.exists() and not temporary.exists()
        if owned:
            server.wait(timeout=5)
        else:
            assert server.poll() is None
    finally:
        if server.poll() is None:
            server.kill()
        server.wait(timeout=5)


def test_save_quit_waits_for_acknowledgement(tmp_path):
    if not Path(GODOT).exists():
        pytest.skip('Godot executable not installed; set GODOT')
    result = subprocess.run([GODOT, '--headless', '--path', str(ROOT / 'godot'),
                             '--script', 'res://tests/pause_save.gd'],
                            capture_output=True, text=True, timeout=30,
                            env={**os.environ, 'XDG_DATA_HOME': str(tmp_path)})
    output = result.stdout + result.stderr
    assert result.returncode == 0 and 'PAUSE_SAVE failures=0' in output, output
    assert 'SCRIPT ERROR' not in output, output
