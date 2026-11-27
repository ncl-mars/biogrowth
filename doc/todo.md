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
- **Public API = attribute schema + bus VDB names.** Freeze naming before 1.0 — renaming after other projects depend on it breaks them. Candidates: `velocity → v`, `branch_radius → pscale` (kills `set_pscale`), shorter accumulator names.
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

## Later
- Velocity modifiers for the slot between `integrate` and `apply`: wind drag, viscosity.
- Streaming attractors: lift the `switchif1` frame-1 gate (animated attractor sources; dedup upstream of `merge_new_attractors`).
- Out of scope: LIGNUM-style carbon balance (would replace Murray with a full allocation model).
