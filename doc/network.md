## SOP Network — BioGrowth

**Status:** documents the **post-physics-refactor** target state (see [biogrowth-plan.md](./biogrowth-plan.md)). Live code still reflects the pre-refactor direct-step model until Stage 1 ships. Re-verify node names/prefixes against AppData\Temp after each checkpoint.

Last updated: 2026-04-18 (planning pass, pre-Stage 0).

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
                         [SOP Solver: biogrowth]
                                 |
                          [split_attractors]
                            |           |
                   [attractors_rest]  [tree_nodes]
```

Indexing: 0-based throughout this doc (matches Houdini's native convention — `opinputpath("../", N)` and the solver's spare-input indices).

**Note on `switchif1` (frame-1 attractor gate).** Temporary bootstrap. The pipeline already supports streaming attractors via `merge_new_attractors` — each frame, Input 1 of the solver is merged in, so in principle new attractors can appear on any frame. The switchif currently clamps this to `$SF == 1` for a one-shot scatter. Relaxing the gate (or replacing Input 1 with an animated source) is how time-additive attractor animation lands. When that happens: if the upstream animated source can re-emit the same point, a dedup step belongs upstream of merge (the solver does not dedup).

---

## Inside the solver (per-frame)

```
[Prev_Frame]     [Object Merge: attractors]   opinputpath("../", 1)
      \                  /
       \                /
       [Merge: merge_new_attractors]     [OM: import_constraints]  [OM: import_collision]
              |                           opinputpath("../", 2)    opinputpath("../", 3)
       [Attribute Wrangle: grid_bounds]            |                        |
              |                                    |                        |
       [OpenCL: grid_count]                        |                        |
              |                                    |                        |
       [Attribute Wrangle: prefix_sum]     (constraints bus)         (collision bus)
              |                                    |                        |
       [OpenCL: grid_scatter]                      |                        |
              |                                    |                        |
       [OpenCL: attract]                           |                        |
              |                                    |                        |
       [OpenCL: avoid]  ←──── input 1 ─────────┤                        |
              |                                    |                        |
       (future soft contributors wire input 1 here — surface, density, photo)
              |                                                             |
       [OpenCL: integrate]                                                  |
              |                                                             |
       [OpenCL: collision]  ←──────── input 1 ──────────────────────────
              |
       [OpenCL: cull]
              |
       [Attribute Wrangle: topology]
              |
       [Group Expression: del_unactive1]   group "del" = @active==0
              |
       [Blast: blast_unactive]             group "del", delete non-selected off
              |
       [Attribute Delete: del_grid_attr]
              |
             OUT
```

Order note: `integrate → collision → cull → topology`. Integrate must finish writing `P`/`velocity` before `collision` resolves surface penetration. Cull reads post-resolve `P` for attractor distances. Topology runs last so interior-branch reads of `att_*` happen after integrate (which only resets `att_*` for tips — interior accumulators survive).

**Four solver inputs (0-based, matches Houdini).**
- **Input 0** — seed (one-shot, frame-1).
- **Input 1** — streaming attractors (sim feedback path via `merge_new_attractors`).
- **Input 2** — constraints bus (soft force VDBs; `avoid` today, future `vdb_surface` / `vdb_density` / `vdb_photo`). Read-only.
- **Input 3** — collision bus (hard SDF resolver). `collision_sdf` + `response_type` + `avoid_weight` VDBs. Read-only.

Two separate buses because the semantics differ: constraints compose freely as forces (pre-integrate `acc_*` atomic-adds); collision is authoritative and post-integrate (directly edits `P`/`velocity`). Keeping them on distinct inputs avoids accidentally routing a collision SDF into a soft-force node or vice versa.

### merge_new_attractors
Combines prev-frame geometry (tree nodes + surviving attractors) with the Input 1 attractor set. Only merges on frame 1 via Switch-If (`$SF == 1`) outside the solver.

### grid_bounds (Attribute Wrangle, detail)
`getbbox_min(0) / getbbox_max(0)` over all points, expand by `pad = cell_size` (`cell_size = perception_radius`). Derives `v@grid_min`, `v@grid_res`, `f@cell_size`, `i@total_cells`. Reinits `cell_count[]`, `cell_start[]`, `cell_offset[]`, `sorted_idx[]` to zero-filled detail int[] every frame.

### grid_count (OpenCL @KERNEL)
Runs over every point. Skips `is_tree_node < 0.5`. `atomic_inc(cell_count[cell_id])` per qualifying tree node.

### prefix_sum (Attribute Wrangle, detail)
Serial exclusive prefix sum over `cell_count[]` into `cell_start[]`. Resets `cell_offset[]` to zero.

### grid_scatter (OpenCL @KERNEL)
Runs over every point. Skips non-tree-nodes. Claims `sorted_idx[cell_start + cell_offset++] = ptnum` atomically. After this pass, `sorted_idx[]` holds tree-node indices grouped by cell.

Grid is rebuilt unconditionally every frame. The previous `grid_dirty` gate was retired with the physics refactor — see [optimization.md](./optimization.md) for the archived mechanism and re-introduction recipe.

### attract (OpenCL @KERNEL) — winner-take-all over any tree node
Runs over every point. Skips non-attractors / inactive attractors. For each active attractor:
- 27-cell neighbor search in `sorted_idx[]`. No `is_tip` filter — attract picks the overall-closest tree-node (tip or interior) within `perception_radius`.
- If no tree-node in range → skip frame.
- If winner found: direction = `normalize(attractor_pos - node_pos) × attract_strength`, atomic-add into the winner's `att_ix/iy/iz`, `atomic_inc(att_count[winner])`.

Attract owns the `att_*` accumulator exclusively. Writes to interior nodes are how classical SCA branching works: the interior node's `att_count` triggers `topology`'s interior-branching path (see below), which spawns a new side-tip at the interior position.

### VDB contributor chain (OpenCL @KERNEL)
Two classes of VDB nodes, distinguished by when they run and what they write:

**Soft contributors (pre-integrate, write `acc_*`).** Between `attract` and `integrate`. Inputs: Input 0 = main geometry (work-item count), Input 1 = constraints bus (solver Input 2 via `import_constraints` Object Merge). Binding: `#bind vdb <name> float input=1 read` (scalar) or `float3` (vector). Sampling: `@<name>.worldSample(P)` / `@<name>.worldGradient(P)` (cnanovdb-backed). Force contract: skip non-tips → compute `normalized_dir × <name>_strength × optional_weight` → `bg_atomic_add_dir` into `acc_*`. Order is commutative.

**Hard resolver (post-integrate, edits `P`/`velocity`/`arc_since_spawn`).** Between `integrate` and `cull`. Input 0 = main geometry, Input 1 = collision bus (solver Input 3 via `import_collision` Object Merge). Not a force contributor — reads post-integrate `P`, snaps it back along the outward normal if penetrated, applies velocity response.

**Live nodes:**

**avoid** (soft, pre-integrate). Reads `collision_sdf` from the collision bus (same SDF the hard resolver uses — soft-anticipates what collision will enforce) plus `avoid_weight` for per-region shaping. When `sdf < avoid_range` AND `dot(velocity, n) < 0` (tip moving into surface): emits force along `normalize(reflect(velocity, n))` scaled by `avoid_strength × (1 - smoothstep(0, avoid_range, sdf)) × sample(avoid_weight)`. Reflecting velocity (rather than pushing along the raw normal) steers head-on approaches backward but oblique approaches *along* the wall — natural deflection vs. dead-stop. **Note:** binds `input=1` but the Object Merge feeding Input 1 on this node pulls solver Input 3 (collision bus) — that's deliberate; avoid and collision read the same physical SDF.

**collision** (hard, post-integrate). Binds `collision_sdf` + `response_type` from the collision bus. When `sdf < surface_band`: snap `P` outward along `normalize(grad_sdf)` by `(surface_band - sdf)`, subtract that push from `arc_since_spawn` (teleported distance isn't traveled), then dispatch on `response_type` sampled at the snap point:
- `0` none — position snap only (physics continues along the wall via next-frame `avoid`).
- `1` stop — zero velocity.
- `2` slide — remove normal component, scale tangent by `(1 - friction)`.
- `3` rebound — reflect velocity across the normal, scale by `restitution`.
Parms: `surface_band`, `friction`, `restitution`. Multi-collider: union SDFs via VDB Combine upstream; author `response_type` as a voxelized int-map (0/1/2/3) keyed by collider.

### integrate (OpenCL @KERNEL) — replaces the old `grow`
Runs over every point. Early return on `is_tree_node < 0.5` OR `is_tip < 0.5`. **Interior nodes never move.**

Sums three force sources:
- `att_force = bg_decode_dir(att_*) / att_count` (averaged) when `att_count > 0`
- `shared_force = bg_decode_dir(acc_*)` (raw sum, from shared contributors — tropism and future VDB chain)
- `tropism_force = bg_safe_normalize(tropism) × tropism_strength`

Semi-implicit Euler with damping and velocity clamp:
```
v' = (v + a*dt) * max(0, 1 - damping*dt)
if |v'| > max_speed: v' *= max_speed / |v'|
P' = P + v'*dt
arc_since_spawn += |v'*dt|
```

Resets `att_*`, `att_count`, `acc_*` to 0.

### topology (Attribute Wrangle, point) — two spawn paths
Outer filter: `is_tree_node == 1`. Two independent paths:

**Tip extension** — fires on `is_tip == 1 AND arc_since_spawn >= step_size`:
- Add child at `v@P` (parent's current position — tail). Polyline parent→child.
- Child: `v=parent.velocity × child_velocity_inherit`, `arc_since_spawn=0`, `att_*/acc_*/att_count=0`, `is_tip=1`, `is_tree_node=1`, `active=1`, `birth_time=@Time`.
- Parent: `is_tip=0`, `arc_since_spawn -= step_size`, `velocity={0,0,0}` (frozen interior).
- Early return — one spawn per point per frame.

**Interior branching** — fires on `is_tip == 0 AND att_count > 0` (interior node was targeted by ≥1 attractor this frame):
- Decode accumulated direction: `dir = normalize(set((float)att_ix, (float)att_iy, (float)att_iz))` (scale factor cancels under normalize).
- Add child at `v@P` (same position as parent — segment starts at length 0). Polyline parent→child.
- Child: `velocity = dir × 1e-3` (tiny directional nudge — just enough to make the child strictly closer to the attractor than the parent next frame; integrator accelerates it from there). `is_tip=1`, rest matches tip-extension child.
- Parent: reset `att_*/att_count/acc_*` to 0 (prevents re-spawn pile-up). Parent stays `is_tip=0`, `velocity={0,0,0}`.

Arc-length on the tip path preserves overshoot and is drift-free under variable `dt`. No `did_grow` / `new_P` / `target_P` writes — those attributes are gone.

### cull (OpenCL @KERNEL) — attractor proximity kill
Runs over attractors only (early-return on `is_attractor < 0.5` or `active < 0.5`).

27-cell neighbor search. Any tree node within `kill_radius` → `active=0`, return. Single concern: consumption by proximity.

**No stall kill.** The previous `stall_frames` mechanism was retired 2026-04-19 — its original purpose (preventing static-tip over-spawn in the direct-step model) is now handled at the source by `arc_since_spawn` in topology. Archived with revival recipe in [optimization.md](./optimization.md). Re-add if Phase 2 VDB obstacle constraints cause trapped-attractor accumulation.

**No dead-tip cull.** We tried it (Stage 2, Apr 2026) and dropped it: newborn tips flickered in/out before accumulating attract signal, and orphan tips are cheap (attract writes to them only when picked). If perf ever degrades from stranded tips, revisit with either a newborn grace period (`@Time - birth_time >= grace`) or a geometric bounds test (tip `P` outside scatter bbox → `active=0`).

### del_unactive1 + blast_unactive
Group Expression creates `del` group from `@active==0`. Blast deletes. Runs every frame — no switchif cycling.

### del_grid_attr (Attribute Delete)
Strips transient grid attribs before feedback: `cell_count`, `cell_start`, `cell_offset`, `sorted_idx`, `cell_size`, `total_cells`, `grid_min`, `grid_res`.

---

## Attribute schema

**Tree nodes:**
- Identity: `P`, `is_tree_node=1`, `is_attractor=0`, `active=1`, `is_tip` (1=tip, 0=interior), `birth_time`.
- Physics state (tips; zeroed on interior): `v@velocity`, `f@arc_since_spawn`.
- Attract accumulator (reset every frame by integrate): `i@att_ix/iy/iz`, `i@att_count`.
- Shared contributors accumulator (reset every frame by integrate): `i@acc_ix/iy/iz`.

**Attractors:** `P`, `is_tree_node=0`, `is_attractor=1`, `active=1`, `closest_node` (debug/viz).

**Detail (transient, stripped by del_grid_attr):** `cell_count[]`, `cell_start[]`, `cell_offset[]`, `sorted_idx[]`, `cell_size`, `total_cells`, `grid_min`, `grid_res`.

---

## Force contract

Every contributor (attract + shared) must:
1. Pre-normalize its direction to unit length.
2. Scale by its own `<name>_strength` parm.
3. Skip non-tips in its inner loop.
4. Write to the appropriate accumulator:
   - `attract` → `att_*` + `att_count` (averaged in integrate).
   - All others → shared `acc_*` (raw vector sum; each contributor's strength is its own knob).

Fixed-point accumulation uses `BG_DIR_SCALE = 1e4` in `biogrowth.cl`. int32 max ≈ 214k unit-vectors per axis, safe for hotspot tips.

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
