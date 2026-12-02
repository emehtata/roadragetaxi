# Cozy Home interior models

Selected models from the [Grab3D Cozy Home Kit](https://grab3d.com/kits/cozy-home/),
downloaded as unchanged GLBs on 2026-12-01. The model pages and the verbatim
per-model manifests confirm CC0 1.0; the downloaded `LICENSE.txt` files contain
the complete CC0 1.0 text and the source's origin/AI disclosure. Each manifest
reports procedural creation with AI-assisted scripts and no AI-generated
geometry or textures. Source meshes, materials and textures are retained.

| Plan kind | Model/page | Download URL | SHA-256 | Source bounds (W×D×H m) | Triangles |
| --- | --- | --- | --- | --- | ---: |
| `bed` | [Double Bed](https://grab3d.com/models/furniture/bed/) | `https://grab3d.com/dl/bed/bed.glb` | `44d8370ab1c343c264747d0abfffa2f8e8f2d03fbc4cd92607d8cc5f25aabc37` | 1.803×2.145×1.120 | 19,420 |
| `sofa` | [Sofa](https://grab3d.com/models/furniture/sofa/) | `https://grab3d.com/dl/sofa/sofa.glb` | `31568af118babd0e88c0a68bcd4e861276e91cbfaec5ac9809960ae0d37566ea` | 2.020×0.900×0.894 | 19,144 |
| `wardrobe` | [Wardrobe](https://grab3d.com/models/furniture/wardrobe/) | `https://grab3d.com/dl/wardrobe/wardrobe.glb` | `df52a981fb3ee3a936c0fad8517a33a780afcffbe46e3f199c4f5317aa07c8ae` | 1.036×0.622×1.896 | 20,364 |
| `shelf` | [Bookshelf](https://grab3d.com/models/furniture/bookshelf/) | `https://grab3d.com/dl/bookshelf/bookshelf.glb` | `a9ddd40a942641c1e74ab0c0460708f92764e288ca4a25ca832e6d0a25dc4420` | 0.824×0.314×1.800 | 19,334 |
| `toilet` | [Toilet](https://grab3d.com/models/furniture/toilet/) | `https://grab3d.com/dl/toilet/toilet.glb` | `e4329b70102cb60b82421e4bc7b6a8f5c038f71d6a966f333196b430ce66c56e` | 0.380×0.645×0.806 | 14,388 |

Runtime maps the unchanged source geometry uniformly into the authoritative
server furniture footprints; see the interior renderer for exact rotations and
scales. No per-placement source copies are made.

## Evaluated and rejected

- [Bathroom Sink](https://grab3d.com/models/furniture/bathroom-sink/) was
  evaluated from its original 0.840×0.550×1.773 m GLB (17,476 triangles, five
  meshes/materials). Its 1.773 m mirror and 0.84×0.55 m vanity exceed the
  generated `sink` footprint of 0.55×0.40 m. Uniformly fitting the whole model
  would shrink the washbasin height from about 0.85 m to about 0.56 m. It is not
  shipped; the existing procedural sink keeps the generated plan's intended
  use height. Its candidate download is excluded from this directory.

Grab3D states CC0 models require no attribution. The game's displayed credits
still identify Cozy Home, Grab3D and CC0 in Finnish, English and German, as
required by the project data-source policy.
