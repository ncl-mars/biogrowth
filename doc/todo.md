# TODO

Pending work only. Shipped features: [changelog.md](changelog.md). Per-rule reference: [network.md](network.md).

## Roadmap (in order)

### 1. Portable include paths
Every kernel does `#include "$HIP/scripts/ocl/include/biogrowth.cl"`, which breaks as soon as a scene lives in another project folder. Ship a Houdini package (`hou/packages/biogrowth.json`) that sets `BIOGROWTH=<repo>/hou` and prepends it to `HOUDINI_PATH`; switch every include to `$BIOGROWTH/scripts/ocl/include/...`. Smallest step, prerequisite for 2–4.

### 2. Global simulation scale factor (mandatory)
Radius laws break at small world sizes. Concretely, `murray_propagate` pushes `(int)(r^p × BG_MURRAY_SCALE + 0.5)`: at r = 0.5 mm, p = 2 → `2.5e-7 × 1e4` rounds to 0 → `murray_acc` stays 0 → finalize skips → parents pinned at spawn radius. Same family: SDF bands (`surface_band`, `avoid_range`), `1e-6` epsilons in kernels, VDB voxel sizes, allometric `k·r^exp`.

- **Scale-in / scale-out** wrapped around the solver (inside the HDA, see 3): transform seed + attractors + bus VDBs by `s`, run, invert at output (`P`, `branch_radius`, `velocity`). SDF VDB *values* need `× s` too — Transform SOP only rescales the grid transform (verify).
- **Canonical unit = `base_radius`** (tip radius = 1), not the trunk. Murray only grows radii tips → root, so the tip is the smallest radius in the tree; anchoring there keeps every `r^p` well above the fixed-point quantum.
- **Murray accumulator → float atomics** (`atomic_cmpxchg` add loop; contention = direct children ≤ ~5, negligible). Int32 fixed-point also overflows on the trunk at p = 3 once trunk/tip > ~60 (`60³ × 1e4 ≈ 2.1e9`). Scaling fixes the bottom end, float atomics fix both. Dominance is unitless — unchanged.
- **Unit-bearing parms** (convert, or author in canonical units — see Decisions): lengths `step_size`, `perception_radius`, `kill_radius`, `base_radius`, `avoid_range`, `surface_band`, `surface_range`, `target_iso`, `senescence_max_arc`; speeds `max_speed`, `lateral_init_speed`; accelerations every `*_strength`; `allometric_k` (unit `length^(1−exp)`). Unitless: `damping`, exponents, curves, `taper_decay`, dominance, damage, light credit.

### 3. HDA 1.0 — biogrowth in other projects
- **Package** (from 1) auto-loads `hou/otls/` + includes in any project: one json pointer in the project's or user's `packages/`.
- **`biogrowth::solver`** — setup + SOP Solver + scale in/out. Four inputs = seed / attractors / constraints bus / collision bus (today's contract). Solver spare parms move to the HDA interface; HDA presets per look (vine, root, tree).
- **`biogrowth::mesh`** — polypath → resample → blur_radius → pscale → sweep (+ option from 6).
- **`biogrowth::heightfield`** — see 4.
- **Public API = attribute schema + bus VDB names + shading attributes** (see "Shading attributes" below). Freeze naming before 1.0 — renaming after other projects depend on it breaks them. Candidates: `velocity → v`, `branch_radius → pscale` (kills `set_pscale`), shorter accumulator names.
- **Dev / publish split.** Develop unlocked in `hou/biogrowth.hiplc`; publish = bump HDA version + Python shelf tool that dumps every snippet to `hou/scripts/{ocl,vex}/sop/` plus a `_network.md` node graph (`parm("snippet").eval()`, `inputs()`/`outputs()`, `parmTemplateGroup()`). Replaces hand-synced tracking copies (drifted, see Housekeeping) and gives new sessions a cold-start view without the .hip.
- **Versioning.** Breaking schema change → new type version (`::2.0`); git tag on `develop` per release.

### 4. Heightfield driver
Drive growth from terrain: roots/vines crawling on or under ground, terrain masks steering growth. Adapter HDA whose output is the existing buses — zero kernel change:
- `height` → SDF in a VDB band around the terrain: `sdf = (P.y − h(x,z)) / sqrt(1 + |∇h|²)` (first-order distance, no polygon conversion). Routed to `surface_sdf` (crawl), `collision_sdf` (stay above / below ground — sign flip), `avoid_sdf`.
- Mask layers → scalar VDBs extruded vertically with a height falloff: `density`, `irradiance`, `damage_field`, `avoid_weight`, `response_type`.
- Seeds + attractors scattered from masks (attractors in a shell above or below the surface).
- Later, if VDB memory bites on large terrains: sample the 2D height layer natively in-kernel (`#bind volume`) — exact surface, no 3D voxelization.

Independent of 2–3: can be prototyped as a subnet in a scene now and HDA-ified later.

### 5. Collision hook — impulse damage + contact
`apply`'s collision stage already computes `push`. Add `damage += impulse_gain × max(0, push − impulse_threshold)` — the last missing damage source (wall hits shed branches). Optionally write `f@contact` from the same hook to feed a thigmotropism velocity modifier (tendril wrap).

### 6. Watertight Y-junctions
Option on `biogrowth::mesh`: sweep → VDB from Polygons → Convert VDB (+ smooth). Hero renders only (cost scales with voxel res). Default stays direct sweep + `offset_lateral_start`.

### 7. Mechanical era (downstream deformer)
Gravity sag, wind, snow load on finished polylines — never inside the growth solver. Try Vellum Hair first (native; per-point stiffness from `branch_radius` + `birth_time`; root pinned) before a custom Cosserat / PBD solver. Design notes: [archive/biogrowth-plan.md](archive/biogrowth-plan.md#mechanical-deformation--downstream-pass-not-part-of-the-sca-solver).

## Housekeeping
- **Tracking copies drifted.** `hou/scripts/ocl/sop/` misses `vdb_avoid`, `apply`, `allometric`, `senescence`, `branch_autonomy`, `damage_growth`; `biogrowth_integrate.cl` is still the pre-split fused version. Re-export now, or let the publish tool (3) do it.
- `hou/scripts/ocl/include/vetiver.cl` is an empty stub (guard `__BIOGROWTH_E__`).

## Decisions pending
- **Parm units** — canonical (presets portable across projects; user only sets `base_radius` in world units) vs world units (HDA converts each unit-bearing parm). Recommended: canonical.
- **Attribute renames** before HDA 1.0 (see 3).

## Shading attributes — output contract (part of HDA 1.0, see 3)
BioGrowth is for technical artists who shade it themselves: the solver's job is to carry the right attributes, stable over time (no swimming as the tree grows), documented as public API.

Already carried, to expose / normalize: `birth_time` (age), `split_depth` (branch order), `branch_radius`, `arc_total_since_seed` (distance from root), `arc_total_since_lateral` (distance along branch), `damage`, `light_credit` (vitality), `dominance`, `is_tip`, `is_lateral_start`.

Candidates to add (pick):
- `branch_id` — per-branch id inherited on tip extension, new on lateral spawn → per-branch random variation.
- `dist_to_tip` — arc distance to the nearest downstream tip (tips → root min pass, Murray-style) → fresh-growth gradients near the front.
- `growth_rate` — tip speed when the node was laid down; `vitality` — product of the modifier growth factors at that moment → bark stretch / density, stress tint.
- Arc-length UVs — `u` from `arc_total_since_seed` (world units, continuous across junctions), `v` around the tube in the mesher → textures that don't stretch or swim.
- Normalized variants (`age01`, `depth01`, `radius01`…) computed at output, so shaders don't need scene-dependent ranges.
- `dead` — dead-wood mask from `light_credit` (and later self-shading) → fade / thin / dead-wood look for starved branches.

## Next rules (after HDA 1.0) — from [state-of-the-art.md](state-of-the-art.md)
- **Self-shading → emergent self-pruning** (first). Today light is only authored, so it can't know where the tree's own branches are. Optional rule, multiplies authored light instead of replacing it (off = today's behaviour):
  1. *Splat* — young nodes (where foliage would be) add occupancy into a coarse voxel grid, one atomic per node.
  2. *Propagate* — sweep the grid along `light_dir` with attenuation + lateral spread (Pałubicki 2009 shadow pyramid as a sweep; OpenCL precedent Kohek & Strnad 2015).
  3. *Consume* — `branch_autonomy` reads `irradiance × transmittance`: shaded interior / lower branches lose `light_credit` and stall → bare interiors, outward crowns, branches avoiding each other's shade. Optional: phototropism toward least shadow.

  Starved branches **freeze**, never delete (split-streams invariant) — the "pruning" shows in shading through the dead-wood mask (see Shading attributes). Real shedding would need ptnum-preserving subtree deletion — separate work. Big value for trees / bushes / dense canopies, little for vines, none for roots.
- **Climbing adhesion** — attach / detach on surfaces (Hädrich 2017), built on the collision-hook contact of 5.
- **Soil resources for roots** — resource-gradient VDBs (water / nutrients, Rhizomorph 2023) through the heightfield driver of 4 onto the `density` bus.

## Later
- Velocity modifiers for the slot between `integrate` and `apply`: wind drag, viscosity.
- Streaming attractors: lift the `switchif1` frame-1 gate (animated attractor sources; dedup upstream of `merge_new_attractors`).
- Out of scope: LIGNUM-style carbon balance (would replace Murray with a full allocation model).
