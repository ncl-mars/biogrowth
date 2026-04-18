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
   [Add: root_pt]                              [Box: attractor_bounds]
         |                                              |
   [Attribute Wrangle: set_seed]               [Points from Volume: scatter]
         |    P, is_tree_node=1,                        |
         |    is_attractor=0, is_tip=1,         [Attribute Wrangle: set_attractor]
         |    velocity={0,0,0},                         |
         |    arc_since_spawn=0,                 [switchif1]  <-- frame-1 gate:
         |    att_*=0, acc_*=0, active=1, ...     $SF==1 only (temporary)
         |                                              |
   [Attribute Wrangle: set_grid_dirty]                  |
         |    i[]@grid_dirty = array(1);                |
         v                                              v
       (input 1)                                    (input 2)
           \                                           /
            \                                         /
             [SOP Solver: tree_growth]
                       |
                 [split_attractors]
                       |         |
               [attractors_rest]  [tree_nodes]
```

**set_grid_dirty** lives outside the solver. Puts initial `grid_dirty = [1]` onto the seed stream. Kept through the refactor pending the Stage 1 perf measurement; deletion is conditional.

**Note on `switchif1` (frame-1 attractor gate).** Temporary bootstrap. The pipeline already supports streaming attractors via `merge_new_attractors` — each frame, Input 2 of the solver is merged in, so in principle new attractors can appear on any frame. The switchif currently clamps this to `$SF == 1` for a one-shot scatter. Relaxing the gate (or replacing Input 2 with an animated source) is how time-additive attractor animation lands. When that happens, two things to revisit:
- **Cull stall-state on new attractors.** Fresh attractors arrive with `stall_count=0, prev_closest_dist=0`. On their first cull pass, `closest_dist ≥ 0` will tick `stall_count` immediately. Either init `prev_closest_dist` to a large value in `set_attractor` (which already runs on new attractors before merge), or guard the first-visit with a `visited` flag.
- **Dedup.** If the upstream animated source can re-emit the same point, a dedup step belongs upstream of merge (the solver does not dedup).

---

## Inside the solver (per-frame)

```
[Prev_Frame]     [Object Merge: attractors]   opinputpath("../", 1)
      \                  /
       \                /
       [Merge: merge_new_attractors]
              |
       [Attribute Wrangle: grid_bounds]
              |
       [OpenCL: grid_count]
              |
       [Attribute Wrangle: prefix_sum]
              |
       [OpenCL: grid_scatter]
              |
       [Attribute Wrangle: grid_dirty]    <-- clear step (may be retired)
              |
       [OpenCL: attract]
              |
       [OpenCL: integrate]                <-- renamed from grow
              |
       [Attribute Wrangle: topology]
              |
       [OpenCL: cull]
              |
       [Group Expression: del_unactive1]   group "del" = @active==0
              |
       [Blast: blast_unactive]             group "del", delete non-selected off
              |
       [Attribute Delete: del_grid_attr]
              |
             OUT
```

Order note: `integrate → topology → cull` is deliberate. Integrate must finish writing `P` before topology reads positions for spawning; cull reads attractor distances against the newly-moved tips.

### merge_new_attractors
Combines prev-frame geometry (tree nodes + surviving attractors) with the Input 2 attractor set. Only merges on frame 1 via Switch-If (`$SF == 1`) outside the solver.

### grid_bounds (Attribute Wrangle, detail)
`getbbox_min(0) / getbbox_max(0)` over all points, expand by `pad = cell_size` (`cell_size = perception_radius`). Derives `v@grid_min`, `v@grid_res`, `f@cell_size`, `i@total_cells`. Reinits `cell_count[]`, `cell_start[]`, `cell_offset[]`, `sorted_idx[]` to zero-filled detail int[] every frame.

### grid_count (OpenCL @KERNEL)
Runs over every point. Skips `is_tree_node < 0.5`. Guards on `grid_dirty[0] < 1` (early-return if grid clean). `atomic_inc(cell_count[cell_id])` per qualifying tree node.

### prefix_sum (Attribute Wrangle, detail)
Guards on `grid_dirty[0] < 1`. Serial exclusive prefix sum over `cell_count[]` into `cell_start[]`. Resets `cell_offset[]` to zero.

### grid_scatter (OpenCL @KERNEL)
Runs over every point. Skips non-tree-nodes. Guards on `grid_dirty[0] < 1`. Claims `sorted_idx[cell_start + cell_offset++] = ptnum` atomically. After this pass, `sorted_idx[]` holds tree-node indices grouped by cell.

### grid_dirty (Attribute Wrangle, detail) — **clear step**
Single line: `i[]@grid_dirty[0] = 0;`. Marks grid clean after rebuild. Integrate (every frame, because tips always move) flips it back to 1 for next frame. Effectively always-true, kept as a safety net.

### attract (OpenCL @KERNEL) — winner-take-all on tips
Runs over every point. Skips non-attractors / inactive attractors. For each active attractor:
- 27-cell neighbor search in `sorted_idx[]`.
- **Skip non-tip candidates** (`all_is_tip[node_idx] < 1`). `best_d2` tracks the closest *tip* within `perception_radius` only.
- If no tip in range → skip frame (attractor sits idle; will contribute next frame when a tip enters range).
- If winner found: decode direction (tip → attractor), atomic-add `normalized_dir × attract_strength` into the winning tip's `att_ix/iy/iz`, `atomic_inc(att_count[winner])`.

Attract owns the `att_*` accumulator exclusively. This preserves the coverage-averaging semantics (a tip picked by N attractors averages the directions in integrate) without diluting other contributors.

### integrate (OpenCL @KERNEL) — replaces the old `grow`
Runs over every point. Early return on `is_tree_node < 0.5` OR `is_tip < 0.5`. **Interior nodes never move.**

Sums three force sources:
- `att_force = tg_decode_dir(att_*) / att_count` (averaged) when `att_count > 0`
- `shared_force = tg_decode_dir(acc_*)` (raw sum, from shared contributors — tropism and future VDB chain)
- `tropism_force = tg_safe_normalize(tropism) × tropism_strength`

Semi-implicit Euler with damping and velocity clamp:
```
v' = (v + a*dt) * max(0, 1 - damping*dt)
if |v'| > max_speed: v' *= max_speed / |v'|
P' = P + v'*dt
arc_since_spawn += |v'*dt|
```

Resets `att_*`, `att_count`, `acc_*` to 0. Sets `grid_dirty[0] = 1` (tips moved, grid now stale).

### topology (Attribute Wrangle, point) — arc-length spawning
Filters to `is_tree_node==1 AND is_tip==1 AND arc_since_spawn >= step_size`.

On spawn:
- Add child at `v@P` (parent's current position — tail). Polyline parent→child.
- Child attribs: `P=parent.P`, `v=parent.velocity × child_velocity_inherit`, `arc_since_spawn=0`, `att_*=0`, `att_count=0`, `acc_*=0`, `is_tip=1`, `is_tree_node=1`, `active=1`, `birth_time=@Time`.
- Parent: `i@is_tip=0`, `f@arc_since_spawn -= step_size`, `v@velocity={0,0,0}` (interior node, frozen forever).

No `did_grow` / `new_P` / `target_P` writes — those attributes are gone. Arc-length preserves overshoot and is drift-free under variable `dt`.

### cull (OpenCL @KERNEL) — stall-based, now with dead-tip cull
Runs over attractors **and** tree nodes.

Attractor path (unchanged logic):
- 27-cell neighbor search for closest tree-node distance (`closest_dist`).
- Immediate kill: any tree node within `kill_radius` → `active=0`.
- Stall kill: `closest_dist >= prev_closest_dist` for `stall_frames` consecutive frames → `active=0`.
- Empty-neighborhood guard: stall state only updates when the search actually found a tree node (`best_d2 < FLT_MAX`).

Dead-tip path (Stage 2):
- Tips with `|velocity| < v_min_tip AND att_count == 0` for `tip_stall_frames` → `active=0`. A tip with no attractor pulling it is a dead-end for SCA coverage.

### del_unactive1 + blast_unactive
Group Expression creates `del` group from `@active==0`. Blast deletes. Runs every frame — no switchif cycling.

### del_grid_attr (Attribute Delete)
Strips transient grid attribs before feedback: `cell_count`, `cell_start`, `cell_offset`, `sorted_idx`, `cell_size`, `total_cells`, `grid_min`, `grid_res`. Does **NOT** strip `grid_dirty` (persists across frames).

---

## grid_dirty — deferred decision

Purpose under the current pre-refactor model: skip grid rebuild on frames where nothing structural changed.

Under physics, tips move every frame, so the gate is effectively always-true. Two options:
1. **Keep flag.** Integrate sets dirty=1 every frame. Zero behaviour change; keeps the safety net.
2. **Delete flag.** Remove guards in grid_count/prefix_sum/grid_scatter; remove the clear wrangle and `set_grid_dirty`; drop the binding in integrate.

Decision deferred to Stage 1 measurement: time frame 175 with the gate on vs. off. If regression is sub-ms, delete. Otherwise keep.

**Current setters** (while alive): `set_grid_dirty` (outside solver, frame 1), `integrate` (every frame — tips moved).
**Cleared by:** `grid_dirty` wrangle, every frame after rebuild.
**Guarded by:** `grid_count`, `prefix_sum`, `grid_scatter`.

---

## Attribute schema

**Tree nodes:**
- Identity: `P`, `is_tree_node=1`, `is_attractor=0`, `active=1`, `is_tip` (1=tip, 0=interior), `birth_time`.
- Physics state (tips; zeroed on interior): `v@velocity`, `f@arc_since_spawn`.
- Attract accumulator (reset every frame by integrate): `i@att_ix/iy/iz`, `i@att_count`.
- Shared contributors accumulator (reset every frame by integrate): `i@acc_ix/iy/iz`.

**Attractors:** `P`, `is_tree_node=0`, `is_attractor=1`, `active=1`, `closest_node`, `closest_dist`, `prev_closest_dist`, `stall_count`.

**Detail (transient, stripped by del_grid_attr):** `cell_count[]`, `cell_start[]`, `cell_offset[]`, `sorted_idx[]`, `cell_size`, `total_cells`, `grid_min`, `grid_res`.

**Detail (persistent across frames, pending deferral decision):** `grid_dirty[]` (length 1).

---

## Force contract

Every contributor (attract + shared) must:
1. Pre-normalize its direction to unit length.
2. Scale by its own `<name>_strength` parm.
3. Skip non-tips in its inner loop.
4. Write to the appropriate accumulator:
   - `attract` → `att_*` + `att_count` (averaged in integrate).
   - All others → shared `acc_*` (raw vector sum; each contributor's strength is its own knob).

Fixed-point accumulation uses `TG_DIR_SCALE = 1e4` in `tree_growth.cl`. int32 max ≈ 214k unit-vectors per axis, safe for hotspot tips.

See the plan's "Force contract enforcement" guardrail for failure modes.

---

## Solver spare parms

| Parm | Type | Default | Notes |
|---|---|---|---|
| `step_size` | float | 0.2 | topology rhythm (arc-length threshold) |
| `perception_radius` | float | (project) | attract search + grid cell size |
| `kill_radius` | float | 0.05 | attractor immediate-kill radius |
| `stall_frames` | int | 10 | attractor stall kill |
| `attract_strength` | float | 1.0 | scales attract's force on its winner |
| `damping` | float | 2.0 | `(1 - damping*dt)` — must be < 1/dt |
| `max_speed` | float | `2 × step_size / dt` | velocity clamp; must be ≥ step_size/dt |
| `tropism` | float3 | `{0,-1,0}` | built-in tropism direction |
| `tropism_strength` | float | 0.0 | off by default; turn up for biased growth |
| `child_velocity_inherit` | float | 0.5 | `child.v = parent.v × this` on spawn |
| `v_min_tip` | float | 0.01 | dead-tip cull velocity threshold (Stage 2) |
| `tip_stall_frames` | int | 20 | dead-tip cull frame count (Stage 2) |
