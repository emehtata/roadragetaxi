import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import visual_test  # noqa: E402


def test_stall_lines_parses_log(tmp_path):
    log = tmp_path / "godot.log"
    log.write_text("noise\nSTALL 200 ms a\nWAIT 40 ms b\nx STALL no\nSTALL 300 ms c\n")
    r = visual_test._stall_lines(log)
    assert (r["stall_count"], r["wait_count"]) == (2, 1)
    assert r["stall"] == ["STALL 200 ms a", "STALL 300 ms c"] and r["wait"] == ["WAIT 40 ms b"]


def test_stall_scenarios_defined():
    rows = {s["id"]: s for s in json.loads((ROOT / "tools/visual_scenarios.json").read_text())["scenarios"]}
    for name, start, sun in [("stall_drive_city_day", "2026-06-20T13:00", [40, 90]),
                             ("stall_drive_tile_cross", "2026-06-20T13:00", [40, 90]),
                             ("stall_drive_city_night", "2026-10-20T22:30", [-90, -12])]:
        s = rows[name]
        assert (s["drive_s"], s["lane_assist"], s["record_stalls"], s["seed"], s["weather"], s["camera"]) == (40, True, True, 1, "clear", "third")
        assert s["requires"] == {} and s["start_time"] == start and s["sun_altitude_deg"] == sun
    t = rows["stall_drive_tile_cross"]
    assert t["box_km"] == 1.0
