# BioGrowth

**Growth as the shot.** An art-directable growth engine for Houdini: roots, vines and organic networks that grow frame by frame, on and around designed objects and terrain — simulated, not keyframed. Space Colonization (Runions et al. 2007) running on the GPU in a SOP Solver of OpenCL kernels, with a broad set of biological rules and every behaviour steerable by fields.

It is not a tree generator — no species library, no foliage, no game export. It is for technical artists who want the growth itself on screen, and who shade it themselves.

## Features

- **GPU scale** — about 1 s/frame at 800k tree nodes (RTX 4090); interior nodes never move, so polylines stay coherent by construction.
- **Biology that reads on screen** — vigor, apical dominance, Murray's rule, reaction wood, allometric limit, senescence, light debt, phyllotaxis and Leonardo's rule, damage, self-collision. Each rule is a toggle.
- **Steered by fields** — collision (stop / slide / bounce per region, radius-aware), avoid, surface-follow, density, light direction, irradiance, damage: VDBs bound by name on one input.
- **Terrain, natively** — an optional Houdini heightfield as the ground, no VDB conversion: roots held above or below it, or weaving through it; hugging, downhill along slopes, channels followed from any 0–1 layer; attractors scattered from a map.
- **One number sets the scale** — canonical units: only the tip radius is in world units, so a look carries over from a perfume bottle to a hillside.
- **Made to be shaded** — a stable output contract on Houdini conventions (`v`, `pscale`, `id`, `age`, distances along the tree, growth rate, dead-wood mask…), raw units, velocity blur on growing tips; tube meshing with stable frames and arc-length UVs that don't swim.
- **Portable** — a Houdini package: import the six-node kit into any scene from the Tab menu, publish improvements back.

## Quick start

1. Install the [Houdini package](#houdini-package) (one JSON file in your preferences).
2. Open `hou/biogrowth.hiplc`, go to `/obj/SCA`.
3. Play from frame 1: three seeds grow roots across a 1 km eroded terrain, drawn into its drainage channels.
4. In your own scene: inside a Geometry node, Tab → *BioGrowth* → *Import BioGrowth Kit*.

Then read the **[User Guide](doc/guide.md)** — setting up seeds, attractors, fields and terrain, the solver panel, the output contract, meshing, recipes and troubleshooting.

## How it works

```
seed points ──────────────► bg_seeds ───────┐
attractor points/terrain ─► bg_attractors ──┼─► bg_solver ─► bg_output ─► bg_surface ─► mesh
fields + terrain ─────────► bg_objects ──────┘     growth      contract    tubes + UVs
```

Each frame, inside the solver:

1. **Attract** — every attractor pulls the closest tree node within its perception radius (winner-take-all over a uniform grid).
2. **Integrate** — growing tips sum their forces (attraction, tropism, fields, terrain, self-repulsion) and update their velocity.
3. **Modify** — growth factors scale tip speed: allometric limit, light debt, damage, senescence.
4. **Apply** — tips move; collision keeps the tube surface off colliders and the ground.
5. **Thicken** — Murray's rule pushes radii from tips toward the root.
6. **Suppress** — apical dominance holds back buds near active leaders.
7. **Branch** — tips lay down a node every step; interior nodes under enough pull sprout laterals, oriented by phyllotaxis and Leonardo's rule.
8. **Cull** — attractors reached by the tree are removed.

Tree nodes keep their point numbers for life: the solver only appends.

## Documentation

| | |
|---|---|
| [doc/guide.md](doc/guide.md) | **User guide** — using BioGrowth in a scene |
| [doc/network.md](doc/network.md) | Technical reference — every kernel, the biological rules, attribute schema, output contract, full parameter table |
| [doc/state-of-the-art.md](doc/state-of-the-art.md) | Growth tools and research compared with BioGrowth |
| [doc/mpm-pattern.md](doc/mpm-pattern.md) | How SideFX builds the MPM solver family, and how BioGrowth maps onto it |
| [doc/todo.md](doc/todo.md) | Roadmap |
| [doc/changelog.md](doc/changelog.md) | One line per landed feature |
| [doc/archive/](doc/archive/) | Original per-feature plans and retired mechanisms |

## Repository layout

```
hou/
  biogrowth.hiplc                          Lab scene — the code lives in its node snippets
  package/                                 Houdini package root (goes on HOUDINI_PATH)
    biogrowth.json                         Package file template
    ocl/include/biogrowth/biogrowth.cl     Shared OpenCL helpers — #include <biogrowth/biogrowth.cl>
    networks/biogrowth_kit.cpio            The kit: the six bg_* nodes, published from the lab
    toolbar/biogrowth.shelf                Tab menu tools: Import / Publish BioGrowth Kit (no shelf tab)
    scripts/python/biogrowth_kit.py        Their code
  scripts/ocl/include/                     Generic OpenCL libraries used by the lab scene's setup kernels
  scripts/ocl/refs/                        OpenCL reference snippets (binding patterns)
  scripts/vex/                             Generic VEX libraries
```

Kernels and wrangles live in node snippets — in the lab `.hiplc`, and in the kit that Import loads into other scenes. The package's include is shared by all of them.

**Changing BioGrowth.** The lab scene is the master, and the kit must always match it — Publish only works from the saved lab, in `/obj/SCA`:
1. On a work branch, edit the `bg_*` nodes in the lab, save.
2. In `/obj/SCA`, Tab → *Publish BioGrowth Kit*.
3. Commit the `.hiplc` and the `.cpio` together.

An improvement found in a shot scene: copy the changed nodes into the lab (copy / paste works between Houdini sessions), then follow the steps above. Projects read the package live, so keep the repo on `develop` while they use it.

## Houdini package

`hou/package/` is added to `HOUDINI_PATH`, so kernels in any project can `#include <biogrowth/biogrowth.cl>`, and SOP networks get the Tab entries *BioGrowth → Import BioGrowth Kit / Publish BioGrowth Kit*.

**What it changes.** Nothing in the Houdini install. One small JSON file in your user preferences sets one environment variable (`BIOGROWTH`) and appends one folder to `HOUDINI_PATH`. The folder holds the OpenCL include, the kit file, and the two Tab menu tools with their Python module — no shelf tab, no startup scripts, nothing executed at launch: the tools' code runs only when you pick them. Scenes that don't use BioGrowth never read it.

### Install

1. Copy `hou/package/biogrowth.json` into your user packages folder, e.g. `%APPDATA%/SideFX/houdini22.0/packages/` (create `packages/` if missing).
2. In the copied file, set `BIOGROWTH` to where `hou/package` lives on this machine (forward slashes).
3. Restart Houdini — packages load at startup only.

```bash
mkdir -p "$APPDATA/SideFX/houdini22.0/packages" && cp hou/package/biogrowth.json "$APPDATA/SideFX/houdini22.0/packages/"
```

**Check it loaded** (Python Shell): `hou.getenv("BIOGROWTH")` prints the package path.

**Try without installing** — one session, nothing written to your preferences:

```bash
HOUDINI_PACKAGE_DIR="<repo>/hou/package" "<Houdini install>/bin/houdini"
```

**Uninstall** — delete `biogrowth.json` from the packages folder and restart Houdini. The Tab entries disappear, and scenes using BioGrowth fail to compile their kernels (include not found); nothing else is affected.

### Troubleshooting

- **`'biogrowth/biogrowth.cl' file not found`** — the package isn't loaded: check `hou.getenv("BIOGROWTH")`. If empty, the JSON isn't in the packages folder of *this* Houdini version, or Houdini wasn't restarted. If set, check it points at the folder that contains `ocl/`.
- **An error still shows an old include after editing kernels** — edits inside the SOP Solver don't dirty its cache: press *Reset Simulation* on the solver.
- **Package silently ignored** — validate the JSON (`python -m json.tool biogrowth.json`); start Houdini with `HOUDINI_PACKAGE_VERBOSE=1` to print package loading messages.
- **New Houdini version, another machine, a render farm** — preferences are per version and per machine: install the JSON there, with `BIOGROWTH` pointing at the local path.

## Status

Every rule listed above has landed, with the output contract, canonical units, the heightfield ground and the Import / Publish kit. Next: the first production use in another project, then a full render setup (cache, Karma, MaterialX) — see the [roadmap](doc/todo.md).

## Requirements

- Houdini 22 with an OpenCL device (GPU recommended).
- Optional: an external code editor linked to Houdini, to edit node snippets with hot reload — [SideFX Labs](https://www.sidefx.com/products/sidefx-labs/) ships the link for VS Code.

## License

[MIT](LICENSE) © 2026 Nicolas Mars
