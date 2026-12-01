# Hipparcos data rights and suitability

## What redistribution terms apply to the Hipparcos main catalogue?

### Takeaway

CDS/VizieR's machine-readable record for Hipparcos catalogue I/239 explicitly lists CC BY-NC 3.0 IGO. That permits sharing and adaptation with attribution but prohibits commercial use; a commercial game should not bundle the catalogue or a filtered derivative without separate permission.

### Cited Findings
- The official CDS/VizieR ReadMe for I/239 lists `License: CC-BY-NC-3.0 IGO`. [Hipparcos and Tycho Catalogues I/239](https://cdsarc.cds.unistra.fr/viz-bin/ReadMe/I/239?format=html&tex=true)
- The CC BY-NC 3.0 IGO deed allows copying and adaptation under attribution, but says the work may not be used for commercial purposes. [Creative Commons CC BY-NC 3.0 IGO deed](https://creativecommons.org/licenses/by-nc/3.0/igo/)
- CDS terms say each dataset has its own user licence and that dataset-specific contributor licences govern the dataset. [CDS legal terms](https://cds.unistra.fr/legals/)
- ESA identifies Hipparcos/Tycho as the primary products of its astrometric mission. [ESA Hipparcos catalogue overview](https://www.cosmos.esa.int/web/hipparcos/catalogues)

### Inferences
- For distribution with a game that may be sold or otherwise used for commercial advantage, treat I/239 as unsuitable unless ESA/CDS grants permission covering that use. Acknowledgement alone does not remove the NC restriction.
- The catalogue file and any filtered star list derived from it should be treated under the same restriction unless a rights-holder confirms otherwise; the project should not assume numeric facts are exempt from the catalogue's database rights.

### Gaps
- I did not find a separate ESA permission that supersedes the I/239 dataset licence. Request written permission if the project wishes to use Hipparcos-derived records in a commercial distribution.

## Does Hipparcos contain the fields and reference frame needed for star rendering?

### Takeaway

Yes. I/239 includes Johnson V, B-V, ICRS positions at J1991.25, and proper motions in RA*cos(dec) and declination. Its epoch is not J2000; coordinates must be propagated with the catalogue's motion conventions before applying date/location sky transforms.

### Cited Findings
- The I/239 ReadMe identifies the main table as 118,218 rows and describes RA/Dec in ICRS at J1991.25, Johnson V, proper-motion components `pmRA = mu_alpha*cos(delta)` and `pmDE`, plus parallax. [Hipparcos and Tycho Catalogues I/239](https://cdsarc.cds.unistra.fr/viz-bin/ReadMe/I/239?format=html&tex=true)
- The ESA catalogue documentation describes Johnson V (H5), ICRS positions at epoch J1991.25 (H8/H9), and proper motion at that epoch in mas/year, expressed in great-circle measure. [ESA Hipparcos catalogue field documentation](https://hipparcos-tools.cosmos.esa.int/pstex/sect2_01.pdf)
- ESA's field documentation identifies B-V as a colour index with a source flag and notes that some values are unavailable or may describe the combined light of a multiple system. [ESA Hipparcos catalogue field documentation](https://hipparcos-tools.cosmos.esa.int/pstex/sect2_01.pdf)

### Inferences
- Hipparcos can supply a magnitude-limited input catalogue and a Johnson-colour basis, but a correct current apparent sky still needs epoch propagation and observer/time conversion; treating its stored coordinates as J2000 would introduce an avoidable systematic error.
- Variable-star flags and unresolved or combined-light systems should be considered when selecting a single apparent magnitude for an eye-visible sky.

### Gaps
- The exact number of I/239 rows satisfying finite Johnson V <= 6.0 was not computed from the pinned raw file in this subtask.

## How does this compare with HYG v4.1 for a bundled filtered set?

### Takeaway

HYG v4.1 is a convenient compiled source and its repository declares CC BY-SA 4.0, which has no non-commercial restriction but carries share-alike requirements. However, because HYG incorporates upstream catalogues, its repository licence alone does not conclusively establish that every upstream-derived record is cleared for commercial redistribution; verify provenance/rights before treating it as the safe choice.

### Cited Findings
- The HYG repository's own `LICENSE` declares CC BY-SA 4.0. [HYG-Database licence](https://github.com/astronexus/HYG-Database/blob/main/LICENSE)
- CC BY-SA 4.0 allows sharing/adaptation, including commercial use, provided attribution and ShareAlike terms are followed. [Creative Commons CC BY-SA 4.0 deed](https://creativecommons.org/licenses/by-sa/4.0/)
- HYG is a compilation from Hipparcos, Yale Bright Star and Gliese catalogues, according to the HYG project documentation. [HYG-Database README](https://github.com/astronexus/HYG-Database/blob/main/README.md)
- I/239 itself is listed by CDS as CC BY-NC 3.0 IGO, which is stricter for commercial use than HYG's declared repository licence. [I/239 ReadMe](https://cdsarc.cds.unistra.fr/viz-bin/ReadMe/I/239?format=html&tex=true); [CC BY-NC deed](https://creativecommons.org/licenses/by-nc/3.0/igo/)

### Inferences
- HYG's declared CC BY-SA terms are mechanically easier to satisfy than Hipparcos's NC term for a commercial release, but the upstream-rights relationship is unresolved by the repository license text alone. Do not silently assume the compiled licence extinguishes upstream restrictions.
- A defensible implementation choice is either (a) obtain explicit clearance for the intended commercial distribution, or (b) select a catalogue/data release whose official source explicitly grants compatible redistribution rights, then retain its license text, attribution and data transformation record.

### Gaps
- The HYG repository README/license reviewed here does not establish whether the Hipparcos-derived subset has separate upstream permission or a rights exception. This needs confirmation from the HYG maintainer/rightsholders or replacement with a source having explicit compatible terms.
