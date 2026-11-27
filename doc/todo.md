# TODO

Pending work only. Shipped features: [changelog.md](changelog.md). Per-rule reference: [network.md](network.md).

## Roadmap (in order)

### 1. `sim_scale` — preset portability (do with 2)
Scale *correctness* is fixed (Murray on float atomics, `branch_radius` in world units — see changelog). What remains is portability: canonical units in, world out, so one preset works on a perfume bottle and a tree. Notes: SDF VDB *values* need `× s` (Transform SOP only rescales the grid transform — verify); unit-bearing parms: lengths `step_size`, `perception_radius`, `kill_radius`, `base_radius`, `avoid_range`, `surface_band`, `surface_range`, `target_iso`, `senescence_max_arc`; speeds `max_speed`, `lateral_speed_init`; accelerations every `*_strength`; `allometric_k` (unit `length^(1−exp)`).

### 2. HDA 1.0 — biogrowth in other projects
- **Package** (landed, `hou/package/`): HDAs go in `hou/package/otls/` and load in any project with the package installed.
- **Five HDAs, the SOP-solver pattern of MPM / FLIP / Vellum** (sources → objects → solver → surface), tab-menu labels "BioGrowth Seeds / Attractors / Objects / Solver / Surface" under a BioGrowth submenu:

  | HDA | MPM / FLIP analogue | Contents |
  |---|---|---|
  | `bg_seeds` | MPM Source | `set_seed`; modes: points, from heightfield mask (see 3) |
  | `bg_attractors` | MPM Source | scatter + `set_attractor`; **emission once / per frame** (replaces the `switchif` frame-1 gate, opens streaming attractors); from heightfield mask |
  | `bg_objects` | MPM Collider / FLIP Collide | everything that steers, by **role menu**: collider (`collision_sdf` + `response_type`), avoid (`avoid_sdf` + `avoid_weight`), surface-follow (`surface_sdf`), density, light (`light_dir` + `irradiance`), damage (`damage_field`); **static / animated** toggle (static caches the VDB once — replaces the manual `F1_prevent_recompute_vdb` timeshift); role defaults: narrow band for colliders, wide band for avoid, voxel size tied to `step_size`; **from heightfield** mode (see 3) |
  | `bg_solver` | MPM Solver | SOP Solver + split + output contract (`bg_output`: subtree passes, shading attributes, internal attributes stripped) + scale in/out; presets per look (vine, root, tree) |
  | `bg_surface` | MPM Surface / Particle Fluid Surface | offset_lateral_start → polypath → resample → smooth → Orientation Along Curve (`N` tangent + `up`) → sweep → arc-length UVs; non-round sections (below); watertight option (see 5) |

- **`bg_surface` — non-round sections** (branches shouldn't end up perfect tubes). Everything hangs on a stable per-point frame (`N` tangent + `up`, parallel-transported — no flips, no twist), which Sweep reads together with vec3 `scale` (Transform Using Curve Point Attributes):
  - **Elliptical / flattened**: `scale = (sx, sy, 1)` per point. Flatten on contact from the solver's `contact` / `contact_N` (see 4: `up = contact_N`, `sy = flatten`); authored ovality from shading attributes (e.g. by `depth01`, `dist_root01`).
  - **Flares**: radius multiplier near the root and at junctions (buttress roots, branch collars) from `dist_root` / `dist_branch`.
  - **Custom profiles**: Sweep's cross-section input with several profiles (lobed, fluted roots) picked per curve through its `variant` attribute, e.g. hashed from `branch_id`.
  - **Surface detail**: displacement after the sweep from the arc-length UVs (bark), geometry or shader side.

- **`bg_objects` removes the silent-failure class**: every VDB bind is `optional`, so a misnamed field today makes its rule a silent no-op. Artists pick a role; the HDA writes the names and companion fields.
- **Three solver inputs**: seeds / attractors / objects. Users just merge `bg_objects` outputs; `bg_solver` sorts the VDBs by name onto the two internal buses (constraints, collision) and combines same-role fields — SDF union (min) for `*_sdf`, sum for `light_dir`, max for the scalar fields. Kernels unchanged; the bus separation stays internal.
- **Public API = the output contract** (landed — see [network.md](network.md#output-contract-public)) + `bg_objects` roles / VDB names + HDA parms. Internal attributes can still change.
- **Dev / publish split.** Develop unlocked in `hou/biogrowth.hiplc`; publish = bump HDA version + Python shelf tool that dumps every snippet to `hou/scripts/{ocl,vex}/sop/` plus a `_network.md` node graph (`parm("snippet").eval()`, `inputs()`/`outputs()`, `parmTemplateGroup()`). Replaces hand-synced tracking copies (drifted, see Housekeeping) and gives new sessions a cold-start view without the .hip.
- **Versioning.** Breaking schema change → new type version (`::2.0`); git tag on `develop` per release.

### 3. Heightfield driver
Drive growth from terrain: roots/vines crawling on or under ground, terrain masks steering growth. A **"from heightfield" mode on `bg_objects`, `bg_seeds` and `bg_attractors`** (see 2), whose output is the existing fields — zero kernel change:
- `height` → SDF in a VDB band around the terrain: `sdf = (P.y − h(x,z)) / sqrt(1 + |∇h|²)` (first-order distance, no polygon conversion). Routed to `surface_sdf` (crawl), `collision_sdf` (stay above / below ground — sign flip), `avoid_sdf`.
- Mask layers → scalar VDBs extruded vertically with a height falloff: `density`, `irradiance`, `damage_field`, `avoid_weight`, `response_type`.
- Seeds + attractors scattered from masks (attractors in a shell above or below the surface).
- Later, if VDB memory bites on large terrains: sample the 2D height layer natively in-kernel (`#bind volume`) — exact surface, no 3D voxelization.

Can be prototyped as a subnet in a scene now and folded into the HDAs' modes later.

### 4. Collision hook — impulse damage + contact
`apply`'s collision stage already computes `push` and the surface normal. Add `damage += impulse_gain × max(0, push − impulse_threshold)` — the last missing damage source (wall hits shed branches). From the same hook write `f@contact` (0–1) and `v@contact_N` (surface normal), consumed by:
- **Flattened sections** in `bg_surface`: where a branch rests on a surface, `up = contact_N` and `scale = (1, flatten, 1)` → the tube squashes into an ellipse against the ground (roots on rock, vines on walls). Sweep reads `up` / `scale` per point (Transform Using Curve Point Attributes); round everywhere else.
- A thigmotropism velocity modifier (tendril wrap).

### 5. Watertight Y-junctions
Option on `bg_surface`: sweep → VDB from Polygons → Convert VDB (+ smooth). Hero renders only (cost scales with voxel res). Default stays direct sweep + `offset_lateral_start`.

### 6. Mechanical era (downstream deformer)
Gravity sag, wind, snow load on finished polylines — never inside the growth solver. Try Vellum Hair first (native; per-point stiffness from `pscale` + `age`; root pinned) before a custom Cosserat / PBD solver. Design notes: [archive/biogrowth-plan.md](archive/biogrowth-plan.md#mechanical-deformation--downstream-pass-not-part-of-the-sca-solver).

## Housekeeping
- **Tracking copies drifted.** `hou/scripts/ocl/sop/` misses `vdb_avoid`, `apply`, `allometric`, `senescence`, `branch_autonomy`, `damage_growth`; `biogrowth_integrate.cl` is still the pre-split fused version. Re-export now, or let the publish tool (3) do it.
- `bg_output`: drop the empty `attractors` group carried from `split_attractors` (Group Delete after `strip_internal`).
- `tree_passes` is two serial VEX loops over all points — move to OpenCL if it shows in the profiler at high node counts.

## Decisions
- **Parm units: canonical** (decided 2026-11-27). The user sets only `base_radius` in world units; every other length is relative to it, so presets work at any scene size. Implemented through `sim_scale` (item 1) inside `bg_solver`.

## Next rules (after HDA 1.0) — from [state-of-the-art.md](state-of-the-art.md)
- **Self-shading → emergent self-pruning** (first). Today light is only authored, so it can't know where the tree's own branches are. Optional rule, multiplies authored light instead of replacing it (off = today's behaviour):
  1. *Splat* — young nodes (where foliage would be) add occupancy into a coarse voxel grid, one atomic per node.
  2. *Propagate* — sweep the grid along `light_dir` with attenuation + lateral spread (Pałubicki 2009 shadow pyramid as a sweep; OpenCL precedent Kohek & Strnad 2015).
  3. *Consume* — `branch_autonomy` reads `irradiance × transmittance`: shaded interior / lower branches lose `light_credit` and stall → bare interiors, outward crowns, branches avoiding each other's shade. Optional: phototropism toward least shadow.

  Starved branches **freeze**, never delete (split-streams invariant) — the "pruning" shows in shading through the `dead` mask of the output contract. Real shedding would need ptnum-preserving subtree deletion — separate work. Big value for trees / bushes / dense canopies, little for vines, none for roots.
- **Climbing adhesion** — attach / detach on surfaces (Hädrich 2017), built on the collision-hook contact of 4.
- **Soil resources for roots** — resource-gradient VDBs (water / nutrients, Rhizomorph 2023) through the heightfield driver of 3 onto the `density` bus.

## Later
- Velocity modifiers for the slot between `integrate` and `apply`: wind drag, viscosity.
- Streaming attractors: lift the `switchif1` frame-1 gate (animated attractor sources; dedup upstream of `merge_new_attractors`).
- Out of scope: LIGNUM-style carbon balance (would replace Murray with a full allocation model).
