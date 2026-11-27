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
  constraints ───┼─→ SOP Solver (biogrowth) → tree_nodes → polypath → sweep → mesh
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
  biogrowth.hiplc                  Main scene
  scripts/ocl/include/biogrowth.cl Shared OpenCL helpers (grid, atomics, safe-normalize) — included at compile time
  scripts/ocl/sop/biogrowth_*.cl   Copies of the OpenCL node snippets
  scripts/vex/sop/biogrowth_*.vfl  Copies of the VEX wrangle snippets
```

The running code lives in node snippets inside the `.hiplc`. The files under `scripts/ocl/sop/` and `scripts/vex/sop/` are copies for review and version control; Houdini never loads them. Only `scripts/ocl/include/` is compiled in.

## Status

All rules above are landed on `develop`. Next: global scale factor, HDA packaging for use in other projects, heightfield-driven growth — see [doc/todo.md](doc/todo.md).

## Requirements

- Houdini 20+ with OpenCL enabled.
- [HoudiniExpressionEditor](https://github.com/Aaron-M/HoudiniExpressionEditor) (optional) — edit snippets in an external IDE with hot reload.
