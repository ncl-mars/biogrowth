# BioGrowth — User Guide

How to set up, drive and read a BioGrowth simulation in your own Houdini scenes. Written for technical artists: it assumes you know SOPs, VDBs and heightfields, not how the solver is built. For the internals — every kernel, the attribute schema, the full parameter table — see [network.md](network.md).

**Contents**
1. [Quick start](#1-quick-start)
2. [The network at a glance](#2-the-network-at-a-glance)
3. [Units: one number sets the scale](#3-units-one-number-sets-the-scale)
4. [Seeds](#4-seeds)
5. [Attractors — where growth goes](#5-attractors--where-growth-goes)
6. [Objects — fields that steer](#6-objects--fields-that-steer)
7. [Terrain — the heightfield ground](#7-terrain--the-heightfield-ground)
8. [The solver panel](#8-the-solver-panel)
9. [Output](#9-output)
10. [Meshing — `bg_surface`](#10-meshing--bg_surface)
11. [Recipes](#11-recipes)
12. [Troubleshooting](#12-troubleshooting)

---

## 1. Quick start

1. **Install the package** — one JSON file in your Houdini preferences: kernels can `#include <biogrowth/biogrowth.cl>` from any project, and the Tab menu gets *BioGrowth → Import / Publish BioGrowth Kit*. Steps, checks and rollback in the [README](../README.md#houdini-package).
2. **Open the lab scene** `hou/biogrowth.hiplc` and go to `/obj/SCA`.
3. **Play from frame 1.** Three seeds grow roots across a 1 km eroded terrain, drawn into its drainage channels.
4. **In your own scene:** Tab → *BioGrowth* → *Import BioGrowth Kit* inside a Geometry node — see [In your own scene](#2-the-network-at-a-glance).

Requirements: Houdini 22 with an OpenCL device (GPU recommended — about 1 s/frame at 800k tree nodes on an RTX 4090).

> **Edits inside the solver don't dirty its cache.** After changing a kernel snippet or anything inside `bg_solver`, press **Reset Simulation** on `bg_solver`. Parameters on the `bg_solver` panel itself do reset it.

## 2. The network at a glance

BioGrowth follows the layout of Houdini's SOP solvers (MPM, FLIP, Vellum): **sources → objects → solver → output → surface**.

```
seed points ──────────────► bg_seeds ───────┐
attractor points/terrain ─► bg_attractors ──┼─► bg_solver ─► bg_output ─► bg_surface ─► mesh
fields + terrain ──────────► bg_objects ─────┘                    └─► leftover attractors (out 2)
```

| Node | Role |
|---|---|
| `bg_seeds` | turns points into seeds (where growth starts) |
| `bg_attractors` | turns points — or a heightfield map — into attractors (where growth goes) |
| `bg_objects` | every field that steers, on three inputs (Constraints, Colliders, Heightfield) → one stream for the solver; **warns on misnamed, unnamed or duplicate fields** |
| `bg_solver` | the Solver SOP; all tuning happens on its panel |
| `bg_output` | separates the tree from the leftover attractors (out 2), builds the public output contract, strips internals |
| `bg_surface` | sweeps the polylines into tubes with stable frames and UVs |

When a node exposes an `OUT_*` null (`OUT_heightfield`, `OUT_tree_nodes`…), read it elsewhere through an **Object Merge** rather than a long wire.

**In your own scene.** These six nodes are the **kit**. Inside any Geometry node, **Tab → BioGrowth → Import BioGrowth Kit** loads them, wired together and centred in the view; plug your geometry into `bg_seeds` (Seed Points), `bg_attractors` (Points, or Heightfield) and `bg_objects`. Import refuses if the network already holds a `bg_*` node — the kit nodes reference each other by name. **Publish BioGrowth Kit** saves the `bg_*` nodes as the kit (`hou/package/networks/biogrowth_kit.cpio`) — only from the saved lab scene, in `/obj/SCA`: the lab is the master. An improvement found on a shot goes into the lab first (copy / paste the nodes), then out through Publish; the confirmation lists any reference that points outside the kit, which would break elsewhere. A scene that already holds the kit is not updated by a Publish: delete its `bg_*` nodes, Import, re-plug.

## 3. Units: one number sets the scale

The solver panel is in **canonical units**: `base_radius` — the radius of a growing tip, in world units — is the only world-unit parameter. Every other length, speed and strength is expressed **in tip radii**:

| Panel value | Means |
|---|---|
| `step_size` = 4 | a new node every 4 tip radii of growth |
| `perception_radius` = 80 | attractors are seen up to 80 tip radii away |
| `ground_hug_offset` = 1.5 | the tube hovers 1.5 tip radii above the ground |

Consequences:
- **A look carries over to any scene size.** Tune once, reuse on a perfume bottle or a hillside.
- **Rescaling a scene** = scale the world-unit inputs (seed positions, attractor volumes, collider geometry, VDB voxel sizes, the terrain) **and** `base_radius` by the same factor. The growth is identical, only bigger.
- **Finer roots on the same terrain** = a smaller `base_radius` alone: everything on the panel follows.

What stays in world units, outside the solver: seed and attractor geometry, `bg_attractors`' map Lift / Shell, collider geometry and VDB voxel sizes, `bg_surface`'s resample length.

The lab scene runs in metres on the default 1 km heightfield: `base_radius` 0.78 m, so a step is about 3.1 m and perception about 62 m.

## 4. Seeds

Any points on solver input 0 become seeds: on the first frame the solver turns each into a growing tip with radius `base_radius`. Sources only place points — the solver owns its state (the MPM pattern), so a scatter, a curve's points or a cache can feed it directly. `bg_seeds` is the seed source slot: it passes its points through today, and is where seed placement and properties land (seeds from a map, start frames — planned). In the lab, `root_pt` is an Add SOP with three points.

Put seeds where growth starts — on a surface, at a trunk base, at a point of interest. For roots on terrain, place them at or just above the ground.

## 5. Attractors — where growth goes

Space Colonization grows toward a cloud of attractor points and removes each one once a branch reaches it. **Where the attractors are is the main art-direction lever**: the tree fills the attractor volume, so its silhouette, density and reach come from the cloud far more than from any force.

`bg_attractors` has two sources (**Source** menu):

- **Input Points** — any points on input 1. The lab scatters them inside a volume (`bounds` → Points from Volume `scatter`).
- **Scatter From Map** — points on a heightfield (input 2, through an Object Merge of `OUT_heightfield`), with a density taken from one of its layers:

  | Parameter | Effect |
  |---|---|
  | Map Layer | layer used as probability, clamped 0–1 — `mask` by convention, any layer works (`flow` traces the drainage). Empty or missing → uniform |
  | Remap | ramp from layer value to probability: threshold, falloff, contrast |
  | Count | number of attractors (fewer, with a warning, if the layer is too sparse) |
  | Lift | world units: offset from the ground — **+** above (roots crawling on the ground), **−** below (roots in the soil) |
  | Shell Thickness | world units: random band around Lift (0 = exactly at Lift) |
  | Seed | random seed |

  For roots crawling on the ground, a Lift of 1–2 tip radii keeps attractors reachable without pulling tips into the air.

Attractors are emitted **once, on `bg_attractors`' Start Frame** (default 1) — keep it equal to the solver's start frame. Points reaching the solver on later frames are added again, so never feed it the same points every frame. (The solver can take new attractors every frame; streaming attractors are planned.)

Sizing the cloud: attractors closer together than `kill_radius` are consumed together; a cloud much sparser than `perception_radius` leaves tips with nothing to see. The density between those two sets how bushy the result is.

## 6. Objects — fields that steer

Everything that steers or limits growth arrives through **`bg_objects`** (inputs: Constraints, Colliders, Heightfield — for organising; the solver binds by name whatever the input) into the solver's third input. A misnamed field would be silently ignored by the solver, so `bg_objects` **warns** on any name the solver doesn't read, unnamed primitives and duplicates. It sits outside the solver, so the check costs nothing per frame.

| Field (primitive `name`) | Type | Used by | Effect | Panel folder |
|---|---|---|---|---|
| `collision_sdf` | SDF VDB | `apply`, `interior_collision_snap` | hard collision, radius-aware: the tube surface, not the centreline, stays off | Physics › Collisions |
| `response_type` | float VDB, optional | `apply` | per-region response: 0 none, 1 stop, 2 slide, 3 rebound (default slide) | Physics › Collisions |
| `avoid_sdf` | SDF VDB — **required when Avoid is on** | `avoid` | steers away before contact | Constraints › Avoid |
| `avoid_weight` | float VDB, optional | `avoid` | per-region avoid strength | Constraints › Avoid |
| `surface_sdf` | SDF VDB | `surface` | pulls tips onto an iso-level (`target_iso`) — vines hugging an object | Constraints › Surface Project |
| `density` | float VDB | `density` | tips grow up its gradient — nutrients, humidity | Constraints › Density |
| `light_dir` | vec3 VDB | `photo` | tips steer along it — phototropism | Constraints › Photo |
| `irradiance` | float VDB | `branch_autonomy` | light credit: shaded branches stall | Growth › Branch Autonomy |
| `damage_field` | float VDB | `damage_field` | accumulates damage: dieback, breakage | Growth › Damages |
| `height` | heightfield layer | `apply`, `interior_collision_snap`, `surface` | the ground — see [Terrain](#7-terrain--the-heightfield-ground) | Physics › Ground |
| `flow` | heightfield layer, 0–1 | `surface` | channels the growth follows | Physics › Ground |

Authoring tips:
- **Collision vs avoid.** Collision is precision: a narrow-band, fine SDF. Avoid is steering: a wide-band, coarse SDF. Use separate fields even when they come from the same object.
- **Voxel size** is in world units; keep it around a step (a few tip radii) for colliders, coarser for steering fields.
- **Static fields**: freeze them (a Time Shift to the first frame) so they aren't rebuilt every frame.
- Each rule also has an **enable toggle** on the panel — a bound field does nothing while its rule is off.

## 7. Terrain — the heightfield ground

BioGrowth reads a Houdini heightfield **natively** — no VDB conversion. The heightfield already is the exact surface: the signed distance to the ground and its normal come from the `height` layer anywhere above or below it, at no memory cost, at any terrain size. The ground is **optional**: with no heightfield, or **Ground Enable** off, nothing changes.

**Wiring.** Build the terrain as usual, keep only the layers the solver needs, end on an `OUT_heightfield` null, and bring it into the `objects` Merge through an Object Merge. Layers:
- `height` — required: the ground.
- `flow` — optional: a **generic 0–1 guide layer** the growth follows. Erosion flow, a river mask, a painted mask: remap it to 0–1 and rename it `flow` before the merge.
- `mask` — not read by the solver; reserved for `bg_attractors`' Scatter From Map.

The terrain is assumed in its standard orientation: ground in world XZ, up +Y.

**Panel: Physics › Ground (heightfield)**

| Parameter | Effect |
|---|---|
| Ground Side | **Above**: tips stay above ground (crawling roots, vines on a slope). **Below**: tips stay underground (roots in the soil). **Weave**: no collision — tips cross the surface, pulled toward it from both sides |
| Ground Collide / Ground Response | collision with the ground, radius-aware; None / Stop / Slide / Rebound (uses Friction / Restitution) |
| Outside Terrain | beyond the heightfield's edge: **No Ground** (roots fall off the edge, grow freely) or **Extend Border** (the edge heights extend forever) |
| Ground Thickness | a tip already deeper than this on the wrong side is considered under the terrain and left there — a root that fell off the edge and grows back underneath isn't snapped up through the ground |
| Ground Hug: Strength / Offset / Range | a spring toward a target distance from the ground: Offset is the gap between the tube and the ground (hover height Above, cover depth Below); the pull ramps up over Range. Keeps roots on the ground **without pressing them into it** |
| Ground Downhill: Strength / Exponent | gravity along the slope (the fall line): zero on flat ground, strongest on steep slopes; Exponent > 1 favours steep slopes. Growth runs down into the valleys |
| Ground Flow: Strength / Threshold / Range / Width | tips are drawn up the `flow` layer's gradient, along the ground, into the channels and along them. The pull is proportional to the layer's slope (full where it rises by 1 over Width) and fades to zero on a channel's crest, so tips settle in instead of zig-zagging across |

**Preparing a `flow` layer from erosion**: erosion flow is thin and heavy-tailed. Blur it so each channel's band is several steps wide (the band is the reach of the pull), then remap it to 0–1 (a `sqrt`/`log` curve before the fit keeps the side channels). In the lab: HeightField Erode (frozen) → Volume Blur on `flow` → HeightField Remap → Blast all layers but `height`, `flow`, `mask`.

## 8. The solver panel

Four tabs. **Sim** holds the Solver SOP's own settings (Reset Simulation, start frame, substeps, cache); the other three are BioGrowth's. Hover a parameter for its tooltip — what it does, and its unit. Every parameter, with its unit, scene value and notes: [network.md › Solver parameters](network.md#solver-parameters).

**Growth — the rules.** Each rule is a toggle plus a few knobs.

| Folder | What it controls | Start with |
|---|---|---|
| Grid | the attractor search | `perception_radius` (reach), `kill_radius` (when an attractor is consumed), `step_size` (segment length) |
| Shape | radius and branching | `base_radius` (**the scale**), `taper_decay` (laterals start thinner), `lateral_base_threshold` (how much pull sprouts a lateral) |
| Senescence | long lineages slow and freeze | `senescence_max_arc` |
| Vigor | deep branches see attractors less often, branch less | `vigor_penalty` |
| Apical Dominance | active leaders suppress buds below them | `dominance_strength`, `dominance_decay` |
| Murray | parents thicken from their children | `murray_exponent` (2 pipe model, 3 Murray) |
| Phyllotaxis / Leonardo | lateral orientation | `leonardo_enable` (pitch from radius ratio), `phyllo_enable` (golden-angle spiral) |
| Allometric | thin branches stop early | `allometric_k` |
| Branch Autonomy | shaded branches lose light credit and stall (needs `irradiance`) | `light_credit_mortality` |
| Damages | dieback / breakage from `damage_field` | `damage_enable` |

**Physics — motion and contact.**

| Folder | What it controls | Start with |
|---|---|---|
| Integrator | speed limit and damping | `max_speed` — must stay ≥ `step_size` / frame time or nothing ever spawns |
| Attractors | pull of the attractor cloud | `attract_strength` |
| Tropism | a constant direction (gravity, light) | `tropism`, `tropism_strength` |
| Collisions | `collision_sdf` contact | `collision_enable`, `friction`, `surface_band` (extra clearance) |
| Ground (heightfield) | the terrain — [section 7](#7-terrain--the-heightfield-ground) | `ground_enable`, `ground_side` |

**Constraints — fields that steer** ([section 6](#6-objects--fields-that-steer)): Avoid, Self Collisions (tips repel nearby non-kin branches), Surface Project, Density, Photo.

Relations to keep:
- `cell_size` ≥ `perception_radius`; `kill_radius` well below `perception_radius`.
- `perception_radius` ≥ 2 (tip radii), so tips see beyond their own tube.
- `max_speed` ≥ `step_size` / frame time.
- `damping` < 1 / frame time.

## 9. Output

`OUT_tree_nodes` is the tree: one point per node, joined by two-point polylines from parent to child, carrying the **output contract** — a stable set of attributes for shading, aligned on Houdini's solver conventions:

| Attribute | Meaning |
|---|---|
| `P`, `v` | position; velocity (growing tips move, the rest is 0 — velocity motion blur on growth) |
| `pscale` | tube radius, world units |
| `id`, `parent_id`, `branch_id` | identity; parent (-1 on seeds); new on each branch — per-branch variation |
| `split_depth` | branch order |
| `age`, `birth_time` | seconds |
| `dist_root`, `dist_branch`, `dist_to_tip` | distances along the tree: from the root, from the branch start, to the nearest growing tip |
| `growth_rate`, `vitality` | speed while growing; the same relative to `max_speed` (0–1) |
| `damage`, `light_credit`, `dominance`, `dead` | rule states; `dead` is a 0–1 dead-wood mask |
| groups `tip`, `lateral_start` | for selection |
| detail `max_age`, `max_depth`, `max_pscale`, `max_dist_root`, `max_dist_to_tip` | per-frame maxima |

Values are **raw** — seconds, world units, counts — and stable: a node keeps its values once it stops growing. Normalising is a look decision left to the shader: divide by a detail maximum for "relative to the current tree", or by your own constant for an absolute look. Full contract: [network.md › Output contract](network.md#output-contract-public).

**Cache the output.** The solver is about 1 s/frame at scale; a File Cache after `OUT_tree_nodes` (points only, light) lets you iterate on meshing and lookdev without re-simulating.

## 10. Meshing — `bg_surface`

`bg_surface` turns the polylines into tubes:

```
offset_lateral_start → polypath → resample → frames → sweep2 → uv_from_dist_root
```

- **`offset_lateral_start`** tucks each lateral's first point inside its parent tube, so junctions don't show a seam (`lateral_offset_frac`, a fraction of the radius).
- **`polypath`** fuses the parent→child segments into continuous curves.
- **`resample`** — `resample_length` on `bg_surface`, world units (around a step).
- **`frames`** (Orientation Along Curve) gives every point a stable `N` (tangent) and `up`, parallel-transported — no flips, no twist. **Required**: Sweep orients sections by `N` and falls back to `v`, which is 0 on all but the tips.
- **`sweep2`** reads `pscale` as the radius, × **Scale Radius** on `bg_surface` (default 1) — a look control on a cached sim, mesh only: the solver and its collisions keep the unscaled radius, so above 1 tubes dig into the ground and colliders, below 1 they float.
- **`uv_from_dist_root`** — u runs around the tube (from Sweep), v = `dist_root` × `v_scale` along it: continuous across junctions and attached to the wood, so textures neither stretch nor swim as the tree grows. `v_scale` defaults to square texels at tip radius. u is 0–1 around every tube, so texels widen on thick branches; for constant density, multiply u by `pscale / base_radius` in the shader.

Every output-contract attribute reaches the mesh points.

## 11. Recipes

### Roots crawling on terrain (the lab)

| Where | Setting |
|---|---|
| Terrain | heightfield with readable relief + eroded `flow` (blurred, remapped 0–1) → `objects` |
| `bg_attractors` | Scatter From Map on `flow` (or a `mask`), Lift ≈ 1–2 tip radii, Shell 0 |
| Ground | Enable, Side Above, Collide + Slide, Outside No Ground, Thickness 10 |
| Ground Hug | on — Strength 800, Offset 1.5, Range 20 |
| Ground Downhill | on — Strength 800, Exponent 1 |
| Ground Flow | on — Strength 1000, Width 10 |
| Tropism | strength ≈ 0 — hug keeps the roots down, downhill keeps the slope bias |
| Collisions | `friction` 0 |
| Attractors | `attract_strength` 500 — low enough for the ground forces to read |

Why hug instead of tropism: a tip **pressed** into the ground every frame triggers a slide contact every frame, and friction then takes its share of the speed every frame — slow tips follow every local pull and kink (see [Troubleshooting](#12-troubleshooting)).

### Growth around an object

- Build the object's fields from its geometry: `collision_sdf` (narrow band, fine) to keep branches off it, `surface_sdf` to pull them onto it (vines), optionally `avoid_sdf` (wide band, coarse) to steer early.
- Scatter attractors in a shell around the object rather than filling a box: growth goes where the attractors are.
- Turn on Collisions and Surface Project; keep `surface_range` within `avoid_range` so the surface pull acts outside the avoid band and doesn't fight it.

## 12. Troubleshooting

| Symptom | Likely cause → fix |
|---|---|
| A rule does nothing | read `bg_objects`' warnings (misnamed field); rule toggle off; field not wired into `bg_objects` |
| Changes don't show | edits inside the solver don't dirty its cache → **Reset Simulation** on `bg_solver` |
| Nothing grows | `max_speed` below `step_size` / frame time; no attractor within `perception_radius` of a seed; seeds on frame 1 missing |
| Kinks and folded tips on a surface | contact drag: tips pressed into a collider every frame lose speed to friction every frame → hold them with Ground Hug, tropism ≈ 0, `friction` 0 |
| Zig-zag across flow channels | `flow` band too narrow (blur it wider than a few steps) or Flow Width too large |
| Cone-shaped spikes in the mesh | a tip turned back on itself within a step (near U-turn) and the tube folds; less frequent once contact drag is fixed |
| Roots snap up through the terrain | a root grew back under the terrain → Ground Thickness |
| Roots ride an invisible ledge past the terrain edge | Outside Terrain = Extend Border → set No Ground |
| Bow-tie tube sections when sweeping or instancing | no `N` on the curves — keep `frames` before the sweep |
| OpenCL error `'biogrowth/biogrowth.cl' file not found` | the package isn't loaded → [README › Troubleshooting](../README.md#troubleshooting) |
| Error still shows an old include after an edit | stale solver cache → Reset Simulation |
