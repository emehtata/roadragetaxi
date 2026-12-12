from collections import defaultdict
import logging
import math
from dataclasses import dataclass, field
from typing import Any, Dict, List, Optional, Tuple


from ..geo import point_in_polygon

logger = logging.getLogger(__name__)


@dataclass
class Way:
    points_m: List[Tuple[float, float]]
    highway: str
    half_width_m: float
    name: Optional[str] = None
    surface: Optional[str] = None
    lit: Optional[str] = None
    is_ice_road: bool = False
    is_drivable: bool = True
    is_busway: bool = False
    oneway: int = 0  # 0: two-way, 1: forward direction, -1: backward direction
    lanes: int = 1  # number of lanes
    layer: int = 0  # OSM vertical layer / level (-5 to 5)
    is_bridge: bool = False
    is_tunnel: bool = False
    speed_limit_kmh: int = 50  # Finnish speed limit in km/h
    bbox: Tuple[float, float, float, float] = (0.0, 0.0, 0.0, 0.0)
    osm_id: Optional[int] = None
    lanes_forward: Optional[int] = None
    lanes_backward: Optional[int] = None
    turn_lanes: Optional[str] = None
    is_roundabout: bool = False
    priority_road: bool = False
    service: Optional[str] = None
    # Explicit OSM level metadata (garage-02.md), never derived from layer=*
    # or geometry: map_level is level=* when it is one clean integer (see
    # parse_map_level), else None = surface world; level is the raw tag.
    map_level: Optional[int] = None
    level: Optional[str] = None
    indoor: Optional[str] = None  # raw indoor=* value, None when untagged
    bus_routes: List[str] = field(default_factory=list)  # route=bus relations running on it (bus_lines.Line keys)
    # Cycling (cycling.py): raw bicycle=* access, the road's own cycle lane or
    # track (cycleway[:right|:left|:both]=lane/track/shared_lane), oneway:bicycle
    # (None: cyclists follow `oneway`; 0: two-way for bicycles) and motorroad=yes
    # (moottoriliikennetie: no cycling).
    bicycle: Optional[str] = None
    cycleway: Optional[str] = None
    oneway_bicycle: Optional[int] = None
    motorroad: bool = False
    ref: Optional[str] = None  # OSM ref=*: the road number(s), e.g. "4" or "E8;21" (Digitraffic matching)
    maxheight_m: Optional[float] = None  # OSM maxheight=* in metres (plain numbers, optional " m"), None: untagged or not metric
    segment_lengths: List[float] = field(default_factory=list, init=False, repr=False)
    segment_headings: List[float] = field(default_factory=list, init=False, repr=False)
    total_length_m: float = field(default=0.0, init=False, repr=False)

    def __post_init__(self) -> None:
        for start, end in zip(self.points_m, self.points_m[1:]):
            dx = end[0] - start[0]
            dy = end[1] - start[1]
            length = math.hypot(dx, dy)
            self.segment_lengths.append(length)
            self.segment_headings.append(math.atan2(dy, dx) if length > 0.0 else 0.0)
            self.total_length_m += length


@dataclass
class Water:
    points_m: List[Tuple[float, float]]
    kind: str
    is_polygon: bool
    name: Optional[str] = None
    bbox: Tuple[float, float, float, float] = (0.0, 0.0, 0.0, 0.0)
    layer: int = 0


@dataclass
class Curb:
    """A raised kerbstone line (OSM barrier=kerb). Driving over one bumps the car."""
    points_m: List[Tuple[float, float]]
    bbox: Tuple[float, float, float, float] = (0.0, 0.0, 0.0, 0.0)


@dataclass
class Railway:
    """A rail line (OSM railway=rail/light_rail/tram/narrow_gauge/funicular). Visual only.
    Kind "ferry": a car ferry route (OSM route=ferry, ferries.py), no track."""
    points_m: List[Tuple[float, float]]
    kind: str = "rail"
    bbox: Tuple[float, float, float, float] = (0.0, 0.0, 0.0, 0.0)
    is_bridge: bool = False
    layer: int = 0
    half_width_m: float = 1.7
    # OSM railway:track_ref without leading zeros ("011" -> "11"): the
    # station track number, which timetable platform codes refer to.
    track_ref: str = ""
    # A tram line's stops on it (OSM railway=tram_stop, or a tram
    # public_transport=stop_position, nodes of this way): (x, y, name).
    stops: List[Tuple[float, float, str]] = field(default_factory=list)
    # The tram lines (OSM route=tram relations' ref, e.g. "7") running over it.
    lines: List[str] = field(default_factory=list)


@dataclass
class Railing:
    """A linear barrier, open at mapped gates. Hedges and wooden fences break
    locally when hit; other barriers stop the taxi (TaxiManager.check_barrier_collision)."""
    points_m: List[Tuple[float, float]]
    bbox: Tuple[float, float, float, float] = (0.0, 0.0, 0.0, 0.0)
    kind: str = "fence"
    layer: int = 0  # OSM layer: a bridge's railing does not wall off the road beneath


@dataclass
class Building:
    points_m: List[Tuple[float, float]]
    name: Optional[str] = None
    housenumber: Optional[str] = None
    street: Optional[str] = None
    height_m: float = 8.0
    levels: Optional[int] = None
    bbox: Tuple[float, float, float, float] = (0.0, 0.0, 0.0, 0.0)
    venue_type: Optional[str] = None
    # windows.md: the raw building=* tag value (e.g. "house", "apartments",
    # "office", "detached", "commercial", ...) - already present in every
    # building way/relation's own OSM tags, just never propagated before.
    # Used to tell a detached house apart from an apartment/office block
    # for window density/size (building_style.py).
    building_type: Optional[str] = None
    roof_shape: Optional[str] = None
    height_is_explicit: bool = False
    center_m: Tuple[float, float] = (0.0, 0.0)
    texture_seed: float = 0.0
    entrances: List[Tuple[float, float]] = field(default_factory=list)
    # Explicit OSM level metadata (garage-02.md), never derived from layer=*
    # or geometry: map_level is level=* when it is one clean integer (see
    # parse_map_level), else None = surface world; level is the raw tag.
    map_level: Optional[int] = None
    level: Optional[str] = None
    indoor: Optional[str] = None  # raw indoor=* value, None when untagged
    associated_places: List["Place"] = field(default_factory=list, repr=False)
    opening_hours: Optional[str] = None
    shop_type: Optional[str] = None


@dataclass
class ParkingGarage:
    """An underground or multi-storey parking facility from OSM (garage-00.md).
    Data only for now: nothing draws, drives into or routes through it.

    levels are logical map levels (-2, -1 below ground, 0, 1, ... above),
    so later phases can tell a surface road from garage level -1 at the
    same x/y; levels_source names the tag they came from ("" = unknown).
    The raw *_levels counts are kept as tagged, never merged into one."""

    osm_type: str  # "node" | "way" | "relation"
    osm_id: int
    garage_type: str  # PARKING_UNDERGROUND | PARKING_MULTI_STOREY (osm/parking.py)
    points_m: List[Tuple[float, float]]  # outer ring; a single point for a node
    bbox: Tuple[float, float, float, float]
    center_m: Tuple[float, float]
    levels: Tuple[int, ...] = ()
    levels_source: str = ""
    parking_levels: Optional[int] = None
    building_levels: Optional[int] = None
    underground_levels: Optional[int] = None
    capacity: Optional[int] = None
    name: Optional[str] = None
    operator: Optional[str] = None
    access: Optional[str] = None
    fee: Optional[str] = None
    maxheight: Optional[str] = None  # raw OSM strings: "2.1", "6'6\"", "default"
    maxweight: Optional[str] = None
    opening_hours: Optional[str] = None
    covered: Optional[str] = None


@dataclass
class Pier:
    """man_made=pier: its deck outline (a line way widened to its width), drawn as a wood deck on posts; render only."""
    points_m: list
    id: Optional[int] = None


@dataclass
class LevelConnector:
    """A possible connection between map levels, recorded exactly as OSM
    states it (garage-07.md) - data only: never drawn, driven, routed or
    collided with. In Oulu's data the only such objects are
    amenity=parking_entrance nodes.

    No from/to levels: an entrance's level=* says where the entrance is,
    not what it connects to, so the other side stays unknown. map_level is
    that level=* when it is one clean integer (parse_map_level), else None
    = unknown (never assumed to be the surface); level keeps the raw tag.
    garage_osm_id / road_osm_ids come only from OSM topology - ways that
    share the entrance node - never from distance or containment."""

    osm_type: str  # "node"
    osm_id: int
    connector_type: str  # "parking_entrance"
    x: float
    y: float
    map_level: Optional[int] = None
    level: Optional[str] = None
    parking: Optional[str] = None  # raw parking=* ("underground", "multi-storey", ...)
    garage_osm_id: Optional[int] = None  # a garage way with this node on its outline
    road_osm_ids: Tuple[int, ...] = ()  # highway ways through this node, in OSM order


@dataclass
class ParkingSpace:
    points_m: List[Tuple[float, float]]
    bbox: Tuple[float, float, float, float]
    orientation: object = None
    osm_id: Optional[int] = None
    occupied: bool = False
    reserved: bool = False
    vehicle_id: Optional[int] = None
    reserved_by_pedestrian_id: Optional[int] = None
    source_building_key: object = None
    access_path: List[Tuple[float, float]] = field(default_factory=list)

    def __post_init__(self) -> None:
        orientation = self.orientation
        if isinstance(orientation, str):
            orientation = orientation.strip().casefold()
            self.orientation = orientation
        if len(self.points_m) < 2:
            return
        longest_edge = max(
            zip(self.points_m, self.points_m[1:] + self.points_m[:1]),
            key=lambda edge: (edge[1][0] - edge[0][0]) ** 2 + (edge[1][1] - edge[0][1]) ** 2,
        )
        axis = math.atan2(
            longest_edge[1][1] - longest_edge[0][1],
            longest_edge[1][0] - longest_edge[0][0],
        )
        if isinstance(orientation, str):
            self.orientation = {
                "parallel": axis,
                "perpendicular": axis + math.pi / 2.0,
                "diagonal": axis + math.pi / 4.0,
                "across": axis + math.pi / 2.0,
                "multi": axis,
            }.get(orientation, axis)
        elif orientation == 0.0:
            self.orientation = axis


@dataclass
class Scenery:
    points_m: List[Tuple[float, float]]
    kind: str
    name: Optional[str] = None
    bbox: Tuple[float, float, float, float] = (0.0, 0.0, 0.0, 0.0)
    # OSM ground material for parking, fuel forecourts and pedestrian areas.
    # Their imported defaults are asphalt or paving_stones; other kinds
    # keep their kind-based ground colour (forest, grass, ...).
    surface: Optional[str] = None
    # True when this vegetation polygon is bounded by barrier=kerb and must
    # remain visible above overlapping road asphalt.
    kerbed: bool = False
    sport: Optional[str] = None  # OSM sport=* of a pitch ("soccer", "tennis", "soccer;pesäpallo"...)
    trees: List[Tuple[float, float]] = field(default_factory=list)
    tree_variations: List[float] = field(default_factory=list)
    # Rendered species, one per entry in `trees` - "spruce"/"pine"/"birch"
    # (see osm/trees.py:classify_tree_kind). Always resolved to a concrete
    # kind at planting time, real OSM genus/species/leaf_type tags if
    # given, otherwise a deterministic per-position mix - never left
    # ambiguous for the renderer to guess at. Empty for a Scenery cached
    # before this field existed.
    tree_kinds: List[str] = field(default_factory=list)
    # Set by remove_trees_under_roads() once it has swept this scenery's
    # trees against the road network, so a later re-sync (a new tile
    # merging in) doesn't re-scan every scenery ever loaded - just the
    # newly-added ones.
    trees_checked_against_roads: bool = field(default=False, repr=False)
    # Provenance for surveyed natural=tree nodes; client canopy trees never enter this list.
    trees_from_osm: bool = field(default=False, repr=False)
    golf_holes: List[List[Tuple[float, float]]] = field(default_factory=list)  # tee-to-pin lines, server only
    tennis_frame: List[float] = field(default_factory=list)  # validated outdoor court geometry
    volleyball_frame: List[float] = field(default_factory=list)  # validated outdoor sand court geometry
    attraction_path: List[Tuple[float, float]] = field(default_factory=list)  # ride loop, server authoritative
    beach_spots: List[Tuple[float, float]] = field(default_factory=list)
    swim_routes: List[List[Tuple[float, float]]] = field(default_factory=list)


def _building_height(tags: Dict[str, Any], points: List[Tuple[float, float]]) -> float:
    """Return explicit OSM height, then level-derived or footprint fallback."""
    raw_height = tags.get("height")
    if raw_height:
        try:
            height = float(str(raw_height).lower().replace("m", "").strip())
            if height > 0:
                return max(3.0, min(height, 120.0))
        except (TypeError, ValueError):
            pass

    raw_levels = tags.get("building:levels") or tags.get("levels")
    if raw_levels:
        try:
            levels = float(raw_levels)
            if levels > 0:
                return max(3.0, min(levels * 3.0, 120.0))
        except (TypeError, ValueError):
            pass

    xs = [point[0] for point in points]
    ys = [point[1] for point in points]
    footprint_scale = math.sqrt(max(0.0, (max(xs) - min(xs)) * (max(ys) - min(ys))))
    return min(24.0, 5.0 + footprint_scale * 0.18)


def _building_levels(tags: Dict[str, Any]) -> Optional[int]:
    raw_levels = tags.get("building:levels") or tags.get("levels")
    try:
        levels = int(float(raw_levels))
    except (TypeError, ValueError):
        return None
    return max(1, min(levels, 40)) if levels > 0 else None


@dataclass
class SignalGroup:
    """Logical signal controlling one or more physical traffic lights."""
    approach_id: str
    allowed_movements: frozenset[str] = frozenset({"straight", "right"})
    phase_id: int = 0
    cycle_time: float = 16.0
    offset: float = 0.0
    state: str = "red"
    green_duration: float = 5.5
    yellow_duration: float = 1.5
    all_red_duration: float = 0.0
    red_duration: float = 7.5
    red_yellow_duration: float = 1.5

    def get_state(self, current_time: float) -> str:
        """Return the current state using the standard four-phase cycle."""
        phase_cycle = (
            self.green_duration + self.yellow_duration + self.all_red_duration
            + self.red_duration + self.red_yellow_duration
        )
        t = (current_time + self.offset) % (phase_cycle if phase_cycle > 0.0 else self.cycle_time)
        if t < self.green_duration:
            self.state = "green"
        elif t < self.green_duration + self.yellow_duration:
            self.state = "yellow"
        elif t < self.green_duration + self.yellow_duration + self.all_red_duration:
            self.state = "all-red"
        elif t < self.green_duration + self.yellow_duration + self.all_red_duration + self.red_duration:
            self.state = "red"
        else:
            self.state = "red+yellow"
        return self.state


@dataclass
class IntersectionApproach:
    """Incoming road direction and generated stop line for one intersection."""
    approach_id: str
    road_segments: List[Way]
    direction_vector: Tuple[float, float]
    stop_line: Tuple[Tuple[float, float], Tuple[float, float]]
    allowed_movements: frozenset[str] = frozenset({"straight", "right"})
    signal_group: Optional[SignalGroup] = None


@dataclass
class LogicalIntersection:
    """Cached signal-controlled intersection assembled from OSM evidence."""
    intersection_id: str
    center: Tuple[float, float]
    radius_m: float
    layer: int = 0
    approaches: List[IntersectionApproach] = field(default_factory=list)
    traffic_lights: List["TrafficLight"] = field(default_factory=list)


@dataclass
class TrafficLight:
    x: float
    y: float
    cycle_time: float = 16.0  # seconds per full cycle
    offset: float = 0.0  # phase offset in seconds (e.g. 0.0 for NS/Main, 8.0 for EW/Cross)
    layer: int = 0
    id: Optional[int] = None
    direction_angle: Optional[float] = None  # Road alignment heading in radians
    render_offset_m: float = 0.0  # Rightward visual offset from the OSM lane/control point
    signal_group: Optional[SignalGroup] = None
    approach_id: Optional[str] = None
    allowed_movements: frozenset[str] = frozenset({"straight", "right"})
    renderable: bool = True

    def get_state(self, current_time: float) -> str:
        """Return a signal state following the Finnish sequence.

        In a 16s cycle:
        - 0.0s to 5.5s: Green (5.5s)
        - 5.5s to 7.0s: Yellow (1.5s transition before red)
        - 7.0s to 14.5s: Red (7.5s clearance / waiting)
        - 14.5s to 16.0s: Red+Yellow (1.5s preparation before green)
        Opposing phase has an 8.0s offset.
        """
        if self.signal_group is not None:
            return self.signal_group.get_state(current_time)
        return SignalGroup(
            approach_id=self.approach_id or str(self.id),
            cycle_time=self.cycle_time,
            offset=self.offset,
        ).get_state(current_time)


@dataclass
class StopSign:
    """OSM stop sign position, snapped onto its nearest road same as
    Crossing/SpeedBump - see RENDER-audit.md section 19's finding that
    this data was previously rendered nowhere."""

    x: float
    y: float
    layer: int = 0
    id: Optional[int] = None
    direction_angle: Optional[float] = None
    road_half_width_m: float = 3.5


@dataclass
class YieldSign:
    """OSM give-way sign position, snapped onto its nearest road same as
    Crossing/SpeedBump - see RENDER-audit.md section 19's finding that
    this data was previously rendered nowhere."""

    x: float
    y: float
    layer: int = 0
    id: Optional[int] = None
    direction_angle: Optional[float] = None
    road_half_width_m: float = 3.5


@dataclass
class Place:
    x: float
    y: float
    name: str
    kind: str
    opening_hours: Optional[str] = None
    shop_type: Optional[str] = None


def associate_places_with_buildings_steps(buildings: List[Building], places: List[Place]):
    """Generator form of associate_places_with_buildings (bin-loader-v5.md):
    yields after each unit of work so a caller can budget it across frames.
    Nothing on the buildings is touched until the final, cheap apply step,
    so an interrupted run never leaves buildings half-cleared."""
    cell_size = 128.0
    buildings = list(buildings)
    building_cells = defaultdict(list)
    for building in buildings:
        bbox = getattr(building, "bbox", (0.0, 0.0, 0.0, 0.0))
        if bbox != (0.0, 0.0, 0.0, 0.0):
            for cell_x in range(math.floor(bbox[0] / cell_size), math.floor(bbox[2] / cell_size) + 1):
                for cell_y in range(math.floor(bbox[1] / cell_size), math.floor(bbox[3] / cell_size) + 1):
                    building_cells[(cell_x, cell_y)].append(building)
        yield
    venue_places = [
        place for place in places
        if (place.name or place.opening_hours) and place.kind not in {
            "suburb", "neighbourhood", "quarter", "village", "town", "city",
        }
    ]
    matches = []
    for place in venue_places:
        candidates = building_cells.get(
            (math.floor(place.x / cell_size), math.floor(place.y / cell_size)),
            (),
        )
        for building in candidates:
            bbox = getattr(building, "bbox", (0.0, 0.0, 0.0, 0.0))
            if not (bbox[0] <= place.x <= bbox[2] and bbox[1] <= place.y <= bbox[3]):
                continue
            if point_in_polygon(place.x, place.y, building.points_m):
                matches.append((building, place))
                break
        yield
    for building in buildings:
        building.associated_places.clear()
    for building, place in matches:
        building.associated_places.append(place)


def associate_places_with_buildings(buildings: List[Building], places: List[Place]) -> None:
    """Attach named venue places to buildings once, before rendering."""
    for _ in associate_places_with_buildings_steps(buildings, places):
        pass


@dataclass
class Crossing:
    """Pedestrian crossing (suojatie)."""
    x: float
    y: float
    layer: int = 0
    id: Optional[int] = None
    crossing_type: str = "zebra"  # zebra, marked, uncontrolled, traffic_signals
    direction_angle: Optional[float] = None  # Road axis alignment angle in radians
    width_m: float = 3.5  # Width across road (length of crossing)
    length_m: float = 2.4


@dataclass
class SpeedBump:
    """OSM traffic_calming=bump/table/cushion/hump (a real physical raised
    road feature, not just a "traffic_calming=no/island" tag with no
    physical bump). Same shape as Crossing - a bar across the road at a
    point along it - since it's the same "snap to nearest road, get
    direction+width" geometry problem; see osm/build.py."""
    x: float
    y: float
    layer: int = 0
    id: Optional[int] = None
    kind: str = "bump"  # bump, table, cushion, hump
    direction_angle: Optional[float] = None  # Road axis alignment angle in radians
    width_m: float = 3.5  # Across-road width


@dataclass
class TaxiStop:
    x: float
    y: float
    id: Optional[int] = None


@dataclass
class BusStop:
    x: float
    y: float
    name: Optional[str] = None
    id: Optional[int] = None
    layer: int = 0
    shelter: bool = False
    bench: bool = False
    routes: list = field(default_factory=list)  # [route key, stop index, line ref] per bus route calling here (bus_lines.py)


@dataclass
class SceneryObject:
    """A small decorative point object from OSM (bench, waste basket,
    bicycle parking, statue/memorial, ...), differentiated by `kind`.

    One shared class rather than one per kind: none of these need their
    own behavior (unlike e.g. TrafficLight's signal timing) - they're all
    just a position, a kind to pick a small icon by, and an id for
    dedup/caching. See osm/build.py for the OSM tags -> kind mapping and
    godot/chunk_detail.gd for how each kind is drawn.

    direction_angle is set only for kinds placed beside a path/way (bench,
    waste_basket, bicycle_parking, picnic_table) or on it (gate) - the position is snapped just past that way's edge, on
    whichever side the raw OSM node already leaned towards, and the angle
    is that way's heading (used to rotate an elongated icon like a bench
    so it sits parallel to the path, not always axis-aligned).
    """

    x: float
    y: float
    kind: str
    name: Optional[str] = None
    id: Optional[int] = None
    direction_angle: Optional[float] = None
    is_area: bool = False
    opening_hours: Optional[str] = None  # OSM opening_hours (nightclubs: nightlife.py)
    capacity: Optional[int] = None  # OSM capacity: vehicles at once (charging stations; EVs to come)
    level: Optional[int] = None  # OSM level: a charging station in a garage (-1) or on a roof deck (5), not on the street
    backrest: Optional[bool] = None  # bench only: OSM backrest=no -> False, yes -> True, absent/unknown -> None
    height_m: Optional[float] = None  # chimney / mast / tower / water_tower: its height (osm-render-gaps.md)
    points_m: Optional[list] = None  # power_line: its poles' positions in order (drawing only)


class MapData(tuple):
    """Container tuple for build_ways results returning 6 elements for backward compatibility while providing traffic_lights and crossings via attributes and slicing."""

    def __new__(cls, ways, waters, buildings, sceneries, places, bounds, traffic_lights=None, crossings=None, taxi_stops=None, bus_stops=None, parking_spaces=None, logical_intersections=None, stop_signs=None, yield_signs=None, curbs=None, scenery_objects=None, speed_bumps=None, railways=None, railings=None, parking_garages=None, level_ways=None, level_connectors=None, piers=None):
        return super().__new__(cls, (ways, waters, buildings, sceneries, places, bounds))

    def __init__(self, ways, waters, buildings, sceneries, places, bounds, traffic_lights=None, crossings=None, taxi_stops=None, bus_stops=None, parking_spaces=None, logical_intersections=None, stop_signs=None, yield_signs=None, curbs=None, scenery_objects=None, speed_bumps=None, railways=None, railings=None, parking_garages=None, level_ways=None, level_connectors=None, piers=None):
        self.ways = ways
        self.waters = waters
        self.buildings = buildings
        self.sceneries = sceneries
        self.places = places
        self.bounds = bounds
        self.traffic_lights = traffic_lights if traffic_lights is not None else []
        self.crossings = crossings if crossings is not None else []
        self.taxi_stops = taxi_stops if taxi_stops is not None else []
        self.bus_stops = bus_stops if bus_stops is not None else []
        self.parking_spaces = parking_spaces if parking_spaces is not None else []
        self.logical_intersections = logical_intersections if logical_intersections is not None else []
        self.stop_signs = stop_signs if stop_signs is not None else []
        self.yield_signs = yield_signs if yield_signs is not None else []
        self.scenery_objects = scenery_objects if scenery_objects is not None else []
        self.curbs = curbs if curbs is not None else []
        self.speed_bumps = speed_bumps if speed_bumps is not None else []
        self.railways = railways if railways is not None else []
        self.railings = railings if railings is not None else []
        self.parking_garages = parking_garages if parking_garages is not None else []
        # Roads with an explicit level=* that the surface road network
        # filters out (underground service/track roads, garage-03.md).
        self.level_ways = level_ways if level_ways is not None else []
        self.level_connectors = level_connectors if level_connectors is not None else []
        self.piers = piers if piers is not None else []  # man_made=pier deck outlines (render only)

    def __reduce__(self):
        # A process build worker returns its world by pickle (world_cache):
        # tuple pickling alone would call __new__ with just the six fields.
        return MapData, (self.ways, self.waters, self.buildings, self.sceneries, self.places, self.bounds,
                         self.traffic_lights, self.crossings, self.taxi_stops, self.bus_stops, self.parking_spaces,
                         self.logical_intersections, self.stop_signs, self.yield_signs, self.curbs,
                         self.scenery_objects, self.speed_bumps, self.railways, self.railings,
                         self.parking_garages, self.level_ways, self.level_connectors, self.piers)

    @property
    def traffic_signals(self):
        return self.traffic_lights
