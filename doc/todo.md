# TODO

Pending work only. Shipped features: [changelog.md](changelog.md). Per-rule reference: [network.md](network.md).

## Roadmap (in order)

**No HDA for now** (decided 2026-11-27). BioGrowth stays a set of scene subnets in `hou/biogrowth.hiplc` — the master lab scene — used in other projects on this PC through the package and Import / Publish, and it evolves through that use. The HDA family comes once the interface is stable (see Later).

### 1. Use in other projects (no HDA)
- **First production use: the portfolio's site** (`D:\Web\portfolio`, its `doc/biogrowth-terrain.md`) — a 2 km heightfield in metres (2048², ~1 m / texel), roots over 1.3–2 km², ~100k nodes, hundreds of thousands of attractors, branches readable from 3–5 m wide, rasterized from above as half-buried relief. Everything it needs from the solver has landed (heightfield ground: collision, hug, downhill, flow; scatter from map). The lab runs on the default 1 km heightfield in metres (`base_radius` 0.78 m); the site wants finer tips (0.2–0.5 m) — set `base_radius` there, the panel is canonical.
- **Package** per user (`%APPDATA%/SideFX/houdini22.0/packages/biogrowth.json` → repo `hou/package/`) — live: every project compiles against the repo's `biogrowth.cl` on the checked-out branch.
- **Kit round trip** — Import / Publish landed (Tab menu, 2026-12-01); Publish from the saved lab only — shot improvements go into the lab first. Open: updating a scene that already holds the kit (today: delete its `bg_*` nodes, Import, re-plug the 3 entry nodes) → an *Update Kit* that swaps the nodes in place and keeps the outside wires, if the round trip gets frequent.
- **Keep `biogrowth.cl` backward compatible** — add helpers, never rename / remove: kernels live inside each scene, older scenes must keep compiling. Finished shots render from caches.
- **Sources as MPM sources**: placement + user-facing properties + emission, never solver internals (those moved into the solver, 2026-11-30). `bg_seeds` gets the Source menu of `bg_attractors` (seeds from a map) and start frames; per-seed properties (e.g. a radius multiplier) when needed.

### 2. Render all the way through
- **Cache** after `OUT_tree_nodes` (File Cache, points only — the solver is ~1 s/frame at scale); mesh and lookdev from the cache.
- **Karma / Solaris**: the mesh carries `uv`, `v` (velocity blur on growing tips) and the output contract as primvars — `age`, `dist_root`, `dist_to_tip`, `vitality`, `dead`, `branch_id`; detail `max_*` arrive as constant primvars.
- **MaterialX**: young → mature colour, bark along v (`dist_root`), dead wood, per-branch variation from `branch_id`. Optional constant texel density: u × `pscale / base_radius`.

### 3. Collision hook — impulse damage + contact
- **Coulomb friction** in `apply`'s Slide response: remove tangential speed ∝ the normal speed that hit (`|v_t| −= friction × |v_n|`, clamp at 0) instead of a fixed fraction per frame — today a tip pressed into a collider every frame loses `friction` of its speed every frame (heavy drag → kinks; found on terrain, 2026-11-30). Slides when pulled harder than pressed, sticks otherwise. Changes VDB colliders too — decide with a test scene.

`apply`'s collision stage already computes `push` and the surface normal. Add `damage += impulse_gain × max(0, push − impulse_threshold)` — the last missing damage source (wall hits shed branches). From the same hook write `f@contact` (0–1) and `v@contact_N` (surface normal), consumed by:
- **Flattened sections** in `bg_surface` (see below): where a branch rests on a surface, `up = contact_N` and `scale = (1, flatten, 1)`.
- A thigmotropism velocity modifier (tendril wrap).

### 4. Watertight Y-junctions
Option in `bg_surface`: sweep → VDB from Polygons → Convert VDB (+ smooth). Hero renders only (cost scales with voxel res). Default stays direct sweep + `offset_lateral_start`.

### 5. Mechanical era (downstream deformer)
Gravity sag, wind, snow load on finished polylines — never inside the growth solver. Try Vellum Hair first (native; per-point stiffness from `pscale` + `age`; root pinned) before a custom Cosserat / PBD solver. Design notes: [archive/biogrowth-plan.md](archive/biogrowth-plan.md#mechanical-deformation--downstream-pass-not-part-of-the-sca-solver).

## `bg_surface` — non-round sections
Branches shouldn't end up perfect tubes. Everything hangs on the stable per-point frame (`frames`: `N` tangent + `up`, parallel-transported — no flips, no twist), which Sweep reads together with vec3 `scale` (Transform Using Curve Point Attributes):
- **Elliptical / flattened**: `scale = (sx, sy, 1)` per point. Flatten on contact from the collision hook (3); authored ovality from the contract (e.g. by `split_depth`, `dist_root`).
- **Ground-seated sections** (roots on terrain — first, for the portfolio site): no hook needed, and contact rarely fires there anyway (ground hug holds tubes `ground_hug_offset` above the ground). `bg_surface` reads the heightfield (new input), measures the gap from tube to ground (ground distance − `pscale`), and within a band flattens the section against the ground (`up` = ground normal, `scale = (1, flatten, 1)`), optionally sinking it (half-buried relief).
- **Flares**: radius multiplier near the root and at junctions (buttress roots, branch collars) from `dist_root` / `dist_branch` — deliberate, unlike the removed radius blur.
- **Custom profiles**: Sweep's cross-section input with several profiles (lobed, fluted roots) picked per curve through its `variant` attribute, e.g. hashed from `branch_id`.
- **Surface detail**: displacement after the sweep from the arc-length UVs (bark), geometry or shader side.

## Heightfield ground — follow-ups
The ground landed (collision, hug, downhill, flow, scatter from map — see changelog). Left:
- **Check downhill** on formed relief (the 1 km lab terrain now; the portfolio site).
- **Avoid** (optional): steering before ground contact — collision + hug have covered terrain so far.
- **More layers**: rock / hardness → collision response (`response_type` / `avoid_weight`); shade → `irradiance`; seeds from a map (like attractors).

## Housekeeping
- `bg_output`: drop the empty `attractors` group carried from `split_attractors` (Group Delete after `strip_internal`).
- `tree_passes` is two serial VEX loops over all points — move to OpenCL if it shows in the profiler at high node counts.

## Decisions
- **Parm units: canonical** (2026-11-27) — only `base_radius` in world units; done in place on the Solver SOP (landed, see changelog).
- **No HDA for now** (2026-11-27) — rules are still evolving, and an HDA would slow the snippet hot-reload loop. Revisit once the interface is stable.

## Next rules (after the render setup) — from [state-of-the-art.md](state-of-the-art.md)
- **Self-shading → emergent self-pruning** (first). Today light is only authored, so it can't know where the tree's own branches are. Optional rule, multiplies authored light instead of replacing it (off = today's behaviour):
  1. *Splat* — young nodes (where foliage would be) add occupancy into a coarse voxel grid, one atomic per node.
  2. *Propagate* — sweep the grid along `light_dir` with attenuation + lateral spread (Pałubicki 2009 shadow pyramid as a sweep; OpenCL precedent Kohek & Strnad 2015).
  3. *Consume* — `branch_autonomy` reads `irradiance × transmittance`: shaded interior / lower branches lose `light_credit` and stall → bare interiors, outward crowns, branches avoiding each other's shade. Optional: phototropism toward least shadow.

  Starved branches **freeze**, never delete (split-streams invariant) — the "pruning" shows in shading through the `dead` mask of the output contract. Real shedding would need ptnum-preserving subtree deletion — separate work. Big value for trees / bushes / dense canopies, little for vines, none for roots.
- **Climbing adhesion** — attach / detach on surfaces (Hädrich 2017), built on the collision-hook contact (3).
- **Soil resources for roots** — resource-gradient VDBs (water / nutrients, Rhizomorph 2023) as heightfield layers (like `flow`) or VDBs onto the `density` field.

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
- **Murray radius cap** — a soft maximum radius inside `murray_propagate` (trunk control). In the solver, not the mesh: the radius also drives collisions, the allometric limit and Leonardo angles.
- Velocity modifiers for the slot between `integrate` and `apply`: wind drag, viscosity, **turn limit** (minimum bend radius ∝ `pscale` — a tip can't U-turn within a step; near U-turns sweep into cones).
- Out of scope: LIGNUM-style carbon balance (would replace Murray with a full allocation model).
