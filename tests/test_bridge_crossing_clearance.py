"""docs/specs/rail-over-saaristonkatu-underpass.md criteria 1-2 on real Oulu data: under every bridge over a
drivable road the deck clears its target (its OSM maxheight when lower, else 4.6 m) and a car sweeping the road through the crossing hits no simulation obstacle.

Decks, abutments and rail supports are Godot meshes without colliders; the simulation's colliders are railings
(layer-matched), solid-area fences and buildings, so the sweep casts a car box against those."""
import json
import math
import os
import pwd
import sys
from pathlib import Path

import pytest
from shapely.geometry import LineString

ROOT = Path(__file__).resolve().parents[1]
# the real cache: the tests run with a throwaway HOME (conftest.py)
CACHE = Path(os.environ.get("RRT_OSM_CACHE_DIR") or Path(pwd.getpwuid(os.getuid()).pw_dir) / ".cache/RoadRageTrip/osm_cache") / "bbox_64p99665_25p42925_65p02422_25p49443.json"
CAR_LENGTH_M, CAR_WIDTH_M, STEP_M, REACH_M = 4.6, 1.9, 0.5, 15.0


@pytest.fixture(scope="module")
def oulu():
    if not CACHE.exists():
        pytest.skip(f"no cached Oulu extract {CACHE}")
    sys.path.insert(0, str(ROOT / "tools"))
    import bridge_clearance_probe as probe

    data = json.load(CACHE.open())
    return probe, probe.build_ways(data["elements"] if isinstance(data, dict) else data)


def _sweep_hits(world, road, footprint, layer):
    from theroadragetrip.collision import box_hits_polygon, box_hits_polyline
    from theroadragetrip.geo import get_oriented_box_corners
    from theroadragetrip.taxi import SOLID_AREA_KINDS

    line = LineString(road.points_m)
    along = line.project(footprint.interpolate(0.5, normalized=True))
    start, end = along - footprint.length / 2 - REACH_M, along + footprint.length / 2 + REACH_M
    railings = [r for r in world.railings if getattr(r, "layer", 0) == layer]
    solid = [s for s in world.sceneries if getattr(s, "kind", "") in SOLID_AREA_KINDS and len(s.points_m) >= 3]
    hits = set()
    s = max(0.0, start)
    while s <= min(line.length, end):
        a, b = line.interpolate(max(0.0, s - 0.1)), line.interpolate(min(line.length, s + 0.1))
        here = line.interpolate(s)
        box = get_oriented_box_corners(here.x, here.y, math.atan2(b.y - a.y, b.x - a.x), CAR_LENGTH_M, CAR_WIDTH_M)
        hits.update(("railing", r.kind, r.layer) for r in railings if box_hits_polyline(box, r.points_m))
        hits.update(("fence", s_.kind, 0) for s_ in solid if box_hits_polygon(box, s_.points_m, (here.x, here.y)))
        s += STEP_M
    return hits


def test_car_passes_under_every_bridge_crossing(oulu):
    probe, world = oulu
    rows = probe.measure(world)
    assert len(rows) >= 30  # the 35 crossings of the Oulu extract
    assert all(probe.within_target(row) for row in rows), [(r[1].osm_id, r[3]) for r in rows if not probe.within_target(r)]
    tunnel_hits = []
    for deck, road, at, clearance, kind, footprint in rows:
        if road.layer < 0:
            # A tunnel road is underground (driving there is off): a surface car is never on its line; the layer -1
            # railings along it, and a layer 0 fence on the cutting's rim, belong to the tunnel and not to a car passing over.
            tunnel_hits += [(road.osm_id, h) for h in _sweep_hits(world, road, footprint, road.layer)]
            continue
        hits = _sweep_hits(world, road, footprint, road.layer)
        assert not hits, f"{kind} crossing over way {road.osm_id} at ({at.x:.1f}, {at.y:.1f}): car hits {sorted(hits)}"
    assert all(h[2] < 0 for _, h in tunnel_hits), tunnel_hits  # layer -1 only: they do not stop a layer 0 car
