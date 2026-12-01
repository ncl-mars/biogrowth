# BioGrowth — SOP Network Reference

Canonical reference for the solver: node-by-node pipeline, biological rules, attribute schema, force contract, parms. Using BioGrowth in a scene: [guide.md](guide.md). Pending work: [todo.md](todo.md). History: [changelog.md](changelog.md).

Checked against `hou/biogrowth.hiplc` on 2026-11-30 (node graph, kernel binds, parameters).

### Two-era model
- **Growth era (this network).** SCA solver grows the tree. Only **tips** integrate under physics; interior nodes freeze on losing tip status. Polyline coherence preserved by construction. (Sole exception: optional `interior_collision_snap` pushes thickened interior nodes out of the collider.)
- **Mechanical era (separate downstream deformer, not built yet).** Mature-branch sag, wind, collision on finished polylines. See [todo.md](todo.md) roadmap.

Tree nodes and attractors share one stream for the grid build and `attract`, then split: a tree-only and an attractor-only stream run their own kernels and re-merge tree-first at the end of the frame (see "The split-streams invariant" below). Grid arrays (`cell_count`, `cell_start`, `cell_offset`, `sorted_idx`) live as detail int[] on the geometry. Kernels filter by the `is_tree_node` / `is_attractor` / `is_tip` int attributes (groups aren't bindable in OCL).

---

## Outside the solver (setup)

```
 [Add: root_pt]          [Box: attractor_bounds]    [merge_constraints]      [merge_collision]    [heightfield chain]
       |                         |                  avoid_sdf, avoid_weight, collision_sdf,      → OUT_heightfield
 [bg_seeds] (points)     [PtsFromVol: scatter]      surface_sdf, density,    response_type        (optional layers:
       |                         |   OM heightfield2 light_dir, irradiance,                        height, flow 0–1)
       |                  [bg_attractors] ←┘        damage_field                                    |
       |                  source: points | map              \                  /                   /
       |                  (emits once: Start Frame)        [bg_objects]      ←──── OM heightfield ┘  (every field, bound by name)
       |                         |                                 |
       v                         v                                 v
   (input 0)                (input 1)                          (input 2)
       \_________________________\________________________________/
                                  |
                         [SOP Solver: bg_solver]
                                 |
                          [bg_output]   out 1: tree + public output contract (see "Output contract")
                            |        └─ out 2: leftover attractors
                            ├─► [OUT_tree_nodes]  (lab-side output null)
                          bg_surface (mesh chain):
                                     [AW: offset_lateral_start]  (hide Y-junction seams)
                                          |
                                     [PolyPath]  (fuse 2-vertex segments into chains)
                                          |
                                     [Resample]
                                          |
                                     [Orientation Along Curve: frames]  (N = tangent, up)
                                          |
                                     [Sweep: sweep2]  (Round Tube; radius scale_radius × pscale; Compute UVs)
                                          |
                                     [AW vertex: uv_from_dist_root]  (v = dist_root × v_scale)
                                          |
                                       mesh_out
```

Indexing: 0-based throughout this doc (matches Houdini's native convention — `opinputpath("../", N)` and the solver's spare-input indices).

**`bg_attractors` — two sources** (menu `attractor_source`): **Input Points** (input 1, e.g. the `scatter` of the `bounds` volume) or **Scatter From Map** — detail wrangle `scatter_from_map` reading a heightfield on input 2 (Object Merge `heightfield2` → `../OUT_heightfield`): uniform candidates over the terrain footprint, each kept with probability `map_remap(clamp(layer, 0, 1))` (ramp: threshold / falloff), placed at the ground height + `map_lift` ± `map_shell / 2`. `map_layer` is any layer (`mask` by convention, `flow` works); empty or missing → uniform. `map_count`, `map_seed`. Lengths in world units, like any source. The points leave bare: the solver initialises them (`init_attractors`).

**`bg_attractors` emission (frame gate).** Inside `bg_attractors`, `emission_gate` (Switch-If, `$F > ch("../start_frame")` → empty `no_emission`) emits the attractors **once, on its Start Frame** (default 1) — keep it equal to `bg_solver`'s start frame. The solver merges input 1 every frame (`merge_new_attractors`), so attractors arriving on later frames are added again: re-emitting the same points every frame duplicates them silently (streaming attractors would need a dedup upstream). A warning in `init_attractors` for late arrivals is planned.

**Heightfield layers (optional ground).** The solver binds two 2D layers by name: `height` (the ground) and `flow` — a **generic 0–1 guide layer**: erosion flow, a river mask, a painted mask, remapped to 0–1 and renamed `flow` before the `objects` merge. `mask` stays out of the solver: it drives `bg_attractors`' Scatter From Map (where to grow belongs upstream). Lab chain: `heightfield1` → `heightfield_noise1` → `erode` (frozen, writes `flow`) → `blur_flow` → `remap_flow` (0–1) → `del_unused` (keeps `height`, `flow`, `mask`) → `heightfield_xform1` (identity) → `OUT_heightfield`; `debug_flow` is a display-only side branch (flow copied to mask).

**Lab scale.** The terrain sets it: the default heightfield, 1000 × 1000 (1 km), untransformed, in metres — `base_radius` 0.78125 m (step ≈ 3.1 m, perception ≈ 62.5 m), root systems a few hundred metres across. World-unit parms outside the solver (seeds, attractor bounds / scatter / map lift, collider geometry, VDB voxel sizes, mesh-chain lengths) follow the same scale; the panel is canonical, so finer roots on the same terrain = a smaller `base_radius` alone.

---

## Inside the solver (per-frame)

```
   [Prev_Frame] ──┬──────────────┐   [Object Merge: attractors]   ← opinputpath("../", 1)
                  └─► [init_seeds] ┤             │
        [Switch-If: init_seeds_gate]      [AW: init_attractors]
         (state exists → Prev_Frame;             │
          first frame → init_seeds)              │
                        \                         /
          [Merge: merge_new_attractors]                   (frame-1 gate or streaming)
                       │
          [AW: grid_bounds]
                       │
          [OpenCL: grid_count]                            (filters is_tree_node)
                       │
          [AW: prefix_sum]
                       │
          [OpenCL: grid_scatter]                          (filters is_tree_node)
                       │
          [OpenCL: attract]                               (runs over attractors, writes tree att_*)
                       │
          ┌──── [split_tree_nodes] (SPLIT on is_tree_node) ────┐
          │                                                    │
          ▼                                                    ▼
  ───────────────────────────                          ──────────────────
  [ tree-only stream ]                                  [ attractor stream ]
  ───────────────────────────                          ──────────────────
          │                                                    │
   damage system (each Switch-gated)                  
          │   [OpenCL: damage_field]   ← OM import_objects, Input 2
          │   [Switch: damage_field_enable]                    │
          │   [OpenCL: damage_propagate]                       │
          │   [Switch: damage_propagate_enable]                │
          │                                                    │
   soft contributors (each Switch-gated)                       │ 
          │   [OM: import_objects] ← Input 2                   │ 
          │   [OpenCL: surface]      → surface_enable          │   (+ ground hug / downhill / flow)
          │   [OpenCL: density]      → density_enable          │
          │   [OpenCL: photo]        → photo_enable            │
          │   [OpenCL: avoid]        → avoid_enable            │
          │   [OpenCL: self_collide] → self_collide_enable     │
          │                                                    │
          [OpenCL: integrate]                                  │
          │   force sum (att + force + tropism)             
          │   → Euler + max_speed clamp → write @v      │
          │   (interior branch: vigor accumulation)             
          │                                                    │
   velocity modifier chain (each Switch-gated)                 │
          │   [OpenCL: allometric]      → allometric_enable    │
          │   [OpenCL: branch_autonomy] → branch_autonomy_enable  ← import_objects
          │   [OpenCL: damage_growth]   → damage_enable        │
          │   [OpenCL: senescence]      → senescence_enable    │
          │           ← future modifiers slot here              
          │                                                    │
          │                                                    │
          [OpenCL: apply]  ← import_objects            [OpenCL: cull]  ← Input 1: tree-stream P
          │   P_new = P + v·dt; radius-aware collision         (vload3 on @tree_P.data)
          │   snap + response; writeback @P, @v, @arc_* │
          │                                                    │
          [OpenCL: murray_propagate]                           │
          [OpenCL: murray_finalize]                            │
          [Switch: murray_enable]                              │
          │                                      [Group Expression: unactive_group]
          [OpenCL: dominance_step]                     group "del" = @active==0
          [OpenCL: dominance_finalize]                         │           && @is_attractor==1
          [Switch: dominance_enable]                           │
          │                                                    │
          [OpenCL: interior_collision_snap]  ← import_objects
          [Switch: collision_snap_enable]                      │
          │                                                    │
          [AW: topology]                              [Blast: blast_unactive]
          │   reads this-frame pscale +                 │
          │   dominance + damage; appends children             │
          │   to end of tree-only ptnums                       │
          │                                                    │
          └──────── [merge_attractors]  ───────────────────────┘
                       │
          [Attribute Delete: del_grid_attr]
                       │
                      OUT
```

Order note: `merge_new_attractors → grid_{bounds,count,scatter} → attract → split_tree_nodes → [tree: damage_* → soft contributors → integrate → velocity-modifier chain → apply → murray_* → dominance_* → interior_collision_snap → topology] ∥ [attractors: cull → blast_unactive] → merge_attractors → del_grid_attr`. The split happens after `attract` so the grid kernels can stay on the merged stream; cross-stream access only kicks in for `cull` (reads tree-stream `@P` via Input 1). **Integrate is small** — it does pure force → velocity (Euler + clamp) plus interior vigor accumulation. **Velocity modifiers** (`allometric` → `branch_autonomy` → `damage_growth` → `senescence`) live in their own kernels in a chain between integrate and apply, each Switch-gated. **Apply** consumes velocity → P + collision + writeback; collision is the only thing left fused inside apply because it's a position resolver (post-step P_new snap + conditional v rewrite, register-resident across the snap). Avoid is its own soft contributor (`avoid_sdf`, distinct from `collision_sdf`). Murray + dominance run *before* topology so it reads this-frame `pscale` and `dominance`; `interior_collision_snap` runs right after them so it pushes out nodes that this frame's Murray thickened into the collider. Damage event sources (`damage_field`, `damage_propagate`) sit at the top of the tree-only stream so propagated damage is visible to all downstream consumers the same frame.

**The split-streams invariant.** Tree_node ptnums never change, ever. Topology may only **append** new children to the end of the tree-only stream. No deletes, no reorders, no upstream sorts on tree_nodes. `parent_id` set at spawn time as `@ptnum` stays valid for the lifetime of the tree. Branch autonomy + allometric both freeze velocity rather than killing — preserving this invariant. If you ever need to *delete* a tree_node, either (a) revive stable-id machinery for tree-only, or (b) cascade-delete entire subtrees in a way that preserves remaining ptnums. Don't introduce surprise deletion; the blast group is guarded `active == 0 && is_attractor == 1` precisely to enforce this.

**Feature enable pattern.** Optional kernels (damage sources, soft contributors, velocity modifiers, `murray`, `dominance`) are toggled by **Switch SOPs** bypassing their respective OCL nodes, driven by solver spare parms `<feature>_enable`. When a feature is off, the Switch routes geometry around the node — zero dispatch cost, and the graph self-documents which subsystems are active. In-kernel `_enable` guards are therefore absent from these nodes; the Switch is the single authority. One kernel carries two rules: the `surface_enable` Switch passes when `surface_enable` **or** a ground force is on (`ch("../../../surface_enable") || (ground_enable && (ground_hug || ground_downhill || ground_flow))`), and the kernel guards each part with its own flag. Exceptions — rules that are a line inside another kernel use multiply-by-flag instead: `reaction_wood_enable` (murray_propagate), `damage_enable` consumers, `phyllo_enable` / `leonardo_enable` / `vigor_filter_enable` / `dominance_enable` factors in topology. Each bypassed contributor must leave the graph in a valid state (e.g. `force` zero-init is fine because `integrate` consumes & resets it every frame; interior `lateral_pressure` stays 0 if vigor branch never writes to it — which is the desired "disabled" behavior).

**`parent_id` is a permanent raw ptnum.** Tree nodes live on their own stream, topology only appends, and the re-merge puts them first, so `parent_id = @ptnum` set at spawn stays valid for the life of the tree. (Before the split-streams refactor, 2026-04-25, a stable-id indirection rebuilt it every frame — [archive/optimization.md](archive/optimization.md).)

**Three solver inputs (0-based, matches Houdini).**
- **Input 0** — seed (one-shot, frame-1).
- **Input 1** — streaming attractors (sim feedback path via `merge_new_attractors`).
- **Input 2** — **objects**, read-only: every field in one stream (merged by `bg_objects`, which warns on names no rule reads). Fields that steer or modulate: `avoid_sdf` + optional `avoid_weight` (avoid), `surface_sdf` (surface), `density` (density), `light_dir` float3 (photo), `irradiance` (branch autonomy), `damage_field` (damage source). Collision: `collision_sdf` + optional `response_type` (`apply`, `interior_collision_snap`). Optional heightfield ground: native 2D layers `height` (`apply`, `interior_collision_snap`, `surface`) and `flow` (`surface`).

**One stream, bound by name.** Inside the solver a single Object Merge, `import_objects` (`opinputpath("../..", 2)`), feeds Input 1 of every kernel that reads a field; each kernel binds only its own fields by name, so a field can't reach the wrong kernel. (Until 2026-11-27 constraints and collisions came in on separate inputs 2 and 3 as a safety measure; name-based binds make that unnecessary, and the optional heightfield ground needs the same stream to reach `apply`, `interior_collision_snap` and `surface`.) Every bind is `optional` (except `avoid_sdf`, whose node is Switch-gated): an unwired field makes its consumer a no-op.

### init_seeds + init_seeds_gate, init_attractors — the solver owns its schema
Sources only place points (MPM pattern: sources own placement and, later, user-facing properties; the solver owns its internal state). The solver initialises what enters it:
- **`init_seeds`** (point wrangle) — on the first frame, `Prev_Frame` carries the bare input-0 points: they become growing tips (`is_tree_node`, `is_tip`, `active`, `parent_id = -1`, `pscale = base_radius`, `light_credit = light_credit_grace`, read from the solver panel) with zeroed state and accumulators.
- **`init_seeds_gate`** (Switch-If, test on its second input = `Prev_Frame`: point attribute `is_tree_node` present → output `Prev_Frame`; absent → `init_seeds`). The wrangle cooks on the first frame only; afterwards the gate passes the previous frame through by reference (one attribute lookup, no per-point work). `init_seeds` keeps an early return as a safety net.
- **`init_attractors`** (point wrangle) — every point arriving on input 1 becomes an attractor (`is_attractor`, `active`, group `attractors` — used by `split_attractors` outside — `parent_id = -1`, `pscale = 0`) with the tree attributes zeroed, so both streams carry one schema for the kernels. Initialises streaming attractors too.

Until 2026-11-30 the sources did this (`set_seed` reading the solver through a `sim_path`, `set_attractor`): a hidden coupling that broke on renaming or moving the solver.

### merge_new_attractors
Combines prev-frame geometry (tree nodes + surviving attractors from the previous frame's output) with the Input 1 attractor set. Input 1 only carries points on frame 1 (the `switchif` after `bg_attractors`, outside the solver, passes nothing after). Tree-first ordering is preserved across the merge so tree_node ptnums stay at the front of the stream.

### grid_bounds (Attribute Wrangle, detail)
`getbbox_min(0) / getbbox_max(0)` over all points, expand by `pad = cell_size` (`cell_size = perception_radius`). Derives `v@grid_min`, `v@grid_res`, `f@cell_size`, `i@total_cells`. Reinits `cell_count[]`, `cell_start[]`, `cell_offset[]`, `sorted_idx[]` to zero-filled detail int[] every frame.

### grid_count (OpenCL @KERNEL)
Runs over every point. Skips `is_tree_node < 0.5`. `atomic_inc(cell_count[cell_id])` per qualifying tree node.

**Vigor grid filter.** When `vigor_filter_enable=1`, interior tree nodes are additionally gated by `bg_grid_eligible(split_depth, tick, vigor_depth_cap, vigor_phase_stride)`: depth-N interior nodes enter the grid every `2^min(N, vigor_depth_cap)` frames, with per-depth phase stagger `split_depth × vigor_phase_stride`. Tips always participate. The SAME predicate with the SAME parms must run in `grid_scatter` or cell offsets corrupt.

### prefix_sum (Attribute Wrangle, detail)
Serial exclusive prefix sum over `cell_count[]` into `cell_start[]`. Resets `cell_offset[]` to zero.

### grid_scatter (OpenCL @KERNEL)
Runs over every point. Skips non-tree-nodes. Applies the same vigor grid filter as `grid_count` (see above) with matching parms. Claims `sorted_idx[cell_start + cell_offset++] = ptnum` atomically. After this pass, `sorted_idx[]` holds tree-node indices grouped by cell.

Grid is rebuilt unconditionally every frame. The previous `grid_dirty` gate was retired with the physics refactor — see [archive/optimization.md](archive/optimization.md) for the archived mechanism and re-introduction recipe.

### attract (OpenCL @KERNEL) — winner-take-all over any tree node
Runs over every point. Skips non-attractors / inactive attractors. For each active attractor:
- 27-cell neighbor search in `sorted_idx[]`. No `is_tip` filter — attract picks the overall-closest tree-node (tip or interior) within `perception_radius`.
- If no tree-node in range → skip frame.
- If winner found: direction = `normalize(attractor_pos - node_pos) × attract_strength`, atomic-add into the winner's `att_ix/iy/iz`, `atomic_inc(att_count[winner])`.

Attract owns the `att_*` accumulator exclusively. Writes to interior nodes are how classical SCA branching works: the interior node's `att_count` triggers `topology`'s interior-branching path (see below), which spawns a new side-tip at the interior position.

### VDB contributor pattern

**Soft contributors (`surface` / `density` / `photo` / `avoid` / `self_collide`).** Separate OCL nodes between the damage block and `integrate`. Inputs: Input 0 = main geometry (work-item count), Input 1 = `import_objects` (solver Input 2). Binding: `#bind vdb <name> float input=1 read` (scalar) or `float3` (vector). Sampling: `@<name>.worldSample(P)` / `@<name>.worldGradient(P)` (cnanovdb-backed). Force contract: skip non-tips → compute force vector → write to `force` (single-writer per point post-`force` rename). Order commutative.

**`avoid` (OpenCL @KERNEL) — soft SDF anticipation.** Tips-only filter. Samples `avoid_sdf` at `@P`; if `sdf < avoid_range` and the tip is moving into the field (`dot(v, n) < 0`), computes the velocity-reflection direction `normalize(v - 2·vn·n)`, scales by `avoid_strength × (1 - smoothstep(0, avoid_range, sdf)) × sample(avoid_weight)`, writes to `force`. `avoid_sdf` is its own VDB, distinct from `collision_sdf`. Authoring intent: avoid is steering (low-res, wide-band field), collision is precision (high-res, narrow-band field). Switch-SOP `avoid_enable`. Parms: `avoid_strength`, `avoid_range`.

**surface (OpenCL @KERNEL) — soft pull toward a surface.** Tips-only, single writer (`@force += f`). Two independent parts:
- **VDB surface** (`surface_enable`): toward the `surface_sdf` iso-level — `delta = sdf − target_iso`; `f = normalize(−grad) × sign(delta) × surface_strength × (1 − smoothstep(0, surface_range, |delta|))` within `surface_range`.
- **Heightfield ground** (`ground_enable`, optional `height` layer; same sampling as `apply`: `bg_hf_index` + `sample2d`, `bg_ground_sdf`, `ground_side` flips sign and normal for Below, `ground_outside` as in `apply`):
  - **Hug** (`ground_hug`) — a spring along the ground normal toward a target distance, zero at the target, saturating at `ground_hug_range`: `f = −n × ground_hug_strength × clamp((sd − target) / ground_hug_range, −1, 1)`. Above / Below: `target = pscale + ground_hug_offset` — radius-aware like `apply`'s band, the tube surface hovers (Above) or stays buried (Below) at the offset; with collision on, an offset below `surface_band` just rests on the collision. Weave: `target = 0`, the centerline pulled onto the surface from both sides.
  - **Downhill** (`ground_downhill`) — gravity projected on the ground's tangent plane (the fall line): `down = (0, −1, 0) + n.y · n` (unflipped normal), `|down| = sin(slope)`, so it vanishes on flat ground; `f = normalize(down) × ground_downhill_strength × sin(slope)^ground_downhill_exponent`. Growth runs down slopes and gathers in valleys even where attractors are sparse. A down `tropism` with a sliding contact already yields part of this; downhill is the tangential part alone, on its own knob (roots follow slopes without pressing into the ground).
  - **Flow** (`ground_flow`, optional `flow` layer) — up the gradient of the generic 0–1 guide layer: central differences of `flow` in x / z (one voxel each way, per world unit), **projected on the tangent plane** so it never pushes into or off the ground (no fight with hug / collision). **Proportional** to the gradient: `f = normalize(g) × ground_flow_strength × w × min(|g| × ground_flow_width, 1)`, `w = clamp((flow − ground_flow_threshold) / ground_flow_range, 0, 1)` — full force where the layer rises by 1 over `ground_flow_width`, zero on a channel's crest. (A unit direction weighted by the layer value peaked exactly where the direction flips: tips zig-zagged across narrow channels at full force.) Tips are drawn into the channels and run along them (accumulated flow grows downstream). The width of the basin of attraction is the blur applied to `flow` upstream — wider than a few steps.
  - Above / Below: a tip deeper than `ground_thickness` on the wrong side is under the terrain — no ground forces (same rule as collision). Weave has no wrong side.
  - Naming: no parm or attribute named `height_*` / `flow_*` — they would collide with the volume binds' `AT_<bind>_<method>` macros; ground parms are all `ground_*`.

**self_collide (OpenCL @KERNEL) — tip-only self-repulsion.** Tips-only filter. 27-cell search over the same grid as attract. For each candidate: distance check first (`d2 < (r_me + r_other)²`), then bidirectional `parent_id` walk up to `ancestor_hops` levels — skip if either chain reaches the other. Force = Σ `normalize(delta) × (1 - smoothstep(0, r_sum, d))`, scaled by `self_collide_strength`, atomic-added into `force`. Unit-dir contract opt-out (sum of weighted vectors; multiple near neighbours push harder than one). Per-node radius: `f@pscale` — on interior nodes, written by `murray_finalize` each frame as `(Σ r_child^p)^(1/p)`; on tips, keeps its spawn-time value (seed=`base_radius`; mainline inherits unchanged; lateral multiplies by `taper_decay`). `parent_id` is permanently valid post-split-streams — no per-frame resolve needed.

**Wall handling.** `avoid` and `collision` are separate subsystems with separate authoring contracts. **Avoid** is a soft contributor (`avoid`) reading a dedicated `avoid_sdf` — a force, writes to `force`; author it low-res, wide-band (steering). **Collision** is resolved inline in `apply` because it's a position resolver tightly coupled to the Euler step; author `collision_sdf` high-res, narrow-band (precision).

### integrate (OpenCL @KERNEL) — force → velocity + interior vigor
Runs over every tree node. Two branches in one dispatch:
- **Tip branch** (`is_tip > 0.5`): sum forces, semi-implicit Euler, clamp, write `@v`. Does **not** move `P` — that's `apply`'s job, after the modifier chain.
- **Interior branch** (`is_tip < 0.5`): vigor accumulation — decode `att_*` raw sum, add `length(signal) × dt` into `lateral_pressure`, store `signal` into `last_att_force`. **Interior nodes never move.**

Both branches reset `att_*`, `att_count`, `force` at the end, so every node is clean for the next frame regardless of role. (Keeping vigor here saves a separate `vigor_accumulate` dispatch.)

Tip branch:
```
att_force     = bg_decode_dir(att_*) / att_count          (when att_count > 0)
shared_force  = @force                                 (avoid, surface, density, photo, self_collide)
tropism_force = bg_safe_normalize(tropism) × tropism_strength
a  = att_force + shared_force + tropism_force
v' = (v + a·dt) × max(0, 1 - damping·dt)
|v'| clamped to max_speed
```

Parms: `damping`, `max_speed`, `tropism` (float3), `tropism_strength`.

### Velocity modifier chain (OpenCL @KERNELs, each Switch-gated)
Between `integrate` and `apply`. Each modifier is tips-only and follows one recipe: read `@v`, scale it by a growth factor in `[0, 1]`, write it back. Factors stack multiplicatively and commute. Order: `allometric` → `branch_autonomy` → `damage_growth` → `senescence`. New modifiers slot in here. Per-rule details in [Biological rules](#biological-rules).

Modifiers slow or freeze tips — they never kill them. Killing tips orphaned their future children and flickered (the original `allometric_cull` with `active=0` was replaced for that reason), and freezing preserves the split-streams invariant.

### apply (OpenCL @KERNEL) — velocity → position + collision + writeback
Tips only. Input 1 = `import_objects` (solver Input 2).

```
P_new = P + v·dt
arc_since_spawn, arc_total_since_lateral, arc_total_since_seed += |v·dt|
```

**Inline collision** (hard post-step resolve) against the **closest collider** at `P_new`: the VDB `collision_sdf` (when `collision_enable` and bound) and / or the optional **heightfield ground** (see below). Radius-aware: the tube surface, not the centerline, stays off the collider. `band = surface_band + pscale`. If the closest signed distance `sdf < band`:
- `n` = its normal (SDF gradient, or the ground normal), `push = band - sdf`.
- Snap: `P_new += n × push`, then `dP = P_new - P` — arc attributes accumulate the actual post-snap displacement.
- Dispatch the response — `response_type = round(sample(response_type, P_new))` for the VDB (default 2 when unbound), `ground_response` for the ground:
  - `0` none — position snap only.
  - `1` stop — `v = 0`.
  - `2` slide — `v = (v - vn·n) × (1 - friction)`.
  - `3` rebound — `v = (v - 2·vn·n) × restitution`.
- Velocity response is gated on `vn < 0` (only if the tip was moving into the surface).
- **Sustained contact = drag.** Slide friction is a fixed fraction per frame, so a tip *pressed* into a collider every frame (tropism into the ground) loses `friction` of its speed every frame (0.3 → ×0.7 per frame). Crawling tips slow down until each segment follows the instantaneous force: V-kinks and folded tips. For roots on terrain, hold them with **hug** (offset ≥ ~1 tip radius, so the tube hovers off the collision band), `tropism_strength` ≈ 0 (downhill keeps the slope bias), and/or `friction` 0. Coulomb friction (loss ∝ normal speed) is the candidate model fix — see [todo.md](todo.md).

**Writeback.** Commit `P_new`, `v`, arc attributes.

Parms: `collision_enable`, `surface_band`, `friction`, `restitution`; ground: `ground_enable`, `ground_collide`, `ground_side`, `ground_response`, `ground_outside`, `ground_thickness`.

**Heightfield ground (optional).** The 2D `height` layer of a Houdini heightfield merged into the objects input, read natively — no VDB conversion (fine roots vs metre-scale terrain; the heightfield already is the exact surface). With no heightfield, or `ground_enable` off, nothing changes.
- Bind (as in `hou/scripts/ocl/refs/inputs.cl`): `#bind volume height float input=1 read optional xformtovoxel resolution voxelsize noforcealign`. `noforcealign` is required when a point kernel reads a volume. H22 volumes have no `worldSample`: SOP → index with `bg_hf_index(P, @height.xformtovoxel)` (P as a **row vector** — verified against VEX `volumesample`, max diff 1.2e-4), then `@height.sample2d(index)` (bilinear). The height doesn't depend on `P.y`.
- `bg_ground_sdf` (in `biogrowth.cl`): signed distance `(P.y − h) / sqrt(1 + |∇h|²)` (positive above) and normal `(−∂h/∂x, 1, −∂h/∂z)` normalised, from five bilinear heights (central differences, step = `voxelsize_x`). First order: exact on planes, close near the surface where it matters.
- `ground_side`: **Above** — tips stay above ground; **Below** — sign flipped, tips stay underground; **Weave** — no ground collision.
- `ground_thickness` (canonical, tip radii, default 10): a tip already deeper than this on the wrong side of the ground **at the start of the step** is under the terrain — the ground ignores it instead of snapping it back to the surface (a root that fell off the edge and grows back underneath stays under). Testing the start, not `P_new`, still catches a fast tip that dives in one frame. `interior_collision_snap` tests the node's current depth.
- `ground_outside`: **No Ground** (default) — beyond the heightfield bounds (`bg_hf_inside`, index outside `[0, xres] × [0, yres]`) there is no ground, roots fall / grow freely; **Extend Border** — `sample2d` clamps, the border heights extend forever.
- Assumes the standard heightfield orientation (ground in world XZ, up +Y).
- Soft ground forces — **hug**, **downhill** and **flow** — live in `surface` (see [VDB contributor pattern](#vdb-contributor-pattern)); collision here stays the last word on penetration.

**Why collision stays fused in apply.** It is a *position resolver*, not a force: it must run after the step (tests the post-step `P_new`), needs `v` / `P_new` register-resident across snap + response, and writes attributes no contributor touches. Avoid, by contrast, fits the contributor contract and lives in its own kernel ([archive/avoid.md](archive/avoid.md)).

### topology (Attribute Wrangle, point) — two spawn paths
Outer filter: `is_tree_node == 1 AND active == 1`. The `active` check is a guard so that any future kernel that kills a tip mid-frame can't produce orphan children. Two independent spawn paths:

**Tip extension** — fires on `is_tip == 1 AND arc_since_spawn >= step_size`:
- Add child at `v@P` (parent's current position — tail). Polyline parent→child.
- Child: `v=parent.v × child_velocity_inherit`, `arc_since_spawn=0`, `att_*/acc_*/att_count=0`, `is_tip=1`, `is_tree_node=1`, `active=1`, `birth_time=@Time`.
- Parent: `is_tip=0`, `arc_since_spawn -= step_size`, `v={0,0,0}` (frozen interior).
- Early return — one spawn per point per frame.

**Interior branching (SCA-gated lateral spawn)** — fires on `is_tip == 0 AND att_count > 0 AND lateral_count < max_laterals_per_node AND lateral_pressure >= threshold`, where
```
threshold = lateral_base_threshold
          × (1 + split_depth × vigor_penalty  × (vigor_filter_enable > 0))
          × (1 + dominance_k  × f@dominance   × (dominance_enable    > 0))
```
— vigor and dominance modulators stack multiplicatively; each enable flag collapses its factor to 1 when disabled (zero-cost-when-off without a Switch-SOP):
- Orient via phyllotaxis + Leonardo pitch (independently toggled): `phyllo_enable` rotates azimuth around parent-tangent by `phyllo_angle × phyllo_index` (golden-angle spiral); `leonardo_enable` sets pitch from radius ratio `cos(θ) = (r_lateral / r_parent)²` (force-balance) instead of user-dialed `lateral_pitch`. Both off → fallback `dir = normalize(last_att_force)`. `init_v = dir × lateral_speed_init`.
- Add child at `v@P` (same position as parent). Polyline parent→child.
- Child: `v = init_v`, `split_depth = parent.split_depth + 1` (lateral increments depth — bifurcations only), `lateral_pressure = 0`, `last_att_force = {0,0,0}`, rest matches tip-extension child.
- Parent: `lateral_pressure = 0`, `last_att_force = {0,0,0}`. (Parent `att_*` is reset every frame by `integrate`'s interior branch, not here.) Parent stays `is_tip=0`, `v={0,0,0}`.

**Swap vs classical SCA.** The former "immediate branch on `att_count > 0`" path was removed in vigor Stage 3. The threshold formula approximates apical dominance: at `vigor_penalty=0` all depths share one threshold (set it low to approximate classical behaviour with ~1-frame delay); at `vigor_penalty > 0` deep lineages take proportionally longer to sprout, producing a frontier-dominated tree without explicit hormone simulation.

Arc-length on the tip path preserves overshoot and is drift-free under variable `dt`.

Both spawn paths write `child.parent_id = @ptnum`. Post-split-streams, this is permanent — tree_node ptnums never change, so the raw ptnum reference stays valid for the lifetime of the tree.

### murray_propagate (OpenCL @KERNEL)
Per-frame tips→root radius propagation, single-hop. Runs over every tree node with a parent. Each node pushes `r^p` into its parent's `f@murray_acc` with `bg_atomic_add_float` (compare-and-swap loop; siblings race on the slot, but only direct children write it, so retries are rare). Transitive tip→root propagation happens over successive frames — one hop per frame is in sync with how fast topology adds children. Float, not int fixed-point: `r^p` spans many orders of magnitude between sub-mm tips and thick trunks — the former `(int)(r^p × 1e4)` rounded small radii to 0 and overflowed int32 on trunks at p = 3, which forced scenes to run radii in a hidden unit.

### murray_finalize (OpenCL @KERNEL)
Runs over every tree node. Skips tips (they keep their spawn-time `pscale` — a tip has no children, so its accumulator is 0). For interior nodes: `pscale = murray_acc^(1/p)` when `murray_acc > 0`, then zero `murray_acc` for next frame. Both kernels are Switch-gated by `murray_enable`; when off, `pscale` stays at spawn-time values.

Ordering with self_collide: `self_collide` on frame N uses `pscale` as written by murray_finalize at end of frame N-1 — one-frame lag, imperceptible at current step sizes.

**Reaction wood (gravity-biased Murray).** In-kernel toggle `reaction_wood_enable` inside `murray_propagate`. When on, the `r^p` contribution pushed into parent is multiplied by `1 + reaction_k × max(0, -dot(branch_axis, up))` where `branch_axis = normalize(child_P - parent_P)`. Only downward-pointing axes get a bonus — hanging/drooping branches thicken ancestors more than vertical ones. See [archive/reaction-wood.md](archive/reaction-wood.md).

### dominance_step (OpenCL @KERNEL) — fused emit + propagate
Runs over every tree node with a parent. Tips atomic_add `dominance_strength × BG_DOMINANCE_SCALE` into parent's `i@dominance_acc`; interior nodes atomic_add `own dominance × dominance_decay × SCALE` into parent's acc. One pass, one atomic per node. Signal walks child → parent one hop per frame; transitive over time. See [archive/apical-dominance.md](archive/apical-dominance.md).

### dominance_finalize (OpenCL @KERNEL)
Runs over every tree node. `f@dominance = dominance_acc / BG_DOMINANCE_SCALE; dominance_acc = 0`. Mirrors `murray_finalize` structure. Together with `dominance_step`, Switch-gated by `dominance_enable`.

### interior_collision_snap (OpenCL @KERNEL) — radius-driven push-out
Interior nodes only (tips are handled in `apply`). Input 1 = `import_objects` (solver Input 2). Murray thickens interior nodes after they froze, so a tube laid down clear of the collider can grow into it. If the closest collider — `collision_sdf` and / or the heightfield ground (same rules as `apply`) — is within `surface_band + pscale` of `P`, push `P` out along its normal by the difference. No-op when clear or when nothing is bound. Switch-gated by solver toggle `collision_snap_enable` (default off). `surface_band` is channel-referenced from the solver.

This is the one deliberate exception to "interior nodes never move": the move is a small radius-driven correction, never a growth step, and it never touches ptnums.

### cull (OpenCL @KERNEL) — attractor proximity kill
Runs on the attractor-only stream (post-split). 27-cell neighbor search over the tree-node grid; any tree_node within `kill_radius` → `active=0`, return.

**Cross-input access.** Cull's primary input is the attractor stream (drives iteration and exposes attractor `@P`); Input 1 is the tree-only stream, bound as:
```cl
#bind point tree_P name=P float3 read input=1
```
Tree positions are read via `vload3(node_idx, (const __global float*) @tree_P.data)` where `node_idx` comes from `sorted_idx[]` (tree-stream ptnums, since the grid was built on the tree side).

The grid detail arrays (`cell_count`, `cell_start`, `sorted_idx`, etc.) propagate through the Blast SOP that performs the split, so they're available on the attractor stream without an explicit cross-input bind. (If the grid is ever moved to be authored only on the tree-only stream, those binds need `input=1` too.)

**No stall kill.** The previous `stall_frames` mechanism was retired 2026-04-19 — its original purpose (preventing static-tip over-spawn in the direct-step model) is now handled at the source by `arc_since_spawn` in topology. Archived with revival recipe in [archive/optimization.md](archive/optimization.md). Re-add if VDB obstacles ever cause trapped-attractor accumulation.

**No dead-tip cull.** We tried it (Stage 2, Apr 2026) and dropped it: newborn tips flickered in/out before accumulating attract signal, and orphan tips are cheap (attract writes to them only when picked). If perf ever degrades from stranded tips, revisit with either a newborn grace period (`@Time - birth_time >= grace`) or a geometric bounds test (tip `P` outside scatter bbox → `active=0`).

### unactive_group + blast_unactive (attractor-only stream)
Group Expression creates `del` group from `@active==0 && @is_attractor==1` — the `is_attractor` guard is load-bearing: it prevents accidental deletion of any tree_node that might ever get `active=0`, preserving the split-streams ptnum invariant. Blast deletes. Runs every frame on the attractor stream only.

### del_grid_attr (Attribute Delete, post-merge)
Strips transient grid attribs before feedback: `cell_count`, `cell_start`, `cell_offset`, `sorted_idx`, `cell_size`, `total_cells`, `grid_min`, `grid_res`. Persistent attribs (`murray_acc`, `dominance_acc`, all point attribs) are not stripped.

---

## Biological rules

Synthetic reference for the rules layered onto the SCA core. Each rule is gated by a Switch-SOP `<rule>_enable` (where applicable) or in-kernel parm. Per-feature plan docs are archived in `doc/archive/` for historical reference.

### Vigor — depth-cycled grid filter + lateral pressure

Approximates apical dominance through two coupled effects: (1) interior nodes participate in the spatial grid only every `2^min(split_depth, depth_cap)` frames, with phase stagger by depth, so deep lineages effectively "see" attractors less often; (2) lateral pressure threshold scales with depth so deeper nodes need more accumulated pull to spawn.

- **Grid filter** (`grid_count` / `grid_scatter`): `bg_grid_eligible(split_depth, tick, vigor_depth_cap, vigor_phase_stride)` gates interior nodes. Tips always participate. Same predicate must run in both kernels or cell offsets corrupt.
- **Pressure accumulator** (in `integrate` interior branch): each frame, `lateral_pressure += length(att_signal) × dt`. Consumed in topology's interior-branch threshold.
- **Threshold modulator** (in topology): `threshold = lateral_base_threshold × (1 + split_depth × vigor_penalty × (vigor_filter_enable > 0)) × ...`. Multiplicative stack with dominance and damage consumers.

Parms: `vigor_filter_enable`, `vigor_depth_cap`, `vigor_phase_stride`, `vigor_penalty`, `lateral_base_threshold`.

### Self-collide — tip repulsion with ancestor exclusion

27-cell tip-only repulsion preventing fine roots from clustering. Ancestor walk (up to `ancestor_hops` levels each direction) excludes recent kin so a tip doesn't repel its own immediate parent / grandparent.

- Force per neighbour: `normalize(delta) × (1 - smoothstep(0, r_sum, d))` where `r_sum = (r_me + r_other) × self_collide_range`.
- Atomic-add into `force` (single-writer per point post-split-streams; plain float3, no int fixed-point).
- Per-node radius `f@pscale` (Murray-driven on interior, spawn-time on tips).

Parms: `self_collide_strength`, `self_collide_range`, `ancestor_hops`. Switch-SOP: `self_collide_enable`.

### Allometric length limit (McMahon)

Tip growth slows / stops when arc-length-since-last-lateral exceeds a thickness-scaled maximum. `L_max = allometric_k × pscale^allometric_exponent`. Closes the Murray-radius → growth-extent feedback loop.

`allometric` velocity modifier (tips only, Switch-gated):
```
ratio = clamp(arc_total_since_lateral / L_max, 0, 1)
gf    = 1 - pow(ratio, allometric_curve)    # 1→0 as ratio→1
v *= gf
```

Stacks multiplicatively with senescence, branch-autonomy and damage growth-factors. (Originally a cull kernel setting `active=0` — replaced because killing tips orphaned future children and flickered.)

Parms: `allometric_enable`, `allometric_k`, `allometric_exponent`, `allometric_curve`. Schema: `f@arc_total_since_lateral` (accumulated in apply, reset on lateral spawn).

### Senescence — per-lineage maturity

Per-lineage growth arrest. Mirror of allometric's shape but uses cumulative path from seed instead of since-last-lateral, so it bounds total lineage length rather than per-segment length. Tips that have grown a long way down a long lineage slow and freeze. Composes commutatively with allometric (per-segment) and the other velocity modifiers — both fire in the modifier chain between `integrate` and `apply`.

```
ratio = clamp(arc_total_since_seed / senescence_max_arc, 0, 1)
gf    = 1 - pow(ratio, senescence_curve)
v *= gf
```

Tip-only filter; runs in its own OCL kernel (`biogrowth_senescence.cl`) so it can be Switch-gated independently. Parms: `senescence_enable`, `senescence_max_arc`, `senescence_curve`. Schema: `f@arc_total_since_seed` accumulated in `apply`, inherited at every spawn.

### Branch autonomy — light-debt growth scaling

Per-node `f@light_credit` accumulates from a scalar `irradiance` VDB on the objects input, decays slowly. Tip velocity scales by `pow(light_credit / mortality, curve)` — shaded tips dim smoothly. No deletion (preserves the split-streams invariant); damage produces *freeze*, not vanish. Render-side fade is the path for visual self-pruning.

`branch_autonomy` velocity modifier (Switch-gated):
- **All tree_nodes**: `light_credit += (intake - drain) × dt` where `intake = irradiance × intake_gain` and `drain = damage × intake_drain × (damage_enable > 0)`. Multiplicative decay `*= (1 - decay × dt)`.
- **Tips**: `v *= pow(clamp(light_credit / mortality, 0, 1), curve)`.

`irradiance` is a **scalar** VDB on the objects input, distinct from the float3 `light_dir` field used by phototropism. Diffuse-shade scenes need both: `irradiance` carries magnitude (credit accumulation), `light_dir` carries direction (tip steering).

Parms: `branch_autonomy_enable`, `light_credit_grace`, `light_credit_decay`, `light_credit_mortality`, `light_credit_curve`, `light_credit_intake_gain`. Schema: `f@light_credit` seeded to grace value, inherited at every spawn.

### Murray's rule — radius propagation

Per-frame tips→root `r_parent^p = Σ r_child^p` propagation via a float CAS-atomic accumulator (scale-free: works at any world size). Replaces geometric per-depth taper with biology-backed thickness from descendant count. Single-hop per frame; transitive over time. `p=2` (da Vinci pipe model) or `p=3` (true Murray hydrodynamic) — `p=3` recommended to keep seed radius proportional in large trees.

Two-kernel pattern (atomic-write + finalize-read can't safely fuse):
- **murray_propagate**: each child atomic_adds `r^p × mult × damage_factor` into parent's `murray_acc`. `mult` carries reaction-wood bias; `damage_factor` carries the damage modulator.
- **murray_finalize**: interior `pscale = (acc / scale)^(1/p)`, then reset acc.

Parms: `murray_enable`, `murray_exponent`, `damage_enable`. Switch-SOP gates the propagate+finalize pair.

### Reaction wood — gravity-biased Murray

In-kernel toggle inside `murray_propagate`. Multiplies the `r^p` push-to-parent by `1 + reaction_k × max(0, -dot(branch_axis, up))`. Drooping branches (downward axis) thicken ancestors more than vertical ones. One-line variation on Murray, no separate kernel.

Parms: `reaction_wood_enable`, `reaction_k`, `up`.

### Apical dominance — auxin-like suppression

Tips emit a suppression signal that flows child → parent (basipetally) one hop per frame, attenuating with `dominance_decay`. Interior nodes propagate their own dominance further. Damaged tips emit less; lose a leader and dominance drains over a few frames → dormant lateral buds upstream wake up (emergent reiteration).

Two-kernel pattern (same shape as Murray):
- **dominance_step** (fused emit + propagate): tips push `strength × (1 - damage × damage_enable)` into parent.acc; interiors push `own dominance × decay` into parent.acc.
- **dominance_finalize**: `f@dominance = acc / scale; acc = 0`.

Consumer: topology threshold modulates by `(1 + dominance_k × dominance × (dominance_enable > 0))`. Multiplicative stack with vigor and damage.

Parms: `dominance_enable`, `dominance_strength`, `dominance_decay`, `dominance_k`. Schema: `i@dominance_acc`, `f@dominance`.

### Damage — orthogonal event bus

Per-node `f@damage ∈ [0,1]` written by event sources, consumed by other rules via `(1 - damage × damage_enable)` modulators. Decoupled from any single rule — composes with everything. Children inherit parent damage at spawn (continuation, not a propagation hop).

**Sources:**
- **`damage_field` kernel** — VDB-driven (pyro heat, painted danger zones, animated burn fields). Reads scalar `damage_field` VDB on the objects input, accumulates `(sample - threshold) × gain × dt` per frame. Switch-SOP `damage_field_enable`.
- **`damage_propagate` kernel** — parent → child `max(self, parent × decay)` propagation. State inheritance, not event accumulation. One hop per frame; transitive over time. Switch-SOP `damage_propagate_enable`.
- **Scripted breakage** — drop a small wrangle on the tree-only stream for one-off events: `if (@Frame == N && @ptnum == X) @damage = clamp(@damage + 1.0, 0, 1);`. Tree_node ptnums are stable post-split-streams, so direct ptnum references work.
- **Collision impulse** (planned, see [todo.md](todo.md)): inside `apply`'s collision stage, accumulate `damage += impulse_gain × push` when push exceeds a threshold.

**Consumers** (all gated by master `damage_enable`):
- **Dominance emission** — damaged tips emit less suppression → reiteration upstream of damage.
- **Murray contribution** — damaged subtrees stop pumping radius into ancestors → trunks visibly thin.
- **Tip growth-factor** (`damage_growth` velocity modifier) — `v *= 1 - damage`; damaged tips slow / freeze. Stacks with the other modifiers.
- **Branch autonomy intake drain** — damaged branches die faster under marginal light.

Parms: `damage_enable`, `damage_field_gain`, `damage_field_threshold`, `damage_propagate_decay`, `damage_intake_drain`. Schema: `f@damage` seeded 0, inherited at every spawn.

### Phyllotaxis + Leonardo — lateral spawn orientation

In-VEX inside topology's interior-branch spawn. Two independent toggles, four combinations:
- **Phyllotaxis** (azimuth): rotates the lateral's azimuth around the parent tangent by `phyllo_angle × phyllo_index` per spawn. Golden-angle (137.5°) produces spiral arrangements.
- **Leonardo** (pitch): force-balance angle from radius ratio, `cos(θ) = (r_lateral / r_parent)²`. Thin laterals peel off near 90°, fat ones stay shallow.
- **Both off**: fallback `dir = normalize(last_att_force)` (attractor-driven).
- **Per-node lateral cap**: `i@lateral_count` gated by `max_laterals_per_node` prevents node crowding when `kill_radius` is small.

Parms: `phyllo_enable`, `phyllo_angle`, `leonardo_enable`, `lateral_pitch`, `lateral_speed_init`, `max_laterals_per_node`. Toggles use multiplicative-by-flag pattern (no Switch-SOP).

### Sweep meshing (post-solver, `bg_surface`)

Per-frame tube meshing outside the solver: `offset_lateral_start → polypath → resample → frames → sweep2 → uv_from_dist_root`.
- **No radius blur, no edge smoothing** (removed 2026-11-27 — renders cleaner without). The Attribute Blur on `pscale` dated from the integer-Murray / `taper_decay = 1` era, when it hid single-node radius spikes; at junctions it bled the parent's radius into the lateral's first points (tucked inside the parent by `offset_lateral_start`) and produced collars. Branch collars, if wanted, are a deliberate flare (see [todo.md](todo.md)).
- **Radius**: `pscale` is the real tube radius in world units (Murray-driven); Sweep reads it directly (Transform Using Curve Point Attributes), × Sweep Radius = `bg_surface`'s `scale_radius` (default 1). `scale_radius` is a mesh-only look control: the solver and its collisions keep the unscaled radius (> 1 tubes dig into colliders and the ground, < 1 they float).
- **Frames**: `frames` (Orientation Along Curve) writes `N` (tangent) + `up`, parallel-transported. Required: Sweep follows Houdini's instancing rules — without `N` it orients cross-sections by `v`, and interior nodes have `v = 0` (degenerate, bow-tie sections). The same frame is the base for non-round sections (vec3 `scale`, see [todo.md](todo.md)).
- **UVs**: Sweep's convention is **u around the tube, v along the curve**. Sweep's Compute UVs gives u (0–1, Length-Weighted UVs **off** — on, it produced u in the 1e7–1e8 range at these radii); `uv_from_dist_root` (vertex wrangle) overrides `v = dist_root × v_scale` (default `1 / (2π · base_radius)`, square texels at tip radius). Continuous across junctions and attached to frozen nodes, so textures neither stretch nor swim as the tree grows — Sweep's own along-curve v restarts wherever polypath splits a chain, e.g. when a new lateral appears. The wrangle reads `dist_root` with `point(0, "dist_root", @ptnum)`: in a vertex wrangle a typed `f@` binding creates an empty vertex attribute instead of falling back to the point one.
- **Junctions**: `offset_lateral_start` reads `i@is_lateral_start` and tucks each lateral's first vertex inside the parent tube to hide Y-junction seams. Watertight junctions (`sweep → VDB from Polygons → Convert VDB`) are on the [roadmap](todo.md).
- **Attributes**: Sweep copies every backbone attribute to the mesh except transform ones (`^P ^N ^up ^pscale ^scale ^orient …`), so the whole output contract — including `v` for velocity motion blur — reaches the mesh points.

---

## Attribute schema

**Tree nodes:**
- Identity: `P`, `is_tree_node=1`, `is_attractor=0`, `active=1`, `is_tip` (1=tip, 0=interior), `birth_time`.
- Physics state (tips; zeroed on interior): `v@v`, `f@arc_since_spawn`.
- Arc-length state:
  - `f@arc_total_since_lateral` — arc since most recent lateral spawn (or seed for trunk lineage). Resets on lateral spawn, inherited on tip extension. Consumed by `allometric`.
  - `f@arc_total_since_seed` — cumulative arc from root, never resets. Inherited on every spawn. Consumed by `senescence`.
- Branch autonomy: `f@light_credit` — light-debt accumulator; seeded to `light_credit_grace`, inherited at every spawn. Updated each frame by the `branch_autonomy` modifier from the `irradiance` VDB.
- Damage: `f@damage` — event-bus scalar in `[0, 1]`; seeded 0, inherited at every spawn. Written by `damage_field` and `damage_propagate`; read by dominance, Murray, `branch_autonomy` (light-credit drain) and `damage_growth` (tip growth-factor).
- Attract accumulator (reset every frame by integrate on both tip and interior branches): `i@att_ix/iy/iz`, `i@att_count`.
- Shared contributors accumulator (reset every frame by integrate): `v@force` (plain float3; writers all target their own point, no atomic needed). POP convention: forces accumulate in `force`, the integrator consumes and clears it (mass = 1, so it is an acceleration).
- Vigor state: `i@split_depth` (bifurcation count; seed=0, increments on lateral spawn only), `f@lateral_pressure` (interior pull accumulator, reset on lateral spawn), `v@last_att_force` (direction of last accumulated pull, used as fallback orientation when both `phyllo_enable` and `leonardo_enable` are off).
- Phyllotaxis / cap state: `i@lateral_count` (per-node counter of laterals spawned from this node; gated by `max_laterals_per_node`), `i@phyllo_index` (azimuth rotation counter; inherits + increments on tip-extension, resets on lateral spawn).
- Apical dominance: `i@dominance_acc` (int fixed-point accumulator; children atomic_add their decayed dominance into parent's slot each frame; reset by finalize), `f@dominance` (post-finalize float, consumed by topology threshold).
- Self-collide state: `i@parent_id` (raw ptnum of parent; set at spawn; permanent post-split-streams since tree_node ptnums never change; seed=-1), `f@pscale` (per-node tube radius in world units; seed=`base_radius`, mainline inherits unchanged, lateral = `base_radius × taper_decay` — then overwritten every frame on interior nodes by Murray's finalize).
- Murray state: `f@murray_acc` (float accumulator for `Σ r_child^p`; reset each frame by finalize on interior nodes, always 0 on tips).
- Sweep-meshing marker: `i@is_lateral_start` (set to 1 on lateral children in topology; 0 otherwise). Read by `offset_lateral_start` in the mesh chain.

**Attractors:** `P`, `is_tree_node=0`, `is_attractor=1`, `active=1`, `closest_node` (debug/viz).

**Detail (persistent through sim):** none.

**Detail (transient, stripped by del_grid_attr):** `cell_count[]`, `cell_start[]`, `cell_offset[]`, `sorted_idx[]`, `cell_size`, `total_cells`, `grid_min`, `grid_res` — stripped at end of frame; rebuilt next frame.

---

## Output contract (public)

What `bg_output` delivers on the tree points (its first output; inside, `split_not_attractors` separates the tree from the leftover attractors, which leave on output 2). This is the public API: internal attributes above may change, these names don't. Aligned on Houdini solver conventions; built for technical artists who shade it themselves.

| Attribute | Type | Meaning |
|---|---|---|
| `P`, `v` | vec3 | position; velocity (tips move, interior = 0 → velocity motion blur on growing tips) |
| `pscale` | float | tube radius, world units (Murray-driven) |
| `id` | int | stable identity (= ptnum; tree ptnums never change) |
| `parent_id` | int | parent point, -1 on seeds |
| `branch_id` | int | new at each seed / lateral start, inherited along the branch — per-branch variation |
| `split_depth` | int | branch order (bifurcations from the seed) |
| `birth_time`, `age` | float | seconds; `age = Time − birth_time` |
| `dist_root` | float | distance from the root along the tree (continuous across junctions) |
| `dist_branch` | float | distance from the branch start |
| `dist_to_tip` | float | distance to the nearest tip downstream — fresh-growth gradients |
| `growth_rate` | float | average speed while the node was a tip (tips: current speed) — bark stretch |
| `vitality` | float | `growth_rate / max_speed` (the solver's speed clamp — natural 0–1) |
| `damage`, `light_credit`, `dominance` | float | rule state (event bus, light debt, apical suppression) |
| `dead` | float | `max(damage, light starvation)` — dead-wood mask, 0–1 |
| `is_tip`, `is_lateral_start` | int | flags (kernels can't bind groups) |
| groups `tip`, `lateral_start` | — | same as the flags, for selection |
| detail `max_age`, `max_depth`, `max_pscale`, `max_dist_root`, `max_dist_to_tip` | float / int | per-frame maxima over the tree |

**Raw units, no look decisions.** Attributes are in seconds, world units and counts — stable (frozen nodes keep their values frame to frame), parameter-free, and meaningful in any scene. Normalization is a look choice and belongs to the shader: divide by the detail max for "relative to the current tree" (it drifts as the tree grows — newest tip 0, seed 1), or by your own constant for an absolute look (e.g. wood fully mature after N seconds). Detail attributes reach Karma as constant primvars. Only quantities with a natural ceiling are delivered as 0–1 (`vitality`, `dead`).

**How it's computed** (outside the solver, no re-sim needed):
- `tree_passes` (detail wrangle) — topology only appends, so a parent always has a lower ptnum than its children: one forward loop gives `branch_id`; one backward loop gives `dist_to_tip` and each parent's freeze time (= birth of its mainline child), hence `growth_rate = segment length / (freeze − birth)`.
- `contract` (point wrangle) — `id`, `age`, distances, `vitality`, `dead`, groups; maxima via `setdetailattrib(…, "max")`.
- `strip_internal` — removes `att_*`, `force`, `murray_acc`, `dominance_acc`, `lateral_pressure`, `last_att_force`, `phyllo_index`, `lateral_count`, `arc_*`, `is_tree_node`, `is_attractor`, `active`, `closest_node`.

**`v` and instancing.** Houdini's instancing rules (Copy to Points, Sweep with transform attributes) orient by `N`, falling back to `v`. Interior nodes have `v = 0` — always provide `N` (e.g. Orientation Along Curve) before instancing or sweeping, as `bg_surface` does.

---

## Force contract

Every contributor (attract + shared) must:
1. Pre-normalize its direction to unit length.
2. Scale by its own `<name>_strength` parm.
3. Skip non-tips in its inner loop.
4. Write to the appropriate accumulator:
   - `attract` → `att_*` + `att_count` (averaged in integrate).
   - All others → shared `v@force` (raw vector sum; each contributor's strength is its own knob; single-writer-per-point so plain `@force.set(@force + f)`).

Cross-point atomics are used only where several points genuinely write into the same slot. Two flavours, helpers in `biogrowth.cl` (package include `<biogrowth/biogrowth.cl>`, file `hou/package/ocl/include/biogrowth/biogrowth.cl`):
- **Int fixed-point** where values are bounded and contention can be high: `att_*` (`BG_DIR_SCALE = 1e4`, many attractors racing on one node — int32 max ≈ 214k unit-vectors per axis), `dominance_acc` (`BG_DOMINANCE_SCALE`, unitless signal). Recipe: [archive/acc-int-atomic-revival.md](archive/acc-int-atomic-revival.md).
- **Float CAS** (`bg_atomic_add_float`) where values span orders of magnitude and only a few writers share a slot: `murray_acc` (children → parent).

**Naming convention.** Houdini solver names where one exists (MPM / FLIP / Vellum / POPs): `v` (velocity), `force` (per-frame force accumulator), `pscale` (radius), `id`, `age`. Otherwise `_acc` suffix = internal **accumulator** (persistent per-point, written by one or more contributors, consumed/reset per frame): `f@murray_acc`, `i@dominance_acc`; `att_*` predates the convention and is its own namespace. Acceleration is never a persistent attribute — it lives as a local variable (`float3 a`) inside `integrate`.

**Failure mode.** A contributor that skips the contract (e.g. writes a raw `1/d²` obstacle field into `force`) dominates every other contributor near strong gradients. Opt-outs are deliberate and documented in the kernel header (density, photo, self_collide sum weighted vectors).

---

## Solver parameters

On `bg_solver` (the Solver SOP), in panel order. **Canonical units:** `base_radius` is the tip radius in world units and the only world-unit parameter; lengths, speeds and strengths are expressed in tip radii, so one preset works at any scene size. Inner readers convert back to world values (`ch("../../../x") * ch("../../../base_radius")`), so geometry and VDBs stay in world units. Unit column: **world** = scene units; × r = multiplied by `base_radius` for the world value; — = unitless. Scene values from `hou/biogrowth.hiplc` (2026-11-30).

| Parm | Unit | Scene value | Notes |
|---|---|---|---|
| **Sim** | | | |
| **Growth** | | | |
| **Grid** | | | |
| `cell_size` | × r | 160 | uniform-grid cell size; keep ≥ `perception_radius` (27-cell search) |
| `perception_radius` | × r | 80 | attractor search radius |
| `step_size` | × r | 4 | arc length between spawned nodes (segment length) |
| `kill_radius` | × r | 16 | attractor removal distance |
| **Shape** | | | |
| `base_radius` | **world** | 0.78125 | tip tube radius in world units — **the canonical unit**; keep ≤ ½ `perception_radius` in effect (canonical `perception_radius` ≥ 2) |
| `taper_decay` | — | 0.8 | lateral birth radius = `base_radius × taper_decay` |
| `max_laterals_per_node` | — | 3 | cap on laterals per node |
| `lateral_base_threshold` | × r | 1600 | accumulated pull needed to sprout a lateral at depth 0 |
| **Senescence** | | | |
| `senescence_enable` | toggle | on | Switch-gate `senescence` |
| `senescence_max_arc` | × r | 32000 | lineage length from the seed at which growth arrests |
| `senescence_curve` | — | 2 | falloff sharpness |
| **Vigor** | | | |
| `vigor_filter_enable` | toggle | on | depth-cycled grid filter (`grid_count` / `grid_scatter`) |
| `vigor_depth_cap` | — | 2 | depth ≥ cap joins the grid every `2^cap` frames |
| `vigor_phase_stride` | — | 1 | phase stagger per depth |
| `vigor_penalty` | — | 0.5 | threshold growth per depth: `base × (1 + d × penalty)` |
| **Apical Dominance** | | | |
| `dominance_enable` | toggle | on | Switch-gate `dominance_step` + `dominance_finalize` |
| `dominance_strength` | — | 2 | tip emission per frame |
| `dominance_k` | — | 1 | lateral-threshold multiplier from dominance |
| `dominance_decay` | — | 0.99 | per-hop attenuation toward the root |
| **Murray** | | | |
| `murray_enable` | toggle | on | Switch-gate `murray_propagate` + `murray_finalize` |
| `murray_exponent` | — | 2 | 2 = pipe model, 3 = Murray |
| `murray_reaction_enable` | toggle | off | reaction wood (gravity-biased Murray) |
| `murray_reaction_k` | — | 0.3 | reaction-wood bias: `1 + k × max(0, −dot(axis, up))` |
| `murray_reaction_up` | — | 0 1 0 | up axis for reaction wood |
| **Phyllotaxis / Leonardo** | | | |
| `leonardo_enable` | toggle | on | pitch from `cos θ = (r_lat / r_parent)²` |
| `phyllo_enable` | toggle | off | golden-angle azimuth rotation of laterals |
| `phyllo_angle` | — | 68.75 | azimuth step per lateral (degrees) |
| `lateral_pitch` | — | 0.3 | pitch lerp when Leonardo is off: 0 perpendicular, 1 parallel |
| `lateral_speed_init` | × r | 1600 | initial speed of a lateral child |
| **Allometric** | | | |
| `allometric_enable` | toggle | on | Switch-gate `allometric` |
| `allometric_k` | × r^(1−exp) | 343.899 | `L_max = k × radius^exp`, lengths in tip radii |
| `allometric_exponent` | — | 0.667 | McMahon: 0.667 |
| `allometric_curve` | — | 0.75 | falloff sharpness |
| **Branch Autonomy** | | | |
| `branch_autonomy_enable` | toggle | off | Switch-gate `branch_autonomy` (light debt) |
| `light_credit_grace` | — | 0.05 | initial light credit |
| `light_credit_decay` | — | 10 | credit decay rate (per second) |
| `light_credit_mortality` | — | 0.005 | credit below which tips stall |
| `light_credit_intake_gain` | — | 1 | credit intake per unit `irradiance` |
| `light_credit_curve` | — | 2 | falloff sharpness |
| **Damages** | | | |
| `damage_enable` | toggle | off | master switch for damage consumers |
| `damage_intake_drain` | — | 2 | light-credit drain per unit damage |
| `damage_field_enable` | toggle | on | Switch-gate `damage_field` |
| `damage_field_gain` | — | 0.5 | accumulation gain from the `damage_field` VDB |
| `damage_field_threshold` | — | 0.1 | field value below which nothing accumulates |
| `damage_propagate_enable` | toggle | on | Switch-gate `damage_propagate` |
| `damage_propagate_decay` | — | 0.5 | parent → child decay |
| **Physics** | | | |
| **Integrator** | | | |
| `max_speed` | × r | 160 | velocity clamp; ≥ `step_size / dt` or topology never spawns |
| `damping` | — | 1 | `v × (1 − damping·dt)`; keep < 1/dt |
| **Attractors** | | | |
| `attract_strength` | × r | 500 | attract force on the winning node |
| `child_velocity_inherit` | — | 1 | `child.v = parent.v × this` on spawn |
| **Tropism (built-in)** | | | |
| `tropism` | — | 0 -1 0 | built-in tropism direction |
| `tropism_strength` | × r | 10 | built-in tropism force |
| **Collisions** | | | |
| `collision_enable` | toggle | off | collision in `apply` |
| `collision_snap_enable` | toggle | off | Switch-gate `interior_collision_snap` |
| `surface_band` | × r | 0 | extra clearance from the collider, on top of the tube radius |
| `friction` | — | 0 | slide response |
| `restitution` | — | 0.5 | rebound response |
| **Ground (heightfield)** | | | |
| `ground_enable` | toggle | on | optional heightfield ground (`height` layer on the objects input) |
| `ground_side` | — | above | Above / Below (tips stay underground) / Weave (no ground collision) |
| `ground_collide` | toggle | on | collide with the ground (radius-aware) |
| `ground_response` | — | slide | None / Stop / Slide / Rebound on ground contact |
| `ground_outside` | — | none | beyond the terrain: No Ground (fall) / Extend Border |
| `ground_thickness` | × r | 10 | a tip deeper than this under the ground at the start of a step is under the terrain: ignored, not snapped back |
| `ground_hug` | toggle | on | spring toward the ground at an offset (`surface` kernel) |
| `ground_hug_strength` | × r | 800 | full hug force, reached at `ground_hug_range` from the target |
| `ground_hug_offset` | × r | 1.5 | tube surface to ground: hover height (Above) / cover depth (Below); unused in Weave |
| `ground_hug_range` | × r | 20 | distance over which the hug ramps from 0 to full |
| `ground_downhill` | toggle | on | gravity on the ground tangent plane (fall line); zero on flat ground |
| `ground_downhill_strength` | × r | 800 | downhill force on a vertical slope |
| `ground_downhill_exponent` | — | 1 | slope response: × sin(slope)^exp — > 1 favours steep slopes |
| `ground_flow` | toggle | on | steer up the `flow` layer gradient (generic 0–1 guide layer), along the ground |
| `ground_flow_strength` | × r | 1000 | flow force × layer weight |
| `ground_flow_threshold` | — | 0 | layer value where the force starts |
| `ground_flow_range` | — | 1 | ramp width above the threshold (layer units) |
| `ground_flow_width` | × r | 10 | full force where the layer rises by 1 over this; proportional below (0 on a channel crest) |
| **Constraints** | | | |
| **Avoid** | | | |
| `avoid_enable` | toggle | off | Switch-gate `avoid` |
| `avoid_range` | × r | 800 | distance from `avoid_sdf` where steering starts |
| `avoid_strength` | × r | 3200 | avoid force |
| **Self Collisions** | | | |
| `self_collide_enable` | toggle | off | Switch-gate `self_collide` |
| `ancestor_hops` | — | 6 | kin excluded from self-collide (hops each way) |
| `self_collide_range` | — | 0.4 | contact buffer, × `(r_me + r_other)` |
| `self_collide_strength` | × r | 1600 | repulsion force |
| **Surface Project** | | | |
| `surface_enable` | toggle | off | VDB surface part of `surface` (its Switch also passes for ground hug / downhill) |
| `surface_strength` | × r | 320 | pull toward the `surface_sdf` iso-level |
| `surface_range` | × r | 80 | falloff distance |
| `target_iso` | × r | 0 | iso-level offset from the surface |
| **Density** | | | |
| `density_enable` | toggle | off | Switch-gate `density` |
| `density_strength` | × r | 800 | up-gradient force |
| `density_threshold` | — | 0 | field value where the force starts |
| `density_range` | — | 1 | ramp width above the threshold (field units) |
| `density_gradient_weight` | — | 1 | blend: unit direction (0) ↔ raw gradient magnitude (1) |
| `density_reference_mag` | ÷ r | 0.0015625 | gradient-magnitude normalizer |
| **Photo** | | | |
| `photo_enable` | toggle | off | Switch-gate `photo` |
| `photo_strength` | × r | 1600 | force along `light_dir` |
