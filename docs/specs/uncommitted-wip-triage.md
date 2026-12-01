# Uncommitted work triage (release/v0.22.0beta at c760dfe8, 2026-11-22)

## Goal
Finish and commit the valid leftovers. Priority: HEAD is broken and pushed. `godot/visual_test.gd:1523` does not parse, and `main.gd` preloads it, so the client fails to load.
Broken in all 28 commits of that file from 24f28efb onward; local checks ran against the uncommitted fixed copy, which hid it. master is not affected.

## Classification (all 44 status paths at start; this spec is extra)
| Class | Paths | Evidence at HEAD |
|---|---|---|
| a (10) | `godot/visual_test.gd`, `godot/tests/run_tests.gd` | Hunk tables below. Checked in an exported copy with Godot 4.7.2 |
| a | `docs/collision-detection.md` | `docs/architecture/godot-client.md` links to it. A clean export fails `test_doc_links.py`; it passes with the file added. Animals (scenario 6) are out of scope by its spec |
| a | `godot/cozy_car.gdshader.uid`; `godot/tests/{hud_responsive_layout,snow_visibility_render,taxi_model_parts,train_coach_roof_vent,walk_camera_keys,wood_and_piers}.gd.uid` | All 7 targets are tracked, no duplicate uid, and 129 .gd.uid files are already tracked |
| b (3) | `tools/visual_scenarios.json` | 17 valid additions mixed with stale edits; do not commit the file as it is |
| b | `docs/specs/hill-visible-first-person.md` | Fallback, warning, make target and 3 tests exist. Its scenarios are absent |
| b | `docs/specs/licence-attribution-check.md` | Not implemented: no registry, no test, 6 sources are English literals in `startup.gd`, no i18n keys, 5 doc notices missing |
| c (15) | `docs/{3rd-person,3rd-person-mouse,road-ground-fix,road-smoothing}.md` | Briefs of committed specs. Named camera, route and road-mesh tests exist. Feel, switching at speed and tunnels not verified |
| c | `docs/specs/{amusement-rides-glb,camping-props-glb,cozy-cars-fleet,outdoor-infrastructure-glb}.md` | Named tests, GLBs with recorded hashes, fi/en/de credits and scenarios exist. Coaster, rack and crossings stay procedural as allowed |
| c | `docs/specs/vqa-{022-carousel,029-swing,030-slide,031-spring-rider,032-climbing-frame,033-seesaw}-glb.md`, `docs/specs/vqa-038-snow-visibility.md` | Named tests and scenarios exist, GLB hashes match. Each says keep local. Screenshots, credits render and p95 claims not re-verified |
| d (5) | `docs/specs/{level-crossing-glb,street-fixtures-glb}.md` | Superseded by outdoor-infrastructure: models rejected, picnic table shipped (f36cc1f9). Their tests and assets were never meant to land |
| d | `.claude/skills/godot-skills` | Symlink out of the repo to another git clone; dangles for everyone else |
| d | `tools/poly/human_{female,male}.blend` | Blender 2.53, no licence, source or references, never in git. Both embed another person's absolute home path. Fails the AGENTS.md licence rule |
| e (0) | none | Codex reported done; its last commit is c760dfe8 |
| f (11) | `.claude/agents/{implementer,spec-writer,tester,traffic-law-reviewer}.md` | Only model and effort changed; a user preference |
| f | `.codex/agents` (deleted link), `.codex/agents/{finalizer,implementer,spec-writer,tester,traffic-law-reviewer}.toml` | Not ignored. Bodies equal `.claude/agents/*.md`; the Codex model and effort values exist nowhere else. A restore of the link would collide with the directory |
| f | `docs/analysing-map-extension-freezes.md` | Work shipped partly: its investigation report still records ticks over 33.3 ms and a main-thread mesh overrun. Continue or close is the user's call |

## Hunks
| File: hunk | Feature | Against HEAD |
|---|---|---|
| visual_test: sun/moon loop moved (2 hunks) | sun-moon-in-sky | Fixes the parse error; enough alone |
| visual_test: `surface_get_array_index_len` | Cozy Cars | Fixes a runtime error; HEAD's method does not exist |
| visual_test: windscreen block moved and narrowed (2); `city_bus_orientation` in the skip and pool guards (2) | windscreen, two-wheeler, city bus | Works. At HEAD the bus checks are unreachable |
| visual_test: two vars reordered; rect in seam message | coaster, camping | Cosmetic and diagnostic |
| run_tests: sky test call moved (2) | sun-moon | Works; HEAD calls it inside the minimap test |
| run_tests: precipitation function moved (2); 2 blank lines removed | precipitation | Cosmetic. No hunk depends on missing code |
| JSON: whole-file layout, order | none | 165 ids become 179; 149 are identical. `3rd-person-mouse` spec says do not commit this reformat |
| JSON: +11 camera, +5 hill, +1 `vqa_city_bus_day` | committed camera, DEM and bus features | All keys are supported. 15 have passing runs from 14 Nov; hill top view and bus day have none |
| JSON: `tree-knocked-topdown` description, why (3675-3676) | collision | REVERTS privacy commit 5c3e7459: street name and tree position return. Drop |
| JSON: `start_time` 22:30 to 22:50 in 9 unrelated scenarios | stray replace of the moon time | Alters committed scenarios. Drop |
| JSON: -3 `*_supports_day`; 3 camping/picnic scenarios overwritten by copies of their `*_glb_day` | obsolete procedural checks | Drops committed work. Keep HEAD; retiring them is the user's call |

## Work, as atomic commits (only a and b; criteria are testable)
1. Parse fix: the loop move only. A clean export passes `--check-only` on visual_test.gd and loads main.gd.
2. Cozy API line. `cozy_cars_fleet_day` and `_night` pass readiness without script errors.
3. City-bus and windscreen guards. `vqa_city_bus_night`, one windscreen and one two-wheeler scenario pass, screenshots inspected.
4. Cosmetic visual_test hunks, then separately the run_tests hunks. The check count stays 19668.
5. Pool test: 4 checks fail with and without this diff (`place_body` evaluates `_shared["car"]` eagerly, test renderer has none). Fix the cause; run_tests gives 0 failed.
6. `docs/collision-detection.md`. The doc-link test passes in a clean export.
7. The 7 uid files. `--import` leaves them unchanged.
8. Add `vqa_city_bus_day` to HEAD's JSON, existing lines untouched. It passes and is inspected.
9. Add the 11 camera scenarios the same way, street and bridge names in two descriptions (3141, 3205) made generic. All pass and are inspected.
10. Add the 5 hill scenarios and the hill spec. All pass; walk and flat differ visibly.
11. Licence spec, criteria 1-6 as written, with the spec committed and the credits view inspected.
12. Gate: in a clean worktree of the result, `make check` and `godot-test` pass with nothing deselected, and CI is green.

## Tests to add
- `tests/test_visual_test_parse.py::test_visual_test_parses` (skip without Godot): fails on HEAD's parse error. Confirm CI's Godot job also fails fast on it.
- Existing `test_reflective_strip_geometry_preserved` and `test_relative_markdown_links_resolve` fail before items 5 and 6.
- `tests/test_data_source_notices.py`: the five tests named in the licence spec; they fail today.

## Out of scope
All of c, d, e and f; the JSON reformat and dropped edits; history rewriting; names and OSM ids already committed. Stage by hunk and never discard the working copies.
