## SOP Network — BioGrowth

**Status:** documents the **post-physics-refactor** target state (see [biogrowth-plan.md](./biogrowth-plan.md)). Live code still reflects the pre-refactor direct-step model until Stage 1 ships. Re-verify node names/prefixes against AppData\Temp after each checkpoint.

Last updated: 2026-04-24 (post-apical-dominance landed: `dominance_step` + `dominance_finalize` between Murray and cull; Murray + dominance moved *before* topology so consumers read this-frame values; `vigor_base_threshold` renamed to `lateral_base_threshold`; per-node lateral cap via `max_laterals_per_node`; phyllotaxis + Leonardo pitch options in topology; reaction-wood gravity bias in `murray_propagate`).

### Two-era model
- **Growth era (this network).** SCA solver grows the tree. Only **tips** integrate under physics; interior nodes freeze on losing tip status. Polyline coherence preserved by construction.
- **Mechanical era (separate downstream deformer, not built yet).** Mature-branch sag, wind, collision run on finished polylines. See Future Extensions in the plan doc.

Single geometry stream inside the solver — tree nodes and attractors stay merged throughout. Grid arrays (`cell_count`, `cell_start`, `cell_offset`, `sorted_idx`) live as detail int[] on the geometry. Each OCL kernel filters by the `is_tree_node` / `is_attractor` / `is_tip` int attributes (groups aren't bindable in OCL).

---

## Outside the solver (setup)

```
 [Add: root_pt]          [Box: attractor_bounds]    [VDB Combine: union]   [VDB Combine: union]
       |                         |                          |                       |
 [AW: set_seed]          [PtsFromVol: scatter]    [constraints bus]       [collision bus]
       |                         |                  soft force VDBs      collision_sdf +
       |                  [AW: set_attractor]      (future: surface,     response_type +
       |                         |                  density, photo)      avoid_weight
       |                  [switchif1]  <-- $SF==1
       |                         |
       v                         v                         v                       v
   (input 0)                (input 1)                  (input 2)               (input 3)
       \______________________\_|_/______________________/_______________________/
                                 |
                    [AW: set_stable_counter]   detail: next_stable_id = 1 if missing
                                 |
                         [SOP Solver: biogrowth]
                                 |
                          [split_attractors]
                            |           |
                   [attractors_rest]  [tree_nodes]
                                          |
                                     [Resample] (optional)
                                          |
                                     [AttribBlur: blur_radius]  (branch_radius, connectivity)
                                          |
                                     [AW: set_pscale]  (@pscale = @branch_radius)
                                          |
                                     [Sweep]  (Round Tube, cols=6)
                                          |
                                       mesh_out
```

Indexing: 0-based throughout this doc (matches Houdini's native convention — `opinputpath("../", N)` and the solver's spare-input indices).

**Note on `switchif1` (frame-1 attractor gate).** Temporary bootstrap. The pipeline already supports streaming attractors via `merge_new_attractors` — each frame, Input 1 of the solver is merged in, so in principle new attractors can appear on any frame. The switchif currently clamps this to `$SF == 1` for a one-shot scatter. Relaxing the gate (or replacing Input 1 with an animated source) is how time-additive attractor animation lands. When that happens: if the upstream animated source can re-emit the same point, a dedup step belongs upstream of merge (the solver does not dedup).

---

## Inside the solver (per-frame)

```
[Prev_Frame]     [Object Merge: attractors]   opinputpath("../", 1)
      \                  /
       \                /
       [Merge: merge_new_attractors]
              |
       [AW: assign_sids]           serial detail wrangle; hands fresh
              |                    next_stable_id values to stable_id=-1 points
       [AW: resize_sid_lookup]     resize(sid_to_ptnum) to next_stable_id
              |
       [OpenCL: resolve_sid_scatter]   sid_to_ptnum[stable_id] = ptnum
              |
       [OpenCL: resolve_parent_id]     parent_id = sid_to_ptnum[parent_stable_id]
              |                        ← all downstream ptnum-chasing kernels run AFTER this
       [AW: grid_bounds]                          [OM: import_constraints]  [OM: import_collision]
              |                                    opinputpath("../", 2)    opinputpath("../", 3)
       [OpenCL: grid_count]                        |                        |
              |                                    |                        |
       [AW: prefix_sum]                    (constraints bus)         (collision bus)
              |                                    |                        |
       [OpenCL: grid_scatter]                      |                        |
              |                                    |                        |
       [OpenCL: attract]                           |                        |
              |                                    |                        |
       [OpenCL: surface / density / photo]                                  |
              |  (soft contributors, input 1 = constraints bus, write acc_*) |
       [OpenCL: self_collide]                                                |
              |  (27-cell self-repulsion; ancestor walk via parent_id)       |
              |                                                             |
       [OpenCL: integrate]  ←──────── input 1 ──────────────────────────────
              |           (fused: tip physics + interior vigor accumulation;
              |            allometric length limit zeroes tip velocity in-kernel)
       [OpenCL: murray_propagate]   child r^p → parent's murray_acc (atomic fixed-point;
              |                     reaction-wood gravity bias multiplies contribution)
       [OpenCL: murray_finalize]    interior r = murray_acc^(1/p); reset accumulator
              |                     (Switch-gated by `murray_enable`)
       [OpenCL: dominance_step]     tips emit strength → parent.dominance_acc;
              |                     interiors emit own·decay → parent.dominance_acc
       [OpenCL: dominance_finalize] @dominance = dominance_acc / SCALE; reset acc
              |                     (Switch-gated by `dominance_enable`)
       [OpenCL: cull]               attractor proximity kill
              |
       [Attribute Wrangle: topology]
              |           (reads this-frame branch_radius + dominance;
              |            spawns children with stable_id=-1, parent_stable_id=parent.stable_id)
       [Group Expression: del_unactive1]   group "del" = @active==0
              |
       [Blast: blast_unactive]             group "del", delete non-selected off
              |
       [Attribute Delete: del_grid_attr]
              |
             OUT
```

Order note: `[resolve sid chain] → attract → [soft contributors] → integrate → murray_{propagate,finalize} → dominance_{step,finalize} → cull → topology`. Murray + dominance run *before* topology so it reads this-frame `branch_radius` and `dominance` (no one-frame lag on those consumers). Avoid and collision are inlined inside `integrate`. Vigor accumulation is also inside `integrate` (interior branch; see below). Allometric length limit (McMahon) is now a velocity-zero step inside `integrate` rather than a separate cull kernel. Any external soft contributor still sits between `attract` and `integrate` and writes its force into `force_acc`; `integrate` reads `force_acc` once at the top of its tip branch.

**Feature enable pattern.** Optional subsystems (`vigor`, `self_collide`, `surface`, `density`, `photo`, `allometric_cull`, `murray`) are toggled by **Switch SOPs** bypassing their respective OCL nodes, driven by solver spare parms `<feature>_enable`. When a feature is off, the Switch routes geometry around the node — zero dispatch cost, and the graph self-documents which subsystems are active. In-kernel `_enable` guards are therefore absent from these nodes; the Switch is the single authority. Each bypassed contributor must leave the graph in a valid state (e.g. `force_acc` zero-init is fine because `integrate` consumes & resets it every frame; interior `lateral_pressure` stays 0 if vigor branch never writes to it — which is the desired "disabled" behavior).

**Stable-id indirection for parent_id.** `blast_unactive` at end of each frame deletes inactive attractors, which shifts ptnums — any `parent_id` stored as a ptnum goes stale across frames. We fix this by storing `i@parent_stable_id` (a monotonically-assigned never-reused id) at spawn, and rebuilding `parent_id` from it each frame via a scatter/gather pair. The resolve chain (`assign_sids → resize_sid_lookup → resolve_sid_scatter → resolve_parent_id`) runs at solver entry so every downstream kernel that walks parents (`self_collide` ancestor walk, `murray_propagate`) sees fresh ptnums. Topology's intra-frame `parent_id = @ptnum` writes for newly-spawned children remain valid through that frame — blast is last.

**Four solver inputs (0-based, matches Houdini).**
- **Input 0** — seed (one-shot, frame-1).
- **Input 1** — streaming attractors (sim feedback path via `merge_new_attractors`).
- **Input 2** — constraints bus (soft force VDBs; `avoid` today, future `vdb_surface` / `vdb_density` / `vdb_photo`). Read-only.
- **Input 3** — collision bus (hard SDF resolver). `collision_sdf` + `response_type` + `avoid_weight` VDBs. Read-only.

Two separate buses because the semantics differ: constraints compose freely as forces (pre-integrate `acc_*` atomic-adds); collision is authoritative and applied inline during integrate (stages 2 and 4). Keeping them on distinct inputs avoids accidentally routing a collision SDF into a soft-force node or vice versa.

**The buses are never combined inside the solver.** Each kernel that needs a VDB wires its own Input N to the appropriate bus's dedicated Object Merge (`import_constraints` for the soft-force bus, `import_collision` for the hard SDF bus). A kernel needing both would take two inputs — Input 1 from one OM, Input 2 from the other — not a single merged bus. Today only `integrate` consumes a VDB bus (collision, via `import_collision`); future `surface` / `density` / `photo` contributors will consume the constraints bus via `import_constraints`.

### merge_new_attractors
Combines prev-frame geometry (tree nodes + surviving attractors) with the Input 1 attractor set. Only merges on frame 1 via Switch-If (`$SF == 1`) outside the solver.

### assign_sids (Attribute Wrangle, serial detail)
Assigns fresh `i@stable_id` values to points carrying `stable_id == -1` (topology spawns children with -1 as placeholder). Reads `i@next_stable_id` (detail, initialized to 1 outside the solver by `set_stable_counter`), iterates all points in ptnum order, and writes back the incremented counter. Serial wrangle is required — parallel would race on the counter; no atomic-increment op returns the value *before* the add in a detail wrangle.

### resize_sid_lookup (Attribute Wrangle, detail)
Ensures `i[]@sid_to_ptnum` length ≥ `i@next_stable_id`. Resizes only on growth; no per-frame realloc once the tree stops adding points.

### resolve_sid_scatter (OpenCL @KERNEL)
Runs over every point. Writes `sid_to_ptnum[@stable_id] = @elemnum`. Rebuilds the reverse lookup each frame — cheap, one write per point.

### resolve_parent_id (OpenCL @KERNEL)
Runs over every point. Sets `@parent_id = sid_to_ptnum[@parent_stable_id]` when `parent_stable_id >= 0`. Skip on seed (`parent_stable_id < 0`). After this kernel, every surviving node's `parent_id` points at its parent's *current* ptnum for this frame.

### grid_bounds (Attribute Wrangle, detail)
`getbbox_min(0) / getbbox_max(0)` over all points, expand by `pad = cell_size` (`cell_size = perception_radius`). Derives `v@grid_min`, `v@grid_res`, `f@cell_size`, `i@total_cells`. Reinits `cell_count[]`, `cell_start[]`, `cell_offset[]`, `sorted_idx[]` to zero-filled detail int[] every frame.

### grid_count (OpenCL @KERNEL)
Runs over every point. Skips `is_tree_node < 0.5`. `atomic_inc(cell_count[cell_id])` per qualifying tree node.

**Vigor grid filter.** When `vigor_filter_enable=1`, interior tree nodes are additionally gated by `bg_grid_eligible(split_depth, tick, vigor_depth_cap, vigor_phase_stride)`: depth-N interior nodes enter the grid every `2^min(N, vigor_depth_cap)` frames, with per-depth phase stagger `split_depth × vigor_phase_stride`. Tips always participate. The SAME predicate with the SAME parms must run in `grid_scatter` or cell offsets corrupt.

### prefix_sum (Attribute Wrangle, detail)
Serial exclusive prefix sum over `cell_count[]` into `cell_start[]`. Resets `cell_offset[]` to zero.

### grid_scatter (OpenCL @KERNEL)
Runs over every point. Skips non-tree-nodes. Applies the same vigor grid filter as `grid_count` (see above) with matching parms. Claims `sorted_idx[cell_start + cell_offset++] = ptnum` atomically. After this pass, `sorted_idx[]` holds tree-node indices grouped by cell.

Grid is rebuilt unconditionally every frame. The previous `grid_dirty` gate was retired with the physics refactor — see [optimization.md](./optimization.md) for the archived mechanism and re-introduction recipe.

### attract (OpenCL @KERNEL) — winner-take-all over any tree node
Runs over every point. Skips non-attractors / inactive attractors. For each active attractor:
- 27-cell neighbor search in `sorted_idx[]`. No `is_tip` filter — attract picks the overall-closest tree-node (tip or interior) within `perception_radius`.
- If no tree-node in range → skip frame.
- If winner found: direction = `normalize(attractor_pos - node_pos) × attract_strength`, atomic-add into the winner's `att_ix/iy/iz`, `atomic_inc(att_count[winner])`.

Attract owns the `att_*` accumulator exclusively. Writes to interior nodes are how classical SCA branching works: the interior node's `att_count` triggers `topology`'s interior-branching path (see below), which spawns a new side-tip at the interior position.

### VDB contributor pattern

**Soft contributors (future `surface` / `density` / `photo`).** Separate OCL nodes between `attract` and `integrate`. Inputs: Input 0 = main geometry (work-item count), Input 1 = constraints bus (solver Input 2 via `import_constraints` Object Merge). Binding: `#bind vdb <name> float input=1 read` (scalar) or `float3` (vector). Sampling: `@<name>.worldSample(P)` / `@<name>.worldGradient(P)` (cnanovdb-backed). Force contract: skip non-tips → compute `normalized_dir × <name>_strength × optional_weight` → `bg_atomic_add_dir` into `acc_*`. Order commutative.

**self_collide (OpenCL @KERNEL) — tip-only self-repulsion.** Tips-only filter. 27-cell search over the same grid as attract. For each candidate: distance check first (`d2 < (r_me + r_other)²`), then bidirectional `parent_id` walk up to `ancestor_hops` levels — skip if either chain reaches the other. Force = Σ `normalize(delta) × (1 - smoothstep(0, r_sum, d))`, scaled by `self_collide_strength`, atomic-added into `acc_*`. Unit-dir contract opt-out (sum of weighted vectors; multiple near neighbours push harder than one). Per-node radius: `f@branch_radius` — on interior nodes, written by `murray_finalize` each frame as `(Σ r_child^p)^(1/p)`; on tips, keeps its spawn-time value (seed=`base_radius`; mainline inherits unchanged; lateral multiplies by `taper_decay`). Depends on `parent_id` being fresh — hence the resolve chain at solver entry.

**Wall handling (`avoid` + `collision`) is fused into `integrate`.** Both read the same `collision_sdf` and form a single "wall" subsystem; separating them cost 3× kernel dispatches and 3× full-point filter with no architectural benefit. The fused kernel's stages 2 (avoid) and 4 (collision) do the work — see the integrate section. Only the `integrate` node needs Input 1 wired to the collision bus (solver Input 3).

### integrate (OpenCL @KERNEL) — fused tip physics + interior vigor
Runs over every tree node. Two branches inside a single kernel dispatch:
- **Tip branch** (`is_tip > 0.5`): full physics pipeline. **Interior nodes never move.**
- **Interior branch** (`is_tip < 0.5`): vigor accumulation only — decode `att_*` raw sum, add `length(signal) × dt` into `lateral_pressure`, store `signal` into `last_att_force`, reset `att_*`.

Why fused: `att_*` reset has to happen per-frame on both tips and interiors (otherwise it compounds). Keeping the interior-accumulator work in integrate eliminates a separate `vigor_accumulate` dispatch and one extra full-point filter pass. Both branches reset their accumulators at the end, so the same node is clean for next frame regardless of role.

Inputs: Input 0 = main geometry, Input 1 = collision bus (solver Input 3 via `import_collision` Object Merge).

Five stages per tip, all register-local on `v` / `P_new` / `a`:

**1. External force contributors.**
- `att_force = bg_decode_dir(att_*) / att_count` (averaged) when `att_count > 0`.
- `shared_force = @force_acc` (plain float3 sum from `self_collide` / `surface` / `density` / `photo`).
- `tropism_force = bg_safe_normalize(tropism) × tropism_strength`.
- `a = att_force + shared_force + tropism_force`.

**2. Inline `avoid` (soft SDF-anticipation).**
Sample `sdf = collision_sdf.worldSample(P)`. If `sdf < avoid_range`:
- `n = normalize(grad_sdf)`, `vn = dot(v, n)`.
- If `vn < 0` (tip moving into surface): `r = v - 2·vn·n` (reflection); `dir = normalize(r)`; `falloff = 1 - smoothstep(0, avoid_range, sdf)`; `a += dir × avoid_strength × falloff × sample(avoid_weight)`.
- Reflecting velocity (rather than the raw normal) bends motion *along* the wall on oblique approach; head-on = full reversal; grazing = near no-op.

**3. Semi-implicit Euler.**
```
v' = (v + a·dt) * max(0, 1 - damping·dt)
|v'| clamped to max_speed
P_new = P + v'·dt
arc  += |v'·dt|
```

**4. Inline `collision` (hard post-step resolve).**
Sample `sdf_new = collision_sdf.worldSample(P_new)`. If `sdf_new < surface_band`:
- `n = normalize(grad_sdf_new)`, `push = surface_band - sdf_new`.
- Snap: `P_new += n × push`; `arc -= push` (teleport isn't traveled distance).
- Dispatch `response_type = round(sample(response_type, P_new))`:
  - `0` none — position snap only.
  - `1` stop — `v = 0`.
  - `2` slide — `v = (v - vn·n) × (1 - friction)`.
  - `3` rebound — `v = (v - 2·vn·n) × restitution`.
- Velocity response is gated on `vn < 0` (only modify if tip was moving into the surface).

**5. Writeback + reset.** Commit `P_new`, `v`, `arc`, `arc_total_since_lateral += dP_len` to point attributes. Zero `att_*`, `att_count`, `force_acc` for the next frame. Interior branch handles its own reset symmetrically.

**Parms on the integrate node:** `damping`, `max_speed`, `tropism` (float3), `tropism_strength`, `avoid_strength`, `avoid_range`, `surface_band`, `friction`, `restitution`.

**Why fused.** As separate `avoid` / `integrate` / `collision` nodes the chain paid 3× kernel dispatches, 3× full-point filter pass (`is_tree_node` + `is_tip`), and `avoid` wrote its force into `acc_*` via int fixed-point atomics only to be decoded one node later by `integrate`. Fused: one dispatch, one filter, `v` / `P` live in registers from stage 1 through stage 5, one SDF sample pre-step + one post-step (both unavoidable — P moves between them). External soft contributors keep the `acc_*` plugin pattern for general extensibility; only avoid+collision are hardwired because they're a single wall-handling subsystem that always moves together.

### Allometric length limit (inside integrate)
No longer a standalone cull kernel. The McMahon check (`L_max = allometric_k × branch_radius^allometric_exponent`) now runs inside `integrate`'s tip branch: when `arc_total_since_lateral > L_max`, the tip's velocity is zeroed for the frame (stops growth; the tip itself stays alive and may still receive damage / dominance / Murray contributions). Toggled by `allometric_enable` (in-kernel). Parms unchanged: `allometric_k`, `allometric_exponent`.

Previous archive: standalone `allometric_cull` with `active=0` — switched to velocity-zero because killing tips orphaned their future children and produced frame-to-frame flicker; stopping velocity is gentler and composes with dominance/Murray continuing to work on the now-frozen tip.

### topology (Attribute Wrangle, point) — two spawn paths
Outer filter: `is_tree_node == 1 AND active == 1`. The `active` check skips dead nodes so any kernel that kills a tip mid-frame (currently `allometric_cull`; future: damage, disease) can't produce orphan children. Two independent spawn paths:

**Tip extension** — fires on `is_tip == 1 AND arc_since_spawn >= step_size`:
- Add child at `v@P` (parent's current position — tail). Polyline parent→child.
- Child: `v=parent.velocity × child_velocity_inherit`, `arc_since_spawn=0`, `att_*/acc_*/att_count=0`, `is_tip=1`, `is_tree_node=1`, `active=1`, `birth_time=@Time`.
- Parent: `is_tip=0`, `arc_since_spawn -= step_size`, `velocity={0,0,0}` (frozen interior).
- Early return — one spawn per point per frame.

**Interior branching (SCA-gated lateral spawn)** — fires on `is_tip == 0 AND att_count > 0 AND lateral_count < max_laterals_per_node AND lateral_pressure >= threshold`, where
```
threshold = lateral_base_threshold
          × (1 + split_depth × vigor_penalty  × (vigor_filter_enable > 0))
          × (1 + dominance_k  × f@dominance   × (dominance_enable    > 0))
```
— vigor and dominance modulators stack multiplicatively; each enable flag collapses its factor to 1 when disabled (zero-cost-when-off without a Switch-SOP):
- Orient via phyllotaxis + Leonardo pitch (independently toggled): `phyllo_enable` rotates azimuth around parent-tangent by `phyllo_angle × phyllo_index` (golden-angle spiral); `leonardo_enable` sets pitch from radius ratio `cos(θ) = (r_lateral / r_parent)²` (force-balance) instead of user-dialed `lateral_pitch`. Both off → fallback `dir = normalize(last_att_force)`. `init_v = dir × lateral_init_speed`.
- Add child at `v@P` (same position as parent). Polyline parent→child.
- Child: `velocity = init_v`, `split_depth = parent.split_depth + 1` (lateral increments depth — bifurcations only), `lateral_pressure = 0`, `last_att_force = {0,0,0}`, rest matches tip-extension child.
- Parent: `lateral_pressure = 0`, `last_att_force = {0,0,0}`. (Parent `att_*` is reset every frame by `vigor_accumulate`, not here.) Parent stays `is_tip=0`, `velocity={0,0,0}`.

**Swap vs classical SCA.** The former "immediate branch on `att_count > 0`" path was removed in vigor Stage 3. The threshold formula approximates apical dominance: at `vigor_penalty=0` all depths share one threshold (set it low to approximate classical behaviour with ~1-frame delay); at `vigor_penalty > 0` deep lineages take proportionally longer to sprout, producing a frontier-dominated tree without explicit hormone simulation.

Arc-length on the tip path preserves overshoot and is drift-free under variable `dt`. No `did_grow` / `new_P` / `target_P` writes — those attributes are gone.

Both spawn paths write `child.stable_id = -1` (placeholder — `assign_sids` fills it in next frame) and `child.parent_stable_id = parent.stable_id` (live, valid) and `child.parent_id = @ptnum` (live ptnum, valid through end-of-frame blast).

### murray_propagate (OpenCL @KERNEL)
Per-frame tips→root radius propagation, single-hop. Runs over every tree node with a parent. Each node pushes `r^p × BG_MURRAY_SCALE` (int fixed-point, atomic-adds race-safe across siblings) into its parent's `i@murray_acc`. Transitive tip→root propagation happens over successive frames — one hop per frame is in sync with how fast topology adds children. `BG_MURRAY_SCALE = 1e4` in biogrowth.cl (int32 headroom: typical direct-child count ≤ 4, `r^p ≤ 1`, well within range).

### murray_finalize (OpenCL @KERNEL)
Runs over every tree node. Skips tips (they keep their spawn-time `branch_radius` — a tip has no children, so its accumulator is 0). For interior nodes: `branch_radius = (murray_acc / BG_MURRAY_SCALE)^(1/p)`, then zero `murray_acc` for next frame. Gated on `murray_enable` — when disabled, just clears the accumulator so `branch_radius` stays at spawn-time values; re-enabling picks up live without a sim restart.

Ordering with self_collide: `self_collide` on frame N uses `branch_radius` as written by murray_finalize at end of frame N-1 — one-frame lag, imperceptible at current step sizes.

**Reaction wood (gravity-biased Murray).** In-kernel toggle `reaction_wood_enable` inside `murray_propagate`. When on, the `r^p` contribution pushed into parent is multiplied by `1 + reaction_k × max(0, -dot(branch_axis, up))` where `branch_axis = normalize(child_P - parent_P)`. Only downward-pointing axes get a bonus — hanging/drooping branches thicken ancestors more than vertical ones. See [reaction-wood.md](reaction-wood.md).

### dominance_step (OpenCL @KERNEL) — fused emit + propagate
Runs over every tree node with a parent. Tips atomic_add `dominance_strength × BG_DOMINANCE_SCALE` into parent's `i@dominance_acc`; interior nodes atomic_add `own dominance × dominance_decay × SCALE` into parent's acc. One pass, one atomic per node. Signal walks child → parent one hop per frame; transitive over time. See [apical-dominance.md](apical-dominance.md).

### dominance_finalize (OpenCL @KERNEL)
Runs over every tree node. `f@dominance = dominance_acc / BG_DOMINANCE_SCALE; dominance_acc = 0`. Mirrors `murray_finalize` structure. Together with `dominance_step`, Switch-gated by `dominance_enable`.

### cull (OpenCL @KERNEL) — attractor proximity kill
Runs over attractors only (early-return on `is_attractor < 0.5` or `active < 0.5`).

27-cell neighbor search. Any tree node within `kill_radius` → `active=0`, return. Single concern: consumption by proximity.

**No stall kill.** The previous `stall_frames` mechanism was retired 2026-04-19 — its original purpose (preventing static-tip over-spawn in the direct-step model) is now handled at the source by `arc_since_spawn` in topology. Archived with revival recipe in [optimization.md](./optimization.md). Re-add if Phase 2 VDB obstacle constraints cause trapped-attractor accumulation.

**No dead-tip cull.** We tried it (Stage 2, Apr 2026) and dropped it: newborn tips flickered in/out before accumulating attract signal, and orphan tips are cheap (attract writes to them only when picked). If perf ever degrades from stranded tips, revisit with either a newborn grace period (`@Time - birth_time >= grace`) or a geometric bounds test (tip `P` outside scatter bbox → `active=0`).

### del_unactive1 + blast_unactive
Group Expression creates `del` group from `@active==0`. Blast deletes. Runs every frame — no switchif cycling.

### del_grid_attr (Attribute Delete)
Strips transient grid + lookup attribs before feedback: `cell_count`, `cell_start`, `cell_offset`, `sorted_idx`, `cell_size`, `total_cells`, `grid_min`, `grid_res`, `sid_to_ptnum`. Persistent attribs (`next_stable_id` detail, all point attribs including `stable_id` / `parent_stable_id` / `murray_acc`) are not stripped.

---

## Attribute schema

**Tree nodes:**
- Identity: `P`, `is_tree_node=1`, `is_attractor=0`, `active=1`, `is_tip` (1=tip, 0=interior), `birth_time`.
- Physics state (tips; zeroed on interior): `v@velocity`, `f@arc_since_spawn`.
- Allometric state: `f@arc_total_since_lateral` — accumulated arc length since this branch's origin (most recent lateral spawn, or seed for trunk lineage). Carried forward on tip-extension; reset to 0 on lateral spawn. Consumed by `allometric_cull`.
- Attract accumulator (reset every frame by integrate on both tip and interior branches): `i@att_ix/iy/iz`, `i@att_count`.
- Shared contributors accumulator (reset every frame by integrate): `v@force_acc` (plain float3; writers all target their own point, no atomic needed).
- Vigor state: `i@split_depth` (bifurcation count; seed=0, increments on lateral spawn only), `f@lateral_pressure` (interior pull accumulator, reset on lateral spawn), `v@last_att_force` (direction of last accumulated pull, used as fallback orientation when both `phyllo_enable` and `leonardo_enable` are off).
- Phyllotaxis / cap state: `i@lateral_count` (per-node counter of laterals spawned from this node; gated by `max_laterals_per_node`), `i@phyllo_index` (azimuth rotation counter; inherits + increments on tip-extension, resets on lateral spawn).
- Apical dominance: `i@dominance_acc` (int fixed-point accumulator; children atomic_add their decayed dominance into parent's slot each frame; reset by finalize), `f@dominance` (post-finalize float, consumed by topology threshold).
- Self-collide state: `i@parent_id` (ptnum of parent; rebuilt each frame by resolve_parent_id from parent_stable_id; seed=-1), `f@branch_radius` (per-node radius; seed=`base_radius`, mainline inherits unchanged, lateral multiplies by `taper_decay` — then overwritten every frame on interior nodes by Murray's finalize).
- Stable-id state: `i@stable_id` (monotonic never-reused id, seed=0, children spawn with -1 and get assigned next frame by `assign_sids`), `i@parent_stable_id` (set at spawn from parent's stable_id; -1 on seed).
- Murray state: `i@murray_acc` (fixed-point accumulator for `Σ r_child^p × BG_MURRAY_SCALE`; reset each frame by finalize on interior nodes, always 0 on tips).
- Sweep-meshing marker: `i@is_lateral_start` (set to 1 on lateral children in topology; 0 otherwise). Unused by the current mesh chain — render-time metadata for future per-lateral variation and the deferred lateral-start offset (see `doc/sweep-meshing.md`).

**Attractors:** `P`, `is_tree_node=0`, `is_attractor=1`, `active=1`, `closest_node` (debug/viz).

**Detail (persistent through sim):** `i@next_stable_id` (monotonic counter; initialized to 1 outside solver by `set_stable_counter`), `i[]@sid_to_ptnum` (reverse lookup, resized each frame by `resize_sid_lookup`, scattered by `resolve_sid_scatter`).

**Detail (transient, stripped by del_grid_attr):** `cell_count[]`, `cell_start[]`, `cell_offset[]`, `sorted_idx[]`, `cell_size`, `total_cells`, `grid_min`, `grid_res`, `sid_to_ptnum` (stripped at end of frame; rebuilt next frame).

---

## Force contract

Every contributor (attract + shared) must:
1. Pre-normalize its direction to unit length.
2. Scale by its own `<name>_strength` parm.
3. Skip non-tips in its inner loop.
4. Write to the appropriate accumulator:
   - `attract` → `att_*` + `att_count` (averaged in integrate).
   - All others → shared `v@force_acc` (raw vector sum; each contributor's strength is its own knob; single-writer-per-point so plain `@force_acc.set(@force_acc + force)`).

Fixed-point accumulation (`BG_DIR_SCALE = 1e4` + `bg_atomic_add_dir` / `bg_decode_dir` in `biogrowth.cl`) applies only to `att_*`, where attractors genuinely race on picking the same tip. int32 max ≈ 214k unit-vectors per axis, safe for hotspot tips. Reintroduce the same pattern locally on any future cross-point contributor (e.g. pairwise self_collide, dominance suppression) — see [acc-int-atomic-revival.md](acc-int-atomic-revival.md).

**Naming convention.** `_acc` suffix on an attribute = **accumulator** (persistent per-point, written by one or more contributors, consumed/reset per frame). Examples: `v@force_acc`, `i@murray_acc`, future `i@dominance_acc`, future `f@damage_acc`. Acceleration is never a persistent attribute — it lives as a local variable (`float3 a`) inside `integrate`. Exception: `att_*` predates the convention and is left as-is — the `att_` prefix is its own namespace.

See the plan's "Force contract enforcement" guardrail for failure modes.

---

## Solver spare parms

| Parm | Type | Default | Notes |
|---|---|---|---|
| `step_size` | float | 0.2 | topology rhythm (arc-length threshold) |
| `perception_radius` | float | (project) | attract search + grid cell size |
| `kill_radius` | float | 0.05 | attractor proximity-kill radius |
| `attract_strength` | float | 1.0 | scales attract's force on its winner |
| `damping` | float | 2.0 | `(1 - damping*dt)` — must be < 1/dt |
| `max_speed` | float | `2 × step_size / dt` | velocity clamp; must be ≥ step_size/dt |
| `tropism` | float3 | `{0,-1,0}` | built-in tropism direction |
| `tropism_strength` | float | 0.0 | off by default; turn up for biased growth |
| `child_velocity_inherit` | float | 0.5 | `child.v = parent.v × this` on spawn |
| `vigor_filter_enable` | int | 1 | toggle depth-cycled grid filter in grid_count/grid_scatter |
| `vigor_depth_cap` | int | 2 | max period exponent; depth ≥ cap → every `2^cap` frames |
| `vigor_phase_stride` | int | 1 | phase stagger; frame offset = `split_depth × this` |
| `lateral_base_threshold` | float | 0.5 | `lateral_pressure` required at depth 0 to sprout a lateral (was `vigor_base_threshold`) |
| `vigor_penalty` | float | 1.0 | threshold growth per depth: `base × (1 + d × penalty)` |
| `max_laterals_per_node` | int | 4 | per-node cap on `lateral_count`; saturated nodes stop spawning regardless of pressure |
| `phyllo_enable` | int | 0 | golden-angle azimuth rotation on lateral spawn direction |
| `phyllo_angle` | float | 137.5 | azimuth rotation per successive lateral on same axis |
| `leonardo_enable` | int | 0 | Leonardo pitch: `cos(θ) = (r_lat / r_parent)²` overrides `lateral_pitch` |
| `lateral_pitch` | float | 0.0 | pitch lerp when Leonardo off: 0 = perpendicular, 1 = parallel to parent |
| `lateral_init_speed` | float | 0.01 | initial speed magnitude of lateral child |
| `base_radius` | float | 0.05 | seed `branch_radius`; must be ≤ `perception_radius` (ideally ≤ `0.5 × perception_radius`) |
| `taper_decay` | float | 1.0 | per-bifurcation radius multiplier on lateral spawn (was 0.8 pre-Murray; set <1 to start laterals thinner and let Murray amplify) |
| `self_collide_strength` | float | 1.0 | scales the self-collide force |
| `self_collide_range` | float | 1.0 | multiplier on `r_me + r_other` — personal-space buffer (>1 = buffer, <1 = overlap allowed) |
| `ancestor_hops` | int | 4 | bidirectional `parent_id` walk depth for ancestor exclusion |
| `murray_enable` | int | 1 | Switch-gate for `murray_propagate` + `murray_finalize` |
| `murray_exponent` | float | 2.0 | Murray's p: 2=da Vinci / pipe model (cross-section conservation), 3=Murray (hydrodynamic optimum) |
| `allometric_enable` | int | 1 | in-kernel gate for allometric length limit inside `integrate` (zeroes tip velocity past `L_max`) |
| `allometric_k` | float | ~2.0 | scene-scaled; L_max = k × r^exp. Rough start: `step_size × 100 / base_radius^exp` |
| `allometric_exponent` | float | 0.6667 | McMahon canonical; lower = more aggressive thin-branch stop |
| `reaction_wood_enable` | int | 0 | gravity-biased Murray contribution in `murray_propagate` |
| `reaction_k` | float | 0.3 | strength of reaction-wood bias; `mult = 1 + k × max(0, -dot(axis, up))` |
| `dominance_enable` | int | 1 | Switch-gate for `dominance_step` + `dominance_finalize` |
| `dominance_strength` | float | 1.0 | per-frame tip emission of dominance signal |
| `dominance_decay` | float | 0.7 | per-hop attenuation as signal walks toward root |
| `dominance_k` | float | 1.0 | topology consumer multiplier; scales threshold bump from dominance |
| `vigor_enable` / `self_collide_enable` / `surface_enable` / `density_enable` / `photo_enable` | int | per-feature | Switch-gates for optional subsystems (bypass node when 0) |
