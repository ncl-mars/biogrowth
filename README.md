# BioGrowth

GPU-accelerated Space Colonization Algorithm (Runions 2007) in Houdini, running inside a SOP Solver with OpenCL `@KERNEL` nodes. Targets organic root / branch growth for offline rendering (advertising, luxury goods) — not realtime. Scale target: 5–10M attractors on an RTX 4090.

## What it does

A seed point grows into a branching polyline tree through a swarm of attractor points. Each frame:

1. Attractors pick the closest tree-node in their perception radius (winner-take-all, via a uniform grid).
2. Tip nodes integrate under accumulated force (attract + tropism + future VDB contributors) using semi-implicit Euler.
3. When a tip has traveled `step_size` of arc length, topology spawns a child; the parent becomes an interior node and freezes.
4. Interior nodes that still get picked by attractors spawn side-branches (classical SCA branching).
5. Attractors within `kill_radius` of any tree-node, or stalled for `stall_frames`, are culled.

Only **tips** move under physics — interior geometry can never drift, so polyline coherence is preserved by construction.

## Repository layout

```
doc/                           Project documentation
  biogrowth-plan.md            Physics refactor plan (landed 2026-04-18)
  network.md                   Live SOP network + pipeline
  physics.md                   Integrator survey (semi-implicit Euler decision)
  vdb-constraints.md           Next: VDB force-contributor chain (Phase 2)
  optimization.md              Retired optimizations (grid_dirty, …)
  todo.md                      Short-term tasks
  existing_houdini_tools.md    Notes on native Houdini nodes we could leverage

hou/
  biogrowth_V2.hiplc           Current scene
  scripts/ocl/
    include/biogrowth.cl       Shared OCL helpers (atomics, grid, safe-normalize)
    sop/biogrowth_*.cl         Tracking copies of SOP OCL kernels
  scripts/vex/sop/
    biogrowth_*.vfl            Tracking copies of VEX wrangles
```

> **Note on tracking copies.** The actual code lives in node snippets inside `biogrowth_V2.hiplc`, edited through the [HoudiniExpressionEditor](https://github.com/Aaron-M/HoudiniExpressionEditor) addon via temp files in `%LOCALAPPDATA%\Temp\`. The files under `hou/scripts/ocl/sop/` and `hou/scripts/vex/sop/` are read-only mirrors for version control and review — they don't run.
>
> Real includes (that Houdini actually includes at compile time) live in `hou/scripts/ocl/include/`.

## Architecture in one diagram

```
Outside solver:
  seed → set_seed ─┐
                    ├─→ SOP Solver (biogrowth) → output
  attractors ──────┘

Inside solver (per frame):
  merge_new_attractors
    → grid_bounds → grid_count → prefix_sum → grid_scatter   (uniform grid rebuild)
    → attract                                                 (attractors pick a tree-node)
    → integrate                                               (tips step under force)
    → topology                                                (spawn children at arc-length)
    → cull                                                    (kill attractors)
    → del_unactive1 → blast_unactive → del_grid_attr
```

See [doc/network.md](doc/network.md) for the full node-by-node breakdown, attribute schema, and force-contract rules.

## Status

- **Branch `develop`** — physics refactor landed (semi-implicit Euler, tips-only integrator, interior branching). Runs 600k+ points at frame 175 in real interactive time at current scale.
- **Branch `feature/vdb-constraints`** — next phase: VDB force contributors (obstacle SDF repulsion, surface projection, density follow, phototropism) as a chain between `attract` and `integrate`. Plan: [doc/vdb-constraints.md](doc/vdb-constraints.md).

## Requirements

- Houdini 20+ with OpenCL enabled.
- [HoudiniExpressionEditor](https://github.com/Aaron-M/HoudiniExpressionEditor) addon (optional but recommended — used for editing snippets in an external IDE).
