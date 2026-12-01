# All-sky catalog candidates to visual magnitude 6

## Which catalog gives real positions, visual magnitudes, colors, and motion?

### Takeaway
Use the archived HYG v4.1 dataset as the practical implementation candidate, after verifying its CC BY-SA obligations against the game's distribution. It already normalizes positions to epoch/equinox J2000.0 and includes proper motion, apparent visual magnitude, and B−V color; direct Hipparcos I/239 is the strongest primary-source alternative when avoiding a precompiled derivative.

### Cited Findings
- HYG v4.1 documents right ascension and declination at epoch and equinox 2000.0; proper motion in mas/year; apparent visual magnitude; and color index B−V. Its README says it corrects some proper-motion errors and marks HYG 4.1 as the current version. — [HYG v4.1 README](https://github.com/astronexus/HYG-Database/blob/main/hyg/README.md)
- The HYG repository licenses its work under Creative Commons Attribution-ShareAlike 4.0 International. The repository was archived on 14 February 2025, so v4.1 is stable but no longer maintained there. — [HYG license](https://github.com/astronexus/HYG-Database/blob/main/LICENSE), [HYG repository](https://github.com/astronexus/HYG-Database)
- Hipparcos I/239 provides Johnson V magnitude, ICRS RA/Dec at epoch J1991.25, and proper motions in mas/year; the main catalog has 118,218 rows. — [CDS/VizieR I/239 metadata](https://vizier.cds.unistra.fr/viz-bin/VizieR-3?-source=I%2F239), [CDS I/239 ReadMe](https://cdsarc.cds.unistra.fr/viz-bin/ReadMe/I/239)
- Hipparcos is complete well below the requested V=6 threshold: the catalog is generally complete to approximately V=7.3–9.0, depending on Galactic latitude. — [ESA Hipparcos catalogue volume](https://www.cosmos.esa.int/documents/532822/552851/vol1_all.pdf)
- HYG is a compilation based on Hipparcos, Yale Bright Star, and Gliese catalogs; a third-party sample project filtered HYG to V≤6.0 and reports 5,070 stars, but that count is a secondary implementation precedent rather than a count verified against a pinned source file. — [HYG v4.1 README](https://github.com/astronexus/HYG-Database/blob/main/hyg/README.md), [Orrery filtered catalog manifest](https://github.com/RTF22/Orrery/blob/master/ASSETS.md)

### Inferences
- HYG is the most convenient compact source for a ready-rendered or GPU-batched star field because the data already joins the desired position, brightness, color, and proper-motion fields and specifies a single common epoch/equinox. Pin the exact HYG v4.1 file and hash, then compute and record the exact V≤6 count from that file during implementation.
- If the project wants strictly primary-source data rather than the HYG compilation, use Hipparcos I/239 (or join Hipparcos identifiers to a newer astrometric reduction only if that reduction's photometry and rights are separately resolved). A versioned source snapshot and exact filter should be kept with the game asset.

### Gaps
- I did not independently count the HYG v4.1 CSV records at V≤6.0 because outbound shell downloads were unavailable in this research environment. The 5,070 count above is reported by a separate filtered derivative, not verified for the exact HYG v4.1 source snapshot.
- HYG's README lists the source catalogs but does not, in the passages reviewed, give a row-by-row provenance/photometric-quality flag for each merged field. Confirm the dataset's source/field provenance before describing every magnitude as a direct Hipparcos Johnson-V measurement.

## Is Yale Bright Star Catalog or Gaia a better direct source?

### Takeaway
The Yale Bright Star Catalog is a good magnitude/photometry cross-check, but it is not the safest data source for a commercial game without explicit rights confirmation. Gaia is much more complete and precise than needed, but its G/BP/RP system is not Johnson V and requires a color-dependent transformation; Hipparcos or HYG is a simpler visual-magnitude fit.

### Cited Findings
- CDS lists 9,110 Bright Star Catalog records, including 9,096 stars; the catalog is intended for stars brighter than magnitude 6.5 and includes J2000 positions, proper motions, and UBVRI photometry when available. — [CDS V/50 ReadMe](https://cdsarc.cds.unistra.fr/viz-bin/ReadMe/V/50)
- NASA HEASARC cautions that it does not own the Yale Bright Star Catalog copyright or control commercial licensing; it says Yale University Observatory and/or the catalog authors may retain rights in the preliminary fifth edition. — [NASA HEASARC BSC5P license note](https://heasarc.gsfc.nasa.gov/W3Browse/catalog/bsc5p.html)
- Gaia DR3's main source catalog publishes G, BP, and RP photometry with astrometry; ESA documents transformations between Gaia and Johnson systems as color-dependent relationships with specified validity limits, rather than a universal identity between G and V. — [Gaia DR3 catalog documentation](https://gea.esac.esa.int/archive/documentation/GDR3/Gaia_archive/chap_datamodel/sec_dm_main_source_catalogue/ssec_dm_gaia_source.html), [Gaia DR3 photometric relations](https://gea.esac.esa.int/archive/documentation/GDR3/Data_processing/chap_cu5pho/cu5pho_sec_photSystem/cu5pho_ssec_photRelations.html)
- NASA's open-data metadata labels its HEASARC Hipparcos copy as a U.S. government work, while its description says the underlying catalog was produced by ESA's NDAC/FAST and Tycho consortia. The metadata does not by itself settle rights in the original non-U.S. compilation. — [NASA Open Data Hipparcos entry](https://catalog.data.gov/dataset/hipparcos-main-catalog)
- CDS requires users to follow each dataset's own license and cite the supplied DOI/source; CDS's general terms do not assign one universal license to every catalog. — [CDS legal and dataset terms](https://cds.unistra.fr/legals/)

### Inferences
- Do not copy Yale's V/50 data into a shipped game until its rights holder gives clear reuse terms. If selecting HYG, preserve its CC BY-SA 4.0 text and attribution, and treat the filtered/converted star database as an adaptation subject to the source license; have project ownership review that obligation before merge.
- Do not select Gaia solely for its astrometric precision: for a V=6 cut, the added data volume and photometric transformation introduce complexity without a practical visual-position benefit for a small set of bright stars.

### Gaps
- The CDS legal page is robots-blocked in the web retrieval tool; the indexed text states per-dataset licensing and citation rules, but the specific I/239 dataset's reuse license was not independently resolved here.
- NASA's metadata license for the redistributed Hipparcos copy does not prove that all original ESA/consortium rights transfer to the underlying machine-readable data. Use a clearly licensed derivative or obtain authoritative clarification before shipping.

## What data should be pinned for the star texture/build step?

### Takeaway
For a pre-rendered texture generated from actual coordinates, pin the catalog version and license, filter strictly on visual `V <= 6.0`, preserve RA/Dec, epoch/equinox, B−V color and proper motion, and record the row count and SHA-256. Render/build from this static file; do not download or project stars every frame.

### Cited Findings
- HYG v4.1 explicitly uses a shared J2000.0 epoch/equinox and provides both position and proper-motion fields, avoiding the small epoch mismatch the maintainer reports for earlier versions. — [HYG v4.1 README](https://github.com/astronexus/HYG-Database/blob/main/hyg/README.md)
- The HYG v4.1 repository has an explicit CC BY-SA 4.0 license file; the requested derivative therefore needs the full license and attribution preserved. — [HYG LICENSE](https://github.com/astronexus/HYG-Database/blob/main/LICENSE)
- Hipparcos I/239 positions are at epoch J1991.25, while proper motion is supplied in ICRS mas/year, so a source file based directly on I/239 must record and correctly propagate its reference epoch rather than treating coordinates as timeless. — [CDS I/239 ReadMe](https://cdsarc.cds.unistra.fr/viz-bin/ReadMe/I/239)
- An existing HYG-derived star-background project records a 5,070-record V≤6.0 filtered subset and retains HYG attribution/license in its asset manifest; this is useful as a cross-check, not a substitute for pinning the upstream data. — [Orrery asset manifest](https://github.com/RTF22/Orrery/blob/master/ASSETS.md)

### Inferences
- The optimizer notes on dirty/lazy evaluation and 2D batching support a build-once, cache-and-render approach: generate the star image/texture off-line from the pinned catalog, then update only the celestial orientation and light-pollution visibility when their inputs change. This is an implementation inference from the project's local `04_dirty_flags.md` and `41_2d_sprite_batching.md`, not astronomy-catalog guidance.
- Choose the exact filter semantics explicitly: apparent Johnson V magnitude ≤6.0, excluding missing/invalid values and non-stellar objects. A numeric count should be generated from the exact pinned source during implementation rather than copied from an unrelated filtered derivative.

### Gaps
- This catalog research does not choose the texture projection, star point-spread function, sky rotation model, light-pollution attenuation, or on-device texture dimensions; those require the rendering/astronomy implementation assessment.
- The source file's exact filtered row count and hash remain to be computed once the implementation pins its upstream file.
