"""One drawn-layer rule for every client message (docs/specs/universal-bridge-drawing.md): synthetic map with cases A-E."""
from types import SimpleNamespace

from shapely.geometry import LineString

from theroadragetrip import map_chunks, protocol, static_world
from theroadragetrip.osm.models import Railway, Way

DECK = Way([(1000.0, -60.0), (1000.0, 60.0)], "primary", 6.0, is_bridge=True, layer=1)  # A: a road bridge...
UNDER = Way([(940.0, 0.0), (1060.0, 0.0)], "primary", 6.0)  # B: ...over a layer 0 road
UNDERPASS = Way([(-30.0, 0.0), (30.0, 0.0)], "primary", 6.0, is_tunnel=True, layer=-1)  # C: a tunnel under a rail span
TUNNEL = Way([(-150.0, 300.0), (150.0, 300.0)], "primary", 6.0, is_tunnel=True, layer=-1)  # D: a true tunnel, longer than the span over it
GRADE = Way([(-60.0, 600.0), (60.0, 600.0)], "primary", 6.0)  # E
WAYS = [DECK, UNDER, UNDERPASS, TUNNEL, GRADE]
RAILS = [Railway([(0.0, -120.0), (0.0, 420.0)])]  # one track over C and D (an untagged rail span)
EXPECTED = {id(DECK): 1, id(UNDER): 0, id(UNDERPASS): 0, id(TUNNEL): -1, id(GRADE): 0}


def _world():
    return SimpleNamespace(ways=WAYS, railways=RAILS, waters=[], buildings=[])


def _crossings():
    return static_world.bridge_crossings(WAYS, RAILS)


def test_drawn_layer_cases():
    crossings = _crossings()
    assert {id(w): static_world.drawn_layer(w, crossings) for w in WAYS} == EXPECTED
    assert static_world.drawn_top_m(TUNNEL, (0.0, 300.0), crossings) == -static_world.DECK_TOP_M  # D: below the ground
    assert static_world.drawn_top_m(UNDERPASS, (0.0, 0.0), crossings) == 0.0  # C: at grade
    assert static_world.drawn_top_m(DECK, (1000.0, 0.0), crossings) == static_world.CLEARANCE_M + static_world.STRUCTURE_M  # A


def test_payload_and_entities_agree():
    drawn = protocol.underpass_of(_world())
    payload = {}
    for cell in map_chunks.ChunkIndex(_world(), map_chunks.CHUNK_SIZE_M)._chunks.values():
        payload.update({(road["points"][0][0], road["points"][0][1]): road["layer"] for road in cell["roads"]})
    for way in WAYS:
        expected = EXPECTED[id(way)]
        assert payload[tuple(round(c, 1) for c in way.points_m[0])] == expected
        assert protocol._road_to_dict(way, None, drawn)["layer"] == expected
        assert static_world.presented_layer(way.layer, drawn, way=way) == expected  # pedestrian row
        mid = LineString(way.points_m).interpolate(0.5, normalized=True)
        npc = static_world.presented_layer(way.layer, drawn, point=(mid.x, mid.y))
        assert npc == (0 if way is UNDERPASS else way.layer)  # NPC row (the deck's NPC keeps its own layer)
        assert protocol.player_walker_dict(SimpleNamespace(x=mid.x, y=mid.y, heading=0.0, speed=0.0, layer=way.layer), drawn)["layer"] == npc


def test_sim_unchanged():
    """The drawn rule is presentation only: the ways the simulation reads keep their layers and geometry."""
    before = [(w.layer, list(w.points_m), w.is_tunnel) for w in WAYS]
    protocol.underpass_of(_world())
    static_world.drawn_layers(_crossings())
    assert [(w.layer, list(w.points_m), w.is_tunnel) for w in WAYS] == before
    assert [w.layer for w in WAYS] == [1, 0, -1, -1, 0]


def test_overlapping_lift_end_is_not_a_deck_end():
    """Two lifts of one track whose vertices differ: the shorter one's end lies along the longer, so it is mid-deck (no ramp)."""
    long_part, short_part = LineString([(0.0, 0.0), (0.0, 50.0)]), LineString([(0.0, 0.0), (0.0, 20.0)])
    assert static_world.rail_bridge_ends([long_part, short_part]) == [(0.0, 50.0)]


def _footbridge_world():
    foot = Way([(10.0, -23.0), (10.0, 23.0)], "footway", 1.0, is_drivable=False, is_bridge=True, layer=1, osm_id=1)
    road = Way([(-30.0, 0.0), (30.0, 0.0)], "primary", 6.0, is_tunnel=True, layer=-1, osm_id=2)
    return SimpleNamespace(ways=[foot, road], railways=[Railway([(0.0, -120.0), (0.0, 120.0)])]), foot, road


def _probe():
    import sys
    from pathlib import Path
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
    import bridge_clearance_probe
    return bridge_clearance_probe


def test_footbridge_over_underpass_is_a_deck():
    world, foot, road = _footbridge_world()
    assert (foot, road) in [(d, r) for d, r, _ in static_world.bridge_crossings(world.ways, world.railways)]
    assert _probe().bridge_way_problems(world) == []


def test_every_bridge_way_over_a_road_is_a_crossing():
    world = _world()
    foot = Way([(1000.0, -400.0), (1000.0, -340.0)], "footway", 1.0, is_drivable=False, is_bridge=True, layer=1, osm_id=7)
    under = Way([(940.0, -370.0), (1060.0, -370.0)], "primary", 6.0, osm_id=8)
    world.ways = WAYS + [foot, under]
    assert any(d is foot for d, _, _ in static_world.bridge_crossings(world.ways, world.railways))
    assert _probe().bridge_way_problems(world) == []


def test_not_recomputed_per_merge_slice(monkeypatch):
    """Merge slices grow world.ways; the crossings are computed once per synced revision."""
    world, calls = _world(), []
    world.ways, real = list(WAYS), static_world.bridge_crossings
    monkeypatch.setattr(protocol, "bridge_crossings", lambda *a: calls.append(1) or real(*a))
    first = protocol.underpass_of(world)
    for extra in range(3):  # merge slices
        world.ways.append(Way([(2000.0 + extra, 0.0), (2050.0 + extra, 0.0)], "primary", 6.0))
        assert protocol.underpass_of(world) is first
    assert len(calls) == 1
    world.synced_revision = 1  # the sync completed
    assert protocol.underpass_of(world) is not first and len(calls) == 2
    assert protocol.underpass_of(world)[1] == first[1]
