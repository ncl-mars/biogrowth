# Tree Growth — Tip-Only Variant (archived)

Superseded by `tree_growth_plan.md` (original SCA). Kept for reference.

---

## Overview
Growth simulation using a **tip-only** variant of the Space Colonization Algorithm. Only active tip endpoints search for attractors and grow. Branching is an explicit probabilistic decision in VEX.

---

## Attribute Schema

### Tips (active growth endpoints)
| Attrib | Type | Description |
|--------|------|-------------|
| P | float3 | position |
| grow_dir | float3 | current growth direction |
| prev_P | float3 | position before last advance (for segment creation) |
| active | int | 1 = growing, 0 = dead |
| depth | int | branching depth (0 = trunk) |
| age | int | frames since tip was created |
| attr_count | int | # attractors influencing this tip last frame |
| branch_id | int | unique id per branch (for post-sim fuse/join) |

### Attractors
| Attrib | Type | Description |
|--------|------|-------------|
| P | float3 | position |
| active | int | 1 = alive, 0 = consumed |

### Segment points (created by VEX topology pass)
| Attrib | Type | Description |
|--------|------|-------------|
| P | float3 | position |
| depth | int | branching depth (from parent tip) |
| branch_id | int | from parent tip |

---

## SOP Solver Network

```
prev_frame (feedback)
      |
  Split (by group: tips / segments / attractors)
      |              |              |
      v              |              v
  OpenCL "grow"  <---|--------- attractors (input 1)
  (tips = input 0)   |
      |              |
      v              |
  VEX "topology"     |
  (extend segments,  |
   branch splits)    |
      |              |
      v              v
  Merge (updated tips + new segs + existing segs)
      |
      +---> OpenCL "cull" <-- attractors (input 0)
           (tree = input 1)
                |
           Blast (active==0)
                |
  Merge (tree + surviving attractors) --> output
```

---

## Files

### 1. `ocl/include/tree_growth.cl`
Shared header: documentation, `tg_safe_normalize()` utility, shared structs.

### 2. `ocl/sop/tree_growth_grow.cl`
**Growth direction + advance kernel** — manual kernel style

- **Runs over:** tips (Input 0)
- **Reads:** attractors (Input 1, raw float buffer via `vload3`)
- **Logic per tip:**
  1. Store current P into `prev_P`
  2. Iterate all attractors, find those within `perception_radius`
  3. Compute average normalized direction toward nearby attractors
  4. Blend with previous direction (inertia) and tropism
  5. Advance tip: `P += dir * step_size`
  6. No attractors in range -> `active = 0`

- **Kernel parameters:**
  - `num_tips` — auto from Input 0
  - `tip_P`, `tip_dir`, `tip_prev_P`, `tip_active`, `tip_depth`, `tip_age`, `tip_attr_count` — Input 0 attribs
  - `num_attractors` — auto from Input 1
  - `attr_P`, `attr_active` — Input 1 attribs (read-only)
  - Spare parms: `perception_radius`, `step_size`, `tropism_x/y/z`, `tropism_strength`, `inertia`

- **Performance:** brute force O(tips x attractors). ~500 tips x ~10-50K attractors is fine on GPU. Grid hash optional for 100K+ attractors.

### 3. `ocl/sop/tree_growth_cull.cl`
**Attractor culling kernel** — manual kernel style

- **Runs over:** attractors (Input 0)
- **Reads:** tree points (Input 1, read-only)
- **Logic:** check distance to every tree point, `active = 0` if within `kill_radius`

### 4. `vex/cvex/tree_growth_topo.vfl`
**VEX Point Wrangle** — topology + branching

- **Runs on:** tips (after OCL growth step)
- **Per active tip:**
  1. Create 2-point polyline segment from `prev_P` to `P`
  2. Copy `depth` and `branch_id` to segment points
- **Branching:**
  - Conditions: `depth < max_depth`, `attr_count >= min_attr`, `age > threshold`
  - Probabilistic: `rand() < branch_prob`
  - New tip: deflected direction by `branch_angle` around random perpendicular axis
  - Unique `branch_id` from `@ptnum * 10000 + @Frame`
- **Channel refs:** `max_depth`, `branch_prob`, `min_attr_branch`, `branch_angle_deg`

---

## Initial Setup (Before Solver, Frame 1)

**Branches:**
1. Define crown envelope (sphere, VDB, custom shape)
2. Scatter attractors inside crown volume — set `active = 1`
3. Seed tip at trunk base: `P = origin`, `grow_dir = {0,1,0}`, `active = 1`, `depth = 0`, `age = 0`, `branch_id = 0`

**Roots:**
1. Define underground volume
2. Scatter attractors inside — set `active = 1`
3. Seed tip: `grow_dir = {0,-1,0}`

**Tropism direction:**
- Branches: `tropism = {0, +bias, 0}` (phototropism)
- Roots: `tropism = {0, -1, 0}` (geotropism)

---

## Post-Simulation

1. Fuse by distance + `branch_id` group -> continuous polylines
2. PolyWire with width driven by `depth` (deeper = thinner) for taper
3. UVs along branch length for bark texturing
4. Optional: resample + smooth for organic curves

---

## Design Decisions

| Decision | Rationale |
|----------|-----------|
| Manual kernel (not @KERNEL) | Need multi-input indexed buffer access via vload3 |
| Brute force attractor search | Fast enough for typical counts; grid hash is optional upgrade |
| VEX for topology + branching | OCL can't create prims/verts; probabilistic branching is art-directable |
| 2-point segments (not growing polylines) | Simpler data flow; fuse/join in post-sim is robust |
| `branch_id` for post-sim join | Prevents incorrect fusing of nearby but separate branches |
| SOP Solver (not For-Loop) | No per-iteration overhead; cleaner time-based growth |

---

## Why This Was Superseded

- Branching is probabilistic and needs manual tuning — doesn't produce natural patterns
- Tip-only growth can't do lateral branching from existing segments (critical for roots)
- Search direction is inverted from the original algorithm (tips find attractors instead of attractors find closest node)
- The original SCA produces better render quality with fewer parameters
