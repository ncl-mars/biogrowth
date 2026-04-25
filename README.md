# BioGrowth

GPU-accelerated Space Colonization Algorithm (Runions 2007) in Houdini, running inside a SOP Solver with OpenCL `@KERNEL` nodes. Targets organic root / branch growth for offline rendering (advertising, luxury goods) — not realtime. Scale target: 5–10M attractors on an RTX 4090.

## What it does

A seed point grows into a branching polyline tree through a swarm of attractor points. Each frame:

1. Attractors pick the closest tree-node in their perception radius (winner-take-all, via a uniform grid).
2. Tip nodes integrate under accumulated force (attract + tropism + VDB contributors + self-collide) using semi-implicit Euler. Avoid / collision / McMahon allometric limit are fused into the same kernel.
3. Interior nodes accumulate pull into `lateral_pressure`; when it crosses a threshold (modulated by vigor + apical dominance) they spawn a side-branch. Lateral orientation comes from phyllotaxis (golden-angle azimuth) + Leonardo (force-balance pitch) when enabled, with per-node cap on how many laterals a single node can emit.
4. When a tip has traveled `step_size` of arc length, topology spawns a child; the parent becomes an interior node and freezes.
5. Murray's rule propagates radii tips → root (`r_parent^p = Σ r_child^p`) one hop per frame, with optional gravity-biased reaction-wood thickening.
6. Apical dominance flows child → parent one hop per frame, suppressing lateral sprouting on young wood near active leaders (reiteration emerges for free when a leader dies).
7. Attractors within `kill_radius` of any tree-node are culled.

Only **tips** move under physics — interior geometry can never drift, so polyline coherence is preserved by construction.

## Repository layout

```
doc/                           Project documentation
  biogrowth-plan.md            Physics refactor plan (landed 2026-04-18)
  network.md                   Live SOP network + pipeline (canonical)
  physics.md                   Integrator survey (semi-implicit Euler decision)
  vdb-constraints.md           VDB force-contributor chain (landed Stages 1–4)
  vigor.md                     Depth-cycled grid filter + lateral pressure
  self-collide.md              27-cell tip repulsion with ancestor walk
  murray-rule.md               Tips-root radius propagation (r_parent^p = Σ r_child^p)
  sweep-meshing.md             Per-frame tube meshing outside the solver
  allometric.md                McMahon length limit (L_max = k × r^exp)
  reaction-wood.md             Gravity-biased Murray thickening
  apical-dominance.md          Auxin-like suppression, topology threshold consumer
  biological-rules.md          Candidate rules inventory + rankings
  acc-int-atomic-revival.md    Cross-point int fixed-point accumulator recipe
  optimization.md              Retired optimizations (grid_dirty, stall_frames, …)
  todo.md                      Short-term tasks + landed log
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
    → grid_bounds → grid_count → prefix_sum → grid_scatter      (uniform grid rebuild)
    → attract                                                   (attractors pick a tree-node)
    ┌── SPLIT (tree-only ∥ attractor-only) ─────────────────────┐
    │  [tree-only stream]                                        │
    │   → surface / density / photo / self_collide              │
    │   → integrate                  (fused avoid + collision   │
    │                                 + vigor + allometric +    │
    │                                 branch autonomy)          │
    │   → murray_propagate → murray_finalize                    │
    │   → dominance_step  → dominance_finalize                  │
    │   → topology                   (appends children at end   │
    │                                 of tree-stream ptnums)    │
    │  [attractor-only stream]                                   │
    │   → cull                       (cross-input bind to       │
    │                                 tree-stream P)            │
    │   → blast_unactive             (group: active==0 &&       │
    │                                 is_attractor==1)          │
    └── MERGE (tree first, attractors second) ──────────────────┘
    → del_grid_attr
```

See [doc/network.md](doc/network.md) for the full node-by-node breakdown, attribute schema, and force-contract rules.

## Status

- **Branch `develop`** — physics, VDB contributors (avoid / collision / surface / density / photo), vigor, self-collide, Murray, sweep meshing, allometric, phyllotaxis + per-node lateral cap + Leonardo pitch, reaction wood, apical dominance, branch autonomy all landed. **Split-streams refactor (2026-04-25)** removed the entire stable-id machinery and unlocked 800k tree_nodes per frame in ~1 second.
- **Next candidates** — damage accumulator (event bus composing with dominance + Murray + cull for reiteration / dieback), `arc_total_since_seed` for length-based tuning curves. See [doc/todo.md](doc/todo.md) and [doc/biological-rules.md](doc/biological-rules.md).

## Requirements

- Houdini 20+ with OpenCL enabled.
- [HoudiniExpressionEditor](https://github.com/Aaron-M/HoudiniExpressionEditor) addon (optional but recommended — used for editing snippets in an external IDE).
