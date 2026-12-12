"""Clearance under every rail/road bridge over a drivable road, from a cached OSM extract.

    .venv/bin/python tools/bridge_clearance_probe.py [osm_cache/bbox_*.json]

Heights follow godot/buildings_3d.gd (DECK_M, RAMP_M, deck_base, rail_deck_height); clearance is
deck top - 1.4 m structure - road surface and must reach the crossing's target (static_world.clearance_target_m: the
OSM maxheight when lower, else 4.6 m) (docs/specs/rail-over-saaristonkatu-underpass.md).
The road surface is static_world.drawn_top_m (0 at grade, layer * DECK_M in a true tunnel).
"""
import json
import math
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))
from shapely.geometry import LineString, Point  # noqa: E402

from theroadragetrip import static_world  # noqa: E402
from theroadragetrip.osm.build import build_ways  # noqa: E402

DECK_M, RAMP_M, STRUCTURE_M = static_world.DECK_TOP_M, static_world.RAIL_RAMP_M, static_world.STRUCTURE_M


def smoothstep(x):
    t = min(1.0, max(0.0, x / RAMP_M))
    return t * t * (3.0 - 2.0 * t)


def measure(world):
    """[(deck, road, at, clearance, kind, footprint)] using the client's height formulas."""
    ways = world.ways
    rails = [r for r in world.railways if r.kind != "ferry"]
    r_ends = static_world.rail_bridge_ends(static_world.rail_bridge_parts(rails, ways))
    b_ends = static_world.road_bridge_ends(ways)
    ramps = static_world.road_bridge_ramps(ways, rails)
    crossings = static_world.bridge_crossings(ways, rails)
    tops = dict(zip(r_ends, static_world.rail_end_tops(r_ends, crossings)))
    rows = []
    for deck, road, footprint in crossings:
        at = footprint.interpolate(0.5, normalized=True)  # the footprint's middle, over the road
        if hasattr(deck, "layer") and hasattr(deck, "highway"):
            top = deck.layer * DECK_M * smoothstep(min((math.dist((at.x, at.y), e) / ramps.get(id(w), RAMP_M) for e, w in b_ends), default=1e9) * RAMP_M)
        else:
            end = min(r_ends, key=lambda e: math.dist((at.x, at.y), e), default=None)
            top = tops.get(end, DECK_M) * smoothstep(max(0.0, math.dist((at.x, at.y), end) - 4.0)) if end else DECK_M
        surface = static_world.drawn_top_m(road, (at.x, at.y), crossings)  # 0 at grade (B, C, E), layer * DECK_M in a true tunnel (D)
        rows.append((deck, road, at, top - STRUCTURE_M - surface, "road" if hasattr(deck, "highway") else "rail", footprint))
    return rows


def bridge_way_problems(world):
    """Criterion 0, independent of bridge_crossings: every way with layer >= 1 or bridge=* (drivable or not) over a drivable
    road of a lower layer leaves deck underside - drawn road top >= the target at each intersection: [(way, road, x, y, clearance)]."""
    ways = [w for w in world.ways if len(w.points_m) >= 2]
    rails = [r for r in world.railways if r.kind != "ferry"]
    b_ends = static_world.road_bridge_ends(ways)
    ramps = static_world.road_bridge_ramps(ways, rails)
    crossings = static_world.bridge_crossings(ways, rails)
    roads = [(w, LineString(w.points_m)) for w in ways if w.is_drivable]
    problems = []
    for deck in (w for w in ways if w.layer >= 1 or w.is_bridge):
        line, level = LineString(deck.points_m), max(1, deck.layer)
        for road, centre in roads:
            if road is deck or not (road.layer < level or road.is_tunnel) or not line.intersects(centre):
                continue
            for pt in getattr(line.intersection(centre), "geoms", [line.intersection(centre)]):
                if pt.geom_type != "Point" or min(pt.distance(Point(line.coords[0])), pt.distance(Point(line.coords[-1]))) < 1.0:
                    continue  # a ramp joining the road is no crossing
                top = level * DECK_M * smoothstep(min((math.dist((pt.x, pt.y), e) / ramps.get(id(w), RAMP_M) for e, w in b_ends), default=1e9) * RAMP_M)
                clear = top - STRUCTURE_M - static_world.drawn_top_m(road, (pt.x, pt.y), crossings)
                if clear < static_world.clearance_target_m(road) - 0.01:
                    problems.append((deck.osm_id, road.osm_id, round(pt.x, 1), round(pt.y, 1), round(clear, 2)))
    return problems


def within_target(row):
    target = static_world.clearance_target_m(row[1])
    return row[3] >= target - 0.01


def payload_problems(world, rows):
    """Criteria 7 and 8 on the merged chunk payload (ChunkIndex, as the chunk worker builds it): ground track on the road
    under a rail span, and rail spans without a lifted track part over the footprint."""
    from theroadragetrip.map_chunks import ChunkIndex

    ground, lifted = [], []
    for chunk in ChunkIndex(world)._chunks.values():
        lifted += [LineString(line) for line in chunk["rail_bridges"]]
    rails = [r for r in world.railways if r.kind != "ferry"]
    # A tram line lies in the street by design (ground_rail_pieces is what ChunkIndex draws): only railway track counts.
    ground = [LineString(piece.coords) for rail, piece in static_world.ground_rail_pieces(rails, static_world.rail_lifts(rails, world.ways)) if rail.kind != "tram"]
    reach = static_world.RAIL_DECK_HALF_M + static_world.RAIL_END_CAP_M
    problems = []
    for deck, road, at, _, kind, footprint in rows:
        if kind != "rail":
            continue
        zone = LineString(road.points_m).buffer(road.half_width_m).intersection(footprint.buffer(2.0))
        if any(g.buffer(reach).intersects(zone) for g in ground if g.distance(at) < 60.0):
            problems.append(("ground track on the road", road.osm_id, round(at.x, 1), round(at.y, 1)))
        if not any(l.distance(at) < 1.0 for l in lifted):
            problems.append(("no lifted track part", road.osm_id, round(at.x, 1), round(at.y, 1)))
    return problems


def rule_problems(world):
    """Criteria 4 and 5: the payload road layer equals the protocol's for every way, and no column lies in a carriageway.
    Also the per-case counts (A deck, B/C/D under a span, E the rest) of static_world.drawn_layers."""
    from theroadragetrip import protocol
    from theroadragetrip.map_chunks import ChunkIndex

    rails = [r for r in world.railways if r.kind != "ferry"]
    crossings = static_world.bridge_crossings(world.ways, rails)
    drawn = static_world.drawn_layers(crossings)
    shim = type("W", (), {"ways": world.ways, "railways": world.railways})()
    protocol_drawn = protocol.underpass_of(shim)
    counts = {"A": sum(hasattr(c[0], "highway") for c in {id(c[0]): c for c in crossings}.values()), "C": len(protocol_drawn[1])}
    counts["D"] = sum(1 for road in {id(c[1]): c[1] for c in crossings}.values() if road.layer < 0) - counts["C"]
    problems, columns = [], []
    index = ChunkIndex(world)
    by_start = {}
    for chunk in index._chunks.values():
        by_start.update({(tuple(r["points"][0]), tuple(r["points"][-1])): r["layer"] for r in chunk["roads"]})
        columns += [Point(c) for c in chunk["rail_columns"]]
    for way in world.ways:
        if len(way.points_m) < 2 or getattr(way, "map_level", None) not in map_chunks_levels():
            continue
        row = by_start.get((tuple(round(c, 1) for c in way.points_m[0]), tuple(round(c, 1) for c in way.points_m[-1])))
        sent = protocol._road_to_dict(way, None, protocol_drawn)["layer"]
        if row is not None and row != sent or sent != drawn.get(id(way), way.layer):
            problems.append(("layer disagrees", way.osm_id, row, sent))
    roads = [(w, LineString(w.points_m).buffer(w.half_width_m)) for w in world.ways if w.is_drivable and len(w.points_m) >= 2 and w.layer >= 0]
    problems += [("column in carriageway", round(c.x, 1), round(c.y, 1)) for c in columns if any(g.contains(c) for _, g in roads)]
    return counts, problems


def map_chunks_levels():
    from theroadragetrip.map_chunks import SURFACE_MAP_LEVELS
    return SURFACE_MAP_LEVELS


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else "/home/ubuntu/.cache/RoadRageTrip/osm_cache/bbox_64p99665_25p42925_65p02422_25p49443.json"
    data = json.load(open(path))
    world = build_ways(data["elements"] if isinstance(data, dict) else data)
    rows = sorted(measure(world), key=lambda r: r[3] - static_world.clearance_target_m(r[1]))
    for deck, road, at, clear, kind, _ in rows:
        print(f"{kind:4} road way {road.osm_id} layer {road.layer} ({getattr(road, 'name', None)}) at ({at.x:.1f}, {at.y:.1f}) "
              f"clearance {clear:.2f} m, target {static_world.clearance_target_m(road):.1f} m")
    bad = sum(not within_target(row) for row in rows)
    print(f"crossings {len(rows)}, off target: {bad}, lowest clearance {min(r[3] for r in rows):.2f} m")
    deck_problems = bridge_way_problems(world)
    for problem in deck_problems:
        print("bridge way:", *problem)
    print(f"bridge ways over a lower road below target (criterion 0): {len(deck_problems)}")
    problems = payload_problems(world, rows)
    for problem in problems:
        print("payload:", *problem)
    print(f"rail crossings {sum(r[4] == 'rail' for r in rows)}, payload problems (criteria 7, 8): {len(problems)}")
    counts, rule = rule_problems(world)
    for problem in rule:
        print("rule:", *problem)
    print(f"cases {counts} (A decks over a road, C underpasses, D true tunnels), rule problems (criteria 4, 5): {len(rule)}")
    return 1 if bad or deck_problems or problems or rule else 0


if __name__ == "__main__":
    sys.exit(main())
