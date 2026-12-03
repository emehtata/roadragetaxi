"""Developer tunnel captures use validated authoritative server state."""
from types import SimpleNamespace

import pytest

from theroadragetrip.osm import Way
from theroadragetrip.server.cli import apply_test_map_level, parse_server_args


def test_normal_launch_does_not_change_map_level():
    car = SimpleNamespace(x=0.0, y=0.0, map_level=0)
    transitions = SimpleNamespace(enabled=False)
    apply_test_map_level(SimpleNamespace(test_map_level=None), car, [], transitions)
    assert car.map_level == 0 and not transitions.enabled


def test_level_fixture_requires_explicit_pose(monkeypatch):
    monkeypatch.setattr("sys.argv", ["server", "--use-sample", "--test-map-level=-2"])
    with pytest.raises(SystemExit) as exc:
        parse_server_args()
    assert exc.value.code == 2


def test_sourced_tunnel_pose_sets_authoritative_level():
    way = Way(points_m=[(427954.78, 7210532.79), (428000.72, 7210605.76)],
              highway="service", half_width_m=3.0, map_level=-2)
    car = SimpleNamespace(x=427977.75, y=7210569.28, map_level=0)
    args = SimpleNamespace(test_map_level=-2, test_pose="427977.75,7210569.28,1.0089")
    transitions = SimpleNamespace(enabled=False)
    apply_test_map_level(args, car, [way], transitions)
    assert car.map_level == -2 and transitions.enabled
    car.map_level = 0
    transitions.enabled = False
    car.x += 50
    with pytest.raises(ValueError, match="mapped road"):
        apply_test_map_level(args, car, [way], transitions)
    assert car.map_level == 0 and not transitions.enabled
    args.test_map_level = -1
    car.x -= 50
    with pytest.raises(ValueError, match="mapped road"):
        apply_test_map_level(args, car, [way])
    assert car.map_level == 0


def test_authoritative_level_survives_simulation_ticks(tmp_path, monkeypatch):
    from test_server_headless import _build_server
    from theroadragetrip.map_level import LevelRoadNetworks

    server = _build_server(tmp_path, monkeypatch, ["--npc-vehicle-count", "0", "--pedestrian-count", "0"])
    assert not server.world.level_transitions.enabled and server.car.map_level == 0
    server.tick(1 / 30)
    assert not server.world.level_transitions.enabled and server.car.map_level == 0
    way = Way(points_m=[(427954.78, 7210532.79), (428000.72, 7210605.76)],
              highway="service", half_width_m=3.0, map_level=-2)
    server.world.level_ways = [way]
    server.world.level_roads = LevelRoadNetworks(server.world.ways, [way])
    server.car.x, server.car.y = 427977.75, 7210569.28
    server._on_foot = False
    server.car.engine_on = True
    args = SimpleNamespace(test_map_level=-2, test_pose="427977.75,7210569.28,1.0089")
    apply_test_map_level(args, server.car, server.world.level_ways, server.world.level_transitions)
    for _ in range(10):
        server.tick(1 / 30)
        assert server.car.map_level == -2
