## SOP Network — BioGrowth

Last reviewed against live nodes: 2026-04-17.

Single geometry stream inside the solver — tree nodes and attractors stay merged throughout. Grid arrays (cell_count, cell_start, cell_offset, sorted_idx) live as detail int[] on the geometry. Each OCL kernel filters by the `is_tree_node` / `is_attractor` int attributes (groups aren't bindable in OCL).

---

## Outside the solver (setup)

```
   [Box: attractor_bounds]
         |
   [Points from Volume: scatter]
         |
   [Attribute Wrangle: set_attractor]
         |
   [switchif1]  <-- frame-1 gate: fresh attractors only merge on $SF==1
         |
         |   [Add: root_pt]
         |         |
         |   [Attribute Wrangle: set_seed]    P, is_tree_node=1, is_attractor=0,
         |         |                          is_arrived=1, target_P=P, active=1, ...
         |   [Attribute Wrangle: set_grid_dirty]   i[]@grid_dirty = array(1);
         |         |
         v         v
   [SOP Solver: tree_growth]   Input 1 = seed+grid_dirty, Input 2 = attractors
         |
   [split_attractors]
         |         |
   [attractors_rest]  [tree_nodes]
```

**set_grid_dirty** lives outside the solver. It runs once per cook of the seed stream and puts the initial `grid_dirty = [1]` onto the geometry. The solver then maintains this value across frames via feedback.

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
       [Attribute Wrangle: grid_dirty]    <-- clear step
              |
       [OpenCL: attract]
              |
       [OpenCL: grow]
              |
       [OpenCL: cull]
              |
       [Attribute Wrangle: topology]
              |
       [Group Expression: del_unactive1]   group "del" = @active==0
              |
       [Blast: blast_unactive]              group "del", delete non-selected off
              |
       [Attribute Delete: del_grid_attr]
              |
             OUT
```

### merge_new_attractors
Combines the previous frame's geometry (tree nodes + surviving attractors) with the Input 2 attractor set. Only runs on frame 1 via a Switch-If (`$SF == 1`) outside the solver, so attractors are seeded once and never re-added.

### grid_bounds (Attribute Wrangle, detail)
Computes `getbbox_min(0) / getbbox_max(0)` over all points, expands by `pad = cell_size` (where `cell_size = chf("cell_size") = perception_radius`). Derives `v@grid_min`, `v@grid_res`, `f@cell_size`, `i@total_cells`. **Reinitializes** all four grid arrays to zero-filled detail int[] every frame: `cell_count[]`, `cell_start[]`, `cell_offset[]`, `sorted_idx[]`.

### grid_count (OpenCL @KERNEL)
Runs over every point; skips `is_tree_node < 0.5` and `is_arrived < 1`. Guards on `grid_dirty[0] < 1` (early-return if grid is clean). For each qualifying tree node, computes its grid cell and `atomic_inc(cell_count[cell_id])`.

### prefix_sum (Attribute Wrangle, detail)
Guards on `grid_dirty[0] < 1`. Serial exclusive prefix sum over `cell_count[]` into `cell_start[]`. Resets `cell_offset[]` to zero (used as write cursor by grid_scatter). Serial is fine for typical grid sizes; OCL 1.2 has no scan primitive.

### grid_scatter (OpenCL @KERNEL)
Runs over every point; skips non-tree-nodes and non-arrived. Guards on `grid_dirty[0] < 1`. For each qualifying tree node, atomically claims `sorted_idx[cell_start[cell_id] + cell_offset[cell_id]++] = ptnum`. After this pass, `sorted_idx[]` holds arrived tree-node indices grouped by cell.

### grid_dirty (Attribute Wrangle, detail) — **clear step**
Single line: `i[]@grid_dirty[0] = 0;`. Always runs. Marks the grid as clean after rebuild; future writers (grow on arrival, topology on new point) will flip it back to 1.

### attract (OpenCL @KERNEL)
Runs over every point; skips non-attractors and inactive attractors. For each active attractor: searches 3×3×3 neighbor cells in `sorted_idx[]` for the closest tree node within `perception_radius`. If found, writes `closest_node`, `atomic_add`s the normalized direction into that node's `grow_dir_ix/iy/iz` (fixed-point int, scale = 1e6), and `atomic_inc`s its `grow_count`.

On non-dirty frames the grid arrays are all zero (reinited by grid_bounds, rebuild skipped) → attract finds nothing. That's intentional: walking tips keep moving via the `grow` is_arrived<1 branch, which doesn't need the grid.

### grow (OpenCL @KERNEL) — dual role
Skips non-tree-nodes. Two paths based on `is_arrived`:

- **is_arrived == 0** (walking to target): steps `P` toward `target_P` by `growth_speed * @TimeInc`. If the step would overshoot, snaps to `target_P`, sets `is_arrived = 1`, and `atomic_xchg(grid_dirty[0], 1)` to mark the grid dirty for next frame.
- **is_arrived == 1 && grow_count > 0**: decodes accumulated direction, normalizes, blends in tropism, writes `new_P = P + dir * step_size`, sets `did_grow = 1`, zeros accumulators.

This replaces the old tip_lerp pass — walking is now handled inside grow itself.

### cull (OpenCL @KERNEL) — stall-based
Runs over attractors. 27-cell neighbor search for closest tree node distance (`closest_dist`). Two cull conditions:
1. Immediate: any tree node within `kill_radius` → `active = 0`.
2. Stall: if `closest_dist >= prev_closest_dist` for `stall_frames` consecutive frames → `active = 0`. Correctly handles unreachable attractors (tropism, geometry, topology blocks) without needing to restrict the attractor volume.

**Empty-neighborhood guard:** stall state (closest_dist, stall_count, prev_closest_dist) is only updated when the 27-cell search actually found a tree node (`best_d2 < FLT_MAX`). Attractors with no tree node in range — either because the grid was skipped (non-dirty frame) or because the attractor is genuinely far from the tree — leave their stall state untouched. Without this guard the stall counter incremented every frame for distant attractors and culled them before the tree could grow toward them.

### topology (Attribute Wrangle, point)
Runs over tree nodes with `did_grow == 1`. Creates the child point at parent `P` (not `new_P` — the child will walk to `new_P` via its own is_arrived=0 state), sets child attribs (is_tree_node=1, is_attractor=0, is_arrived=0, active=1, target_P=parent's new_P, birth_time=@Time), creates a polyline parent→child, flips `grid_dirty = [1]`, resets parent's `did_grow = 0` and `new_P = 0`.

### del_unactive1 (Group Expression) + blast_unactive (Blast)
Group Expression creates point group `del` from `@active==0`, Blast deletes the group. Runs every frame — no switchif cycling needed.

The original implementation was a single Delete SOP with inline expression `@active<0.5`, gated by a switchif `$F%20!=0` to amortize cost. Profiling showed the inline expression evaluation in Delete was the dominant cost (not the point removal itself). Group Expression evaluates the same condition much faster, so Group+Blast running every frame costs roughly the same as the cycled Delete. Blast is marginally faster than Delete-by-group, but the expression eval was the real win. Bonus: inactive points no longer linger up to 20 frames in the geometry dragging all the kernel filters.

### del_grid_attr (Attribute Delete)
Strips transient grid attributes before the geometry feeds back into Prev_Frame: `cell_count`, `cell_start`, `cell_offset`, `sorted_idx`, `cell_size`, `total_cells`, `grid_min`, `grid_res`. **Does NOT strip `grid_dirty`** — that one persists across frames as part of the solver state.

---

## grid_dirty optimization — summary

Purpose: skip the grid rebuild (count + prefix_sum + scatter) on frames where nothing structural has changed.

- **Set to 1 by**: `set_grid_dirty` (init, outside solver), `grow` on arrival, `topology` on new point spawn.
- **Cleared to 0 by**: the inner `grid_dirty` wrangle, every frame after the rebuild passes.
- **Guarded by**: `grid_count`, `prefix_sum`, `grid_scatter` (all early-return if `grid_dirty[0] == 0`).

`grid_bounds` always runs (it reinits the arrays, and the bbox might shift as tips walk). `attract` / `grow` / `cull` don't guard — when the grid is zeroed (non-dirty frame), `attract` naturally finds nothing and the walking-only path through `grow` keeps tips moving.

---

## Attribute schema

**Tree nodes**: `P`, `is_tree_node=1`, `is_attractor=0`, `active=1`, `is_arrived`, `target_P`, `did_grow`, `grow_dir_ix/iy/iz` (fixed-point int), `grow_count`, `new_P`, `birth_time`

**Attractors**: `P`, `is_tree_node=0`, `is_attractor=1`, `active=1`, `closest_node`, `closest_dist`, `prev_closest_dist`, `stall_count`

**Detail (transient, stripped by del_grid_attr)**: `cell_count[]`, `cell_start[]`, `cell_offset[]`, `sorted_idx[]`, `cell_size`, `total_cells`, `grid_min`, `grid_res`

**Detail (persistent)**: `grid_dirty[]` (length 1)
