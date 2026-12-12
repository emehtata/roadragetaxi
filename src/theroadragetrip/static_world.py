"""The rest of the static world for chunk streaming (godot-16): what the
client draws from the map, prepared once at server start for clients that draw
from chunks (the Godot client). Everything here is static and visual: no
collision, no routing.

Ownership: every feature is in exactly one chunk, so a client never draws
one twice and an unloaded chunk takes exactly its own features along:
- points (crossings, signs, labels...): the chunk containing them
- polylines (curbs, level roads' parts...): their first point's chunk
- area polygons (landuse, islands, bridge decks): clipped to each chunk
  square they cover, each piece in its own chunk - a forest relation can
  span kilometres, more than the loaded chunks around the player
- bridge guardrail segments: their midpoint's chunk

Styles (colours, roof colours, gabled roofs) come from building_style.py
and map_style.py, computed here once.
"""

from __future__ import annotations

import functools
import json
import math
from pathlib import Path

from shapely.geometry import LineString, Point, Polygon, box
from shapely.ops import substring, unary_union
from shapely.strtree import STRtree

from .geo import dist_point_to_segment

GUARDRAIL_JOIN_M = 3.0  # close gaps between parallel bridge ways (~3 px at any zoom)
RAIL_BRIDGE_JOIN_M = 2.5  # one platform across ordinary parallel-track spacing
RAIL_DECK_HALF_M = 2.6 / 2.0 + 0.4  # half a sleeper + the deck margin
RAIL_RAMP_M = 45.0  # godot/buildings_3d.gd RAMP_M: a rail deck climbs over this from its end
DECK_TOP_M = 6.0  # godot/buildings_3d.gd DECK_M: a deck's top above the road below, 4.6 m clearance + STRUCTURE_M
STRUCTURE_M = 1.4
CLEARANCE_M = 4.6
ROAD_RAMP_MIN_M = 2.0  # the shortest ramp of a short road bridge
RAIL_END_CAP_M = 4.0  # the client's ballast and end caps run this far past a track end (map_chunk.gd)
RAIL_UNDERPASS_MARGIN_M = 3.0  # deck/abutment beyond each side of the road cutting
LABEL_DISTRICT, LABEL_WATER, LABEL_AREA, LABEL_BUILDING, LABEL_ROAD = range(5)


def _rgb(color) -> list:
    return [int(color[0]), int(color[1]), int(color[2])]


def _ring(points) -> list:
    return [[round(x, 1), round(y, 1)] for x, y in points]


def clipped_pieces(points, size: float):
    """(cell, ring) pieces of a polygon cut along the chunk grid."""
    try:
        polygon = Polygon(points)
        if not polygon.is_valid:
            polygon = polygon.buffer(0)
    except (ValueError, TypeError):
        return
    if polygon.is_empty:
        return
    minx, miny, maxx, maxy = polygon.bounds
    for ix in range(math.floor(minx / size), math.floor(maxx / size) + 1):
        for iy in range(math.floor(miny / size), math.floor(maxy / size) + 1):
            piece = polygon.intersection(box(ix * size, iy * size, (ix + 1) * size, (iy + 1) * size))
            for part in getattr(piece, "geoms", [piece]):
                if part.geom_type == "Polygon" and not part.is_empty and part.area > 0.05:
                    yield (ix, iy), _ring(part.exterior.coords[:-1])


def road_style(way) -> dict:
    """The parts of a road's look that aren't geometry:
    colour (road_color_for_way), centre line (dashed, or solid on a two-way
    road of 3+ lanes), one-way chevrons, bridge."""
    from .map_style import road_color_for_way, road_draw_rank, surface_texture

    style = {"color": _rgb(road_color_for_way(way)), "rank": road_draw_rank(way)}
    texture = surface_texture(getattr(way, "surface", None))
    if texture:
        style["surface_texture"] = texture
    if way.is_drivable:
        lanes = max(1, int(getattr(way, "lanes", 1) or 1))
        forward, backward = getattr(way, "lanes_forward", None), getattr(way, "lanes_backward", None)
        oneway = int(getattr(way, "oneway", 0) or 0)
        solid = oneway == 0 and (lanes >= 3 or (forward or 0) >= 2 or (backward or 0) >= 2)
        color = (210, 235, 250) if getattr(way, "is_ice_road", False) else (130, 125, 120) if getattr(way, "highway", "") == "living_street" else (110, 110, 110)
        style["center"] = _rgb(color) + [2 if solid else 1]  # [r, g, b, 1 dashed / 2 solid]
        if oneway:
            style["oneway"] = 1 if oneway > 0 else -1
    if getattr(way, "is_bridge", False):
        style["bridge"] = True
    return style


_OWN_CENTERLINE_M = 50.0  # a bridge outline's own centrelines lie within its bounds; margin for safety


def _side_edges(polygons, centerlines, max_angle=math.radians(30)):
    """Boundary edges of the union running along a centreline (not the flat
    ends): the bridge guardrails, in world metres."""
    merged = unary_union([p.buffer(GUARDRAIL_JOIN_M) for p in polygons]).buffer(-GUARDRAIL_JOIN_M)
    edges = []
    for polygon in getattr(merged, "geoms", [merged]):
        if polygon.is_empty or polygon.geom_type != "Polygon":
            continue
        ring = list(polygon.exterior.coords)
        # Only this bridge's own centrelines can be nearest to its edges (a
        # closer one would have joined it): not every bridge on the map per edge.
        minx, miny, maxx, maxy = polygon.bounds
        own = [s for s in centerlines if min(s[0][0], s[1][0]) <= maxx + _OWN_CENTERLINE_M
               and max(s[0][0], s[1][0]) >= minx - _OWN_CENTERLINE_M and min(s[0][1], s[1][1]) <= maxy + _OWN_CENTERLINE_M
               and max(s[0][1], s[1][1]) >= miny - _OWN_CENTERLINE_M] or centerlines
        for a, b in zip(ring, ring[1:]):
            angle = math.atan2(b[1] - a[1], b[0] - a[0])
            mid = ((a[0] + b[0]) / 2.0, (a[1] + b[1]) / 2.0)
            best = min(own, key=lambda s: dist_point_to_segment(mid[0], mid[1], s[0][0], s[0][1], s[1][0], s[1][1]))
            seg_angle = math.atan2(best[1][1] - best[0][1], best[1][0] - best[0][0])
            if abs((angle - seg_angle + math.pi / 2.0) % math.pi - math.pi / 2.0) < max_angle:
                edges.append((a, b))
    return edges


def bridge_guardrails(ways) -> list:
    """Guardrail segments along the outside of all road bridges."""
    bridges = [w for w in ways if getattr(w, "is_bridge", False) and len(w.points_m) >= 2]
    polygons, centerlines = [], []
    for way in bridges:
        line = LineString(way.points_m)
        if line.length > 1e-9:
            polygons.append(line.buffer(max(way.half_width_m, 0.5), cap_style="flat", join_style="mitre"))
            centerlines.extend(zip(way.points_m, way.points_m[1:]))
    return _side_edges(polygons, centerlines) if polygons else []


def _rail_spans(railways, ways=()):
    """[(line, railway index)]: track lines above vehicles, including untagged track over an underpass."""
    parts = [(LineString(r.points_m), i) for i, r in enumerate(railways) if r.is_bridge and len(r.points_m) >= 2]
    underpasses = [
        LineString(w.points_m).buffer(max(0.5, w.half_width_m) + RAIL_UNDERPASS_MARGIN_M)
        for w in ways
        if len(w.points_m) >= 2 and getattr(w, "is_drivable", True)
        and (getattr(w, "is_tunnel", False) or getattr(w, "layer", 0) < 0)
    ]
    if not underpasses:
        return parts
    covered = unary_union(underpasses)
    for index, railway in enumerate(railways):
        if railway.is_bridge or len(railway.points_m) < 2:
            continue
        intersection = LineString(railway.points_m).intersection(covered)
        if intersection.geom_type == "LineString" and not intersection.is_empty:
            parts.append((intersection, index))
        else:
            parts.extend((line, index) for line in getattr(intersection, "geoms", ()) if line.geom_type == "LineString" and not line.is_empty)
    return parts


def bridge_crossings(ways, railways):
    """(deck, road, footprint) for every elevated rail/road span over a drivable road.

    deck: a Way (any bridge way, drivable or not, layer >= 1) or a Railway or a LineString (inferred rail span);
    road: the Way below it; footprint: the part of the deck's centre line inside the
    road's buffer (half width + RAIL_UNDERPASS_MARGIN_M). Level crossings are not listed.
    """
    roads = [w for w in ways if len(w.points_m) >= 2 and getattr(w, "is_drivable", True)]
    lines = {id(w): LineString(w.points_m) for w in roads}
    decks = [(w, lines.get(id(w)) or LineString(w.points_m), max(1, w.layer)) for w in ways
             if len(w.points_m) >= 2 and (w.layer >= 1 or getattr(w, "is_bridge", False))]
    decks += [(r, LineString(r.points_m), 1) for r in railways if r.is_bridge and len(r.points_m) >= 2]
    explicit = sum(r.is_bridge and len(r.points_m) >= 2 for r in railways)
    decks += [(p, p, 1) for p, _ in _rail_spans(railways, ways)[explicit:]]
    found = []
    tree = STRtree([lines[id(w)] for w in roads])
    for deck, line, level in decks:
        for i in tree.query(line, predicate="intersects"):
            road, centre = roads[i], lines[id(roads[i])]
            if road is deck or not (road.layer < level or getattr(road, "is_tunnel", False)):
                continue
            footprint = line.intersection(centre.buffer(max(0.5, road.half_width_m) + RAIL_UNDERPASS_MARGIN_M))
            hit = line.intersection(centre)
            # a deck that only starts or ends on the road (a ramp joining it) is no crossing
            if footprint.is_empty or footprint.length < 1.0 or not hit.is_empty and all(
                    min(pt.distance(Point(line.coords[0])), pt.distance(Point(line.coords[-1]))) < 1.0
                    for pt in getattr(hit, "geoms", [hit])):
                continue
            found.append((deck, road, footprint))
    return found


def _approach(end, away, length, grounds, source):
    """[(railway index or None, LineString)]: the track from `end` (heading `away`) for `length` m.

    First along the railway `source` the span was lifted from (so its own track is replaced, not a neighbour's),
    then on through the best-aligned ground way at each join, then straight on where no track carries on
    (ponytail: a dead-end track gets a straight ramp)."""
    ways, pieces, used, here = dict(grounds), [], set(), end
    if source is not None and source in ways:
        line = LineString(ways[source])
        at = line.project(Point(end))
        tangent = (line.interpolate(min(line.length, at + 0.5)).x - line.interpolate(max(0.0, at - 0.5)).x,
                   line.interpolate(min(line.length, at + 0.5)).y - line.interpolate(max(0.0, at - 0.5)).y)
        forward = tangent[0] * away[0] + tangent[1] * away[1] >= 0.0
        to = min(line.length, at + length) if forward else max(0.0, at - length)
        piece = substring(line, at, to)
        if piece.geom_type == "LineString" and piece.length > 0.01:
            pieces.append((source, piece))
            length -= piece.length
            here = piece.coords[-1]
            used.add(source)
    while length > 0.01:
        best = None
        for index, points in ways.items():
            for i, p in enumerate(points):
                if index in used or math.dist(p, here) > 0.5:
                    continue
                for step in (1, -1):
                    if 0 <= i + step < len(points):
                        q = points[i + step]
                        cos = ((q[0] - p[0]) * away[0] + (q[1] - p[1]) * away[1]) / (math.dist(p, q) or 1.0)
                        if cos > 0.5 and (best is None or cos > best[0]):
                            best = (cos, index, i, step)
        if best is None:
            pieces.append((None, LineString([here, (here[0] + away[0] * length, here[1] + away[1] * length)])))
            break
        _, index, i, step = best
        used.add(index)
        points, coords = ways[index], [here]
        while 0 <= i + step < len(points) and length > 0.01:
            a, b = points[i], points[i + step]
            seg = math.dist(a, b)
            take = min(seg, length)
            here = (a[0] + (b[0] - a[0]) * take / seg, a[1] + (b[1] - a[1]) * take / seg) if seg else a
            coords.append(here)
            length -= take
            away = ((b[0] - a[0]) / seg, (b[1] - a[1]) / seg) if seg else away
            i += step
        if len(coords) >= 2:
            pieces.append((index, LineString(coords)))
    return pieces


def rail_lifts(railways, ways=()):
    """[(LineString, railway index or None)]: every track line lifted onto a deck, with the railway it came from.

    The tagged bridges, the inferred spans over an underpass and - where a span's crossing lies closer than the 45 m
    ramp (plus 4 m flat) to its outer end - the track beyond that end, so the deck is full height over the road."""
    lifts = _rail_spans(railways, ways)
    footprints = [fp for deck, _, fp in bridge_crossings(ways, railways) if not hasattr(deck, "highway")]
    grounds = [(i, r.points_m) for i, r in enumerate(railways) if not r.is_bridge and len(r.points_m) >= 2]
    reach = RAIL_RAMP_M + 4.0
    for end in rail_bridge_ends([line for line, _ in lifts]):
        near = min((Point(end).distance(fp) for fp in footprints), default=reach)
        if near >= reach:
            continue
        line, source = next((l, i) for l, i in lifts if end in {(round(x, 2), round(y, 2)) for x, y in (l.coords[0], l.coords[-1])})
        a, b = (line.coords[1], line.coords[0]) if (round(line.coords[0][0], 2), round(line.coords[0][1], 2)) == end else (line.coords[-2], line.coords[-1])
        norm = math.dist(a, b) or 1.0
        lifts.extend((piece, i) for i, piece in _approach(tuple(b), ((b[0] - a[0]) / norm, (b[1] - a[1]) / norm), reach - near + 0.5, grounds, source))
    return lifts


def rail_bridge_parts(railways, ways=()):
    """The track lines above vehicles (rail_lifts)."""
    return [line for line, _ in rail_lifts(railways, ways)]


def ground_rail_pieces(railways, lifts):
    """[(railway, LineString)]: each ground track without the lines lifted from it, and without the stubs shorter
    than a track end (RAIL_END_CAP_M) the cut leaves: their ballast and end caps would lie on the road."""
    covered = {}
    for line, source in lifts:
        if source is not None:
            covered.setdefault(source, []).append(line.buffer(0.5))
    pieces = []
    for index, rail in enumerate(railways):
        if rail.is_bridge or len(rail.points_m) < 2:
            continue
        line = LineString(rail.points_m)
        cut = unary_union(covered[index]) if index in covered else None
        if cut is None or not line.intersects(cut):
            pieces.append((rail, line))
            continue
        rest = line.difference(cut)
        pieces.extend((rail, piece) for piece in getattr(rest, "geoms", [rest])
                      if piece.geom_type == "LineString" and piece.length >= RAIL_END_CAP_M)
    return pieces


def road_bridge_ends(ways):
    """[(point, way)]: map_chunk.bridge_ends_of - bridge way ends that meet a lower road or no bridge way."""
    at = {}
    for way in ways:
        for p in way.points_m:
            at.setdefault((round(p[0]), round(p[1])), []).append((way, p))
    ends = []
    for way in ways:
        if way.layer <= 0 or len(way.points_m) < 2:
            continue
        for p in (way.points_m[0], way.points_m[-1]):
            near = [o for dx in (-1, 0, 1) for dy in (-1, 0, 1) for o, q in at.get((round(p[0]) + dx, round(p[1]) + dy), [])
                    if o is not way and math.dist(p, q) <= 1.0]
            if any(o.layer < way.layer for o in near) or not any(o.layer >= way.layer for o in near):
                ends.append((p, way))
    return ends


def road_bridge_ramps(ways, railways) -> dict:
    """id(way) -> ramp length m, for a road bridge way with an end closer to a crossing than the 45 m ramp
    (godot/buildings_3d.gd RAMP_M): the deck then climbs over that distance, so it is full height over the road below."""
    ends = road_bridge_ends(ways)
    ramps = {}
    for deck, _, footprint in bridge_crossings(ways, railways):
        if hasattr(deck, "highway") and ends:
            for part in getattr(footprint, "geoms", [footprint]):  # each crossing of the deck over this road
                for point, way in ends:  # every end that would still be ramping under the crossing
                    ramp = max(ROAD_RAMP_MIN_M, part.distance(Point(point)))
                    if ramp < RAIL_RAMP_M:
                        ramps[id(way)] = min(ramp, ramps.get(id(way), ramp))
    return ramps


def clearance_target_m(road) -> float:
    """The clearance a span over `road` must leave: the lowest of its signed height (data/height_overrides.json, way id -> m),
    its OSM maxheight and 4.6 m."""
    return min(CLEARANCE_M, getattr(road, "maxheight_m", None) or CLEARANCE_M, _signed_heights().get(str(getattr(road, "osm_id", None)), CLEARANCE_M))


def rail_deck_crossings(crossings):
    """The crossings whose deck is a rail span."""
    return [c for c in crossings if not hasattr(c[0], "highway")]


@functools.lru_cache(maxsize=1)
def _signed_heights() -> dict:
    path = Path(__file__).resolve().parents[2] / "data" / "height_overrides.json"
    return json.loads(path.read_text()) if path.exists() else {}


def _spans(crossings):
    """{id(road): [road, longest footprint m]} for the road side of every crossing."""
    spans = {}
    for _, road, footprint in crossings:
        span = spans.setdefault(id(road), [road, 0.0])
        span[1] = max(span[1], footprint.length)
    return spans


def _is_underpass(road, span):
    """A tunnel road (layer < 0) no longer than the span over it plus its two deck ramps: case C, else a true tunnel (D)."""
    return road.layer < 0 and LineString(road.points_m).length <= span + 2 * RAIL_RAMP_M


def drawn_layers(crossings):
    """{id(way): layer the client draws} for the ways in `crossings`; any other way is drawn at its own layer (case E).
    A: a bridge deck over a road, max(1, layer). B: a road under a deck keeps its layer. C: a tunnel under a span is at grade (0).
    D: a true tunnel keeps its layer. Presentation only: the simulation keeps way.layer."""
    drawn = {id(deck): max(1, deck.layer) for deck, _, _ in crossings if hasattr(deck, "highway")}
    for key, (road, span) in _spans(crossings).items():
        drawn.setdefault(key, 0 if _is_underpass(road, span) else road.layer)
    return drawn


def drawn_layer(way, crossings) -> int:
    return drawn_layers(crossings).get(id(way), way.layer)


def drawn_top_m(way, at, crossings) -> float:
    """Height above the ground at `at` (x, y): a deck's top over a crossing within a ramp of it (the lowest clearance
    target + STRUCTURE_M), a true tunnel's layer * DECK_TOP_M, else 0 (ground)."""
    if drawn_layer(way, crossings) < 0:
        return way.layer * DECK_TOP_M
    near = [clearance_target_m(road) + STRUCTURE_M for deck, road, fp in crossings
            if deck is way and fp.distance(Point(at)) <= RAIL_RAMP_M]
    return max(near, default=0.0)


def underpass_ways(crossings):
    """The tunnel roads drawn at grade under a span (case C)."""
    return [road for road, span in _spans(crossings).values() if _is_underpass(road, span)]


def presented_layer(layer, drawn, way=None, point=None):
    """The layer the client draws for an entity on `way` (or at `point`): drawn_layers' for the way, 0 at a point on an
    underpass way, else `layer`. `drawn` is (drawn_layers, underpass_ways) of the world, () for none."""
    if not drawn:
        return layer
    layers, underpass = drawn
    if way is not None:
        return layers.get(id(way), layer)
    if layer >= 0:
        return layer
    return 0 if any(Point(point).distance(LineString(u.points_m)) <= u.half_width_m for u in underpass) else layer


def rail_end_tops(ends, crossings):
    """Deck top m for each outer rail end: structure + the highest target of the crossings within 120 m of it (every one is met)."""
    reach = 120.0  # ponytail: crossings of one chain share a top by distance, not by chain tracing
    return [max([clearance_target_m(road) + STRUCTURE_M for _, road, fp in rail_deck_crossings(crossings)
                 if Point(end).distance(fp) < reach] or [DECK_TOP_M]) for end in ends]


def rail_columns(crossings, ways=()):
    """Column points under each rail span: at both kerbs of the road(s) it crosses and in the median between two.
    None stands in a carriageway of `ways` (a drivable road at grade, e.g. the approach road beside a tunnel)."""
    by_deck = {}
    for deck, road, fp in rail_deck_crossings(crossings):
        line = deck if isinstance(deck, LineString) else LineString(deck.points_m)
        by_deck.setdefault(id(deck), (line, []))[1].append((line.project(fp.interpolate(0.5, normalized=True)), road.half_width_m + 1.0))
    points = []
    for deck, roads in by_deck.values():
        roads.sort()
        stations = [roads[0][0] - roads[0][1], roads[-1][0] + roads[-1][1]]
        stations += [(a[0] + a[1] + b[0] - b[1]) / 2.0 for a, b in zip(roads, roads[1:]) if b[0] - b[1] - a[0] - a[1] > 0.5]
        for station in stations:
            point = deck.interpolate(station)
            if all(math.dist((point.x, point.y), q) > 1.5 for q in points):
                points.append((round(point.x, 1), round(point.y, 1)))
    roads = [w for w in ways if w.is_drivable and w.layer >= 0 and len(w.points_m) >= 2]
    if roads:
        lines = [LineString(w.points_m) for w in roads]
        tree = STRtree(lines)
        points = [p for p in points if not any(lines[i].distance(Point(p)) < roads[i].half_width_m for i in tree.query(Point(p).buffer(20.0)))]
    return points


def piers_over_water(piers, waters) -> list:
    """The pier decks' parts over water polygons: their posts stand in the water, not on a lawn."""
    ponds = [Polygon(w.points_m).buffer(0) for w in waters if getattr(w, "is_polygon", False) and len(w.points_m) >= 3]
    rings = []
    for pier in piers:
        deck = Polygon(pier.points_m).buffer(0)
        area = box(*deck.bounds)
        wet = [w for w in ponds if box(*w.bounds).intersects(area)]
        part = deck.intersection(unary_union(wet)) if wet else None
        for p in getattr(part, "geoms", [part]) if part is not None else ():
            if p.geom_type == "Polygon" and p.area > 1.0:
                rings.append(list(p.exterior.coords)[:-1])
    return rings


def rail_bridge_ends(parts):
    """Outer endpoints of connected elevated tracks, before chunk clipping.

    A shared node in a chain is not an approach. Ground tracks do not define
    deck heights: they may cross below a span or continue to a distant city.
    """
    at = {}
    for index, line in enumerate(parts):
        for x, y in line.coords:
            at.setdefault((round(x, 1), round(y, 1)), set()).add(index)
    ends = set()
    for index, line in enumerate(parts):
        for x, y in (line.coords[0], line.coords[-1]):
            if len(at[(round(x, 1), round(y, 1))]) == 1 and line.coords[0] != line.coords[-1]:
                # An end lying along another part (overlapping lifts of one track, vertices not shared) is mid-deck.
                if not any(j != index and other.distance(Point(x, y)) < 0.3 for j, other in enumerate(parts) if other.bounds[0] - 0.3 <= x <= other.bounds[2] + 0.3 and other.bounds[1] - 0.3 <= y <= other.bounds[3] + 0.3):
                    ends.add((round(x, 2), round(y, 2)))
    return sorted(ends)


def rail_bridge_decks(railways, ways=(), bridge_parts=None):
    """Deck polygons (union of the bridge tracks' sleeper width + margin)
    for the rail bridges."""
    lines = bridge_parts if bridge_parts is not None else rail_bridge_parts(railways, ways)
    if not lines:
        return []
    decks = unary_union([l.buffer(RAIL_DECK_HALF_M, cap_style="flat", join_style="mitre").buffer(RAIL_BRIDGE_JOIN_M)
                         for l in lines]).buffer(-RAIL_BRIDGE_JOIN_M)
    return [list(p.exterior.coords)[:-1] for p in getattr(decks, "geoms", [decks]) if p.geom_type == "Polygon" and not p.is_empty]


def building_style(building) -> list:
    """[roof colour, gabled (1, or 2 steep), height m, entrances, wall colour, floors,
    category] as building_style.py picks them: colours named in the
    building's (Finnish) name, else the per-building texture pick; the OSM
    entrances ([x, y] each); its floor count (OSM levels, else height / 3);
    category 1 house, 2 commercial, 3 plain walls (outbuildings), 4 retail hall, 0 other
    (the window rules); then
    optionally 1 arena windows or 2 glasshouse."""
    from . import building_style as rb

    named = rb._building_colors_from_name(getattr(building, "colour_name", None) or getattr(building, "name", None))
    if named is not None:
        wall, roof = named
    elif rb._building_type(building) in rb.TANK_TYPES:
        wall = roof = rb.TANK_COLOR
    else:
        seed = getattr(building, "texture_seed", None)
        if seed is None:
            cx, cy = getattr(building, "center_m", (0.0, 0.0))
            seed = abs(math.sin(cx * 0.013 + cy * 0.017))
        index = min(len(rb.BUILDING_ROOF_COLORS) - 1, int(seed * len(rb.BUILDING_ROOF_COLORS)))
        roof, wall = rb.BUILDING_ROOF_COLORS[index], rb.BUILDING_WALL_COLORS[index]
    gabled = (2 if rb._building_type(building) in rb.CHURCH_TYPES else 1) if rb._uses_gabled_roof(building) else 0
    return [_rgb(roof), gabled, round(rb._building_render_height(building), 1),
            [[round(x, 1), round(y, 1)] for x, y in getattr(building, "entrances", ())],
            _rgb(wall), rb._building_window_story_count(building),
            3 if rb._building_is_windowless(building) else 4 if rb._building_is_retail_hall(building)
            else 5 if rb._building_type(building) in rb.WOOD_BUILDING_TYPES
            else 1 if rb._building_is_house(building)
            else 2 if rb._building_is_commercial(building) else 0] + \
        ([1] if getattr(building, "arena_windows", False) else [2] if is_glasshouse(building) else [])


GLASSHOUSE_TYPES = {"greenhouse", "glasshouse"}


def is_glasshouse(building) -> bool:
    """building=greenhouse/glasshouse: drawn as see-through glass (buildings_3d.gd)."""
    return str(getattr(building, "building_type", "") or "").casefold() in GLASSHOUSE_TYPES


def inherit_part_colours(buildings) -> int:
    """A building:part (no building type of its own, no name) inside a
    building whose name names a colour takes that name for its colour
    (`colour_name`): Valkealinnantalo's taller unnamed part otherwise
    covered its white roof with a palette brown. Returns how many."""
    from .geo import point_in_polygon
    from . import building_style as rb

    named = [b for b in buildings if len(b.points_m) >= 3 and rb._building_colors_from_name(getattr(b, "name", None))]
    count = 0
    for part in buildings:
        if getattr(part, "name", None) or getattr(part, "building_type", None) is not None or len(part.points_m) < 3:
            continue
        cx, cy = building_owner(part)
        for parent in named:
            minx, miny, maxx, maxy = parent.bbox
            if minx <= cx <= maxx and miny <= cy <= maxy and point_in_polygon(cx, cy, parent.points_m):
                part.colour_name = parent.name
                count += 1
                break
    return count


def drop_outlines_with_parts(buildings) -> int:
    """OSM Simple 3D Buildings: an outline holding building:part centroids is
    not drawn, its parts are (outline and part walls were coplanar and
    z-fought). Flags `has_parts`; collision and the 2D map keep the outline.
    Returns how many. Run after inherit_part_colours."""
    from .geo import point_in_polygon

    outlines = [b for b in buildings if len(b.points_m) >= 3 and getattr(b, "building_type", None) is not None]
    count = 0
    for part in buildings:
        if getattr(part, "building_type", None) is not None or len(part.points_m) < 3:
            continue
        cx, cy = building_owner(part)
        for outline in outlines:
            minx, miny, maxx, maxy = outline.bbox
            if minx <= cx <= maxx and miny <= cy <= maxy and point_in_polygon(cx, cy, outline.points_m):
                count += not getattr(outline, "has_parts", False)
                outline.has_parts = True
                break
    return count


def building_owner(building):
    """The one point a building is owned by (godot-17): its centre - a 2.5D
    volume drawn twice, by two chunks, would cover its neighbours."""
    cx, cy = getattr(building, "center_m", None) or (0.0, 0.0)
    if (cx, cy) == (0.0, 0.0):
        points = building.points_m
        cx, cy = sum(p[0] for p in points) / len(points), sum(p[1] for p in points) / len(points)
    return cx, cy


def is_open_roof(building) -> bool:
    from .building_style import _is_open_roof

    return _is_open_roof(building)


BUS_BAY_DEPTH_M = 3.0  # beside the carriageway; a bus is 2.55 m wide


# Not where a bus stops: a stop beside a driveway into a block, a track or a
# pedestrian street is the bus road's stop (Oulu's Elokuvakeskus took a service
# entrance's line and its bay lay across Torikatu's junction).
NOT_BUS_ROADS = frozenset({"service", "track", "living_street", "pedestrian", "path", "footway", "cycleway"})


def _bus_road_rank(way) -> int:
    """0 a road on a mapped bus route, 1 an ordinary road, 2 any other drivable way."""
    if getattr(way, "bus_routes", None):
        return 0
    return 2 if way.highway in NOT_BUS_ROADS else 1


def _bus_stop_road(stop, ways):
    """The road a bus stop belongs to: the nearest same-layer drivable road
    within 45 m, preferring a bus route's, then any but service roads and
    tracks: (nearest point, unit direction t, unit normal n towards the stop,
    the stop's side of t (+1 left), the way), or None."""
    for rank in (0, 1, 2):
        found = _nearest_stop_road(stop, [way for way in ways if way.is_drivable and _bus_road_rank(way) <= rank])
        if found is not None:
            return found
    return None


def _nearest_stop_road(stop, ways):
    nearest = None
    for way in ways:
        if len(way.points_m) < 2 or getattr(way, "layer", 0) != getattr(stop, "layer", 0):
            continue
        for start, end in zip(way.points_m, way.points_m[1:]):
            dx, dy = end[0] - start[0], end[1] - start[1]
            length_sq = dx * dx + dy * dy
            if length_sq <= 1e-9:
                continue
            f = max(0.0, min(1.0, ((stop.x - start[0]) * dx + (stop.y - start[1]) * dy) / length_sq))
            p = (start[0] + f * dx, start[1] + f * dy)
            d = (stop.x - p[0]) ** 2 + (stop.y - p[1]) ** 2
            if nearest is None or d < nearest[0]:
                length = math.sqrt(length_sq)
                nearest = (d, p, (dx / length, dy / length), way)
    if nearest is None or nearest[0] > 45.0 * 45.0:
        return None
    _, p, t, way = nearest
    n = (-t[1], t[0])  # left of t
    side = 1.0 if (stop.x - p[0]) * n[0] + (stop.y - p[1]) * n[1] >= 0.0 else -1.0
    return p, t, (n[0] * side, n[1] * side), side, way


def _clear_bay_length(p, t, n, out, direction, own, ways, longest=16.0) -> float:
    """How far (up to `longest`) the bay's middle line, `out` from the road's
    centre, runs along t in `direction` before entering another drivable road."""
    reach = longest + out + 12.0
    others = [way for way in ways if way is not own and way.is_drivable and len(way.points_m) >= 2
              and any(abs(x - p[0]) < reach + 40.0 and abs(y - p[1]) < reach + 40.0 for x, y in way.points_m)]
    along = 0.0
    while along < longest:
        nxt = min(longest, along + 1.0)
        x, y = p[0] + t[0] * direction * nxt + n[0] * out, p[1] + t[1] * direction * nxt + n[1] * out
        for way in others:
            if any(dist_point_to_segment(x, y, a[0], a[1], b[0], b[1]) < way.half_width_m + 0.5
                   for a, b in zip(way.points_m, way.points_m[1:])):
                return along
        along = nxt
    return along


def bus_stop_point(stop, ways):
    """The road beside a bus stop: (centre-line point, unit normal towards
    the stop, the way), or None. Its bay lies beyond that way's edge."""
    road = _bus_stop_road(stop, ways)
    return None if road is None else (road[0], road[2], road[4])


def bus_stop_shapes(stop, ways):
    """A bus stop beside the nearest same-layer drivable road within 45 m
    (None without one): the bay in that road's colour with "BUS" painted
    in it (`label`, along `angle`), the E6 stop sign at the bay's front
    end in right-hand traffic (`sign`), and a shelter or a bench behind
    the kerb when OSM says so."""
    from .map_style import road_color_for_way
    road = _bus_stop_road(stop, ways)
    if road is None:
        return None
    p, t, n, side, way = road
    at = lambda along, out: [round(p[0] + t[0] * along + n[0] * out, 2), round(p[1] + t[1] * along + n[1] * out, 2)]
    front = -side  # right-hand traffic: on t's left side buses drive against t
    hw = way.half_width_m
    depth = BUS_BAY_DEPTH_M
    # 16 m each way, shortened where the bay would reach into another road (a junction ahead).
    back, ahead = (_clear_bay_length(p, t, n, hw + depth / 2.0, -1.0, way, ways),
                   _clear_bay_length(p, t, n, hw + depth / 2.0, 1.0, way, ways))
    if back + ahead < 8.0:
        return None  # no room for a bay at all: a stop squeezed into a junction
    bay = [at(-back, hw), at(ahead, hw), at(ahead - min(5.0, ahead / 2.0), hw + depth), at(-back + min(5.0, back / 2.0), hw + depth)]
    kerb = hw + depth + 1.2  # the waiting area behind the bay's kerb
    rect = lambda along, out, half_along, half_out: [at(along - half_along, out - half_out), at(along + half_along, out - half_out),
                                                    at(along + half_along, out + half_out), at(along - half_along, out + half_out)]
    shelter = rect(0.0, kerb + 0.6, 2.5, 0.8) if getattr(stop, "shelter", False) else None
    bench = rect(0.0, kerb + 0.4, 0.9, 0.25) if getattr(stop, "bench", False) and shelter is None else None
    angle = math.atan2(t[1], t[0])  # "BUS" along the bay, never upside down on the north-up map
    if abs(angle) > math.pi / 2:
        angle -= math.copysign(math.pi, angle)
    return {"bay": bay, "color": list(road_color_for_way(way)), "label": at(0.0, hw + depth / 2.0),
            "angle": round(angle, 3), "sign": at(front * 9.0, kerb + 0.4), "shelter": shelter, "bench": bench}


def labels(world) -> list:
    """Label candidates, by priority:
    districts, named waters, named areas, buildings (their places and
    their own name), roads. [x, y, text, category]; the client declutters
    per view."""
    from .map_style import DISTRICT_PLACE_KINDS

    found = []
    for place in getattr(world, "places", ()):
        if getattr(place, "name", None) and getattr(place, "kind", None) in DISTRICT_PLACE_KINDS:
            found.append([place.x, place.y, place.name, LABEL_DISTRICT])

    def centre(feature):
        bb = getattr(feature, "bbox", None)
        if bb and bb != (0.0, 0.0, 0.0, 0.0):
            return (bb[0] + bb[2]) * 0.5, (bb[1] + bb[3]) * 0.5
        points = feature.points_m
        return sum(p[0] for p in points) / len(points), sum(p[1] for p in points) / len(points)

    for water in getattr(world, "waters", ()):
        if getattr(water, "name", None) and water.points_m:
            found.append([*centre(water), water.name, LABEL_WATER])
    for scenery in getattr(world, "sceneries", ()):
        if getattr(scenery, "name", None) and scenery.points_m:
            found.append([*centre(scenery), scenery.name, LABEL_AREA])
    for building in getattr(world, "buildings", ()):
        named = [(p.name, p.x, p.y) for p in getattr(building, "associated_places", ()) if getattr(p, "name", None)]
        name = getattr(building, "name", None)
        if name and not any(n == name for n, _, _ in named) and building.points_m:
            named.append((name, *(getattr(building, "center_m", None) or centre(building))))
        found.extend([x, y, n, LABEL_BUILDING] for n, x, y in named)
    for way in getattr(world, "ways", ()):
        if getattr(way, "name", None) and len(way.points_m) >= 2:
            mid = len(way.points_m) // 2
            a, b = way.points_m[mid - 1], way.points_m[mid]
            found.append([(a[0] + b[0]) * 0.5, (a[1] + b[1]) * 0.5, way.name, LABEL_ROAD])
    return [[round(x, 1), round(y, 1), text, category] for x, y, text, category in found]
