"""The bridge approaches are render metadata, independent of chunk clipping and ground lines."""
from pathlib import Path
import subprocess
from types import SimpleNamespace

from shapely.geometry import LineString

from theroadragetrip import map_chunks, static_world


def test_bridge_chain_profiles_keep_only_outer_connected_ends():
    parts = [LineString([(0, 0), (100, 0)]), LineString([(100, 0), (200, 0)])]
    assert static_world.rail_bridge_ends(parts) == [(0.0, 0.0), (200.0, 0.0)]


def test_bridge_endpoints_are_sent_across_chunk_boundary():
    rail = SimpleNamespace(kind="rail", is_bridge=True, points_m=[(490, 10), (600, 10)])
    ground = SimpleNamespace(kind="rail", is_bridge=False, points_m=[(-9000, 10), (490, 10)])
    world = SimpleNamespace(ways=[], railways=[rail, ground], waters=[], buildings=[])
    index = map_chunks.ChunkIndex(world)
    assert index.message("0_0")["rail_bridge_ends"] == [[490.0, 10.0]]
    assert index.message("1_0")["rail_bridge_ends"] == [[490.0, 10.0], [600.0, 10.0]]


def test_godot_bridge_support_and_mesh_regressions():
    repo = Path(__file__).resolve().parents[1]
    godot = Path("/home/ubuntu/tools/godot/Godot_v4.7.2-stable_linux.x86_64")
    result = subprocess.run([str(godot), "--headless", "--path", str(repo / "godot"), "--script", "res://tests/rail_bridge_continuity.gd"],
                            capture_output=True, text=True, timeout=60)
    assert result.returncode == 0, result.stdout + result.stderr
    assert "rail bridge checks passed" in result.stdout, result.stdout + result.stderr


def test_bridge_visual_fixture_compiles():
    repo = Path(__file__).resolve().parents[1]
    result = subprocess.run(["/home/ubuntu/tools/godot/Godot_v4.7.2-stable_linux.x86_64", "--headless", "--path", str(repo / "godot"),
                             "--check-only", "--script", "res://visual_test.gd"], capture_output=True, text=True, timeout=60)
    assert result.returncode == 0, result.stdout + result.stderr
