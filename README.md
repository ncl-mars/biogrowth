# BioGrowth

GPU-accelerated Space Colonization (Runions et al. 2007) in Houdini, running inside a SOP Solver built from OpenCL `@KERNEL` nodes. Grows organic roots, vines and branches for offline rendering — advertising and luxury-goods work, not realtime. ~1 s/frame at 800k tree nodes on an RTX 4090; target 5–10M attractors.

## What it does

A seed grows into a branching polyline tree through a cloud of attractor points. Each frame:

1. **Attract** — every attractor pulls the closest tree node within its perception radius (winner-take-all over a uniform grid).
2. **Integrate** — tips sum their forces (attract, tropism, VDB fields, self-repulsion) and step their velocity with semi-implicit Euler. Interior nodes never move, so polylines stay coherent by construction.
3. **Modify** — a chain of growth factors scales tip velocity: allometric length limit, light debt, damage, senescence.
4. **Apply** — tips move; radius-aware collision keeps the tube surface off the SDF and stops, slides or bounces the tip.
5. **Thicken** — Murray's rule pushes radii tips → root, one hop per frame.
6. **Suppress** — apical dominance flows child → parent, holding back lateral buds near active leaders.
7. **Branch** — a tip that has travelled `step_size` spawns a child; an interior node whose accumulated pull crosses a threshold sprouts a lateral, oriented by phyllotaxis and Leonardo's rule.
8. **Cull** — attractors reached by the tree are removed.

## Biological rules

Each rule is a small, independently toggleable kernel or a one-line modulator on an existing one.

| Rule | Effect |
|---|---|
| Vigor | Deep lineages see attractors less often and need more pull to branch — the growth frontier dominates. |
| Apical dominance | Auxin-like suppression flows from tips toward the root; lose a leader and dormant buds below wake up. |
| Murray's rule | Parent radius from its children: `r_parent^p = Σ r_child^p` (p = 2 pipe model, p = 3 Murray). |
| Reaction wood | Drooping branches thicken their ancestors more than vertical ones. |
| Allometric limit | McMahon scaling `L_max = k·r^(2/3)` — thin branches stop growing early. |
| Senescence | Long lineages slow and freeze. |
| Branch autonomy | Shaded branches lose light credit and stall. |
| Phyllotaxis + Leonardo | Golden-angle spiral azimuth; branching pitch from force balance `cos θ = (r_lat / r_parent)²`. |
| Damage | Event bus (VDB-painted or scripted) feeding dominance, Murray, growth and light credit — breakage, dieback, reiteration. |
| Self-collide | Tips repel nearby non-kin nodes. |

Scene control comes through two VDB buses: a **constraints bus** (avoid, surface-follow, density, light direction, irradiance, damage) and a **collision bus** (hard SDF with per-region response).

## Architecture

```
Outside solver:
  seed ──────────┐
  attractors ────┤
  constraints ───┼─→ bg_solver → bg_output (output contract) → bg_surface (frames → sweep → UVs) → mesh
  collision ─────┘

Inside solver (per frame):
  merge_new_attractors
    → grid_bounds → grid_count → prefix_sum → grid_scatter     (uniform grid rebuild)
    → attract                                                  (attractors pick a tree node)
    ┌── SPLIT (tree-only ∥ attractor-only) ───────────────────────────┐
    │  tree-only:                                                      │
    │   → damage_field → damage_propagate                             │
    │   → avoid / surface / density / photo / self_collide   (forces) │
    │   → integrate                                (force → velocity) │
    │   → allometric → branch_autonomy → damage_growth → senescence   │
    │   → apply                         (velocity → P + collision)    │
    │   → murray_propagate → murray_finalize                          │
    │   → dominance_step  → dominance_finalize                        │
    │   → interior_collision_snap          (push thickened nodes out) │
    │   → topology                       (append-only child spawning) │
    │  attractor-only:                                                 │
    │   → cull → blast_unactive                                        │
    └── MERGE (tree first) ───────────────────────────────────────────┘
    → del_grid_attr
```

Tree-node point numbers never change: topology only appends, and the tree stream is merged first. `parent_id` is a plain point number, valid for the life of the tree.

## Documentation

```
doc/
  network.md           Canonical reference: pipeline, biological rules, schema, force contract, parms
  todo.md              Roadmap and pending work
  changelog.md         One line per landed feature
  state-of-the-art.md  Survey of growth tools and research vs BioGrowth (2026-11)
  archive/             Original per-feature plans and retired mechanisms (historical)
```

## Repository layout

```
hou/
  biogrowth.hiplc                          Main scene
  package/                                 Houdini package root (goes on HOUDINI_PATH)
    biogrowth.json                         Package file template
    ocl/include/biogrowth/biogrowth.cl     Shared OpenCL helpers (grid, atomics, ground) — #include <biogrowth/biogrowth.cl>
  scripts/ocl/include/                     Generic OpenCL libraries used by the lab scene's setup kernels ($HIP includes)
  scripts/ocl/refs/                        OpenCL reference snippets (binding patterns)
  scripts/vex/                             Generic VEX libraries
```

The running code lives in node snippets inside the `.hiplc` — there are no separate copies to keep in sync. Only the package's `ocl/include/` is shared across projects.

## Houdini package

BioGrowth ships as a [Houdini package](https://www.sidefx.com/docs/houdini/ref/plugins.html): `hou/package/` is added to `HOUDINI_PATH`, so kernels in any project can `#include <biogrowth/biogrowth.cl>`.

**What it changes.** Nothing in the Houdini install. One small JSON file in your user preferences sets one environment variable (`BIOGROWTH`) and appends one folder to `HOUDINI_PATH`; Houdini's own paths are untouched. The folder only holds `ocl/include/biogrowth/` — no startup scripts, no shelf tools, nothing executed at launch. Scenes that don't include `<biogrowth/biogrowth.cl>` never read it.

### Install

1. Copy `hou/package/biogrowth.json` into your user packages folder, e.g. `%APPDATA%/SideFX/houdini22.0/packages/` (create `packages/` if missing).
2. In the copied file, set `BIOGROWTH` to where `hou/package` lives on this machine (forward slashes).
3. Restart Houdini — packages load at startup only.

```bash
mkdir -p "$APPDATA/SideFX/houdini22.0/packages" && cp hou/package/biogrowth.json "$APPDATA/SideFX/houdini22.0/packages/"
```

**Check it loaded** (Python Shell): `hou.getenv("BIOGROWTH")` prints the package path, and it appears in `hou.houdiniPath()`.

**Try without installing** — one session, nothing written to your preferences:

```bash
HOUDINI_PACKAGE_DIR="D:/Spec/BioGrowth/hou/package" "/c/Program Files/Side Effects Software/Houdini 22.0.368/bin/houdini.exe"
```

### Uninstall / rollback

Delete `biogrowth.json` from the packages folder and restart Houdini — you are exactly back to before. Scenes using BioGrowth will then fail to compile their kernels (include not found); nothing else is affected.

```bash
rm "$APPDATA/SideFX/houdini22.0/packages/biogrowth.json"
```

### Troubleshooting

- **`'biogrowth/biogrowth.cl' file not found`** — the package isn't loaded: check `hou.getenv("BIOGROWTH")`; if empty, the JSON isn't in the packages folder of *this* Houdini version, or Houdini wasn't restarted. If set, check the path points at the folder that contains `ocl/`.
- **Error still shows the old `$HIP/...` include after editing kernels** — stale: edits inside the SOP Solver don't dirty its cache. Press *Reset Simulation* on the solver (or reopen the scene).
- **Package silently ignored** — validate the JSON (`python -m json.tool biogrowth.json`); start Houdini with `HOUDINI_PACKAGE_VERBOSE=1` to print package loading messages to the console.
- **New Houdini version** — user preferences are per version (`houdini22.0`, `houdini22.5`, …): copy the JSON into the new version's `packages/` folder.
- **Moved the repo / another machine or render farm** — install the JSON there and update `BIOGROWTH` to the local path.

## Status

All rules above are landed on `develop`, with a public output contract for shading and canonical units (one preset works at any scene size). An optional heightfield ground is native to the solver (roots following terrain: collision, hug, downhill, flow; attractors scattered from a map). Next: use in other projects (Import / Publish), a full render setup — see [doc/todo.md](doc/todo.md).

## Requirements

- Houdini 20+ with OpenCL enabled.
- [HoudiniExpressionEditor](https://github.com/Aaron-M/HoudiniExpressionEditor) (optional) — edit snippets in an external IDE with hot reload.
