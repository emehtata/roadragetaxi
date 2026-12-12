import bisect
import collections
import itertools
from collections import defaultdict
import logging
import math
import time
from typing import Callable, Dict, List, Optional, Set, Tuple

from ..geo import compute_bbox, dist_point_to_segment, point_in_polygon


logger = logging.getLogger(__name__)

from .constants import (
    CROSSING_OVERLAP_SEARCH_RADIUS_M,
    NATURAL_SCENERY_KINDS,
    parse_road_half_width_m,
    parse_speed_limit_kmh,
)

from ..map_level import parse_level_list, parse_map_level
from ..playground_equipment import OSM_EQUIPMENT_KINDS, longest_edge_angle
from .parking import GARAGE_TYPES, make_parking_garage, parking_facility_type
from .models import (
    Way,
    Water,
    Curb,
    Railway,
    Railing,
    Building,
    ParkingSpace,
    Scenery,
    _building_height,
    _building_levels,
    TrafficLight,
    StopSign,
    YieldSign,
    Place,
    associate_places_with_buildings,
    Crossing,
    TaxiStop,
    BusStop,
    SceneryObject,
    SpeedBump,
    MapData,
    LevelConnector,
    Pier,
)

from .traffic_signals import (
    build_traffic_light_system,
)

from .trees import (
    plant_trees,
)

# OSM tags -> SceneryObject.kind for small decorative point features (see
# godot/chunk_detail.gd for how each kind is drawn).
# Deliberately narrow: only the statue-like historic/tourism subtypes count
# as "statue" - a flat plaque or a bare stele isn't a 3D object worth its
# own icon the way a statue/bust/sculpture is.
_STATUE_MEMORIAL_TYPES = {"statue", "bust", "sculpture"}
_STATUE_ARTWORK_TYPES = {"statue", "sculpture"}

# Scenery-object kinds placed beside a path rather than free-standing -
# see the scenery_object_nodes_raw loop below.
_ALIGN_TO_PATH_SCENERY_KINDS = {"bench", "waste_basket", "bicycle_parking", "picnic_table"}
# Mapped on the path itself, or beside the bays they serve: they take the
# nearest way's direction but stay where they are.
_ON_PATH_SCENERY_KINDS = {"gate", "charging_station", "level_crossing", "level_crossing_barrier"}
# Skyline structures (man_made=*): default and maximum drawn height, metres.
_SKYLINE_HEIGHTS_M = {"chimney": 25.0, "mast": 30.0, "tower": 30.0, "communications_tower": 30.0, "water_tower": 20.0}
_SKYLINE_MAX_M = 80.0
TREE_ROW_SPACING_M = 6.0


def _skyline_height(kind: str, tags: Dict[str, str]) -> float:
    try:
        height = float(str(tags.get("height", "")).split()[0].replace(",", "."))
    except (ValueError, IndexError):
        height = _SKYLINE_HEIGHTS_M[kind]
    return min(max(height, 2.0), _SKYLINE_MAX_M)

# A real traffic/pedestrian-refuge island's kerb outline is compact (real
# Oulu examples measured 3-12m across) and has genuine extent in both
# directions (the same examples' narrower dimension was still 2.3m+) -
# unlike an ordinary curb line along a street, which is frequently mapped
# in short segments too but is always a near-straight, thin sliver. See
# curb_raw's own traffic-island fallback fill below for the full reasoning.
MAX_TRAFFIC_ISLAND_SPAN_M = 25.0
MIN_TRAFFIC_ISLAND_WIDTH_M = 1.5



# A real kerb runs *along* a road edge; where a mapped barrier=kerb line
# crosses a drivable road's centerline it is a lowered kerb at an entrance
# or a kerb drawn straight across a side street's mouth - cars drive over
# it. Measured on Oulu: 189 of 818 kerbs crossed a drivable centerline at
# ~2700 points, which made NPC route validation reject 98% of trips.
KERB_ROAD_CROSSING_MARGIN_M = 1.0  # extra gap beyond the road's half width
_KERB_CROSSING_GRID_CELL_M = 50.0


# Tram track and lines: railway=/route= tram, or light_rail (Tampere's tram,
# Helsinki's Raide-Jokeri). trams.py runs on both; trains keep to rail.
TRAM_KINDS = ("tram", "light_rail")
TRAM_STOP_SNAP_M = 15.0  # a tram stop beside its track (Railway.stops; trams.py snaps it the same)
# A car ferry route (ferries.py) is kept as a Railway of this kind: cached
# and streamed with the rails, but no rail consumer takes it.
FERRY_KIND = "ferry"
_FERRY_NOT_ROAD_CLASSES = ("footway", "path", "cycleway", "pedestrian")


def _is_car_ferry(tags: dict) -> bool:
    """An OSM route=ferry way that carries cars: motor_vehicle/motorcar=yes,
    or a road class (ferry=secondary) that does not shut cars out."""
    if tags.get("route") != "ferry":
        return False
    access = tags.get("motorcar", tags.get("motor_vehicle", ""))
    if access in ("yes", "designated"):
        return True
    return access not in ("no", "private") and tags.get("ferry", "") not in ("", *_FERRY_NOT_ROAD_CLASSES)


def _stadium_as_ground(tags: dict) -> dict:
    """building=stadium (Bolt Arena's outline) is a stadium like
    leisure=stadium: its grounds, the stands drawn round its pitch."""
    if tags.get("building") == "stadium" and "leisure" not in tags:
        return {**tags, "leisure": "stadium"}
    return tags


# Sports played under a roof: a stadium for them is a hall (Helsingin jäähalli).
INDOOR_SPORTS = frozenset({"ice_hockey", "basketball", "volleyball", "floorball", "handball", "futsal", "bandy_indoor"})


def _is_building(tags: dict) -> bool:
    """Whether an area is a building. A leisure=stadium outline often carries
    a building=* tag too, but it is the open grounds round the pitch - its
    roofed stands are mapped as their own building=roof/bleachers - unless
    its sport is an indoor one: then it is an arena, roof and all."""
    if not ("building" in tags or "building:part" in tags):
        return False
    if tags.get("leisure") != "stadium":
        return True
    return bool(INDOOR_SPORTS.intersection((tags.get("sport") or "").split(";")))


def _water_kind(tags: dict) -> Optional[str]:
    """A river's area (natural=water + water=river, or the old
    waterway=riverbank) is "river": its ice is not safe to drive on."""
    if tags.get("water") in ("river", "canal", "stream", "rapids") or tags.get("waterway") == "riverbank":
        return "river"
    return None


def _is_water_area(tags):
    return (tags.get("natural") in ("water", "bay", "strait")
            or tags.get("landuse") == "reservoir" or tags.get("waterway") == "riverbank")


def _water_rings(poly):
    """Preserve holes in the hole-free Water/wire format by splitting areas."""
    from shapely.geometry import LineString
    from shapely.ops import split

    pending = [poly]
    rings = []
    while pending:
        part = pending.pop()
        if not part.is_valid:
            logger.warning("Invalid water polygon; refusing to fill it")
            continue
        if part.is_empty or part.area == 0:
            continue
        if part.interiors:
            hx = part.interiors[0].centroid.x
            pieces = list(split(part, LineString([(hx, part.bounds[1]), (hx, part.bounds[3])])).geoms)
            if sum(len(p.interiors) for p in pieces) >= len(part.interiors):
                logger.warning("Could not split water island holes safely; refusing to fill polygon")
                continue
            pending.extend(pieces)
        else:
            rings.append([(float(x), float(y)) for x, y in part.exterior.coords])
    return rings


def _sea_polygons(coast_lines, rect) -> List[List[Tuple[float, float]]]:
    """Polygonize directed coastline/bounds; classify from shared boundary edges.

    A CCW face has its interior left of its exterior edges (right of holes).
    Matching coast direction therefore means land, opposite means sea.
    Ambiguous or incomplete faces are never assumed to be sea.
    """
    from shapely import STRtree
    from shapely.geometry import LineString, box
    from shapely.geometry.polygon import orient
    from shapely.ops import polygonize_full, unary_union

    if any(len(pts) < 2 for pts in coast_lines):
        logger.warning("Degenerate coastline fragment; sea classification withheld")
        return []
    lines = [LineString(pts) for pts in coast_lines]
    if not lines:
        return []
    region = box(*rect)
    if any(not line.is_valid or not line.is_simple for line in lines):
        logger.warning("Invalid/self-intersecting coastline; sea classification withheld")
        return []
    clipped = unary_union([line.intersection(region) for line in lines])
    degrees = collections.Counter()
    for line in getattr(clipped, "geoms", [clipped]):
        if line.geom_type == "LineString" and not line.is_empty:
            degrees.update((line.coords[0], line.coords[-1]))
    if any(degree > 2 for degree in degrees.values()):
        logger.warning("Branching/intersecting coastline; sea classification withheld")
        return []
    faces, cuts, dangles, invalid = polygonize_full(unary_union([region.boundary, clipped]))
    broken = unary_union([cuts, dangles, invalid])
    if not broken.is_empty:
        logger.warning("Incomplete coastline: %d cuts, %d dangles, %d invalid rings",
                       len(cuts.geoms), len(dangles.geoms), len(invalid.geoms))
    segments = [LineString([a, b]) for line in lines for a, b in zip(line.coords, list(line.coords)[1:]) if a != b]
    tree = STRtree(segments)
    rings = []
    ambiguous = 0
    for face in faces.geoms:
        if not broken.is_empty and face.intersection(broken).length > 0:
            ambiguous += 1
            continue
        directed = orient(face, sign=1)
        sides = set()
        for boundary in [directed.exterior, *directed.interiors]:
            for a, b in zip(boundary.coords, list(boundary.coords)[1:]):
                edge = LineString([a, b])
                for index in tree.query(edge, predicate="intersects"):
                    segment = segments[index]
                    if edge.intersection(segment).length == 0:
                        continue
                    c, d = segment.coords
                    sides.add((b[0] - a[0]) * (d[0] - c[0]) + (b[1] - a[1]) * (d[1] - c[1]) < 0)
        if not sides:
            # A complete surrounding ring can establish an offshore/inland
            # region even if its coastline is outside the requested bounds.
            from shapely.geometry import Polygon
            enclosing = [line for line in lines if line.is_ring and Polygon(line).covers(face)]
            if enclosing:
                sides.add(not Polygon(min(enclosing, key=lambda line: Polygon(line).area)).exterior.is_ccw)
        if sides == {True}:
            rings.extend(_water_rings(face))
        elif sides != {False}:
            ambiguous += 1
    if ambiguous:
        logger.warning("Sea classification withheld for %d ambiguous/incomplete faces", ambiguous)
    return rings


def _relation_waters(tags, members, ways_by_id, process_node_ids, region=None):
    """Stitch outer/inner members without filling islands or closing gaps."""
    from shapely.geometry import Polygon
    from shapely.ops import unary_union
    from shapely.prepared import prep

    roles = {role: [m["ref"] for m in members if m.get("type") == "way"
                    and m.get("role", "") in (("outer", "") if role == "outer" else ("inner",))]
             for role in ("outer", "inner")}
    for wid in roles["outer"] + roles["inner"]:
        way = ways_by_id.get(wid)
        if not way or not process_node_ids(way.get("nodes", []))[0]:
            logger.warning("Incomplete water relation member %s; area fill withheld", wid)
            return []
    rings = {role: _stitch_member_ways_into_rings(ids, ways_by_id, lambda ids: process_node_ids(ids)[0])
             for role, ids in roles.items()}
    if any(not closed for _, closed in rings["inner"]):
        logger.warning("Open water relation island ring; area fill withheld")
        return []
    holes = [Polygon(pts) for pts, _ in rings["inner"]]
    if any(not hole.is_valid for hole in holes):
        logger.warning("Invalid water relation island ring; area fill withheld")
        return []
    kind = _water_kind(tags) or tags.get("natural") or tags.get("landuse") or "water"
    try:
        layer = int(float(str(tags.get("layer", 0)).strip()))
    except (ValueError, TypeError):
        layer = 0
    waters = []
    assigned = set()
    for pts, closed in rings["outer"]:
        if not closed:
            logger.warning("Open water relation outer ring; retaining line, not inventing closure")
            waters.append(Water(pts, kind, False, name=tags.get("name"), bbox=compute_bbox(pts), layer=layer))
            continue
        outer = Polygon(pts)
        if not outer.is_valid:
            logger.warning("Invalid water relation outer ring; area fill withheld")
            continue
        prepared = prep(outer)
        selected = [i for i, hole in enumerate(holes) if prepared.covers(hole)]
        assigned.update(selected)
        area = outer.difference(unary_union([holes[i] for i in selected]))
        if region is not None:
            # Smart PBF extracts contain whole lakes; split islands only in the loaded area.
            area = area.intersection(region)
        for poly in getattr(area, "geoms", [area]):
            if poly.geom_type == "Polygon":
                waters.extend(Water(ring, kind, True, name=tags.get("name"), bbox=compute_bbox(ring), layer=layer)
                              for ring in _water_rings(poly))
    if len(assigned) != len(holes):
        logger.warning("Water relation has islands without a complete containing outer; area fill withheld")
        return []
    return waters


def _segment_intersection_t(a, b, p, q) -> Optional[float]:
    """Parameter t along a->b where it crosses p->q, or None."""
    denom = (b[0] - a[0]) * (q[1] - p[1]) - (b[1] - a[1]) * (q[0] - p[0])
    if abs(denom) < 1e-12:
        return None
    t = ((p[0] - a[0]) * (q[1] - p[1]) - (p[1] - a[1]) * (q[0] - p[0])) / denom
    u = ((p[0] - a[0]) * (b[1] - a[1]) - (p[1] - a[1]) * (b[0] - a[0])) / denom
    return t if 0.0 <= t <= 1.0 and 0.0 <= u <= 1.0 else None


def open_kerbs_at_road_crossings(curbs: List[Curb], ways: List[Way]) -> List[Curb]:
    """Cut a gap into every kerb around each ground-level drivable road
    centerline it crosses (road half width + margin each side, widened for
    a slanted crossing); the remaining pieces stay curbs, unchanged."""
    cell = _KERB_CROSSING_GRID_CELL_M
    road_grid: Dict[Tuple[int, int], List] = defaultdict(list)
    for way in ways:
        if not getattr(way, "is_drivable", True) or getattr(way, "is_bridge", False) or getattr(way, "layer", 0) != 0:
            continue
        for p, q in zip(way.points_m, way.points_m[1:]):
            for cx in range(math.floor(min(p[0], q[0]) / cell), math.floor(max(p[0], q[0]) / cell) + 1):
                for cy in range(math.floor(min(p[1], q[1]) / cell), math.floor(max(p[1], q[1]) / cell) + 1):
                    road_grid[(cx, cy)].append((p, q, getattr(way, "half_width_m", 3.0)))
    result: List[Curb] = []
    for curb in curbs:
        pts = curb.points_m
        lengths = [math.hypot(b[0] - a[0], b[1] - a[1]) for a, b in zip(pts, pts[1:])]
        gaps = []
        start_s = 0.0
        for (a, b), length in zip(zip(pts, pts[1:]), lengths):
            seen = set()
            for cx in range(math.floor(min(a[0], b[0]) / cell), math.floor(max(a[0], b[0]) / cell) + 1):
                for cy in range(math.floor(min(a[1], b[1]) / cell), math.floor(max(a[1], b[1]) / cell) + 1):
                    for p, q, half_width in road_grid.get((cx, cy), ()):
                        if (p, q) in seen:
                            continue
                        seen.add((p, q))
                        t = _segment_intersection_t(a, b, p, q)
                        if t is None or length < 1e-9:
                            continue
                        road_length = math.hypot(q[0] - p[0], q[1] - p[1]) or 1.0
                        sin_angle = abs(
                            ((b[0] - a[0]) * (q[1] - p[1]) - (b[1] - a[1]) * (q[0] - p[0])) / (length * road_length)
                        )
                        half_gap = (half_width + KERB_ROAD_CROSSING_MARGIN_M) / max(0.3, sin_angle)
                        crossing_s = start_s + t * length
                        gaps.append((crossing_s - half_gap, crossing_s + half_gap))
            start_s += length
        if not gaps:
            result.append(curb)
            continue
        result.extend(
            Curb(points_m=piece, bbox=compute_bbox(piece))
            for piece in _polyline_without_ranges(pts, lengths, sorted(gaps))
        )
    return result


def _polyline_without_ranges(pts, lengths, gaps) -> List[List[Tuple[float, float]]]:
    """Pieces (each >= 0.5 m) of a polyline left after removing sorted
    arclength ranges."""
    cumulative = [0.0]
    for length in lengths:
        cumulative.append(cumulative[-1] + length)
    total = cumulative[-1]
    keep = []
    cursor = 0.0
    for low, high in gaps:
        if low > cursor:
            keep.append((cursor, min(low, total)))
        cursor = max(cursor, high)
    if cursor < total:
        keep.append((cursor, total))

    def point_at(s):
        i = min(max(0, bisect.bisect_right(cumulative, s) - 1), len(lengths) - 1)
        a, b = pts[i], pts[i + 1]
        f = 0.0 if lengths[i] < 1e-9 else (s - cumulative[i]) / lengths[i]
        return (a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f)

    pieces = []
    for low, high in keep:
        if high - low < 0.5:
            continue
        pieces.append([point_at(low)] + [pt for pt, s in zip(pts, cumulative) if low < s < high] + [point_at(high)])
    return pieces


def _capacity(tags: Dict[str, str]) -> Optional[int]:
    """OSM capacity: how many vehicles at once (a charging station's cars), None when unmapped or bad."""
    try:
        value = int(str(tags.get("capacity", "")).strip())
    except ValueError:
        return None
    return value if 0 < value <= 100 else None


def _level(tags: Dict[str, str]) -> Optional[int]:
    """OSM level as a whole floor ("-1", "5"; "0;1" -> 0), None when unmapped or not a number."""
    try:
        return int(float(str(tags.get("level", "")).split(";")[0].strip()))
    except ValueError:
        return None


def _scenery_object_kind(tags: Dict[str, str]) -> Optional[str]:
    if tags.get("natural") == "shrub":
        return "shrub"
    amenity = tags.get("amenity")
    if amenity in ("bench", "waste_basket", "bicycle_parking", "fountain", "fuel", "biergarten", "grave_yard", "nightclub", "charging_station"):
        return amenity
    if tags.get("highway") == "street_lamp":
        # lights.md: explicit physical lamp-pole data, when mapped, is the
        # primary source for street-light placement - street_lights.py
        # prefers these real positions over its own
        # lit=*-driven fixed-spacing synthesis wherever they exist.
        return "street_lamp"
    if tags.get("historic") == "memorial" and tags.get("memorial") in _STATUE_MEMORIAL_TYPES:
        return "statue"
    if tags.get("tourism") == "artwork" and tags.get("artwork_type") in _STATUE_ARTWORK_TYPES:
        return "statue"
    if tags.get("leisure") in ("picnic_table", "firepit"):
        return tags["leisure"]
    if tags.get("playground") in OSM_EQUIPMENT_KINDS:  # swings, slides, ... (playground_equipment.py)
        return OSM_EQUIPMENT_KINDS[tags["playground"]]
    if tags.get("barrier") in ("gate", "bollard"):
        return tags["barrier"]
    if tags.get("power") in ("pole", "tower"):
        return "power_" + tags["power"]
    if tags.get("man_made") in _SKYLINE_HEIGHTS_M:
        return tags["man_made"]
    if tags.get("natural") in ("stone", "rock"):
        return "boulder"
    if tags.get("railway") == "level_crossing":
        return "level_crossing_barrier" if tags.get("crossing:barrier") in ("yes", "full", "half") else "level_crossing"
    return None


BARRIER_OPENINGS = ("gate", "lift_gate", "swing_gate", "sliding_gate", "entrance")
BARRIER_OPENING_HALF_M = 1.5  # a gate leaves this much open on each side of its node


WOODEN_FENCE_TYPES = {"wood", "split_rail", "picket"}  # OSM fence_type values that are wooden


def _barrier_kind(tags) -> str:
    """Railing.kind: the barrier tag, with wooden fences as "wood_fence" (they break like hedges)."""
    kind = tags.get("barrier", "fence")
    if kind == "fence" and (tags.get("fence_type") in WOODEN_FENCE_TYPES or tags.get("material") == "wood"):
        return "wood_fence"
    return kind


def _split_at_openings(node_ids, opening_ids, nodes_m) -> list:
    """A fence's point lists between its gates, each cut back
    BARRIER_OPENING_HALF_M from a gate so a car fits through."""
    parts, current = [], []
    for nid in node_ids:
        if nid not in nodes_m:  # outside the loaded area: no fence drawn across the gap
            if current and current[0] is not None:
                parts.append(current)
            current = []
            continue
        point = nodes_m[nid]
        if nid in opening_ids:
            if current and current[0] is not None:  # (gate after gate: nothing between them to keep)
                current.append(_toward(point, current[-1], BARRIER_OPENING_HALF_M))
                parts.append(current)
            current = [None, point]  # the next part starts cut back from this gate
            continue
        if current and current[0] is None:
            current = [_toward(current[1], point, BARRIER_OPENING_HALF_M), point]
        else:
            current.append(point)
    if current and current[0] is not None:
        parts.append(current)
    return parts


def _toward(origin, target, distance):
    length = math.hypot(target[0] - origin[0], target[1] - origin[1])
    if length <= distance:
        return target
    ratio = distance / length
    return (origin[0] + (target[0] - origin[0]) * ratio, origin[1] + (target[1] - origin[1]) * ratio)


def _build_roads_grid(
    ways: List["Way"], r_grid_size: float, drivable_only: bool = True,
) -> Dict[Tuple[int, int], List["Way"]]:
    """Spatial grid of ways, for finding the nearest way's direction/width
    at a point (crossings, speed bumps, stop/yield signs snap an OSM node
    - often digitized a little off the centerline - onto the drivable road
    it actually belongs to; bench/waste-basket placement needs the nearest
    way of *any* kind, since those sit beside footways/paths, not roads)."""
    roads_grid: Dict[Tuple[int, int], List["Way"]] = defaultdict(list)
    for w in ways:
        if drivable_only and not getattr(w, "is_drivable", True):
            continue
        bbox = getattr(w, "bbox", None)
        if not bbox or bbox == (0.0, 0.0, 0.0, 0.0):
            continue
        minx_b, miny_b, maxx_b, maxy_b = bbox
        gx0 = int((minx_b - 5.0) // r_grid_size)
        gx1 = int((maxx_b + 5.0) // r_grid_size)
        gy0 = int((miny_b - 5.0) // r_grid_size)
        gy1 = int((maxy_b + 5.0) // r_grid_size)
        for gx in range(gx0, gx1 + 1):
            for gy in range(gy0, gy1 + 1):
                roads_grid[(gx, gy)].append(w)
    return roads_grid


def _snap_to_nearest_road(
    pt: Tuple[float, float],
    layer_val: int,
    roads_grid: Dict[Tuple[int, int], List["Way"]],
    r_grid_size: float,
    max_dist: float = 8.0,
    junction_tie_m: float = 1.5,
    directed: bool = False,
) -> Tuple[float, float, float, float, bool]:
    """Snap `pt` onto the nearest same-layer drivable road within
    `max_dist`. Returns (x, y, direction_angle_rad, road_half_width_m,
    found) - (pt[0], pt[1], 0.0, 3.5, False) if nothing was close enough.

    OSM splits a road into a separate way object at every junction, so a
    node sitting exactly at a T-junction (a highway=crossing/traffic_calming
    node is sometimes digitized right on the junction vertex rather than
    slightly along the road it actually crosses) is equidistant from
    *every* road meeting there - including a short side street that merely
    starts or ends at that point. Picking whichever happens to be nearest
    by a hair is then a coin flip between the through road being crossed
    and that side street - showing up as the crossing/bump rendering along
    the wrong road, up to 90 degrees off real-world data confirmed this:
    a crossing/table node at the exact junction of two residential streets
    snapped to the short side street's ~142 deg heading instead of the
    through road's ~57 deg one. Among roads tied for nearest (within
    junction_tie_m of each other), prefer one whose name has *another*
    tied candidate sharing it - the through road, split into two way
    objects by the junction, unlike a side street that only touches this
    point once.
    """
    gx = int(pt[0] // r_grid_size)
    gy = int(pt[1] // r_grid_size)
    # A way spanning multiple grid cells is registered in each of them (see
    # _build_roads_grid), so the same way object can turn up more than once
    # here - dedupe by identity, or its name would be over-counted in the
    # junction tie-break below (a lone side street inflated to look like a
    # through road split into pieces, defeating the whole tie-break).
    candidate_roads = []
    seen_way_ids: set = set()
    for dx_c in (-1, 0, 1):
        for dy_c in (-1, 0, 1):
            for w in roads_grid.get((gx + dx_c, gy + dy_c), []):
                if id(w) not in seen_way_ids:
                    seen_way_ids.add(id(w))
                    candidate_roads.append(w)

    matches = []  # (distance, x, y, angle, half_width, name) - closest point per candidate way
    for w in candidate_roads:
        if getattr(w, "layer", 0) != layer_val:
            continue
        pts = w.points_m
        best_for_way = None
        for i in range(len(pts) - 1):
            p1, p2 = pts[i], pts[i + 1]
            dx = p2[0] - p1[0]
            dy = p2[1] - p1[1]
            seg_len = math.hypot(dx, dy)
            if seg_len <= 1e-3:
                continue
            t = max(0.0, min(1.0, ((pt[0] - p1[0]) * dx + (pt[1] - p1[1]) * dy) / (seg_len * seg_len)))
            px = p1[0] + t * dx
            py = p1[1] + t * dy
            d = math.hypot(pt[0] - px, pt[1] - py)
            if d > max_dist:
                continue
            if best_for_way is None or d < best_for_way[0]:
                angle = math.atan2(dy, dx) % (2.0 * math.pi if directed else math.pi)
                best_for_way = (d, px, py, angle, getattr(w, "half_width_m", 3.5), getattr(w, "name", None))
        if best_for_way is not None:
            matches.append(best_for_way)

    if not matches:
        return pt[0], pt[1], 0.0, 3.5, False

    matches.sort(key=lambda m: m[0])
    tied = [m for m in matches if m[0] <= matches[0][0] + junction_tie_m]
    if len(tied) > 1:
        name_counts: Dict[Optional[str], int] = {}
        for m in tied:
            name_counts[m[5]] = name_counts.get(m[5], 0) + 1
        through_roads = [m for m in tied if m[5] is not None and name_counts[m[5]] > 1]
        if through_roads:
            through_roads.sort(key=lambda m: m[0])
            tied = through_roads

    _, snap_x, snap_y, road_angle, road_half_w, _ = tied[0]
    return snap_x, snap_y, road_angle, road_half_w, True


def _stitch_member_ways_into_rings(
    way_ids: List[int],
    ways_by_id: Dict[int, dict],
    process_node_ids_fn: Callable[[List[int]], Optional[List[Tuple[float, float]]]],
) -> List[Tuple[List[Tuple[float, float]], bool]]:
    """Stitch member ways into closed polygon rings or continuous linestrings in O(N) time.

    Returns a list of (points_m, is_closed) tuples.
    """
    segments: List[List[int]] = []
    for wid in way_ids:
        way_el = ways_by_id.get(wid)
        if way_el and way_el.get("nodes") and len(way_el["nodes"]) >= 2:
            segments.append(list(way_el["nodes"]))

    if not segments:
        return []

    node_to_segs = defaultdict(list)
    for seg_idx, nodes in enumerate(segments):
        node_to_segs[nodes[0]].append((seg_idx, True))
        node_to_segs[nodes[-1]].append((seg_idx, False))

    used = [False] * len(segments)
    rings: List[Tuple[List[Tuple[float, float]], bool]] = []

    for start_idx in range(len(segments)):
        if used[start_idx]:
            continue
        used[start_idx] = True
        chain = collections.deque(segments[start_idx])

        # Extend forward from chain[-1]
        while chain[0] != chain[-1]:
            end_node = chain[-1]
            found_next = False
            for seg_idx, is_start in node_to_segs[end_node]:
                if not used[seg_idx]:
                    used[seg_idx] = True
                    nodes = segments[seg_idx]
                    if is_start:
                        chain.extend(nodes[1:])
                    else:
                        chain.extend(reversed(nodes[:-1]))
                    found_next = True
                    break
            if not found_next:
                break

        # Extend backward from chain[0]
        while chain[0] != chain[-1]:
            start_node = chain[0]
            found_prev = False
            for seg_idx, is_start in node_to_segs[start_node]:
                if not used[seg_idx]:
                    used[seg_idx] = True
                    nodes = segments[seg_idx]
                    if is_start:
                        for n in nodes[1:]:
                            chain.appendleft(n)
                    else:
                        for n in reversed(nodes[:-1]):
                            chain.appendleft(n)
                    found_prev = True
                    break
            if not found_prev:
                break

        chain_list = list(chain)
        is_closed = len(chain_list) >= 4 and chain_list[0] == chain_list[-1]
        pts = process_node_ids_fn(chain_list)
        if pts and len(pts) >= 2:
            rings.append((pts, is_closed))

    return rings


def _level_metadata(tags: dict) -> dict:
    """Way/Building level fields from explicit tags only; layer=* never feeds in."""
    level = tags.get("level")
    return {"map_level": parse_map_level(level), "level": level, "indoor": tags.get("indoor")}


# Walkways that can lead onto a station platform (see build_ways' platform branch).
PLATFORM_ACCESS_HIGHWAYS = frozenset({"footway", "steps", "path", "pedestrian", "platform", "corridor", "cycleway"})
PLATFORM_NODE_SPACING_M = 8.0


def _platform_centreline(pts: List[Tuple[float, float]]) -> Tuple[Tuple[float, float], Tuple[float, float]]:
    """Ends of a platform polygon's long (principal) axis through its
    vertex centroid, pulled 2 m in from each end."""
    # ponytail: straight line - a strongly curved platform's centreline can
    # leave the polygon; follow the medial axis if that shows up.
    n = len(pts)
    cx = sum(x for x, _ in pts) / n
    cy = sum(y for _, y in pts) / n
    sxx = sum((x - cx) ** 2 for x, _ in pts)
    syy = sum((y - cy) ** 2 for _, y in pts)
    sxy = sum((x - cx) * (y - cy) for x, y in pts)
    angle = 0.5 * math.atan2(2.0 * sxy, sxx - syy)
    ux, uy = math.cos(angle), math.sin(angle)
    along = [(x - cx) * ux + (y - cy) * uy for x, y in pts]
    lo, hi = min(along) + 2.0, max(along) - 2.0
    if hi < lo:
        lo = hi = 0.0
    return (cx + ux * lo, cy + uy * lo), (cx + ux * hi, cy + uy * hi)


BUS_ROUTE_KINDS = ("bus", "trolleybus")
BUS_ROUTE_STOP_SNAP_M = 30.0  # a route's stop member (often its stop_position on the road) to the BusStop it belongs to


def _bus_route_stops(tags: dict, relation_id, members: list) -> list:
    """A route=bus relation's stops in order: (key, index, ref, type, id).
    Its platform members when it has any (PTv2), else its stops."""
    key = str(relation_id)
    ref = str(tags.get("ref") or tags.get("name") or key)
    for roles in (("platform", "platform_entry_only", "platform_exit_only"), ("stop", "stop_entry_only", "stop_exit_only")):
        stops = [(key, index, ref, m.get("type"), m.get("ref")) for index, m in enumerate(members) if m.get("role") in roles]
        if stops:
            return stops
    return []


def _attach_bus_routes(bus_stops: list, route_members: list, nodes_m: dict) -> None:
    """BusStop.routes: each stop the routes calling at it, as [key, index, ref]
    (sorted by index they give the route's stop order, bus_lines.py). A
    member is its own stop (the same OSM id) or, a node, the nearest stop
    within BUS_ROUTE_STOP_SNAP_M."""
    by_id = {stop.id: stop for stop in bus_stops}
    for key, index, ref, member_type, member_id in route_members:
        stop = by_id.get(member_id)
        if stop is None and member_type == "node" and member_id in nodes_m:
            x, y = nodes_m[member_id]
            # ponytail: a scan of every stop per member; a grid if routes x stops grow large
            nearest = min(bus_stops, key=lambda b: (b.x - x) ** 2 + (b.y - y) ** 2, default=None)
            if nearest is not None and (nearest.x - x) ** 2 + (nearest.y - y) ** 2 <= BUS_ROUTE_STOP_SNAP_M ** 2:
                stop = nearest
        if stop is not None and not any(route[0] == key for route in stop.routes):
            stop.routes.append([key, index, ref])


def _is_bus_stop(tags: dict) -> bool:
    """A bus stop where passengers wait: highway=bus_stop, or a platform
    that is not a railway/tram one. A stop_position (the vehicle's spot on
    the road) is not one: it would put a second bay on the same stop."""
    if tags.get("highway") == "bus_stop":
        return True
    if tags.get("public_transport") != "platform" or tags.get("railway") or tags.get("highway") not in (None, "platform"):
        return False
    return not any(tags.get(mode) == "yes" for mode in ("train", "tram", "subway", "light_rail", "monorail", "ferry"))


def parse_maxheight_m(value) -> Optional[float]:
    """OSM maxheight=* as metres: "4.4" or "4.4 m"; feet, "default" and "none" give None."""
    try:
        height = float(str(value).strip().removesuffix("m").strip())
    except ValueError:
        return None
    return height if 0.0 < height < 20.0 else None


def build_ways(
    elements: List[dict],
    progress_callback: Optional[Callable[[float, str], None]] = None,
    include_bus_stops: bool = True,
) -> MapData:
    """Convert OSM elements to EPSG:3067 meters.

    Returns:
      - MapData (ways, waters, buildings, sceneries, places, (minx, miny, maxx, maxy))
        with .traffic_lights attribute, compatible with 6-tuple unpacking `ways, waters, buildings, sceneries, places, bounds = build_ways(...)`.
    """
    t_start = time.time()
    if progress_callback:
        progress_callback(0.65, "Indexing OSM elements...")

    from pyproj import Transformer

    transformer = Transformer.from_crs("EPSG:4326", "EPSG:3067", always_xy=True)

    node_ids_list: List[int] = []
    node_lons: List[float] = []
    node_lats: List[float] = []

    place_nodes_raw: List[Tuple[dict, int]] = []
    named_nodes_raw: List[Tuple[dict, int]] = []
    traffic_signals_raw: List[Tuple[dict, int]] = []
    stop_signs_raw: List[Tuple[dict, int]] = []
    yield_signs_raw: List[Tuple[dict, int]] = []
    crossings_raw: List[Tuple[dict, int]] = []
    speed_bumps_raw: List[Tuple[dict, int]] = []
    taxi_stops_raw: List[Tuple[dict, int]] = []
    bus_stops_raw: List[Tuple[dict, int]] = []
    bus_platforms_raw: List[Tuple[dict, List[int], int]] = []
    tree_node_ids: List[int] = []
    tree_node_tags: Dict[int, dict] = {}
    scenery_object_nodes_raw: List[Tuple[dict, int]] = []
    equipment_ways_raw: List[Tuple[dict, int, list]] = []  # playground=* mapped as an area (a sandpit, ...)
    pier_raw: List[Tuple[dict, int, list]] = []  # man_made=pier ways: drawn as wood decks (docs/specs/wood-cabins-and-piers.md)
    gap_ways_raw: List[Tuple[dict, int, list]] = []  # power lines, tree rows, man_made areas (osm-render-gaps.md)
    entrance_node_ids: set[int] = set()
    ways_by_id: Dict[int, dict] = {}
    ways_raw: List[Tuple[dict, str, List[int]]] = []
    water_raw: List[Tuple[dict, List[int], int]] = []
    coast_raw: List[List[int]] = []
    fetch_bbox = None  # (south, west, north, east): world_loader.with_fetch_bbox
    curb_raw: List[Tuple[dict, List[int]]] = []
    railway_raw: List[Tuple[dict, List[int]]] = []
    railing_raw: List[Tuple[dict, List[int]]] = []
    barrier_opening_ids: Set[int] = set()  # gate nodes: a fence is open there
    building_raw: List[Tuple[dict, List[int]]] = []
    fuel_area_raw: List[Tuple[dict, List[int], Optional[int]]] = []
    parking_space_raw: List[Tuple[dict, List[int], Optional[int]]] = []
    golf_holes_raw = []
    miniature_golf_nodes = []
    surface_miniature_courses = set()
    surface_beaches = set()
    surface_tennis = set()
    surface_volleyball = set()
    from ..activities.plugins.beach_volleyball import is_beach_court
    scenery_raw: List[Tuple[dict, List[int]]] = []
    named_ways_raw: List[Tuple[dict, List[int]]] = []
    parking_space_nodes_raw: List[Tuple[dict, int]] = []
    relations_raw: List[Tuple[dict, List[dict]]] = []
    garage_raw: List[Tuple[dict, str, int, object]] = []  # (tags, osm type, osm id, node ids / members)
    connector_nodes: Dict[int, dict] = {}  # amenity=parking_entrance node id -> tags
    tram_stop_names: Dict[int, str] = {}  # tram stop node id -> its name (Railway.stops)
    tram_line_refs: Dict[int, Set[str]] = defaultdict(set)  # tram way id -> the lines over it (Railway.lines)
    bus_route_refs: Dict[int, Set[str]] = defaultdict(set)  # road way id -> route=bus relations on it (Way.bus_routes)
    bus_route_members: List[Tuple[str, int, str, str, int]] = []  # (route key, member index, ref, member type, member id): BusStop.routes
    connector_ways: Dict[int, List[Tuple[int, dict]]] = defaultdict(list)  # node id -> ways through it

    for el in elements:
        el_type = el.get("type")
        if el_type == "fetch_bbox":
            fetch_bbox = el["bounds"]
            continue
        if el_type == "node":
            nid = el["id"]
            node_ids_list.append(nid)
            node_lons.append(el["lon"])
            node_lats.append(el["lat"])
            tags = el.get("tags", {})
            if tags.get("leisure") == "miniature_golf" and tags.get("layer", "0") == "0" and tags.get("level", "0") == "0" and tags.get("indoor") != "yes":
                miniature_golf_nodes.append((tags, nid))
            if "place" in tags and "name" in tags:
                place_nodes_raw.append((tags, nid))
            elif "name" in tags or (tags.get("shop") and tags.get("opening_hours")):
                named_nodes_raw.append((tags, nid))
            if tags.get("highway") == "traffic_signals":
                traffic_signals_raw.append((tags, nid))
            if tags.get("highway") == "stop":
                stop_signs_raw.append((tags, nid))
            if tags.get("highway") == "give_way":
                yield_signs_raw.append((tags, nid))
            if tags.get("highway") == "taxi_stop" or tags.get("amenity") == "taxi":
                taxi_stops_raw.append((tags, nid))
            if tags.get("railway") == "tram_stop" or (
                tags.get("railway") in ("stop", "station", "halt") or tags.get("public_transport") == "stop_position"
            ) and (tags.get("tram") == "yes" or tags.get("light_rail") == "yes"):
                tram_stop_names[nid] = tags.get("name", "")  # (Tampere maps its tram as light rail)
            if include_bus_stops and _is_bus_stop(tags):
                bus_stops_raw.append((tags, nid))
            if "entrance" in tags:
                entrance_node_ids.add(nid)
            if tags.get("barrier") in BARRIER_OPENINGS:
                barrier_opening_ids.add(nid)
            if tags.get("amenity") == "parking_space":
                parking_space_nodes_raw.append((tags, nid))
            if tags.get("highway") == "crossing" or tags.get("crossing") in ("zebra", "marked", "uncontrolled", "traffic_signals", "yes"):
                crossings_raw.append((tags, nid))
            if tags.get("traffic_calming") in ("bump", "table", "cushion", "hump"):
                speed_bumps_raw.append((tags, nid))
            if tags.get("natural") == "tree":
                tree_node_ids.append(nid)
                if tags:
                    tree_node_tags[nid] = tags
            if _scenery_object_kind(tags) is not None:
                scenery_object_nodes_raw.append((tags, nid))
            if parking_facility_type(tags) in GARAGE_TYPES:
                garage_raw.append((tags, "node", nid, None))
            if tags.get("amenity") == "parking_entrance":
                connector_nodes[nid] = tags
        elif el_type == "way":
            tags = _stadium_as_ground(el.get("tags", {}))
            node_ids = el.get("nodes", [])
            if tags.get("playground") in OSM_EQUIPMENT_KINDS:
                equipment_ways_raw.append((tags, el["id"], node_ids))
            if tags.get("power") in ("line", "minor_line") or tags.get("natural") == "tree_row" or (
                    tags.get("man_made") in _SKYLINE_HEIGHTS_M and len(node_ids) >= 4 and node_ids[0] == node_ids[-1]):
                gap_ways_raw.append((tags, el["id"], node_ids))
            if tags.get("man_made") == "pier":
                pier_raw.append((tags, el["id"], node_ids))
            way_id = el.get("id")
            if way_id is not None:
                ways_by_id[way_id] = el
            if len(node_ids) < 2:
                continue
            if tags.get("amenity") == "fuel":
                fuel_area_raw.append((tags, node_ids, way_id))
            if parking_facility_type(tags) in GARAGE_TYPES:
                garage_raw.append((tags, "way", way_id, node_ids))
            # Ways sharing a parking entrance node: its explicit garage /
            # road topology (garage-07.md). isdisjoint keeps the common no-
            # entrance way at one C-level set check.
            if connector_nodes and not connector_nodes.keys().isdisjoint(node_ids):
                for nid in set(node_ids).intersection(connector_nodes):
                    connector_ways[nid].append((way_id, tags))
            if include_bus_stops and _is_bus_stop(tags):
                bus_platforms_raw.append((tags, node_ids, way_id))
            # Coastline can also be a fence, wall or weir. Keep its topology
            # independently of those features; it is never an ordinary area.
            if tags.get("natural") == "coastline":
                coast_raw.append(node_ids)
            if tags.get("golf") == "hole" and tags.get("layer", "0") == "0" and tags.get("level", "0") == "0":
                golf_holes_raw.append(node_ids)
            if _is_building(tags):
                building_raw.append((tags, node_ids))
            elif tags.get("amenity") == "parking_space":
                parking_space_raw.append((tags, node_ids, way_id))
            elif tags.get("barrier") in ("fence", "railing", "hedge", "wall"):
                railing_raw.append((tags, node_ids))
                # A cemetery/biergarten boundary can also be its enclosing wall.
                if node_ids[0] == node_ids[-1] and (
                    tags.get("landuse") == "cemetery" or tags.get("amenity") in ("grave_yard", "biergarten")
                ):
                    scenery_raw.append((tags, node_ids))
            elif tags.get("railway") in ("rail", "light_rail", "tram", "narrow_gauge", "funicular"):
                railway_raw.append((tags, node_ids, way_id))
            elif _is_car_ferry(tags):
                railway_raw.append(({"railway": FERRY_KIND}, node_ids, way_id))
            elif tags.get("natural") == "coastline":
                pass  # already collected, including coastline + waterway tags
            elif "waterway" in tags and (tags.get("tunnel") or tags.get("location") == "underground"):
                pass  # a culverted or piped waterway runs under the parks and streets, not on them
            elif tags.get("natural") in ("water", "bay", "strait") or ("waterway" in tags) or tags.get("landuse") == "reservoir":
                water_raw.append((tags, node_ids, way_id))
            elif tags.get("amenity") in ("parking", "fuel") or tags.get("landuse") == "parking":
                scenery_raw.append((tags, node_ids))
            elif tags.get("amenity") in ("biergarten", "grave_yard"):
                scenery_raw.append((tags, node_ids))
            elif tags.get("tourism") in ("theme_park", "camp_site", "caravan_site", "camp_pitch") or "leisure" in tags or "landuse" in tags or tags.get("natural") in NATURAL_SCENERY_KINDS or tags.get("golf") in ("tee", "fairway", "green"):
                scenery_raw.append((tags, node_ids))
            elif tags.get("railway") == "platform" and node_ids[0] == node_ids[-1]:
                # Station platform area: paved ground, not the grass under it.
                scenery_raw.append((tags, node_ids))
            elif "highway" in tags:
                highway = tags.get("highway", "unclassified")
                ways_raw.append((tags, highway, node_ids, way_id))
            elif "name" in tags:
                named_ways_raw.append((tags, node_ids))
            # Independent of the classification above, not part of the
            # elif chain: a real, raised planting island is commonly
            # mapped as ONE closed way carrying both barrier=kerb (the
            # physical edge) and an area tag like natural=scrub or
            # landuse=grass (what's inside it) - e.g. a real Oulu parking
            # lot island tagged {barrier=kerb, kerb=raised,
            # natural=scrub}. Putting this check in the elif chain (as it
            # used to be) meant "barrier=kerb" matched first and the area
            # tag was never even looked at, so the kerb outline rendered
            # but its scrub/grass fill silently never existed.
            if tags.get("barrier") == "kerb":
                curb_raw.append((tags, node_ids))
        elif el_type == "relation":
            tags = _stadium_as_ground(el.get("tags", {}))
            if tags.get("type") == "route" and tags.get("route") in TRAM_KINDS:  # a tram line: its ways (Railway.lines)
                line = tags.get("ref") or tags.get("name") or str(el.get("id"))
                for member in el.get("members", []):
                    if member.get("type") == "way":
                        tram_line_refs[member.get("ref")].add(line)
            if include_bus_stops and tags.get("type") == "route" and tags.get("route") in BUS_ROUTE_KINDS:
                bus_route_members.extend(_bus_route_stops(tags, el.get("id"), el.get("members", [])))
                for member in el.get("members", []):  # the streets it runs on (no role, or forward/backward)
                    if member.get("type") == "way" and member.get("role", "") in ("", "forward", "backward"):
                        bus_route_refs[member.get("ref")].add(str(el.get("id")))
            if tags.get("type") == "multipolygon":
                members = el.get("members", [])
                relations_raw.append((tags, members))
                if parking_facility_type(tags) in GARAGE_TYPES:
                    garage_raw.append((tags, "relation", el.get("id"), members))

    logger.info(
        "Parsed %d OSM elements: %d nodes, %d ways, %d relations",
        len(elements),
        len(node_ids_list),
        len(ways_by_id),
        len(relations_raw),
    )

    # Transform coordinates in batch
    nodes_m: Dict[int, Tuple[float, float]] = {}
    if node_ids_list:
        if progress_callback:
            progress_callback(0.70, f"Transforming {len(node_ids_list)} coordinates...")
        logger.info("Transforming %d node coordinates to EPSG:3067...", len(node_ids_list))

        try:
            xs, ys = transformer.transform(node_lons, node_lats)
            if hasattr(xs, "__len__") and len(xs) == len(node_ids_list):
                nodes_m = {nid: (x, y) for nid, x, y in zip(node_ids_list, xs, ys)}
            else:
                nodes_m = {
                    nid: transformer.transform(lon, lat)
                    for nid, lon, lat in zip(node_ids_list, node_lons, node_lats)
                }
        except Exception:
            nodes_m = {
                nid: transformer.transform(lon, lat)
                for nid, lon, lat in zip(node_ids_list, node_lons, node_lats)
            }

    t_transform = time.time() - t_start
    logger.info("Coordinate transformation finished in %.3fs (%d nodes)", t_transform, len(nodes_m))

    real_trees_m: List[Tuple[float, float]] = [
        nodes_m[nid] for nid in tree_node_ids if nid in nodes_m
    ]
    real_tree_tags: List[dict] = [
        tree_node_tags.get(nid, {}) for nid in tree_node_ids if nid in nodes_m
    ]
    for tags, _way_id, node_ids in gap_ways_raw:  # natural=tree_row: a tree every TREE_ROW_SPACING_M along it
        if tags.get("natural") != "tree_row":
            continue
        pts = [nodes_m[n] for n in node_ids if n in nodes_m]
        for (ax, ay), (bx, by) in zip(pts, pts[1:]):
            steps = max(1, math.ceil(math.hypot(bx - ax, by - ay) / TREE_ROW_SPACING_M))
            for i in range(steps + (1 if (bx, by) == pts[-1] else 0)):
                real_trees_m.append((ax + (bx - ax) * i / steps, ay + (by - ay) * i / steps))
                real_tree_tags.append({})
    if real_trees_m:
        logger.info("Found %d real OSM tree positions (natural=tree)", len(real_trees_m))

    ways: List[Way] = []
    waters: List[Water] = []
    curbs: List[Curb] = []
    railways: List[Railway] = []
    railings: List[Railing] = []
    buildings: List[Building] = []
    sceneries: List[Scenery] = []
    places: List[Place] = []
    traffic_lights: List[TrafficLight] = []
    stop_signs: List[StopSign] = []
    yield_signs: List[YieldSign] = []
    crossings: List[Crossing] = []
    speed_bumps: List[SpeedBump] = []
    taxi_stops: List[TaxiStop] = []
    bus_stops: List[BusStop] = []
    parking_spaces: List[ParkingSpace] = []
    scenery_objects: List[SceneryObject] = []

    minx = miny = float("inf")
    maxx = maxy = float("-inf")

    # Helper to convert node_ids to metric coordinates, calculate item bbox, and update global bounds
    def process_node_ids(
        node_ids: List[int],
    ) -> Tuple[Optional[List[Tuple[float, float]]], Tuple[float, float, float, float]]:
        pts = []
        iminx = iminy = float("inf")
        imaxx = imaxy = float("-inf")
        for nid in node_ids:
            pt = nodes_m.get(nid)
            if pt is None:
                return None, (0.0, 0.0, 0.0, 0.0)
            pts.append(pt)
            x, y = pt
            if x < iminx:
                iminx = x
            if x > imaxx:
                imaxx = x
            if y < iminy:
                iminy = y
            if y > imaxy:
                imaxy = y
        return pts, (iminx, iminy, imaxx, imaxy)

    # 1. Scenery polygons (parks, forests, grass)
    synthetic_node_ids = itertools.count(-1, -1)  # platform centreline nodes (OSM ids are positive)
    platform_ways_start = len(ways_raw)  # only real OSM ways can join a platform
    if progress_callback:
        progress_callback(0.78, f"Building scenery ({len(scenery_raw)} areas)...")
    for tags, node_ids in scenery_raw:
        pts, ibbox = process_node_ids(node_ids)
        if not pts or len(pts) < 3:
            continue
        if parking_facility_type(tags) in GARAGE_TYPES:
            continue  # a garage (its own record) is no paved lot on the surface
        is_parking = tags.get("amenity") == "parking" or tags.get("landuse") == "parking"
        is_fuel = tags.get("amenity") == "fuel"
        is_platform = tags.get("railway") == "platform"
        kind = (
            "parking" if is_parking else "fuel" if is_fuel else "pedestrian_area" if is_platform
            else tags.get("amenity") if tags.get("amenity") in ("biergarten", "grave_yard")
            else "golf_" + tags["golf"] if tags.get("golf") in ("tee", "fairway", "green")
            and tags.get("layer", "0") == "0" and tags.get("level", "0") == "0"
            else tags["tourism"] if tags.get("tourism") in ("theme_park", "camp_site", "caravan_site", "camp_pitch") and tags.get("layer", "0") == "0" and tags.get("level", "0") == "0" and tags.get("indoor") != "yes"
            else tags.get("leisure") or tags.get("landuse") or tags.get("natural") or "park"
        )
        name = tags.get("name")
        # A mapped parking lot (or fuel station forecourt) is paved ground
        # even when nobody bothered tagging surface=* - only every other
        # scenery kind (forest, grass, ...) leaves this None, since kind
        # itself already says what that ground is.
        surface = (tags.get("surface") or "asphalt") if (is_parking or is_fuel) else None
        if is_platform:
            surface = tags.get("surface") or "paving_stones"
            # Walkable centreline, so station passengers (who stand on
            # pedestrian ways, off-track) can wait and alight on the
            # platform. Built as an ordinary highway=platform way below.
            end_a, end_b = _platform_centreline(pts)
            dx, dy = end_b[0] - end_a[0], end_b[1] - end_a[1]
            length_sq = dx * dx + dy * dy
            # Footways/steps ending on the platform (e.g. an underpass's
            # stairs) join it with a short connector to the centreline,
            # or the platform is an island no route can reach.
            joins = []
            for _, way_highway, way_node_ids, _ in ways_raw[:platform_ways_start]:
                if way_highway not in PLATFORM_ACCESS_HIGHWAYS:
                    continue
                for end_id in (way_node_ids[0], way_node_ids[-1]):
                    end = nodes_m.get(end_id)
                    if end is not None and point_in_polygon(end[0], end[1], pts):
                        t = ((end[0] - end_a[0]) * dx + (end[1] - end_a[1]) * dy) / length_sq if length_sq else 0.0
                        joins.append((min(max(t, 0.0), 1.0), end_id))
            # A node at least every PLATFORM_NODE_SPACING_M: routing starts
            # from the nearest *node*, which must be on this platform, not
            # a footway across the track.
            steps = max(1, math.ceil(math.sqrt(length_sq) / PLATFORM_NODE_SPACING_M))
            stations = sorted({i / steps for i in range(steps + 1)} | {t for t, _ in joins})
            centreline_ids = {}
            for t in stations:
                centreline_ids[t] = next(synthetic_node_ids)
                nodes_m[centreline_ids[t]] = (end_a[0] + dx * t, end_a[1] + dy * t)
            ways_raw.append((
                {"highway": "platform", "surface": surface},
                "platform", [centreline_ids[t] for t in stations], None,
            ))
            for t, end_id in joins:
                ways_raw.append(({"highway": "footway"}, "footway", [end_id, centreline_ids[t]], None))
        sceneries.append(Scenery(
            points_m=pts, kind=kind, name=name, bbox=ibbox, surface=surface,
            kerbed=tags.get("barrier") == "kerb", sport=tags.get("sport"),
        ))
        if kind == "miniature_golf" and tags.get("layer", "0") == "0" and tags.get("level", "0") == "0" and tags.get("indoor") != "yes":
            surface_miniature_courses.add(id(sceneries[-1]))
        if kind == "pitch" and "tennis" in tags.get("sport", "").split(";") and tags.get("layer", "0") == "0" and tags.get("level", "0") == "0" and tags.get("indoor") != "yes":
            surface_tennis.add(id(sceneries[-1]))
        if kind == "pitch" and is_beach_court(tags):
            surface_volleyball.add(id(sceneries[-1]))
        if kind == "beach" and tags.get("layer", "0") == "0" and tags.get("level", "0") == "0" and tags.get("indoor") != "yes":
            surface_beaches.add(id(sceneries[-1]))

    for tags, node_ids, parking_id in parking_space_raw:
        pts, ibbox = process_node_ids(node_ids)
        if not pts:
            continue
        if len(pts) < 3:
            x, y = pts[0]
            half_width = 1.25
            half_length = 2.5
            pts = [
                (x - half_width, y - half_length),
                (x + half_width, y - half_length),
                (x + half_width, y + half_length),
                (x - half_width, y + half_length),
            ]
            ibbox = (x - half_width, y - half_length, x + half_width, y + half_length)
        parking_spaces.append(
            ParkingSpace(
                points_m=pts,
                bbox=ibbox,
                orientation=tags.get("orientation"),
                osm_id=parking_id,
            )
        )
    for tags, node_id in parking_space_nodes_raw:
        point = nodes_m.get(node_id)
        if point is None:
            continue
        x, y = point
        half_width = 1.25
        half_length = 2.5
        points = [
            (x - half_width, y - half_length),
            (x + half_width, y - half_length),
            (x + half_width, y + half_length),
            (x - half_width, y + half_length),
        ]
        parking_spaces.append(
            ParkingSpace(
                points_m=points,
                bbox=(x - half_width, y - half_length, x + half_width, y + half_length),
                orientation=tags.get("orientation"),
                osm_id=node_id,
            )
        )

    # 2. Water polygons and waterways
    if progress_callback:
        progress_callback(0.84, f"Building water features ({len(water_raw)} elements)...")
    water_members = {m["ref"] for tags, members in relations_raw if _is_water_area(tags)
                     for m in members if m.get("type") == "way"}
    for tags, node_ids, way_id in water_raw:
        if way_id in water_members and _is_water_area(tags) and node_ids[0] == node_ids[-1]:
            continue  # the relation's holes, not a duplicate outer fill, define this area
        pts, ibbox = process_node_ids(node_ids)
        if not pts or len(pts) < 2:
            continue
        is_poly = pts[0] == pts[-1]
        if is_poly:
            from shapely.geometry import Polygon
            if not Polygon(pts).is_valid:
                logger.warning("Invalid water way %s; retaining line, not filling polygon", way_id)
                is_poly = False
        kind = _water_kind(tags) or tags.get("natural") or tags.get("waterway") or tags.get("landuse") or "water"
        name = tags.get("name")
        try:
            layer = int(float(str(tags.get("layer", 0)).strip()))
        except (TypeError, ValueError):
            layer = 0
        waters.append(Water(points_m=pts, kind=kind, is_polygon=is_poly, name=name, bbox=ibbox, layer=layer))

    if coast_raw and fetch_bbox is not None:
        # Requested bounds are not proof of complete coastline coverage.
        # Preserve gaps as disconnected lines so polygonization can diagnose
        # them; never close missing nodes with a fabricated straight edge.
        south, west, north, east = fetch_bbox
        (x0, y0), (x1, y1), (x2, y2), (x3, y3) = (
            transformer.transform(lon, lat) for lon, lat in ((west, south), (west, north), (east, south), (east, north)))
        rect = (max(x0, x1), max(y0, y2), min(x2, x3), min(y1, y3))  # the projected box's inner rectangle
        if rect[0] < rect[2] and rect[1] < rect[3]:
            coast_lines = []
            missing = 0
            for node_ids in coast_raw:
                part = []
                for nid in node_ids:
                    if nid in nodes_m:
                        part.append(nodes_m[nid])
                    else:
                        missing += 1
                        if len(part) >= 2:
                            coast_lines.append(part)
                        part = []
                if len(part) >= 2:
                    coast_lines.append(part)
            if missing:
                logger.warning("Coastline has %d missing node references; preserving gaps", missing)
            for ring in _sea_polygons(coast_lines, rect):
                waters.append(Water(points_m=ring, kind="sea", is_polygon=True, bbox=compute_bbox(ring)))

    for tags, node_ids in curb_raw:
        pts, ibbox = process_node_ids(node_ids)
        if not pts or len(pts) < 2:
            continue
        curbs.append(Curb(points_m=pts, bbox=ibbox))
        # A kerb shape with no separate natural=*/landuse=*/leisure=* area
        # tag is still, in practice, virtually always a real traffic or
        # pedestrian-refuge island - without a fill, it only ever got the
        # curb outline above: a thin line sitting directly on the road's
        # own asphalt with nothing distinguishing its interior (reads as
        # empty road, not a solid island - the reported missing feature).
        # Real Oulu data confirms this two ways: explicitly, via either
        # area:highway=traffic_island (the newer, dedicated convention) or
        # traffic_calming=island alongside the bare kerb; and implicitly,
        # via plain {barrier=kerb} with neither tag but a small, compact
        # shape - most such ways are *not even a literally closed ring*
        # (checked examples had a few-meter gap between first and last
        # node - each traces one curved side of a small island; filling it
        # as a polygon regardless still approximates the real shape far
        # better than an unfilled outline, a minor simplification for a
        # shape this small). The natural=scrub/landuse=grass case (a real
        # planted island) already gets its own fill through the ordinary
        # scenery_raw path elsewhere in this function and must not be
        # doubled up here.
        has_area_or_leisure_tag = "natural" in tags or "landuse" in tags or "leisure" in tags
        is_explicitly_tagged_island = (
            tags.get("area:highway") == "traffic_island" or tags.get("traffic_calming") == "island"
        )
        island_width = ibbox[2] - ibbox[0]
        island_height = ibbox[3] - ibbox[1]
        # An ordinary curb line along a street - by far the more common
        # barrier=kerb case - is frequently mapped in short segments too,
        # so span alone doesn't tell it apart from a real island; but it's
        # always a near-straight, thin sliver (one dimension close to
        # zero), while a real island has real extent in both directions.
        looks_like_a_compact_island = (
            len(pts) >= 3
            and max(island_width, island_height) <= MAX_TRAFFIC_ISLAND_SPAN_M
            and min(island_width, island_height) >= MIN_TRAFFIC_ISLAND_WIDTH_M
        )
        if not has_area_or_leisure_tag and (is_explicitly_tagged_island or looks_like_a_compact_island):
            sceneries.append(Scenery(points_m=pts, kind="traffic_island", bbox=ibbox))

    for tags, node_ids, way_id in railway_raw:
        pts, ibbox = process_node_ids(node_ids)
        if not pts or len(pts) < 2:
            continue
        # Same bridge detection as roads (see is_bridge above): an explicit
        # bridge tag, or a positive OSM layer with no bridge tag at all
        # (some rail bridges are mapped that way) - both mean this track is
        # a structure spanning whatever is below it, not ground-level rail.
        try:
            railway_layer = int(tags.get("layer", "") or 0)
        except ValueError:
            railway_layer = 0
        railway_is_bridge = tags.get("bridge") in ("yes", "viaduct", "movable") or railway_layer > 0
        railways.append(
            Railway(
                points_m=pts,
                kind=tags.get("railway", "rail"),
                bbox=ibbox,
                is_bridge=railway_is_bridge,
                layer=railway_layer,
                track_ref=tags.get("railway:track_ref", "").strip().lstrip("0"),
                lines=sorted(tram_line_refs.get(way_id, ())),
            )
        )
    # Tram stops are mostly mapped beside the track (on the platform side),
    # not as one of its nodes: each joins the nearest tram line this near.
    tram_lines = [r for r in railways if r.kind in TRAM_KINDS]
    for nid, name in tram_stop_names.items():
        if nid not in nodes_m:
            continue
        x, y = nodes_m[nid]
        best = None
        for line in tram_lines:
            minx, miny, maxx, maxy = line.bbox
            if not (minx - TRAM_STOP_SNAP_M <= x <= maxx + TRAM_STOP_SNAP_M and miny - TRAM_STOP_SNAP_M <= y <= maxy + TRAM_STOP_SNAP_M):
                continue
            gap = min(dist_point_to_segment(x, y, *a, *b) for a, b in zip(line.points_m, line.points_m[1:]))
            if gap <= TRAM_STOP_SNAP_M and (best is None or gap < best[0]):
                best = (gap, line)
        if best is not None:
            best[1].stops.append((x, y, name))

    for tags, node_ids in railing_raw:
        try:
            layer = int(str(tags.get("layer", 0)).split(";")[0])
        except ValueError:
            layer = 0
        for part in _split_at_openings(node_ids, barrier_opening_ids, nodes_m):
            if len(part) < 2:
                continue
            xs, ys = [p[0] for p in part], [p[1] for p in part]
            railings.append(Railing(points_m=part, bbox=(min(xs), min(ys), max(xs), max(ys)),
                                    kind=_barrier_kind(tags), layer=layer))

    # 3. Buildings
    if progress_callback:
        progress_callback(0.90, f"Building structures ({len(building_raw)} buildings)...")
    for tags, node_ids in building_raw:
        pts, ibbox = process_node_ids(node_ids)
        if not pts or len(pts) < 3:
            continue
        name = tags.get("name")
        housenumber = tags.get("addr:housenumber")
        street = tags.get("addr:street")
        center_x = sum(point[0] for point in pts) / len(pts)
        center_y = sum(point[1] for point in pts) / len(pts)
        entrances = [nodes_m[nid] for nid in node_ids if nid in entrance_node_ids]
        buildings.append(Building(
            points_m=pts,
            name=name,
            housenumber=housenumber,
            street=street,
            height_m=_building_height(tags, pts),
            levels=_building_levels(tags),
            bbox=ibbox,
            venue_type=tags.get("amenity") or tags.get("shop") or (
                tags.get("building")
                if tags.get("building") in {"commercial", "retail", "shop"}
                else None
            ),
            building_type=tags.get("building"),
            opening_hours=tags.get("opening_hours"),
            shop_type=tags.get("shop"),
            roof_shape=tags.get("roof:shape"),
            height_is_explicit=bool(tags.get("height") or tags.get("building:levels") or tags.get("levels")),
            center_m=(center_x, center_y),
            texture_seed=abs(math.sin(center_x * 0.013 + center_y * 0.017)),
            entrances=entrances,
            **_level_metadata(tags),
        ))

    # 4. Roads (ways)
    level_ways: List[Way] = []
    if progress_callback:
        progress_callback(0.94, f"Building road network ({len(ways_raw)} ways)...")
    non_drivable_highways = {
        "footway",
        "path",
        "pedestrian",
        "cycleway",
        "steps",
        "bridleway",
        "corridor",
        "track",
        "platform",
    }
    for tags, highway, node_ids, way_id in ways_raw:
        pts, ibbox = process_node_ids(node_ids)
        if not pts or len(pts) < 2:
            continue
        # Update road coverage bounds based specifically on drivable roads
        for px, py in pts:
            if px < minx:
                minx = px
            if px > maxx:
                maxx = px
            if py < miny:
                miny = py
            if py > maxy:
                maxy = py
        halfw = parse_road_half_width_m(tags.get("width"), highway)
        name = tags.get("name") or tags.get("name:fi") or tags.get("name:en") or tags.get("official_name")
        ref_num = tags.get("ref")
        if not name and ref_num:
            # Check if road is a main Finnish valtatie / kantatie / seututie
            if ref_num.startswith("E") or highway in ("motorway", "trunk"):
                name = f"Valtatie {ref_num}"
            elif highway == "primary":
                name = f"Kantatie {ref_num}"
            elif highway in ("secondary", "tertiary"):
                name = f"Seututie {ref_num}"
            else:
                name = f"Yhdystie {ref_num}"
        is_ice = (
            tags.get("ice_road") in ("yes", "seasonal")
            or tags.get("winter_road") in ("yes", "seasonal")
            or tags.get("seasonal") in ("winter", "ice", "yes")
        )
        # Underground / parking garage detection
        # Filter out underground aisles, underground parking garages, or underground tunnel service roads
        parking_tag = tags.get("parking", "")
        location_tag = tags.get("location", "")
        covered_tag = tags.get("covered", "")
        tunnel_tag = tags.get("tunnel", "")
        level_tag = tags.get("level", "")
        layer_tag = tags.get("layer", "")

        is_underground = (
            location_tag == "underground"
            or parking_tag in ("underground", "multi-storey", "sheds", "carports")
            or covered_tag in ("yes", "arcade")
            or tunnel_tag in ("yes", "building_passage")
        )
        if level_tag:
            try:
                # Negative floor levels (e.g. -1, -2) are underground
                if float(level_tag) < 0:
                    is_underground = True
            except ValueError:
                pass

        # Parse layer integer
        layer_val = 0
        if layer_tag:
            try:
                layer_val = int(layer_tag)
            except ValueError:
                pass
        elif tunnel_tag in ("yes", "building_passage"):
            layer_val = -1
        elif tags.get("bridge") in ("yes", "viaduct", "movable"):
            layer_val = 1

        if layer_val < 0:
            is_underground = True

        # Underground-looking service/track roads stay off the surface road
        # network (they'd draw and route as surface roads). One with an
        # explicit level=* is kept instead, in level_ways - level-aware
        # world data no surface system reads, for the level render gate
        # (garage-03.md). Without level=* it is still dropped: no level is
        # inferred from tunnel/covered/layer hints.
        level_only = False
        if is_underground and (highway in ("service", "track") or "parking" in tags) and tags.get("service") != "parking_aisle":
            explicit_level = parse_map_level(level_tag)
            listed_levels = parse_level_list(level_tag)
            if explicit_level is None and not listed_levels:
                continue
            # level=0 is the surface: a covered surface road joins the
            # surface network (garage-05.md); other levels go to level_ways.
            # A multi-level one (level=0;-1, a tunnel ramp - garage-09.md)
            # joins the surface network only when it names level 0; a
            # "-1;-2" one stays in level_ways, never a surface road.
            level_only = explicit_level != 0 if explicit_level is not None else 0 not in listed_levels

        is_bridge = tags.get("bridge") in ("yes", "viaduct", "movable") or layer_val > 0
        is_tunnel = tunnel_tag in ("yes", "building_passage") or layer_val < 0

        # Check busways and public transport lanes (taxis are legally permitted to drive on bus lanes/busways)
        bus_tag = tags.get("bus")
        psv_tag = tags.get("psv")  # Public service vehicle
        taxi_tag = tags.get("taxi")
        lanes_bus = tags.get("lanes:bus") or tags.get("bus:lanes") or tags.get("lanes:psv")
        is_bus_route = (
            highway == "busway"
            or bus_tag in ("yes", "designated", "permissive", "only")
            or psv_tag in ("yes", "designated", "permissive", "only")
            or taxi_tag in ("yes", "designated", "permissive")
            or bool(lanes_bus)
        )

        # Check car access
        motorcar = tags.get("motorcar")
        vehicle = tags.get("vehicle")
        access = tags.get("access")

        # In Finland, living streets (pihatiet), service drives, and bus lanes are fully allowed for taxis
        if highway == "platform":
            # Before the bus checks: a bus platform is often tagged bus=yes,
            # which made it a drivable busway.
            is_drivable = False
        elif highway == "living_street":
            is_drivable = True
        elif is_bus_route:
            is_drivable = True
        elif taxi_tag in ("yes", "designated", "permissive"):
            is_drivable = True
        elif motorcar in ("no", "private") or vehicle in ("no", "private") or access in ("no", "private"):
            is_drivable = False
        elif motorcar in ("yes", "designated", "permissive"):
            is_drivable = True
        elif highway in non_drivable_highways:
            is_drivable = False
        else:
            is_drivable = True

        # Check oneway driving direction
        # oneway values in OSM: 'yes', '1', 'true', '-1', 'reverse', 'no'
        oneway_tag = str(tags.get("oneway", "")).lower()
        junction_tag = str(tags.get("junction", "")).lower()
        is_roundabout = junction_tag == "roundabout"
        oneway_dir = 0
        if oneway_tag in ("yes", "1", "true"):
            oneway_dir = 1
        elif oneway_tag in ("-1", "reverse"):
            oneway_dir = -1
        elif oneway_tag == "no":
            oneway_dir = 0
        elif highway in ("motorway", "motorway_link") or junction_tag == "roundabout":
            oneway_dir = 1

        # Parse lanes
        lanes_val = 1
        lanes_tag = tags.get("lanes")
        if lanes_tag:
            try:
                lanes_val = max(1, int(str(lanes_tag).split(";")[0].strip()))
            except ValueError:
                pass
        elif oneway_dir != 0:
            # Multi-lane default for wide oneways / motorways
            if highway in ("motorway", "trunk") or halfw >= 6.0:
                lanes_val = 2

        # Parse speed limit (OSM maxspeed tag with Finnish fallback)
        speed_lim = parse_speed_limit_kmh(tags.get("maxspeed"), highway)
        def parse_lane_count(value: object) -> Optional[int]:
            try:
                return max(1, int(str(value).split(";")[0].strip()))
            except (TypeError, ValueError):
                return None

        lanes_forward = parse_lane_count(tags.get("lanes:forward"))
        lanes_backward = parse_lane_count(tags.get("lanes:backward"))
        lit_tag = str(tags.get("lit", "")).strip().lower() or None
        surface_tag = str(tags.get("surface", "")).strip().lower() or None
        priority_tag = str(tags.get("priority_road", "")).strip().lower()
        is_priority_road = priority_tag in {"yes", "designated", "true", "1"} or junction_tag == "priority"

        bicycle_tag = str(tags.get("bicycle", "")).strip().lower() or None
        cycleway_tag = None
        for key in ("cycleway", "cycleway:both", "cycleway:right", "cycleway:left"):
            value = str(tags.get(key, "")).strip().lower()
            if value in ("lane", "track", "shared_lane", "opposite_lane", "opposite_track", "opposite"):
                cycleway_tag = value
                break
        oneway_bicycle_tag = str(tags.get("oneway:bicycle", "")).strip().lower()
        oneway_bicycle = 0 if oneway_bicycle_tag == "no" or (cycleway_tag or "").startswith("opposite") else (
            oneway_dir if oneway_bicycle_tag in ("yes", "1", "true", "-1") else None)

        (level_ways if level_only else ways).append(
            Way(
                points_m=pts,
                highway=highway,
                half_width_m=halfw,
                name=name,
                surface=surface_tag,
                lit=lit_tag,
                is_ice_road=is_ice,
                is_drivable=is_drivable,
                is_busway=is_bus_route,
                oneway=oneway_dir,
                is_roundabout=is_roundabout,
                lanes=lanes_val,
                layer=layer_val,
                is_bridge=is_bridge,
                is_tunnel=is_tunnel,
                speed_limit_kmh=speed_lim,
                bbox=ibbox,
                osm_id=way_id,
                lanes_forward=lanes_forward,
                lanes_backward=lanes_backward,
                turn_lanes=tags.get("turn:lanes") or tags.get("turn:lanes:forward"),
                priority_road=is_priority_road,
                service=tags.get("service"),
                maxheight_m=parse_maxheight_m(tags.get("maxheight")),
                bus_routes=sorted(bus_route_refs.get(way_id, ())),
                bicycle=bicycle_tag,
                cycleway=cycleway_tag,
                oneway_bicycle=oneway_bicycle,
                motorroad=str(tags.get("motorroad", "")).lower() == "yes",
                ref=ref_num or None,
                **_level_metadata(tags),
            )
        )

    water_region = None
    if fetch_bbox is not None:
        from shapely.geometry import Polygon
        south, west, north, east = fetch_bbox
        water_region = Polygon([transformer.transform(lon, lat) for lon, lat in
                                ((west, south), (east, south), (east, north), (west, north))])

    # 5. Multipolygon Relations (stitched into proper closed rings)
    if progress_callback:
        progress_callback(0.97, f"Processing {len(relations_raw)} multipolygon relations...")
    relation_count = len(relations_raw)
    for relation_index, (tags, members) in enumerate(relations_raw):
        if progress_callback and relation_count:
            progress_callback(
                0.97 + 0.01 * relation_index / relation_count,
                f"Processing multipolygon {relation_index + 1}/{relation_count}...",
            )
        outer_way_ids = [
            m["ref"]
            for m in members
            if m.get("type") == "way" and (m.get("role") == "outer" or m.get("role") == "")
        ]
        relation_is_kerbed = tags.get("barrier") == "kerb" or any(
            (ways_by_id.get(way_id, {}).get("tags", {}).get("barrier") == "kerb")
            for way_id in outer_way_ids
        )
        if _is_water_area(tags):
            waters.extend(_relation_waters(tags, members, ways_by_id, process_node_ids, water_region))
            if progress_callback:
                progress_callback(0.97 + 0.01 * (relation_index + 1) / relation_count,
                                  f"Processed multipolygon {relation_index + 1}/{relation_count}")
            continue
        rings = _stitch_member_ways_into_rings(
            outer_way_ids, ways_by_id, lambda nids: process_node_ids(nids)[0]
        )
        if progress_callback and relation_count:
            progress_callback(
                0.97 + 0.01 * (relation_index + 1) / relation_count,
                f"Processed multipolygon {relation_index + 1}/{relation_count}",
            )
        name = tags.get("name")
        for pts, is_closed in rings:
            xs = [p[0] for p in pts]
            ys = [p[1] for p in pts]
            ibbox = (min(xs), min(ys), max(xs), max(ys))
            if _is_building(tags):
                housenumber = tags.get("addr:housenumber")
                street = tags.get("addr:street")
                center_x = sum(point[0] for point in pts) / len(pts)
                center_y = sum(point[1] for point in pts) / len(pts)
                buildings.append(Building(
                    points_m=pts,
                    name=name,
                    housenumber=housenumber,
                    street=street,
                    height_m=_building_height(tags, pts),
                    levels=_building_levels(tags),
                    bbox=ibbox,
                    venue_type=tags.get("amenity") or tags.get("shop") or (
                        tags.get("building")
                        if tags.get("building") in {"commercial", "retail", "shop"}
                        else None
                    ),
                    building_type=tags.get("building"),
                    opening_hours=tags.get("opening_hours"),
                    shop_type=tags.get("shop"),
                    roof_shape=tags.get("roof:shape"),
                    height_is_explicit=bool(tags.get("height") or tags.get("building:levels") or tags.get("levels")),
                    center_m=(center_x, center_y),
                    texture_seed=abs(math.sin(center_x * 0.013 + center_y * 0.017)),
                    **_level_metadata(tags),
                ))
            elif (tags.get("amenity") == "parking" or tags.get("landuse") == "parking") and parking_facility_type(tags) not in GARAGE_TYPES:
                sceneries.append(Scenery(
                    points_m=pts, kind="parking", name=name, bbox=ibbox,
                    surface=tags.get("surface") or "asphalt",
                ))
            elif tags.get("highway") in non_drivable_highways or tags.get("railway") == "platform":
                # A paved pedestrian plaza/square is commonly mapped as a
                # type=multipolygon relation tagged highway=pedestrian
                # (+ surface=paving_stones) rather than a simple way -
                # without this branch it fell through every case above
                # and was silently dropped, leaving only whatever ground
                # scenery sat underneath visible (reported: a real paved
                # square over a small nearby landuse=grass patch rendered
                # as if the grass itself were the square).
                sceneries.append(Scenery(
                    points_m=pts, kind="pedestrian_area", name=name, bbox=ibbox,
                    surface=tags.get("surface") or "paving_stones",
                ))
            elif tags.get("amenity") in ("biergarten", "grave_yard"):
                sceneries.append(Scenery(points_m=pts, kind=tags["amenity"], name=name, bbox=ibbox))
            elif tags.get("tourism") in ("theme_park", "camp_site", "caravan_site", "camp_pitch") or "leisure" in tags or "landuse" in tags or tags.get("natural") in NATURAL_SCENERY_KINDS or tags.get("golf") in ("tee", "fairway", "green"):
                kind = ("golf_" + tags["golf"] if tags.get("golf") in ("tee", "fairway", "green")
                        and tags.get("layer", "0") == "0" and tags.get("level", "0") == "0"
                        else tags["tourism"] if tags.get("tourism") in ("theme_park", "camp_site", "caravan_site", "camp_pitch") and tags.get("layer", "0") == "0" and tags.get("level", "0") == "0" and tags.get("indoor") != "yes"
                        else tags.get("leisure") or tags.get("landuse") or tags.get("natural") or "park")
                scenery = Scenery(points_m=pts, kind=kind, name=name, bbox=ibbox, kerbed=relation_is_kerbed,
                                  sport=tags.get("sport"))
                if kind == "miniature_golf" and tags.get("layer", "0") == "0" and tags.get("level", "0") == "0" and tags.get("indoor") != "yes":
                    surface_miniature_courses.add(id(scenery))
                if kind == "pitch" and "tennis" in tags.get("sport", "").split(";") and tags.get("layer", "0") == "0" and tags.get("level", "0") == "0" and tags.get("indoor") != "yes":
                    surface_tennis.add(id(scenery))
                if kind == "pitch" and is_beach_court(tags):
                    surface_volleyball.add(id(scenery))
                if kind == "beach" and tags.get("layer", "0") == "0" and tags.get("level", "0") == "0" and tags.get("indoor") != "yes":
                    surface_beaches.add(id(scenery))
                sceneries.append(scenery)
            elif "place" in tags and name and pts:
                cx = sum(xs) / len(xs)
                cy = sum(ys) / len(ys)
                places.append(Place(x=cx, y=cy, name=name, kind=tags.get("place", "suburb")))

    # 6. Place nodes (suburbs, neighbourhoods, districts)
    for tags, nid in place_nodes_raw:
        pt = nodes_m.get(nid)
        if pt:
            places.append(Place(x=pt[0], y=pt[1], name=tags["name"], kind=tags.get("place", "suburb")))

    # 6b. Other named OSM points and areas (e.g. attractions and named venues)
    for tags, nid in named_nodes_raw:
        pt = nodes_m.get(nid)
        if pt:
            places.append(Place(x=pt[0], y=pt[1], name=tags.get("name", ""), kind=tags.get("shop") or tags.get("amenity", "poi"),
                                opening_hours=tags.get("opening_hours"), shop_type=tags.get("shop")))
    for tags, node_ids in named_ways_raw:
        pts, _ = process_node_ids(node_ids)
        if pts:
            places.append(
                Place(
                    x=sum(point[0] for point in pts) / len(pts),
                    y=sum(point[1] for point in pts) / len(pts),
                    name=tags["name"],
                    kind=tags.get("shop") or tags.get("amenity", "poi"),
                    opening_hours=tags.get("opening_hours"),
                    shop_type=tags.get("shop"),
                )
            )

    for tags, nid in taxi_stops_raw:
        pt = nodes_m.get(nid)
        if pt:
            taxi_stops.append(TaxiStop(x=pt[0], y=pt[1], id=nid))

    # Bench/waste-basket nodes sit beside a path, not floating free like a
    # statue or fountain - snapped onto the nearest way of *any* kind
    # (drivable_only=False: these are almost always beside a footway/path,
    # not a road) the same way stop/yield signs snap onto their road, then
    # pushed out past that way's edge on whichever side the raw OSM node
    # already leaned towards. Without this every one of them rendered as
    # the same axis-aligned box regardless of the path's own direction.
    path_ways_grid = None
    path_grid_size = 50.0
    if scenery_object_nodes_raw:
        path_ways_grid = _build_roads_grid(ways, path_grid_size, drivable_only=False)

    for tags, nid in scenery_object_nodes_raw:
        pt = nodes_m.get(nid)
        kind = _scenery_object_kind(tags)
        if not pt or kind is None:
            continue
        obj_x, obj_y, angle = pt[0], pt[1], None
        if kind in _ALIGN_TO_PATH_SCENERY_KINDS or kind in _ON_PATH_SCENERY_KINDS:
            try:
                layer_val = int(tags.get("layer", 0))
            except (TypeError, ValueError):
                layer_val = 0
            snap_x, snap_y, way_angle, way_half_w, found = _snap_to_nearest_road(
                pt, layer_val, path_ways_grid, path_grid_size
            )
            if found and kind in _ON_PATH_SCENERY_KINDS:
                angle = way_angle
            elif found:
                normal_x, normal_y = -math.sin(way_angle), math.cos(way_angle)
                side = 1.0 if (pt[0] - snap_x) * normal_x + (pt[1] - snap_y) * normal_y >= 0.0 else -1.0
                clearance = way_half_w + 0.5
                obj_x = snap_x + normal_x * side * clearance
                obj_y = snap_y + normal_y * side * clearance
                angle = way_angle
        scenery_objects.append(SceneryObject(x=obj_x, y=obj_y, kind=kind, name=tags.get("name"), id=nid, direction_angle=angle,
                                             opening_hours=tags.get("opening_hours") if kind == "nightclub" else None,
                                             capacity=_capacity(tags) if kind == "charging_station" else None,
                                             level=_level(tags) if kind == "charging_station" else None,
                                             backrest={"no": False, "yes": True}.get(tags.get("backrest")) if kind == "bench" else None,
                                             height_m=_skyline_height(kind, tags) if kind in _SKYLINE_HEIGHTS_M else None))
    for tags, way_id, node_ids in gap_ways_raw:  # power lines along their poles; man_made areas once, at their centre
        pts = [nodes_m[n] for n in node_ids if n in nodes_m]
        if len(pts) < 2 or tags.get("natural") == "tree_row":
            continue
        if tags.get("power"):
            scenery_objects.append(SceneryObject(x=pts[0][0], y=pts[0][1], kind="power_line", id=-way_id, points_m=pts))
            continue
        pts = pts[:-1] if pts[0] == pts[-1] else pts
        scenery_objects.append(SceneryObject(x=sum(x for x, _ in pts) / len(pts), y=sum(y for _, y in pts) / len(pts),
                                             kind=tags["man_made"], name=tags.get("name"), id=-way_id,
                                             height_m=_skyline_height(tags["man_made"], tags)))
    piers = []
    for tags, way_id, node_ids in pier_raw:  # an area as is; a line widened to its width=* (else 2.5 m)
        pts = [nodes_m[n] for n in node_ids if n in nodes_m]
        if len(pts) >= 4 and node_ids[0] == node_ids[-1]:
            piers.append(Pier(pts[:-1], way_id))
        elif len(pts) >= 2:
            try:
                width = float(str(tags.get("width", "")).replace("m", "").strip())
            except ValueError:
                width = 2.5
            from shapely.geometry import LineString
            deck = LineString(pts).buffer(max(0.5, width) / 2.0, cap_style="flat", join_style="mitre")
            if deck.geom_type == "Polygon" and not deck.is_empty:
                piers.append(Pier(list(deck.exterior.coords)[:-1], way_id))
    for tags, way_id, node_ids in equipment_ways_raw:  # at its centre, square to its longest edge
        pts = [nodes_m[n] for n in node_ids if n in nodes_m]
        if len(pts) >= 3:
            pts = pts[:-1] if pts[0] == pts[-1] else pts
            scenery_objects.append(SceneryObject(
                x=sum(x for x, _ in pts) / len(pts), y=sum(y for _, y in pts) / len(pts),
                kind=OSM_EQUIPMENT_KINDS[tags["playground"]], name=tags.get("name"), id=-way_id,  # apart from node ids
                direction_angle=longest_edge_angle(pts)))

    # Fuel stations are frequently mapped only as an amenity=fuel area,
    # especially when the same way is also the building=roof pump canopy.
    # Such a way never enters scenery_object_nodes_raw, so without this
    # fallback it has a name/roof but no pumps, price marker, refueling
    # target, or deterministic station price. Prefer real mapped fuel nodes
    # inside the area; otherwise synthesize one stable station at its center.
    mapped_fuel_objects = [obj for obj in scenery_objects if obj.kind == "fuel"]
    for tags, node_ids, way_id in fuel_area_raw:
        pts, _ = process_node_ids(node_ids)
        if not pts or len(pts) < 3:
            continue
        if any(point_in_polygon(obj.x, obj.y, pts) for obj in mapped_fuel_objects):
            continue
        center_points = pts[:-1] if len(pts) > 1 and pts[0] == pts[-1] else pts
        center_x = sum(point[0] for point in center_points) / len(center_points)
        center_y = sum(point[1] for point in center_points) / len(center_points)
        longest_start, longest_end = max(
            zip(pts, pts[1:] + pts[:1]),
            key=lambda edge: (edge[1][0] - edge[0][0]) ** 2 + (edge[1][1] - edge[0][1]) ** 2,
        )
        angle = math.atan2(longest_end[1] - longest_start[1], longest_end[0] - longest_start[0])
        station = SceneryObject(
            x=center_x,
            y=center_y,
            kind="fuel",
            name=tags.get("name") or tags.get("brand") or tags.get("operator"),
            id=way_id,
            direction_angle=angle,
            is_area=True,
        )
        scenery_objects.append(station)
        mapped_fuel_objects.append(station)

    def add_bus_stop(tags, x, y, osm_id):
        # One stop mapped twice (a bus_stop node and its platform): keep the first.
        if any((x - b.x) ** 2 + (y - b.y) ** 2 < 25.0 ** 2 for b in bus_stops):
            return
        yes = lambda key: str(tags.get(key, "")).lower() in {"yes", "true", "1"}
        bus_stops.append(BusStop(x=x, y=y, name=tags.get("name"), id=osm_id, shelter=yes("shelter"), bench=yes("bench")))

    for tags, nid in bus_stops_raw:
        pt = nodes_m.get(nid)
        if pt:
            add_bus_stop(tags, pt[0], pt[1], nid)
    for tags, node_ids, way_id in bus_platforms_raw:
        pts, _ = process_node_ids(node_ids)
        if pts:
            add_bus_stop(tags, sum(p[0] for p in pts) / len(pts), sum(p[1] for p in pts) / len(pts), way_id)
    _attach_bus_routes(bus_stops, bus_route_members, nodes_m)

    # 7. Traffic signals from OSM nodes.
    #
    # OSM traffic-signal nodes are evidence that an intersection is
    # signal-controlled, not a complete physical description of it - one
    # extract may have a single node for a whole 4-way junction, another
    # may tag only one of its roads. build_traffic_light_system treats
    # these node positions purely as that evidence and derives the actual
    # approaches, signals, and phases from the surrounding road geometry
    # (see osm/traffic_signals.py).
    if traffic_signals_raw:
        signal_points = []
        for tags, nid in traffic_signals_raw:
            point = nodes_m.get(nid)
            if point is None:
                continue
            try:
                signal_layer = int(tags.get("layer", 0))
            except (TypeError, ValueError):
                signal_layer = 0
            signal_points.append((point[0], point[1], signal_layer))
        traffic_lights, logical_intersections = build_traffic_light_system(signal_points, ways)
    else:
        logical_intersections = []

    # 9. Pedestrian Crossings (suojatiet), speed bumps, stop signs and
    # yield signs from OSM nodes - all four are "snap this node onto the
    # nearest road, get its direction and width" problems, so they share
    # one roads_grid/_snap_to_nearest_road. Stop/yield signs are physical
    # roadside objects, not road-surface markings, so the renderer offsets
    # them out to the road's edge using direction_angle/road_half_width_m -
    # unlike a Crossing/SpeedBump, which is drawn right on the snapped point.
    if crossings_raw or speed_bumps_raw or stop_signs_raw or yield_signs_raw:
        r_grid_size = 50.0
        roads_grid = _build_roads_grid(ways, r_grid_size)

        seen_crossing_locs: Set[Tuple[int, int]] = set()

        for tags, nid in crossings_raw:
            pt = nodes_m.get(nid)
            if not pt:
                continue

            # Deduplicate closely co-located crossing nodes within 2 meters
            loc_key = (int(round(pt[0] / 2.0)), int(round(pt[1] / 2.0)))
            if loc_key in seen_crossing_locs:
                continue
            seen_crossing_locs.add(loc_key)

            layer_tag = tags.get("layer", "")
            layer_val = 0
            if layer_tag:
                try:
                    layer_val = int(layer_tag)
                except ValueError:
                    pass

            crossing_type = tags.get("crossing") or tags.get("crossing_ref") or "zebra"
            # The OSM crossing node itself is often digitized a little off the
            # road centerline - snap to the nearest point on the matched road
            # so the rendered zebra stripes sit flush on the road surface
            # instead of floating beside it.
            snap_x, snap_y, road_angle, road_half_w, found_orientation = _snap_to_nearest_road(
                pt, layer_val, roads_grid, r_grid_size
            )

            crossings.append(
                Crossing(
                    x=snap_x,
                    y=snap_y,
                    layer=layer_val,
                    id=nid,
                    crossing_type=crossing_type,
                    direction_angle=road_angle if found_orientation else None,
                    width_m=max(3.0, road_half_w * 1.8),
                    length_m=2.4,
                )
            )

        # A compact real junction can map several crossing nodes (one per
        # leg) within a few meters of each other; each sized to its own
        # road's width otherwise bleeds into the open junction and into
        # its neighbors (see CROSSING_OVERLAP_SEARCH_RADIUS_M). Clip every
        # crossing's width to the distance to its nearest neighbor so its
        # stripes never extend past the midpoint between the two.
        for crossing in crossings:
            nearest_dist = CROSSING_OVERLAP_SEARCH_RADIUS_M
            for other in crossings:
                if other is crossing or other.layer != crossing.layer:
                    continue
                dist = math.hypot(other.x - crossing.x, other.y - crossing.y)
                if dist < nearest_dist:
                    nearest_dist = dist
            crossing.width_m = min(crossing.width_m, nearest_dist)

        # 9b. Speed bumps/tables/cushions - real physical raised road
        # features (as opposed to traffic_calming=no/island, which aren't).
        # A "table" is very often also a raised pedestrian crossing (see
        # osm/build.py's tag mapping), so it can legitimately land right on
        # top of a Crossing above - that's correct, not a duplicate.
        seen_bump_locs: Set[Tuple[int, int]] = set()
        for tags, nid in speed_bumps_raw:
            pt = nodes_m.get(nid)
            if not pt:
                continue
            loc_key = (int(round(pt[0] / 2.0)), int(round(pt[1] / 2.0)))
            if loc_key in seen_bump_locs:
                continue
            seen_bump_locs.add(loc_key)

            layer_tag = tags.get("layer", "")
            layer_val = 0
            if layer_tag:
                try:
                    layer_val = int(layer_tag)
                except ValueError:
                    pass

            snap_x, snap_y, road_angle, road_half_w, found_orientation = _snap_to_nearest_road(
                pt, layer_val, roads_grid, r_grid_size
            )
            speed_bumps.append(
                SpeedBump(
                    x=snap_x,
                    y=snap_y,
                    layer=layer_val,
                    id=nid,
                    kind=tags["traffic_calming"],
                    direction_angle=road_angle if found_orientation else None,
                    width_m=max(3.0, road_half_w * 1.8),
                )
            )

        # Unlike a Crossing/SpeedBump (a road-surface marking, correctly
        # drawn right on the snapped centerline point), a stop/yield sign
        # is a physical post beside the road - placed at whichever side of
        # the centerline the raw OSM node itself already leans towards
        # (mappers commonly nudge these nodes slightly off-center towards
        # the sign's real post), pushed out to just past the road edge.
        def _snap_road_sign(tags: Dict[str, str], nid: int):
            pt = nodes_m.get(nid)
            if not pt:
                return None
            try:
                layer_val = int(tags.get("layer", 0))
            except (TypeError, ValueError):
                layer_val = 0
            snap_x, snap_y, road_angle, road_half_w, found_orientation = _snap_to_nearest_road(
                pt, layer_val, roads_grid, r_grid_size, directed=True
            )
            if not found_orientation:
                return pt[0], pt[1], layer_val, None, road_half_w
            normal_x, normal_y = -math.sin(road_angle), math.cos(road_angle)
            side = 1.0 if (pt[0] - snap_x) * normal_x + (pt[1] - snap_y) * normal_y >= 0.0 else -1.0
            osm_direction = tags.get("direction")
            if osm_direction == "backward" or (osm_direction != "forward" and side > 0.0):
                road_angle = (road_angle + math.pi) % (2.0 * math.pi)
            clearance = road_half_w + 1.0
            post_x = snap_x + normal_x * side * clearance
            post_y = snap_y + normal_y * side * clearance
            return post_x, post_y, layer_val, road_angle, road_half_w

        for tags, nid in stop_signs_raw:
            snapped = _snap_road_sign(tags, nid)
            if snapped is None:
                continue
            post_x, post_y, layer_val, road_angle, road_half_w = snapped
            stop_signs.append(StopSign(
                x=post_x, y=post_y, layer=layer_val, id=nid,
                direction_angle=road_angle, road_half_width_m=road_half_w,
            ))

        for tags, nid in yield_signs_raw:
            snapped = _snap_road_sign(tags, nid)
            if snapped is None:
                continue
            post_x, post_y, layer_val, road_angle, road_half_w = snapped
            yield_signs.append(YieldSign(
                x=post_x, y=post_y, layer=layer_val, id=nid,
                direction_angle=road_angle, road_half_width_m=road_half_w,
            ))

    plant_trees(sceneries, ways, real_trees=real_trees_m, real_tree_tags=real_tree_tags,
                progress_callback=progress_callback, progress_start=0.99, progress_end=0.995)

    t_total = time.time() - t_start
    logger.info(
        "Map generation complete in %.3fs: %d roads, %d waters, %d buildings, %d scenery polygons, %d places, %d traffic signals, %d crossings",
        t_total,
        len(ways),
        len(waters),
        len(buildings),
        len(sceneries),
        len(places),
        len(traffic_lights),
        len(crossings),
    )
    associate_places_with_buildings(buildings, places)

    if progress_callback:
        progress_callback(
            1.0,
            f"Ready ({len(ways)} roads, {len(places)} districts, {len(buildings)} buildings, {len(waters)} waters, {len(crossings)} crossings)",
        )

    # Fallback if no roads were loaded
    if minx == float("inf") or miny == float("inf"):
        all_pts = []
        for w in waters:
            all_pts.extend(w.points_m)
        for s in sceneries:
            all_pts.extend(s.points_m)
        for b in buildings:
            all_pts.extend(b.points_m)
        if all_pts:
            xs = [p[0] for p in all_pts]
            ys = [p[1] for p in all_pts]
            minx, miny, maxx, maxy = min(xs), min(ys), max(xs), max(ys)
        else:
            minx = miny = 0.0
            maxx = maxy = 1000.0

    parking_garages = []
    for tags, osm_type, osm_id, geometry in garage_raw:
        if osm_type == "node":
            point = nodes_m.get(osm_id)
            points = [point] if point is not None else None
        elif osm_type == "way":
            points = process_node_ids(geometry)[0]
            if points and len(points) < 3:
                points = None  # a garage way must be an area
        else:
            outer_way_ids = [
                m["ref"] for m in geometry
                if m.get("type") == "way" and m.get("role") in ("outer", "")
            ]
            rings = [
                pts for pts, is_closed in _stitch_member_ways_into_rings(
                    outer_way_ids, ways_by_id, lambda nids: process_node_ids(nids)[0],
                ) if is_closed and len(pts) >= 3
            ]
            # ponytail: one garage per relation, its largest outer ring;
            # split per ring if multi-part garages show up in real data.
            points = max(rings, key=lambda pts: abs(sum(
                ax * by - bx * ay for (ax, ay), (bx, by) in zip(pts, pts[1:] + pts[:1])
            )), default=None)
        garage = make_parking_garage(tags, osm_type, osm_id, points) if points else None
        if garage is not None:
            parking_garages.append(garage)

    level_connectors = []
    for nid, tags in connector_nodes.items():
        point = nodes_m.get(nid)
        if point is None:
            continue
        sharing = connector_ways.get(nid, ())
        garage_ids = [way_id for way_id, way_tags in sharing if parking_facility_type(way_tags) in GARAGE_TYPES]
        level_connectors.append(LevelConnector(
            osm_type="node", osm_id=nid, connector_type="parking_entrance", x=point[0], y=point[1],
            map_level=parse_map_level(tags.get("level")), level=tags.get("level"), parking=tags.get("parking"),
            garage_osm_id=garage_ids[0] if garage_ids else None,
            road_osm_ids=tuple(way_id for way_id, way_tags in sharing if "highway" in way_tags),
        ))

    # Hole ways are lines of play, never scenery polygons or road-network edges.
    for tags, nid in miniature_golf_nodes:
        x, y = nodes_m[nid]
        if any(s.kind == "miniature_golf" and point_in_polygon(x, y, s.points_m) for s in sceneries):
            continue
        # shortcut: node-only facilities use a 14 x 12 m practice patch until an outline is mapped.
        sceneries.append(Scenery([(x-7, y-6), (x+7, y-6), (x+7, y+6), (x-7, y+6)],
                                 "miniature_golf", name=tags.get("name"), bbox=(x-7, y-6, x+7, y+6)))
        surface_miniature_courses.add(id(sceneries[-1]))
    courses = sorted((s for s in sceneries if s.kind == "golf_course" or id(s) in surface_miniature_courses),
                     key=lambda s: (s.bbox[2] - s.bbox[0]) * (s.bbox[3] - s.bbox[1]))
    for node_ids in golf_holes_raw:
        if any(nid not in nodes_m for nid in node_ids):
            continue  # streamed/incomplete holes must not become shortcuts
        points, _ = process_node_ids(node_ids)
        if len(points) < 2 or points[0] == points[-1]:
            continue
        for course in courses:
            if all(point_in_polygon(x, y, course.points_m) for x, y in (points[0], points[-1])):
                course.golf_holes.append(points)
                break

    # shortcut: unmapped hole layouts use generated tracks; replace them with mapped layouts when available.
    from shapely.geometry import LineString, Polygon
    from .miniature_golf import miniature_golf_holes
    for course in courses:
        if course.kind != "miniature_golf" or course.golf_holes:
            continue
        minx, miny, maxx, maxy = course.bbox
        obstacles = []
        for feature in itertools.chain(buildings, waters, ways):
            bbox = feature.bbox
            if bbox[0] > maxx or bbox[2] < minx or bbox[1] > maxy or bbox[3] < miny:
                continue
            if isinstance(feature, Way):
                obstacles.append(LineString(feature.points_m).buffer(feature.half_width_m + 0.5))
            elif len(feature.points_m) >= 3:
                obstacles.append(Polygon(feature.points_m).buffer(0.5))
        course.golf_holes = miniature_golf_holes(course.points_m, obstacles)

    from .campsites import populate_camp_pitches
    scenery_objects.extend(populate_camp_pitches(elements, nodes_m, buildings, waters, ways, railings))

    from ..activities.plugins.tennis import court_frame, prepare_court
    for court in sceneries:
        if id(court) in surface_tennis:
            prepare_court(court)
        if id(court) in surface_volleyball:
            court.volleyball_frame = court_frame(court.points_m)

    from .theme_parks import prepare_theme_parks
    prepare_theme_parks(sceneries, elements, nodes_m, buildings, waters, ways)

    from .beaches import prepare_beach
    for beach in sceneries:
        if id(beach) in surface_beaches:
            prepare_beach(beach, waters, buildings, ways)

    curbs = open_kerbs_at_road_crossings(curbs, ways)
    return MapData(
        ways, waters, buildings, sceneries, places, (minx, miny, maxx, maxy),
        traffic_lights, crossings, taxi_stops, bus_stops, parking_spaces, logical_intersections, stop_signs, yield_signs,
        curbs=curbs, scenery_objects=scenery_objects, speed_bumps=speed_bumps,
        railways=railways, railings=railings, parking_garages=parking_garages,
        level_ways=level_ways, level_connectors=level_connectors, piers=piers,
    )
