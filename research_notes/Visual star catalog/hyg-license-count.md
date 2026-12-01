# HYG license and filtered count

## Can HYG v4.4 be used in a commercial game, and what does CC BY-SA require?

### Takeaway
HYG v4.4 is explicitly offered under CC BY-SA 4.0, which permits commercial redistribution and adaptation with attribution and ShareAlike conditions. A filtered star file is a database derivative; whether its 5,071 rows are a legally “substantial” extraction, and whether a generated atlas is an adaptation under applicable rights, is not resolved by the catalog documentation. The conservative implementation is to ship and mark the catalog-derived data separately under CC BY-SA 4.0, include the full notice/license link and modification statement, and confirm the game's bundle terms do not add restrictions to that data.

### Cited Findings
- The current AstroNexus HYG repository identifies v4.4 as the current release, states it combines Hipparcos, Yale Bright Star, and Gliese data, and explicitly licenses HYG under CC BY-SA 4.0. [HYG v4.4 README](https://codeberg.org/astronexus/hyg/src/branch/main/data/hyg/README.md)
- The HYG v4.4 README describes the license as Creative Commons Attribution-ShareAlike 4.0. [HYG v4.4 README](https://codeberg.org/astronexus/hyg/src/branch/main/data/hyg/README.md); the repository includes a matching [LICENSE file](https://codeberg.org/astronexus/hyg/src/branch/main/LICENSE).
- CC BY-SA 4.0 permits sharing and adaptation for any purpose, including commercial use, provided the conditions are met. [CC BY-SA 4.0 deed](https://creativecommons.org/licenses/by-sa/4.0/deed)
- When sharing licensed material, attribution must retain supplied creator/copyright/license/disclaimer/source-link information where supplied and state modifications. Shared adapted material must be licensed under CC BY-SA 4.0 (or a later version/compatible license), with no additional terms that restrict the licensed rights. [CC BY-SA 4.0 legal code §§3(a)–3(b)](https://creativecommons.org/licenses/by-sa/4.0/legalcode.en)
- For database rights, CC BY-SA 4.0 expressly permits extracting, reusing, reproducing and sharing even all or a substantial portion; if all or a substantial portion is included in a new protected database, that database is adapted material. [CC BY-SA 4.0 legal code §4](https://creativecommons.org/licenses/by-sa/4.0/legalcode.en)
- The HYG GitHub repository is archived and directs users to the Codeberg repository for future HYG updates. [HYG GitHub archive notice](https://github.com/astronexus/HYG-Database)

### Inferences
- Because the filtered dataset is a rearranged/reduced subset and a baked sky atlas may encode the same curated positions, safest compliance is to treat the shipped star data and any catalog-derived atlas as CC BY-SA material. This avoids relying on whether the selected portion is legally “substantial.”
- CC BY-SA permits commercial use. The ShareAlike obligation attaches to adaptations of the licensed material, not automatically to unrelated game source code; nevertheless, distribute the catalog/atlas license separately and avoid extending the game’s restrictive terms or DRM to the catalog-derived file without rights review.

### Gaps
- The catalog documentation does not determine whether this particular 5,071-row extraction, or its rasterized sky-atlas output, is protected as an adaptation/substantial database extraction under every jurisdiction. That is a legal characterization, not answered by the license text.
- HYG is a combined catalog; this research did not audit upstream rights for each source catalog individually. HYG v4.4's own license and notices are the operative published terms to assess, but any separate upstream conditions remain outside these notes.

## How many HYG v4.4 records have apparent visual magnitude V ≤ 6.0, and what fields support rendering?

### Takeaway
The official HYG v4.4 compressed catalog contains 119,614 rows; filtering its `mag` field inclusively at `<= 6.0` yields 5,071 stars. Its published schema identifies `mag` as apparent visual magnitude, `ra`/`dec` as epoch/equinox 2000.0, `pmra`/`pmdec` as proper motions, and `ci` as B−V color index.

### Cited Findings
- The official HYG v4.4 file is [`hyg_v44.csv.gz`](https://codeberg.org/astronexus/hyg/raw/branch/main/data/hyg/CURRENT/hyg_v44.csv.gz). The publisher's LFS pointer gives SHA-256 `00b349893b9a53106dd488d8371e8d2fa586043e500bb3cdb8bff3931682197d` and compressed size 13,636,362 bytes; the downloaded file matched that hash. [HYG current-data directory](https://codeberg.org/astronexus/hyg/src/branch/main/data/hyg/CURRENT)
- Counting rows from that pinned file, with no other filtering and inclusive numeric condition `mag <= 6.0`, yields 5,071 of 119,614 rows. The uncompressed CSV SHA-256 was `ea0e1699a1e7d48daa197b5fe567fcf447420e367f37619862ee1d6f077599cd`; count is a reproducible calculation on the publisher's file, rather than a number stated by the publisher. [Official HYG v4.4 data file](https://codeberg.org/astronexus/hyg/raw/branch/main/data/hyg/CURRENT/hyg_v44.csv.gz)
- The HYG data README defines `ra` and `dec` as the star's coordinates for epoch/equinox 2000.0; `mag` is apparent visual magnitude; `pmra` and `pmdec` are proper motion; `ci` is blue-minus-visual (B−V) color index. [HYG data schema](https://codeberg.org/astronexus/hyg/src/branch/main/data/hyg/README.md)
- The current README reports 119,614 stars and identifies HYG v4.4 as the current release. [HYG v4.4 README](https://codeberg.org/astronexus/hyg/src/branch/main/data/hyg/README.md)

### Inferences
- 5,071 rows are a concrete complete catalog candidate for an inclusive V≤6.0 sky. For reproducible implementation, pin the compressed-file SHA-256, keep the `mag <= 6.0` rule explicit, and record the exact count in the asset manifest/test.
- Because `ci` is missing for some catalog entries (observed while inspecting the file), an atlas builder should define a deterministic fallback color when B−V is absent rather than dropping otherwise eligible stars.

### Gaps
- The HYG README documents proper-motion units but the exact RA proper-motion convention was not resolved here; use the separate astrometry research notes before transforming positions.
- This count is tied to HYG v4.4 as downloaded for this research; a future release could alter rows or magnitudes, so the file hash is the reproducibility boundary.
