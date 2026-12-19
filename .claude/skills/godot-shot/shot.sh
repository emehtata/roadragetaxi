#!/usr/bin/env bash
# Render the real game and save a screenshot.
#
# usage: shot.sh OUT.png [--wait SECONDS] [--godot-arg ARG]... [SERVER ARGS...]
#   OUT.png          where the screenshot goes (an absolute path is safest)
#   --wait S         seconds of play before the screenshot (default 15)
#   --godot-arg ARG  extra user argument for the game (after --), e.g. --godot-arg --zoom --godot-arg 2
#   --engine-arg ARG engine argument (before --), e.g. --engine-arg --rendering-method --engine-arg forward_plus
#   SERVER ARGS      passed to `python -m theroadragetrip.server`, e.g.
#                    --preset Helsinki --start-time 2026-09-27T00:30 --no-historical-weather
#
# The server's log is written next to the screenshot (OUT.png.log). The
# server is stopped by its own PID - never by a pattern, which can match
# the calling shell.
set -u
if [ $# -lt 1 ]; then
  sed -n '2,13p' "$0"
  exit 2
fi
out=$(realpath -m "$1"); shift
wait_s=15
godot_args=()
engine_args=()
server_args=()
while [ $# -gt 0 ]; do
  case "$1" in
    --wait) wait_s=$2; shift 2 ;;
    --godot-arg) godot_args+=("$2"); shift 2 ;;
    --engine-arg) engine_args+=("$2"); shift 2 ;;
    *) server_args+=("$1"); shift ;;
  esac
done

repo=$(cd "$(dirname "$0")/../../.." && pwd)
godot=${GODOT:-}
if [ -z "$godot" ] && [ -f /proc/sys/fs/binfmt_misc/WSLInterop ]; then
  godot=/mnt/c/Godot/Godot_v4.7.2-stable_win64_console.exe
fi
if [ -z "$godot" ]; then
  godot=$(ls "$HOME"/tools/godot/Godot_v*-stable_linux.x86_64 2>/dev/null | sort | tail -1)
fi
if [ ! -x "$godot" ]; then
  echo "Godot binary not found (set GODOT=/path/to/godot)" >&2
  exit 1
fi
# A free port, so a running game or another shot is never disturbed.
port=$("$repo/.venv/bin/python" -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')

mkdir -p "$(dirname "$out")"
rm -f "$out"
cd "$repo"
PYTHONPATH=src .venv/bin/python -m theroadragetrip.server --port "$port" "${server_args[@]}" > "$out.log" 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null; wait "$server" 2>/dev/null' EXIT

if ! .venv/bin/python tools/wait_for_port.py 127.0.0.1 "$port" 300; then
  echo "The server did not start; its log: $out.log" >&2
  tail -20 "$out.log" >&2
  exit 1
fi
project=godot
shot_path=$out
renderer_args=(--rendering-method forward_plus --rendering-driver vulkan --display-driver x11)
if [[ "$godot" == *.exe ]]; then
  project=$(wslpath -w "$repo/godot")
  shot_path=$(wslpath -w "$out")
  renderer_args=(--rendering-method forward_plus --rendering-driver vulkan)
fi
timeout $((wait_s + 120)) "$godot" --path "$project" "${renderer_args[@]}" "${engine_args[@]}" \
  -- --port "$port" --screenshot "$shot_path" --screenshot-wait "$wait_s" "${godot_args[@]}" 2>&1 \
  | tee "$out.client.log" | grep -E "SCRIPT ERROR|Parse Error|screenshot saved|Using Device" >&2

grep -E '^(STALL|STALL_TMPDIAG|TMPDIAG|BENCH|DRIVE) ' "$out.client.log" > "$out.summary.txt"
if [ -f "$out" ]; then
  echo "$out"
elif grep -q '^BENCH ' "$out.client.log"; then
  echo "$out.summary.txt"  # --bench ended the run: no screenshot is expected
else
  echo "No screenshot was saved; server log: $out.log" >&2
  exit 1
fi
