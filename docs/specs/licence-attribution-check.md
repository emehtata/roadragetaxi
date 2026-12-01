# Spec: licence and attribution check

## Goal
Every data source the game uses has its notice in the docs, in the in-game credits and in
every shipped language (en, fi, de). `make check` fails if one is missing (AGENTS.md "Data sources and licence").

## Inventory (2026-11-14)
| id | Source / licence | Required notice (verbatim substring) | Docs | Credits | i18n fi/en/de |
|---|---|---|---|---|---|
| osm | OpenStreetMap (Overpass, Geofabrik, tiles, Nominatim), ODbL 1.0 | `© OpenStreetMap contributors` | LICENSE_AUDIT.md yes | yes (literal) | no |
| copernicus | Copernicus GLO-30, DEM licence | `produced using Copernicus WorldDEM-30 © DLR e.V. 2010-2014 and © Airbus Defence and Space GmbH 2014-2018 provided under COPERNICUS by the European Union and ESA; all rights reserved` | docs/dem-terrain-80m.md yes | yes | yes (`credits_terrain`) |
| digitraffic | Fintraffic trains + roadworks, CC BY 4.0 | `Source: Fintraffic / digitraffic.fi, license CC 4.0 BY` | docs/digitraffic-road-data.md yes | yes (literal) | no |
| fmi | FMI open data weather, CC BY 4.0 | `Finnish Meteorological Institute (FMI) open data, CC BY 4.0` | LICENSE_AUDIT.md says "FMI" only: no | yes (literal) | no |
| dvv | DVV name data, CC BY 4.0 | `Digital and Population Data Services Agency (DVV) name data, CC BY 4.0` | LICENSE_AUDIT.md says "DVV" only: no | yes (literal) | no |
| wikipedia | Wikipedia municipalities, CC BY-SA 4.0 | `© Wikipedia contributors, CC BY-SA 4.0` | no | yes (literal) | no |
| fixtures | Liiga / Veikkausliiga results, rights reserved | `copyright of Liiga, Veikkausliiga and their data providers` | docs/license-open-items.md partial: no | yes (literal) | no |

Sounds and software are covered by tests/test_license_inventory.py and THIRD_PARTY_LICENSES.md. They are out of scope here.

## Design
- Registry `docs/data-sources.md`: one Markdown table with the columns `id | source | licence | doc | notice`.
  `doc` is the repo path of the doc that holds the notice. `notice` is the verbatim string in backticks.
  This registry is the record. A new source means adding one row, one doc line and one i18n key.
- Each source gets the i18n key `credits_<id>` in FI, EN and DE in godot/i18n.gd. The key is a translated
  lead-in followed by the verbatim notice, as `credits_terrain` does now. `credits_terrain` is renamed
  to `credits_copernicus`.
- `credits_text()` builds every data line from `T.text("credits_<id>", "en")` and no longer uses literals.
- The test is plain text search with the stdlib only: it parses the table rows, reads the files and
  checks substrings. It does not run Godot.

## Files to change
- `docs/data-sources.md` (new): the registry.
- `LICENSE_AUDIT.md`: add the verbatim FMI, DVV and Wikipedia notices. Or point their `doc` to a
  dedicated doc. Fixtures: add the notice to docs/license-open-items.md section 1.
- `godot/i18n.gd`: add `credits_osm`, `credits_digitraffic`, `credits_fmi`, `credits_dvv`,
  `credits_wikipedia` and `credits_fixtures` to FI, EN and DE. Rename `credits_terrain`.
- `godot/startup.gd`: `static func credits_text() -> String` uses the keys.
- `tests/test_data_source_notices.py` (new).

## Acceptance criteria
1. Every row in docs/data-sources.md has a non-empty id, licence, doc and notice.
2. For each row, the notice is in the `doc` file.
3. For each row, `credits_<id>` exists in the FI, EN and DE blocks of godot/i18n.gd and each value contains the notice.
4. godot/startup.gd `credits_text` references `"credits_<id>"` for each row.
5. Removing the notice from any one of the doc, a language's key or the credits_text reference makes the test fail,
   and the failure message names the id and the location. This must be shown: delete the FMI notice from DE,
   run the test (it fails), then restore it (it passes). Paste both outputs in the PR.
6. The in-game credits view still renders. Check it with a screenshot of the Credits menu (godot-shot) per AGENTS.md.

## Tests to add
`tests/test_data_source_notices.py`:
- `test_registry_rows_are_complete`: fails on an empty field.
- `test_notice_in_doc`: fails today for fmi, dvv, wikipedia and fixtures.
- `test_notice_in_every_language`: splits i18n.gd at `const FI/EN/DE := {` and checks each block.
  Fails today for every id except copernicus.
- `test_credits_text_uses_key`: fails today because the credits are literals.
- `test_registry_lists_known_sources`: asserts that the ids include osm, copernicus, digitraffic, fmi, dvv,
  wikipedia and fixtures, so the test cannot pass by deleting rows.

## Commands
- `make check`
- `XDG_DATA_HOME=$(mktemp -d) make godot-test`

## Out of scope
- Auto-detecting new sources from URLs in code.
- Sounds and software licences (existing inventory test).
- Legal review of the notice wording.
- Translating the licensor wording itself, which stays verbatim.
