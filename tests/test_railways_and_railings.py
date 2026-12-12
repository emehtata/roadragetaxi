"""Tests for railway (railway=rail/tram/...) and railing (barrier=fence/railing) extraction and rendering."""
from theroadragetrip.osm import build_ways
from theroadragetrip.world_cache import BinaryWorldCacheLoader, BinaryWorldCacheWriter


def test_build_ways_parses_railway_rail_as_railway():
    elements = [
        {"type": "node", "id": 1, "lat": 60.0, "lon": 25.0},
        {"type": "node", "id": 2, "lat": 60.0, "lon": 25.001},
        {"type": "way", "id": 30, "nodes": [1, 2], "tags": {"railway": "rail"}},
    ]

    result = build_ways(elements)

    assert len(result.railways) == 1
    assert result.railways[0].kind == "rail"
    assert len(result.railways[0].points_m) == 2


def test_build_ways_marks_railway_bridge_yes_as_is_bridge():
    """A rail line tagged bridge=yes (or a positive layer with no bridge
    tag) is a structure spanning whatever's below it, not ground-level
    track - same detection as roads' is_bridge (osm/build.py)."""
    elements = [
        {"type": "node", "id": 1, "lat": 60.0, "lon": 25.0},
        {"type": "node", "id": 2, "lat": 60.0, "lon": 25.001},
        {"type": "way", "id": 30, "nodes": [1, 2], "tags": {"railway": "rail", "bridge": "yes", "layer": "1"}},
        {"type": "node", "id": 3, "lat": 60.001, "lon": 25.0},
        {"type": "node", "id": 4, "lat": 60.001, "lon": 25.001},
        {"type": "way", "id": 31, "nodes": [3, 4], "tags": {"railway": "rail"}},
    ]

    result = build_ways(elements)

    assert len(result.railways) == 2
    assert result.railways[0].is_bridge is True
    assert result.railways[1].is_bridge is False




def test_build_ways_ignores_subway_railway():
    """Subway is underground and invisible from street level - must not
    render as a surface rail line."""
    elements = [
        {"type": "node", "id": 1, "lat": 60.0, "lon": 25.0},
        {"type": "node", "id": 2, "lat": 60.0, "lon": 25.001},
        {"type": "way", "id": 31, "nodes": [1, 2], "tags": {"railway": "subway"}},
    ]

    result = build_ways(elements)

    assert len(result.railways) == 0


def test_build_ways_parses_barrier_fence_and_railing():
    elements = [
        {"type": "node", "id": 1, "lat": 60.0, "lon": 25.0},
        {"type": "node", "id": 2, "lat": 60.0, "lon": 25.001},
        {"type": "way", "id": 32, "nodes": [1, 2], "tags": {"barrier": "fence"}},
        {"type": "node", "id": 3, "lat": 60.001, "lon": 25.0},
        {"type": "node", "id": 4, "lat": 60.001, "lon": 25.001},
        {"type": "way", "id": 33, "nodes": [3, 4], "tags": {"barrier": "railing"}},
    ]

    result = build_ways(elements)

    assert len(result.railings) == 2


def test_build_ways_parses_barrier_hedge_and_wall_with_kind():
    elements = [
        {"type": "node", "id": 1, "lat": 60.0, "lon": 25.0},
        {"type": "node", "id": 2, "lat": 60.0, "lon": 25.001},
        {"type": "way", "id": 32, "nodes": [1, 2], "tags": {"barrier": "hedge"}},
        {"type": "node", "id": 3, "lat": 60.001, "lon": 25.0},
        {"type": "node", "id": 4, "lat": 60.001, "lon": 25.001},
        {"type": "way", "id": 33, "nodes": [3, 4], "tags": {"barrier": "wall"}},
    ]

    result = build_ways(elements)

    by_kind = {r.kind for r in result.railings}
    assert by_kind == {"hedge", "wall"}


def test_wooden_fences_get_their_own_kind():
    from theroadragetrip.osm.build import _barrier_kind
    assert _barrier_kind({"barrier": "fence", "fence_type": "wood"}) == "wood_fence"
    assert _barrier_kind({"barrier": "fence", "fence_type": "split_rail"}) == "wood_fence"
    assert _barrier_kind({"barrier": "fence", "material": "wood"}) == "wood_fence"
    assert _barrier_kind({"barrier": "fence", "fence_type": "chain_link"}) == "fence"
    assert _barrier_kind({"barrier": "fence"}) == "fence"
    assert _barrier_kind({"barrier": "wall", "material": "wood"}) == "wall"




def test_railway_is_bridge_round_trips_through_world_cache(tmp_path):
    """Regression: a Railway loaded from a cached .rwc written before
    is_bridge existed on the dataclass silently reconstructs with
    is_bridge=False (Railway(**record) just uses the field's default for
    a missing key) - no error, no warning. That's exactly what
    FORMAT_VERSION (world_cache.py) exists to catch by forcing a rebuild
    instead of a silent wrong reload; this only confirms today's format
    actually carries the field through, not the version-bump discipline
    itself (see test_stale_format_version_forces_a_rebuild_even_within_
    the_ttl in test_world_cache.py for that)."""
    elements = [
        {"type": "node", "id": 1, "lat": 60.0, "lon": 25.0},
        {"type": "node", "id": 2, "lat": 60.0, "lon": 25.001},
        {"type": "way", "id": 30, "nodes": [1, 2], "tags": {"railway": "rail", "bridge": "yes"}},
    ]
    world = build_ways(elements)
    assert world.railways[0].is_bridge is True
    path = tmp_path / "bridge.rwc"
    BinaryWorldCacheWriter().write(path, world, area_id="bridge")
    loaded = BinaryWorldCacheLoader().load(path)

    assert loaded.railways[0].is_bridge is True


def test_railways_and_railings_round_trip_through_world_cache(tmp_path):
    elements = [
        {"type": "node", "id": 1, "lat": 60.0, "lon": 25.0},
        {"type": "node", "id": 2, "lat": 60.0, "lon": 25.001},
        {"type": "way", "id": 30, "nodes": [1, 2], "tags": {"railway": "tram"}},
        {"type": "node", "id": 3, "lat": 60.001, "lon": 25.0},
        {"type": "node", "id": 4, "lat": 60.001, "lon": 25.001},
        {"type": "way", "id": 32, "nodes": [3, 4], "tags": {"barrier": "fence"}},
    ]
    world = build_ways(elements)
    path = tmp_path / "area.rwc"
    BinaryWorldCacheWriter().write(path, world, area_id="area")
    loaded = BinaryWorldCacheLoader().load(path)

    assert len(loaded.railways) == 1
    assert loaded.railways[0].kind == "tram"
    assert loaded.railways[0].points_m == world.railways[0].points_m
    assert len(loaded.railings) == 1
    assert loaded.railings[0].points_m == world.railings[0].points_m


























def test_untagged_rail_over_tunnel_road_is_lifted():
    from types import SimpleNamespace

    from theroadragetrip import map_chunks

    road = SimpleNamespace(points_m=[(0, 0), (100, 0)], half_width_m=6.0, is_drivable=True, is_tunnel=True, layer=-1, map_level=None,
                           kind="primary", name="x", highway="primary", is_bridge=False)
    rails = [SimpleNamespace(kind="rail", is_bridge=False, points_m=[(50, -40), (50, 40)]),
             SimpleNamespace(kind="rail", is_bridge=False, points_m=[(60, -40), (60, 40)])]
    world = SimpleNamespace(ways=[road], railways=rails, waters=[], buildings=[])
    message = map_chunks.ChunkIndex(world).message("0_0")
    assert len(message["rail_bridges"]) == 6 and message["rail_decks"]  # 2 spans + their approach pieces in this chunk
    assert not [line for line in message["railways"] if any(abs(y) < 9.0 for _, y in line)]  # no ground track under the slab, on the road


def test_bridge_crossings_found_from_data():
    from shapely.geometry import Point
    from theroadragetrip import static_world
    from theroadragetrip.osm.models import Railway, Way

    tunnel = Way([(0.0, 0.0), (200.0, 0.0)], "primary", 6.0, is_tunnel=True, layer=-1)
    under_tagged = Way([(0.0, 500.0), (200.0, 500.0)], "primary", 6.0)
    under_road = Way([(0.0, 1000.0), (200.0, 1000.0)], "primary", 6.0)
    level = Way([(0.0, 1500.0), (200.0, 1500.0)], "primary", 6.0)
    bridge = Way([(100.0, 960.0), (100.0, 1040.0)], "primary", 6.0, layer=1, is_bridge=True)
    rails = [Railway([(100.0, -30.0), (100.0, 30.0)]), Railway([(100.0, 470.0), (100.0, 530.0)], is_bridge=True),
             Railway([(100.0, 1470.0), (100.0, 1530.0)])]  # the last one: a level crossing
    ways = [tunnel, under_tagged, under_road, level, bridge]

    found = static_world.bridge_crossings(ways, rails)
    assert sorted(road.points_m[0][1] for _, road, _ in found) == [0.0, 500.0, 1000.0]
    assert all(footprint.distance(Point(100.0, road.points_m[0][1])) < 1.0 for _, road, footprint in found)
    assert id(bridge) in static_world.road_bridge_ramps(ways, rails)  # 40 m from its ends: a ramp shorter than 45 m
    for end in static_world.rail_bridge_ends(static_world.rail_bridge_parts(rails, ways)):  # decks ramp outside the roads
        assert min(abs(end[1] - y) for y in (0.0, 500.0)) >= static_world.RAIL_RAMP_M + 4.0 - 1.0


def test_maxheight_sets_the_clearance_target():
    from theroadragetrip import static_world
    from theroadragetrip.osm.build import parse_maxheight_m
    from theroadragetrip.osm.models import Way

    assert [parse_maxheight_m(v) for v in ("4.4", "4.2 m", "default", "6'6\"", None)] == [4.4, 4.2, None, None, None]
    low = Way([(0.0, 0.0), (10.0, 0.0)], "primary", 6.0, maxheight_m=4.2)
    assert static_world.clearance_target_m(low) == 4.2
    assert static_world.clearance_target_m(Way([(0.0, 0.0), (10.0, 0.0)], "primary", 6.0)) == static_world.CLEARANCE_M


def test_no_ground_track_on_road_under_span():
    """A yard of 4 parallel untagged tracks (one bending 25 m past the road) over a tunnel road, built as the chunk worker
    builds a region: every track is lifted over the road and none leaves ground track, ballast or end cap on the carriageway."""
    from types import SimpleNamespace

    from shapely.geometry import LineString

    from theroadragetrip import map_chunks, static_world
    from theroadragetrip.osm.models import Railway, Way

    road = Way([(-60.0, 0.0), (80.0, 0.0)], "primary", 6.0, is_tunnel=True, layer=-1)
    tracks = [Railway([(x, -120.0), (x, 120.0)]) for x in (0.0, 4.5, 13.5)]
    tracks.insert(2, Railway([(9.0, -120.0), (9.0, 25.0), (15.0, 45.0), (15.0, 120.0)]))
    world = SimpleNamespace(ways=[road], railways=tracks, waters=[], buildings=[])
    size = map_chunks.CHUNK_SIZE_M
    region = (-map_chunks.REGION_MARGIN_M, -map_chunks.REGION_MARGIN_M, size + map_chunks.REGION_MARGIN_M, size + map_chunks.REGION_MARGIN_M)
    assert map_chunks.REGION_MARGIN_M >= static_world.RAIL_RAMP_M + 4.0
    index = map_chunks.ChunkIndex(map_chunks._RegionWorld(world, region), size, {(0, 0), (-1, -1), (0, -1), (-1, 0)})
    ground, lifted = [], []
    for cell in index._chunks.values():
        ground += [LineString(line) for line in cell["railways"]]
        lifted += [LineString(line) for line in cell["rail_bridges"]]
    carriageway = LineString(road.points_m).buffer(road.half_width_m)
    reach = static_world.RAIL_DECK_HALF_M + static_world.RAIL_END_CAP_M
    assert not [g for g in ground if g.buffer(reach).intersects(carriageway)]  # criterion 7
    for x in (0.0, 4.5, 9.0, 13.5):  # criterion 8: each track has a lifted part over the road
        assert any(l.intersects(LineString([(x - 0.5, 0.0), (x + 0.5, 0.0)])) for l in lifted), x
