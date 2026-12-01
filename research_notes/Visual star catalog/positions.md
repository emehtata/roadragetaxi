# Apparent star positions for a real-time sky

## Propagate catalog positions to the game date

### Takeaway
Use a catalog's stated astrometric epoch and propagate proper motion before drawing. For a rigorous route, keep positions in ICRS and use the SOFA catalog-to-current/observed transform; do not treat every catalog's coordinates as J2000 just because its frame is approximately aligned with J2000.

### Cited Findings
- Hipparcos positions are ICRS coordinates at epoch J1991.25; the catalog gives proper motions and recommends propagating using the five astrometric parameters, with radial velocity when perspective acceleration matters. Its reference says the catalog's non-linear acceleration terms are not intended for extrapolation beyond the mission interval. — [ESA Hipparcos/Tycho Catalog, Vol. 1, §2.1](https://hipparcos-tools.cosmos.esa.int/pstex/sect2_01.pdf)
- ESA describes star propagation as vector motion: it propagates the barycentric direction from the catalog position, proper-motion vector and (when relevant) radial velocity; it notes that changes in RA/Dec due to proper motion are normally the appreciable terms. — [ESA Hipparcos/Tycho Catalog, Vol. 1, §§1.2 and 1.5](https://www.cosmos.esa.int/documents/532822/552851/vol1_all.pdf)
- SOFA's astrometry chain starts from ICRS catalog position, proper motion, parallax and radial velocity, then applies space motion, parallax, light deflection, aberration, frame bias/precession-nutation, Earth rotation, site position and optionally refraction. `iauAtci13` maps ICRS catalog coordinates to CIRS; `iauAtio13` maps CIRS to observed topocentric coordinates; `iauAtco13` combines the chain. — [IAU SOFA Astrometry Tools, §§1.2 and 2](https://www.iausofa.org/s/sofa_ast_c.pdf)
- SOFA's catalog transform expects RA proper motion as coordinate-angle derivative `dα/dt`, not `μᵅ cos δ`; Hipparcos catalog fields often provide `μᵅ* = μᵅ cos δ`, so conversion/field semantics must be checked to avoid a declination-dependent error. — [IAU SOFA Astrometry Tools, `iauAtci13` notes](https://www.iausofa.org/s/sofa_ast_c.pdf); [NASA HEASARC Hipparcos field description](https://heasarc.gsfc.nasa.gov/W3Browse/star-catalog/hipparcos.html)
- SOFA documents the IAU 2006 precession model used with IAU 2000A nutation; IAU Resolution B1 recommends replacing the older precession component with P03 beginning in 2009. — [IAU SOFA current software notes](https://www.iausofa.org/current-software); [IAU 2006 Resolution B1](https://iauarchive.eso.org/static/resolutions/IAU2006_Resol1.pdf)

### Inferences
- The scene needs coordinates for the simulation date, not frozen coordinates from the catalog epoch. The build-time star asset should retain the catalog epoch and proper-motion fields (or a documented position propagated to a fixed epoch plus motion), so updates don't silently become wrong as game time advances.
- For an interactive game, proper motion and current-date precession are more visually consequential than milliarcsecond catalog precision. A direct SOFA-compatible transform gives a strong reference implementation/test oracle; a simplified shader path can be tested against it.
- Avoid applying mean sidereal rotation to coordinates already transformed to an apparent/current equinox, or apparent sidereal time to untransformed ICRS values: the SOFA chain and USNO formulas distinguish these frames/origins.

### Gaps
- The team's chosen catalog and its exact RA-motion field convention are still being assessed; the final importer must use that source's data dictionary rather than assume Hipparcos conventions.
- Whether to include annual aberration, topocentric parallax, polar motion and atmospheric refraction depends on the selected visual-accuracy target; these are small or local corrections for a stylized game and need a spec decision.

## Convert celestial coordinates to the local sky

### Takeaway
Use the player's geographic latitude/longitude and the game's astronomical time. Convert right ascension/declination through local hour angle to altitude/azimuth, or use the SOFA ICRS→CIRS→observed chain. Latitude controls altitude/azimuth; east-positive longitude offsets sidereal time.

### Cited Findings
- USNO defines altitude as angular height above the horizon and azimuth clockwise from true north; with observer location, RA/Dec and GAST, it computes local hour angle, altitude and azimuth. — [USNO Computing Altitude and Azimuth](https://aa.usno.navy.mil/faq/alt_az)
- USNO gives `LHA = GAST − RA + longitude` (with units converted consistently; east longitude positive), and `sin(alt) = cos(LHA) cos(dec) cos(latitude) + sin(dec) sin(latitude)`. It recommends a two-argument arctangent for azimuth quadrant handling. — [USNO Computing Altitude and Azimuth](https://aa.usno.navy.mil/faq/alt_az)
- USNO's approximate sidereal-time method separates UT1 and TT, computes GMST and adds the equation of equinoxes for GAST; it states about 0.1 seconds of time / 1.5 arcseconds accuracy and gives local sidereal time as Greenwich sidereal time plus east-positive longitude divided by 15. — [USNO Computing Approximate Sidereal Time](https://aa.usno.navy.mil/faq/GAST)
- Sidereal time is the RA of objects crossing the local meridian; the USNO service distinguishes mean/apparent and Greenwich/local sidereal time, and notes latitude is not part of sidereal-time calculation. — [USNO Sidereal Time](https://aa.usno.navy.mil/data/siderealtime)
- SOFA's observed-coordinate routines use east-positive geodetic longitude, north-positive latitude, Earth-orientation/time inputs, and return azimuth north-through-east; refraction is optional. — [IAU SOFA Astrometry Tools, `iauAtio13`/`iauAtco13`](https://www.iausofa.org/s/sofa_ast_c.pdf)

### Inferences
- Keep a single tested coordinate convention between astronomy and Godot: north/east/up in the horizon frame, azimuth north-through-east, then map those directions explicitly to Godot axes/camera heading. This catches mirrored skies and hemisphere/longitude sign mistakes.
- For the exact game clock, compute sidereal rotation from UTC/UT1 time and longitude, while using latitude only for horizon projection. If the game has accelerated/paused simulation time, derive both from game time rather than wall-clock time.
- For a ready-rendered texture or dome, bake star dots in catalog/ICRS coordinates and rotate the star field with a single date/location-dependent transform; alternatively bake a direction texture per coarse lat/time is risky because time/position interpolation may distort real placements. The texture should contain geometry-free star data rather than a single static local-horizon panorama if the world time moves.

### Gaps
- The game's map/provider path must supply a reliable geographic lat/lon at the active world point; confirm whether the time source is server simulation time or client local time.
- The sky coordinate system's exact orientation and camera yaw conventions require validation against named stars at a known location/time.

## Magnitude, color, and visual corrections

### Takeaway
Filter using Johnson V magnitude `V ≤ 6.0` if the requirement is literal visual magnitude 6.0, while preserving a stable photometric value and color index. Keep astronomical positions separate from the artistic visibility model for light pollution and display exposure.

### Cited Findings
- The Hipparcos catalog's V field is intended as an approximate, homogeneous Johnson V magnitude; ESA warns it is derived by transformations and has limitations, so its source/quality flags matter. — [ESA Hipparcos/Tycho Catalog, §2.1, Field H5](https://hipparcos-tools.cosmos.esa.int/pstex/sect2_01.pdf)
- Hipparcos provides B−V color index in addition to V magnitude, while Tycho gives BT and VT photometry and ESA provides transformations to approximate Johnson V and B−V. — [ESA Hipparcos/Tycho Catalog, Vol. 1, §1.3](https://www.cosmos.esa.int/documents/532822/552851/vol1_all.pdf); [ESA Tycho Catalog, §2.2](https://hipparcos-tools.cosmos.esa.int/pstex/sect2_02.pdf)
- SOFA's precomputed astrometry context is explicitly designed to calculate star-independent parameters once, then transform multiple catalog targets; it also provides update-time functions when only time has changed. — [IAU SOFA Astrometry Tools, §§5.1–5.3](https://www.iausofa.org/s/sofa_ast_c.pdf)

### Inferences
- For the most stars users can see, use exact coordinates for every source row and a separate visibility transfer function based on magnitude and local light-pollution brightness; do not delete/shift catalog stars when the city is bright. This lets dark areas show down toward the magnitude-6 cutoff while bright urban skies suppress the faint tail.
- Use B−V (or a documented source temperature) for restrained stellar color; use magnitude for radius/intensity with a calibrated curve and an exposure floor. A literal linear magnitude→brightness mapping would be misleading in a game renderer and should be visually calibrated against the sky's adaptation/exposure.
- Apply the cached transform only when game time/location changes, then render all stars in one sky texture/dome/material rather than doing astronomical transforms or node work per frame. This follows SOFA's time-context pattern and the repo's lazy-evaluation/batching guidance.

### Gaps
- A physical model connecting the game's light-pollution value to naked-eye limiting magnitude was not covered by these astrometry sources; a separate project decision/data source is needed.
- Hipparcos V/B−V values may be variable, blended or transformed estimates. The selected catalog researcher should confirm completeness, quality flags, license and attribution before importing.
