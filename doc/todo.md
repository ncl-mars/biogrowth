# TODO

Pending work only. Shipped features: [changelog.md](changelog.md). Per-rule reference: [network.md](network.md).

## Roadmap (in order)

**No HDA for now** (decided 2026-11-27). BioGrowth stays a set of scene subnets in `hou/biogrowth.hiplc` — the master lab scene — used in other projects on this PC through the package and Import / Publish, and it evolves through that use. The HDA family comes once the interface is stable (see Later).

### 1. Canonical units, in place
Directly on the Solver SOP's parameters — no wrapper. The panel shows canonical values; `base_radius` (tip radius) stays the only world-unit parameter, so one preset works on a perfume bottle and on a tree. A script rewrites the channel expressions the kernels use to read parameters (`ch("../../../step_size")` → `ch("../../../step_size") * ch("../../../base_radius")`): geometry and VDBs stay in world units — no scale in / out, no VDB value rescaling. Parameters stay on the Solver SOP, so changing them still resets the sim.

| Kind | Parameters | World value |
|---|---|---|
| lengths | `step_size`, `perception_radius`, `cell_size`, `kill_radius`, `senescence_max_arc`, `surface_band`, `avoid_range`, `surface_range`, `target_iso`, `lateral_base_threshold` (accumulates speed) | × r |
| speeds | `max_speed`, `lateral_speed_init` | × r |
| accelerations | `attract_strength`, `tropism_strength`, `avoid_strength`, `self_collide_strength`, `surface_strength`, `density_strength`, `photo_strength` | × r |
| special | `allometric_k` | × r^(1−exp) |
| | `density_reference_mag` | ÷ r |
| unitless | everything else | unchanged |

Readers outside the solver need world values too: `bg_output/contract` (`max_speed`) and `bg_surface/uv_from_dist_root` (`base_radius`, already world). Must reproduce the current look exactly (today's scene: `step_size` 0.00125 → 4 tip radii, `perception_radius` 0.025 → 80).

### 2. Heightfield driver — the key constraint for roots
Drive growth from terrain: roots / vines crawling on or under ground, terrain masks steering growth. A scene subnet now (a mode of `bg_objects` / `bg_seeds` / `bg_attractors` once the HDAs exist), whose output is the existing fields — zero kernel change:
- `height` → SDF in a VDB band around the terrain: `sdf = (P.y − h(x,z)) / sqrt(1 + |∇h|²)` (first-order distance, no polygon conversion). Routed to `surface_sdf` (crawl), `collision_sdf` (stay above / below ground — sign flip), `avoid_sdf`.
- Mask layers → scalar VDBs extruded vertically with a height falloff: `density`, `irradiance`, `damage_field`, `avoid_weight`, `response_type`.
- Seeds + attractors scattered from masks (attractors in a shell above or below the surface).
- Later, if VDB memory bites on large terrains: sample the 2D height layer natively in-kernel (`#bind volume`) — exact surface, no 3D voxelization.

### 3. One objects input
Kernels bind VDBs by name, so every field can arrive in one stream: merge everything into solver input 2 and point `import_collisions` at input 2; input 3 goes away. Name-based binds already prevent a field reaching the wrong kernel (the reason for the two buses).

### 4. Use in other projects (no HDA)
- **Package** per user (`%APPDATA%/SideFX/houdini22.0/packages/biogrowth.json` → repo `hou/package/`) — live: every project compiles against the repo's `biogrowth.cl` on the checked-out branch.
- **Shelf tools** in the package (`hou/package/toolbar/`): **Import** pastes the current BioGrowth network (seeds, attractors, solver, output, surface) from a saved network file in the repo; **Publish** saves improved nodes back — improvements made on a shot flow back into the master. Until then: File → Merge from `biogrowth.hiplc`.
- **Keep `biogrowth.cl` backward compatible** — add helpers, never rename / remove: kernels live inside each scene, older scenes must keep compiling. Finished shots render from caches.
- **Decouple sources from the solver** on the way: `bg_seeds` reads `base_radius` / `light_credit_grace` from the solver (`sim_path`), and `set_seed` / `set_attractor` initialize solver-internal attributes. The solver should own its schema; sources only produce points.

### 5. Render all the way through
- **Cache** after `OUT_tree_nodes` (File Cache, points only — the solver is ~1 s/frame at scale); mesh and lookdev from the cache.
- **Karma / Solaris**: the mesh carries `uv`, `v` (velocity blur on growing tips) and the output contract as primvars — `age`, `dist_root`, `dist_to_tip`, `vitality`, `dead`, `branch_id`; detail `max_*` arrive as constant primvars.
- **MaterialX**: young → mature colour, bark along v (`dist_root`), dead wood, per-branch variation from `branch_id`. Optional constant texel density: u × `pscale / base_radius`.

### 6. Collision hook — impulse damage + contact
`apply`'s collision stage already computes `push` and the surface normal. Add `damage += impulse_gain × max(0, push − impulse_threshold)` — the last missing damage source (wall hits shed branches). From the same hook write `f@contact` (0–1) and `v@contact_N` (surface normal), consumed by:
- **Flattened sections** in `bg_surface` (see below): where a branch rests on a surface, `up = contact_N` and `scale = (1, flatten, 1)`.
- A thigmotropism velocity modifier (tendril wrap).

### 7. Watertight Y-junctions
Option in `bg_surface`: sweep → VDB from Polygons → Convert VDB (+ smooth). Hero renders only (cost scales with voxel res). Default stays direct sweep + `offset_lateral_start`.

### 8. Mechanical era (downstream deformer)
Gravity sag, wind, snow load on finished polylines — never inside the growth solver. Try Vellum Hair first (native; per-point stiffness from `pscale` + `age`; root pinned) before a custom Cosserat / PBD solver. Design notes: [archive/biogrowth-plan.md](archive/biogrowth-plan.md#mechanical-deformation--downstream-pass-not-part-of-the-sca-solver).

## `bg_surface` — non-round sections
Branches shouldn't end up perfect tubes. Everything hangs on the stable per-point frame (`frames`: `N` tangent + `up`, parallel-transported — no flips, no twist), which Sweep reads together with vec3 `scale` (Transform Using Curve Point Attributes):
- **Elliptical / flattened**: `scale = (sx, sy, 1)` per point. Flatten on contact from the collision hook (6); authored ovality from the contract (e.g. by `split_depth`, `dist_root`).
- **Flares**: radius multiplier near the root and at junctions (buttress roots, branch collars) from `dist_root` / `dist_branch` — deliberate, unlike the removed radius blur.
- **Custom profiles**: Sweep's cross-section input with several profiles (lobed, fluted roots) picked per curve through its `variant` attribute, e.g. hashed from `branch_id`.
- **Surface detail**: displacement after the sweep from the arc-length UVs (bark), geometry or shader side.

## Housekeeping
- **Delete the drifted tracking copies** (`hou/scripts/ocl/sop/`, `hou/scripts/vex/sop/`): the `.hiplc` is readable directly, and the code shouldn't be visible on the remote. Update the README layout when doing it.
- `bg_output`: drop the empty `attractors` group carried from `split_attractors` (Group Delete after `strip_internal`).
- `tree_passes` is two serial VEX loops over all points — move to OpenCL if it shows in the profiler at high node counts.

## Decisions
- **Parm units: canonical** (2026-11-27) — only `base_radius` in world units; done in place on the Solver SOP (item 1).
- **No HDA for now** (2026-11-27) — rules are still evolving, and an HDA would slow the snippet hot-reload loop. Revisit once the interface is stable.

## Next rules (after the render setup) — from [state-of-the-art.md](state-of-the-art.md)
- **Self-shading → emergent self-pruning** (first). Today light is only authored, so it can't know where the tree's own branches are. Optional rule, multiplies authored light instead of replacing it (off = today's behaviour):
  1. *Splat* — young nodes (where foliage would be) add occupancy into a coarse voxel grid, one atomic per node.
  2. *Propagate* — sweep the grid along `light_dir` with attenuation + lateral spread (Pałubicki 2009 shadow pyramid as a sweep; OpenCL precedent Kohek & Strnad 2015).
  3. *Consume* — `branch_autonomy` reads `irradiance × transmittance`: shaded interior / lower branches lose `light_credit` and stall → bare interiors, outward crowns, branches avoiding each other's shade. Optional: phototropism toward least shadow.

  Starved branches **freeze**, never delete (split-streams invariant) — the "pruning" shows in shading through the `dead` mask of the output contract. Real shedding would need ptnum-preserving subtree deletion — separate work. Big value for trees / bushes / dense canopies, little for vines, none for roots.
- **Climbing adhesion** — attach / detach on surfaces (Hädrich 2017), built on the collision-hook contact (6).
- **Soil resources for roots** — resource-gradient VDBs (water / nutrients, Rhizomorph 2023) through the heightfield driver (2) onto the `density` field.

## Later
- **HDA family**, once the interface is stable — five HDAs on the SOP-solver pattern of MPM / FLIP / Vellum (sources → objects → solver → surface), tab-menu labels "BioGrowth Seeds / Attractors / Objects / Solver / Surface" under a BioGrowth submenu, in `hou/package/otls/`:

  | HDA | MPM / FLIP analogue | Contents |
  |---|---|---|
  | `bg_seeds` | MPM Source | seed points; from heightfield mask |
  | `bg_attractors` | MPM Source | scatter; **emission once / per frame** (replaces the `switchif` frame-1 gate, opens streaming attractors); from heightfield mask |
  | `bg_objects` | MPM Collider / FLIP Collide | everything that steers, by **role menu**: collider (`collision_sdf` + `response_type`), avoid (`avoid_sdf` + `avoid_weight`), surface-follow (`surface_sdf`), density, light (`light_dir` + `irradiance`), damage (`damage_field`); **static / animated** toggle (replaces the manual `F1_prevent_recompute_vdb` timeshift); role defaults: narrow band for colliders, wide band for avoid, voxel size tied to `step_size`; from heightfield mode |
  | `bg_solver` | MPM Solver | the Solver SOP + output contract + presets per look (vine, root, tree); the HDA is the only wrapper (the Solver SOP already wraps its DOP network) |
  | `bg_surface` | MPM Surface / Particle Fluid Surface | the mesh chain, non-round sections, watertight option |

  `bg_objects` removes a silent-failure class: every VDB bind is `optional`, so a misnamed field today makes its rule a silent no-op — artists pick a role, the HDA writes names and companion fields, and combines same-role fields (SDF union for `*_sdf`, sum for `light_dir`, max for scalars). Public API = the output contract ([network.md](network.md#output-contract-public)) + `bg_objects` roles + HDA parms. Breaking change → new type version (`::2.0`); git tag on `develop` per release.
- Velocity modifiers for the slot between `integrate` and `apply`: wind drag, viscosity.
- Out of scope: LIGNUM-style carbon balance (would replace Murray with a full allocation model).
