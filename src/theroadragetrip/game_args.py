import argparse
import atexit
import logging
import logging.handlers
import queue
import os
import sys
from typing import Optional


from .config import get_vehicle_distribution
from . import motorcycle_season
from .osm import (
    BBOX_PRESETS,
)


logger = logging.getLogger(__name__)


def parse_args(config=None, city_names=None, parser: Optional[argparse.ArgumentParser] = None) -> argparse.Namespace:
    """Builds (or extends, if `parser` is given) the shared argparse
    surface for world-selection flags. `server/cli.py` passes its own
    parser in, with --host/--port/--tick-rate already added, so both
    processes accept identical world arguments from one definition."""
    p = parser if parser is not None else argparse.ArgumentParser(description="The Road Rage Trip (OSM PoC)")
    game = config["game"] if config else {}
    map_config = config["map"] if config else {}
    traffic_config = config["traffic"] if config else {}
    experimental_config = config["experimental"] if config else {}
    p.add_argument("--place-name", type=str, default=None, help="start sign name for a custom --bbox start")
    p.add_argument("--bbox", type=str, default=game.get("bbox") or None, help="south,west,north,east (lat/lon)")
    p.add_argument(
        "--preset",
        type=str,
        choices=city_names or list(BBOX_PRESETS.keys()),
        default=game.get("preset") or None,
        help="Named bounding box preset (e.g., oulu, helsinki, tampere, espoo)",
    )
    p.add_argument("--no-menu", action="store_true", default=game.getboolean("no_menu", fallback=False), help="Skip interactive city menu")
    p.add_argument("--force-refresh", action="store_true", default=game.getboolean("force_refresh", fallback=False), help="Force refresh from Overpass (ignore cache)")
    p.add_argument("--use-sample", action="store_true", default=game.getboolean("use_sample", fallback=False), help="Use bundled sample OSM data and skip Overpass")
    p.add_argument("--px-per-m", type=float, default=game.getfloat("px_per_m", fallback=9.0), help="Initial pixels per meter (zoom)")
    p.add_argument("--log-level", type=str, default=game.get("log_level", "INFO"), help="Logging level (DEBUG/INFO/WARNING)")
    p.add_argument("--no-cache", action="store_true", default=game.getboolean("no_cache", fallback=False), help="Disable cache usage (treated like force-refresh)")
    p.add_argument(
        "--osm-source",
        choices=["overpass", "pbf"],
        default=map_config.get("osm_source", "overpass"),
        help="Where to fetch OSM data from: live Overpass API, or a local .osm.pbf extract via osmium-tool (no downloads)",
    )
    p.add_argument(
        "--osm-pbf-path",
        type=str,
        default=map_config.get("osm_pbf_path", "") or None,
        help="Path to a local .osm.pbf file for --osm-source=pbf (default: assets/osm/finland-latest.osm.pbf)",
    )

    p.add_argument(
        "--train-timetable",
        action=argparse.BooleanOptionalAction,
        default=config.getboolean("game", "train_timetable", fallback=True) if config else True,
        help="Trains run on the real Digitraffic timetable; off: at a fixed interval (default: config game.train_timetable)",
    )

    p.add_argument(
        "--road-digitraffic",
        action=argparse.BooleanOptionalAction,
        default=config.getboolean("game", "road_digitraffic", fallback=False) if config else False,
        help="Live roadworks and nearby electronic signs from Fintraffic's Digitraffic Road API (default: config game.road_digitraffic)",
    )

    p.add_argument(
        "--terrain-dem80",
        action=argparse.BooleanOptionalAction,
        default=config.getboolean("game", "terrain_dem80", fallback=True) if config else True,
        help="Experimental 80 m Copernicus terrain from <cache>/dem80/ (render only; default: config game.terrain_dem80)",
    )

    p.add_argument(
        "--live-clock",
        action=argparse.BooleanOptionalAction,
        default=config.getboolean("game", "live_clock", fallback=False) if config else False,
        help="Game time follows the computer's clock in real time: starts now, never runs 60x (default: config game.live_clock)",
    )

    p.add_argument("--intercity-fares",action=argparse.BooleanOptionalAction,
                   default=config.getboolean("game", "intercity_fares", fallback=False) if config else False,
                   help="Enable intercity fares after preparing the navigation database from a local Finland PBF")

    # Auto-fetching nearby map tiles when the car approaches the bbox edge
    p.add_argument("--no-auto-fetch", dest="auto_fetch", action="store_false", default=map_config.getboolean("auto_fetch", fallback=True), help="Disable on-demand map expansion")
    p.add_argument(
        "--fetch-margin",
        type=float,
        default=map_config.getfloat("fetch_margin", fallback=350.0),
        help="Distance in meters from bbox edge that triggers auto-fetch",
    )
    p.add_argument(
        "--build-in-process",
        action="store_true",
        default=map_config.getboolean("build_in_process", fallback=True),
        help="Build auto-fetched map data outside the gameplay process",
    )
    # Bisect switches (stutter hunting): each turns one feature fully off; default off = feature on.
    for name, what in (
        ("trains", "timetable trains, their passengers and bookings"), ("trams", "trams"), ("ferries", "car ferries"),
        ("arena-crowds", "arena match crowds"), ("shopper-crowds", "shoppers around grocery stores"),
        ("pedestrians", "pedestrian spawning and updates"), ("npc-vehicles", "NPC vehicle spawning and updates"),
        ("protests", "protest groups"),
    ):
        p.add_argument(f"--bisect-{name}", action="store_true", help=f"Bisect switch: turn off {what}")
    p.add_argument("--pedestrian-count", type=int, default=traffic_config.getint("pedestrian_count", fallback=60), help="Target number of pedestrians")
    p.add_argument(
        "--npc-vehicle-count", type=int,
        # Not traffic_config.getint(..., fallback=40): an existing
        # config.ini saved before this option existed may have persisted
        # the old placeholder empty string, which getint's fallback does
        # not cover (fallback only applies to a missing *key*, not an
        # empty *value*).
        default=int(traffic_config.get("traffic_count") or 0) or None,
        help="Target NPC vehicle population (vehicle-population; default: scaled from the city's population)",
    )
    p.add_argument(
        "--npc-vehicle-min", type=int,
        default=int(traffic_config.get("traffic_count_min") or 0) or None,
        help="Minimum NPC vehicle population (default: derived from --npc-vehicle-count)",
    )
    p.add_argument(
        "--npc-vehicle-max", type=int,
        default=int(traffic_config.get("traffic_count_max") or 0) or None,
        help="Maximum NPC vehicle population (default: derived from --npc-vehicle-count)",
    )
    p.add_argument(
        "--enable-two-wheelers", action="store_true",
        default=experimental_config.getboolean("enable_two_wheelers", fallback=False),
        help="Include experimental vehicle types in the NPC vehicle population (motorcycles are regular traffic now, in season)",
    )
    # No CLI flag - [traffic] vehicle_distribution is a config-file-only
    # knob (a comma-separated "id:weight" list has no clean single-flag
    # CLI shape); attached here so the server's NPCVehicleManager
    # construction doesn't need config threaded through separately.
    p.set_defaults(vehicle_distribution=get_vehicle_distribution(config) if config else None,
                   motorcycle_season=motorcycle_season.from_config(config))  # [motorcycles]: config file only

    return p.parse_args()


def configure_logging(level: Optional[str] = None, file_logging: bool = False, log_file: Optional[str] = None) -> None:
    lvl = os.getenv("LOG_LEVEL", level or "INFO").upper()
    log_level = getattr(logging, lvl, logging.INFO)
    log_format = "%(asctime)s %(levelname)s %(name)s: %(message)s"
    handlers = [logging.StreamHandler()]
    handlers[0].setFormatter(logging.Formatter(log_format))
    if file_logging or log_file:
        try:
            file_handler = logging.FileHandler(log_file or "roadragetrip.log", encoding="utf-8")
        except OSError as exc:  # an unwritable log must not stop the game
            print(f"logging to console only: {exc}", file=sys.stderr)
        else:
            file_handler.setFormatter(logging.Formatter(log_format))
            handlers.append(file_handler)
    # The handlers write on their own thread: a slow disk flush stalled a tick 100 ms.
    log_queue = queue.SimpleQueue()
    listener = logging.handlers.QueueListener(log_queue, *handlers, respect_handler_level=True)
    listener.start()
    atexit.register(listener.stop)  # flushes what is queued, a crash's traceback too
    logging.basicConfig(level=log_level, handlers=[logging.handlers.QueueHandler(log_queue)], force=True)
