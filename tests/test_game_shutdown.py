"""A quit regression must observe process exit, not merely a printed success."""
import os
import json
import queue
import shutil
import subprocess
import sys
import threading
import time
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
GODOT = os.environ.get('GODOT', shutil.which('godot') or '/home/ubuntu/tools/godot/Godot_v4.7.2-stable_linux.x86_64')


# Observe the Windows child handle inside Windows; WSL's /init proxy can outlive it.
WINDOWS_EXIT_PROBE = '''
import json, queue, subprocess, sys, threading, time
child = subprocess.Popen(sys.argv[1:], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
output = queue.Queue()
def read_output():
    for line in child.stdout:
        output.put((line, time.monotonic()))
        print(line, end='', flush=True)
    output.put((None, time.monotonic()))
reader = threading.Thread(target=read_output, daemon=True)
reader.start()
try:
    while True:
        line, seen = output.get(timeout=110)
        if line is None:
            raise RuntimeError('Godot exited before quit request')
        if 'FINAL_QUIT_STARTED' in line:
            break
    timed_out = False
    try:
        child.wait(timeout=max(0, seen + 5 - time.monotonic()))
    except subprocess.TimeoutExpired:
        timed_out = True
        child.kill()
        child.wait(timeout=5)
    elapsed = time.monotonic() - seen
    reader.join(timeout=1)
    print('NATIVE_PROCESS_EXIT ' + json.dumps(dict(code=child.returncode, elapsed_s=elapsed, timed_out=timed_out)), flush=True)
finally:
    if child.poll() is None:
        child.kill()
    child.wait(timeout=5)
'''


def test_exit_probe_reports_surviving_process():
    result = subprocess.run([sys.executable, '-u', '-c', WINDOWS_EXIT_PROBE,
                             sys.executable, '-u', '-c',
                             "import time; print('FINAL_QUIT_STARTED', flush=True); time.sleep(60)"],
                            capture_output=True, text=True, timeout=15)
    assert result.returncode == 0, result.stdout + result.stderr
    report = next(line for line in result.stdout.splitlines() if line.startswith('NATIVE_PROCESS_EXIT '))
    observed = json.loads(report.removeprefix('NATIVE_PROCESS_EXIT '))
    assert observed['timed_out'] and observed['elapsed_s'] >= 5, report


def run_fixture(mode, tmp_path, extra_env=None, *, godot=GODOT, forced=False, exit_code=0):
    if not Path(godot).exists():
        pytest.skip('Godot executable not installed; set GODOT')
    env = {**os.environ, 'XDG_DATA_HOME': str(tmp_path), **(extra_env or {})}
    env.pop('DISPLAY', None)
    env.pop('WAYLAND_DISPLAY', None)
    project = str(ROOT / 'godot')
    wsl_windows = godot.endswith('.exe') and os.name != 'nt'
    if wsl_windows:
        project = subprocess.check_output(['wslpath', '-w', project], text=True).strip()
    command = [godot, '--headless', '--path', project,
               '--script', 'res://tests/shutdown.gd', '--', mode]
    if wsl_windows:
        python = os.environ.get('WINDOWS_PYTHON', '/mnt/c/Godot/Python312/python.exe')
        if not Path(python).exists():
            pytest.skip('native Windows Python is needed to observe the Windows process handle under WSL')
        command[0] = subprocess.check_output(['wslpath', '-w', godot], text=True).strip()
        command = [python, '-u', '-c', WINDOWS_EXIT_PROBE, *command]
    proc = subprocess.Popen(command,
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
    native_exit = None
    try:
        while True:
            try:
                line = output.get(timeout=120 if godot.endswith('.exe') else 30)
            except queue.Empty:
                pytest.fail('Godot did not reach quit request:\n' + ''.join(lines))
            assert line is not None, ''.join(lines)
            if 'FINAL_QUIT_STARTED' in line:
                break
        started = time.monotonic()
        if wsl_windows:
            # The probe enforces the five-second deadline using the actual Windows handle.
            while True:
                try:
                    line = output.get(timeout=15)
                except queue.Empty:
                    pytest.fail('Windows exit probe did not report:\n' + ''.join(lines))
                assert line is not None, ''.join(lines)
                if line.startswith('NATIVE_PROCESS_EXIT '):
                    native_exit = json.loads(line.removeprefix('NATIVE_PROCESS_EXIT '))
                    break
            assert not native_exit['timed_out'] and native_exit['elapsed_s'] < 5, ''.join(lines)
            code, elapsed = native_exit['code'], native_exit['elapsed_s']
        else:
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                pytest.fail('Godot hung after quit request:\n' + ''.join(lines))
            elapsed = time.monotonic() - started
            reader.join(timeout=1)
            code = proc.returncode
        transcript = ''.join(lines)
        if forced:
            assert code == (0 if godot.endswith('.exe') else -9), transcript
            assert transcript.count('SHUTDOWN_TIMEOUT phase=') == 1, transcript
            assert transcript.count('CLEANUP_COMPLETE music=1 time=1 server=1 owner_alive=true task_retained=true') == 1, transcript
            assert 'OWNER_DESTROYED' not in transcript, transcript
            assert 2.5 <= elapsed < 5, transcript
        else:
            assert code == exit_code, transcript
        assert 'SCRIPT ERROR' not in ''.join(lines), ''.join(lines)
        assert 'FAIL:' not in ''.join(lines), ''.join(lines)
        return transcript
    finally:
        if proc.poll() is None:
            if godot.endswith('.exe') and native_exit is None:
                pid = next((line.split('FIXTURE_PID=')[1].strip() for line in lines if 'FIXTURE_PID=' in line), None)
                if pid:
                    taskkill = 'taskkill' if os.name == 'nt' else '/mnt/c/Windows/System32/taskkill.exe'
                    subprocess.run([taskkill, '/F', '/PID', pid],
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=10)
            proc.kill()
        proc.wait(timeout=5)
        reader.join(timeout=1)


@pytest.mark.parametrize('mode', ['menu', 'running', 'paused', 'save', 'window', 'restart'])
def test_quit_exits_with_active_workers(mode, tmp_path):
    run_fixture(mode, tmp_path)


def test_direct_quit_preserves_exit_code(tmp_path):
    transcript = run_fixture('direct_code', tmp_path, exit_code=23)
    assert 'DIRECT_QUIT_CODE=23' in transcript


def test_orphan_tasks_reaped_during_play(tmp_path):
    transcript = run_fixture('orphan_reap', tmp_path)
    assert 'ORPHAN_REAP complete=true live_retained=true' in transcript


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


@pytest.mark.parametrize('worker', ['parse', 'person', 'chunk'])
@pytest.mark.parametrize('path', ['quit', 'paused', 'window', 'menu_stop', 'direct'])
def test_stalled_worker_exits(worker, path, tmp_path):
    run_fixture(f'stalled_{worker}_{path}', tmp_path, forced=True)


@pytest.mark.parametrize('owned', [False, True])
def test_timeout_cleans_owned_server_only(owned, tmp_path):
    server = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(60)'])
    status = tmp_path / 'startup.json'
    status.write_text('{}')
    temporary = status.with_suffix('.json.tmp')
    temporary.write_text('{}')
    try:
        run_fixture('stalled_parse_quit', tmp_path,
                    {'RRT_SHUTDOWN_SERVER_PID': str(server.pid) if owned else '0',
                     'RRT_SHUTDOWN_STATUS_PATH': str(status)}, forced=True)
        assert not status.exists() and not temporary.exists()
        if owned:
            server.wait(timeout=5)
        else:
            assert server.poll() is None
    finally:
        if server.poll() is None:
            server.kill()
        server.wait(timeout=5)


@pytest.mark.parametrize('ack', ['success', 'failure', 'missing'])
def test_deadline_waits_for_save_ack(ack, tmp_path):
    transcript = run_fixture(f'save_delayed_{ack}', tmp_path, forced=ack == 'success')
    assert 'SAVE_PENDING_ALIVE' in transcript
    if ack == 'success':
        assert transcript.index('SAVE_ACKNOWLEDGED') < transcript.index('SHUTDOWN_TIMEOUT')
    else:
        assert 'SAVE_RETRY_CANCEL_AVAILABLE' in transcript
        assert 'SHUTDOWN_TIMEOUT' not in transcript


@pytest.mark.parametrize('worker', ['parse', 'person', 'chunk'])
def test_stalled_worker_exits_native_windows(worker, tmp_path):
    binary = GODOT if os.name == 'nt' else '/mnt/c/Godot/Godot_v4.7.2-stable_win64_console.exe'
    if not Path(binary).exists():
        pytest.skip('native Windows Godot not available')
    if os.name == 'nt':
        run_fixture(f'stalled_{worker}_quit', tmp_path, godot=binary, forced=True)
    else:
        import fcntl
        with (tmp_path.parent.parent / 'native-shutdown.lock').open('w') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            run_fixture(f'stalled_{worker}_quit', tmp_path, godot=binary, forced=True)


def test_shutdown_deadline_spans_all_phases(tmp_path):
    transcript = run_fixture('stalled_combined_quit', tmp_path, forced=True)
    assert 'SHUTDOWN_TIMEOUT phase=person' in transcript
    elapsed = float(transcript.split('SHUTDOWN_ELAPSED_MS=')[1].splitlines()[0])
    assert 2900 <= elapsed < 4000, transcript
