# Tree Growth — Space Colonization Implementation Plan

> **Note (2026-04-17):** This is the foundational implementation plan, including academic references and Phase 2 (VDB) / Phase 3 (meshing) designs. For the *current* solver pipeline and attribute schema, see [network.md](network.md) — this document has drift in places (tip_lerp is no longer in the pipeline; grid_dirty optimization was added; grow kernel absorbed walking via is_arrived).

## Overview
Growth simulation for branches and roots using the Space Colonization algorithm, running inside a Houdini SOP Solver with OpenCL kernels for the heavy computation.

Same algorithm drives both roots and branches — just flip attractor volumes and tropism direction. OpenCL parallelizes the attractor search across all tree nodes via spatial grid hashing.

---

## Why Original SCA (not tip-only)

We implement the faithful Space Colonization Algorithm (Runions 2007) fully on GPU. A simpler tip-only variant exists (see [archived plan](tree_growth_plan_tip_only.md)) but was rejected.

### How the original SCA works

1. Each **attractor** finds its **closest tree node** (any node in the tree, not just endpoints)
2. Each tree node that is closest to at least one attractor computes the **average direction** toward its associated attractors
3. A new node is added at `node_pos + step * avg_direction`
4. Attractors within `kill_distance` of any tree node are removed
5. Repeat

Branching is **emergent**: when a growing node moves past an attractor cluster, the segment node it left behind may become the closest node to a different set of attractors. That segment node then grows a new branch — no explicit branching logic, no probabilities, no VEX randomness. All growth decisions happen on the GPU.

### Why this over tip-only

- **Branching is emergent, not parameterized.** No `branch_prob` / `branch_angle` to tune. The attractor distribution alone drives the structure.
- **Lateral branching from existing segments.** Critical for roots — real root systems colonize soil volume by branching off existing segments, not just from tips.
- **Proven at scale.** Pirk 2015 validated this exact model in OpenCL. Tree-D Fusion (ECCV 2024) uses it for 600K genus-conditioned trees.
- **The growth IS the render.** Frame-by-frame space colonization unfolding over time — not a static tree with a carve SOP faking growth.

### Trade-offs we accept

- **O(attractors × all_tree_nodes) per frame** — grows over time. Grid hash is mandatory from day one.
- **Art direction is indirect** — shape the attractor volume and density gradients rather than tuning branching parameters per depth.
- **Any node can spawn growth** — topology pass must handle mid-tree branch insertion, not just tip extension.

### Palubicki / Pirk extension: light competition (future, not v1)

Palubicki 2009 (SIGGRAPH) adds a layer on top of the SCA:
- Each bud computes its **light exposure** (shadow from other branches)
- An internal **auxin signal** propagates basipetally (tip to trunk)
- Bud fate is determined by light + auxin: **grow**, **dormant**, or **die**

This produces asymmetric crowns, self-thinning, density variation. Pirk 2015 implemented this full model in OpenCL. Not in v1 — but the architecture supports adding it as a pass between attractor search and node growth.

### Realism beyond the algorithm

The SCA provides the topology. Render quality depends equally on:
- **Attractor distribution** — density gradients (denser at crown periphery) matter more than any parameter. This is where art direction lives.
- **`perception_radius / kill_distance` ratio** — the single most impactful parameter at every scale. Controls branching density and space-filling character.
- **Post-processing** — resample + smooth for organic curves, pipe model for taper, secondary twig generation for canopy fill.

---

## Attribute Schema

### Tree nodes (all points in the growing tree)
| Attrib | Type | Description |
|--------|------|-------------|
| P | float3 | position |
| parent | int | index of parent node (-1 for root seed) |
| grow_dir | float3 | accumulated growth direction (written by GPU, zeroed each frame) |
| grow_count | int | number of attractors that chose this node this frame |
| did_grow | int | 1 if this node produced a child this frame |

### Attractors
| Attrib | Type | Description |
|--------|------|-------------|
| P | float3 | position |
| active | int | 1 = alive, 0 = consumed |
| closest_node | int | index of closest tree node (written by GPU each frame) |

### Grid hash (transient buffers, rebuilt each frame)
| Buffer | Type | Description |
|--------|------|-------------|
| cell_count | int[] | number of tree nodes per grid cell |
| cell_start | int[] | prefix sum — start index in sorted array per cell |
| sorted_idx | int[] | tree node indices sorted by cell |
| grid_res | int3 | grid resolution |
| grid_min | float3 | bounding box min |
| cell_size | float | = perception_radius |

---

## SOP Solver Network

```
prev_frame (feedback: tree nodes + attractors)
      │
  Split (group: tree_nodes / attractors)
      │                    │
      ▼                    ▼
  ┌──────────── OCL PIPELINE (4 kernels) ───────────────┐
  │                                                      │
  │  1. grid_build (over tree nodes)                     │
  │     → hash each node to cell, counting sort          │
  │     → produces: cell_start[], sorted_idx[]           │
  │                                                      │
  │  2. attractor_search (over attractors)               │
  │     → find closest tree node via grid                │
  │     → writes closest_node per attractor              │
  │     → atomic-adds direction to that node's accum     │
  │                                                      │
  │  3. node_grow (over tree nodes)                      │
  │     → if grow_count > 0: compute new child position  │
  │       (normalize accum dir + tropism, step forward)  │
  │     → write child pos to pre-allocated buffer        │
  │     → flag did_grow = 1                              │
  │     → zero accumulators for next frame               │
  │                                                      │
  │  4. attractor_cull (over attractors)                 │
  │     → check distance to tree nodes via grid          │
  │     → active = 0 if within kill_radius               │
  │                                                      │
  └──────────────────────────────────────────────────────┘
      │                    │
      ▼                    ▼
  VEX "topology"      Blast (active==0)
  (connect new child       │
   points to parents,      │
   create polyline         │
   segments)               │
      │                    │
      ▼                    ▼
  Merge (tree + surviving attractors) ──► output
```

---

## GPU Kernel Pipeline (4 passes)

All four kernels run inside the SOP Solver per frame. **@KERNEL style** — arbitrary-index cross-input access via `@attrib.data` raw pointer (confirmed working). No manual kernel needed.

### Pass 1: `tree_growth_grid.cl` — Build spatial grid
- **Runs over:** tree nodes
- **Output:** `cell_count[]`, `cell_start[]` (prefix sum), `sorted_idx[]`
- **Method:** uniform grid, cell_size = `perception_radius`
  1. Sub-pass A `@KERNEL` (over nodes): compute cell ID per node, `atomic_inc` on `cell_count[cell_id]` via `.data`
  2. Sub-pass B **VEX detail wrangle** (over cells): serial prefix sum → `cell_start[]`. Serial is fine for typical grid sizes; avoids Blelloch scan complexity.
  3. Sub-pass C `@KERNEL` (over nodes): scatter into `sorted_idx[]` at `cell_start[cell_id] + atomic_inc(offset[cell_id])`
- **Grid geometry:** a separate point geometry where each point = one grid cell, holding `cell_count` and `cell_start` int attributes. `sorted_idx` lives as a point attribute on a same-sized geometry (one point per tree node).

### Pass 2: `tree_growth_attract.cl` — Attractor → closest node search
- **@KERNEL, runs over:** attractors
- **Reads:** tree node positions and grid buffers via `.data` raw pointers
- **Per attractor:**
  1. Skip if `active == 0`
  2. Compute grid cell from attractor position
  3. Iterate 27 neighbor cells (3x3x3)
  4. For each tree node in those cells, compute distance
  5. Track the closest node within `perception_radius`
  6. Write `closest_node[attractor_idx] = best_node_idx`
  7. Atomic-add `normalize(attractor_P - node_P)` to `node.grow_dir` via `.data` (fixed-point int atomics: scale float by 10000, atomic_add on int, decode later)
  8. Atomic-increment `node.grow_count` via `.data`

- **Atomic float workaround:** OpenCL 1.2 (Houdini) only has int atomics. Encode float3 direction as int3: `(int)(dir.x * 10000.0f)`, `atomic_add(&node_grow_dir_x[idx], encoded)`. Decode in pass 3.
- **Cross-input write pattern:** `__global int* gc = (__global int*)@grow_count.data; atomic_inc(&gc[best]);`

### Pass 3: `tree_growth_grow.cl` — Node growth
- **@KERNEL, runs over:** tree nodes (fully self-contained, no cross-input access needed)
- **Per node:**
  1. If `grow_count == 0` → skip (no attractors chose this node)
  2. Decode accumulated direction: `dir = (float3)(grow_dir_ix, grow_dir_iy, grow_dir_iz) / 10000.0f`
  3. Normalize: `dir = normalize(dir / grow_count)`
  4. Apply tropism: `dir = normalize(dir + tropism * tropism_strength)`
  5. Compute child position: `child_P = node_P + dir * step_size`
  6. Write child to pre-allocated buffer: `new_nodes_P[idx]`, `new_nodes_parent[idx] = node_idx`
  7. Set `did_grow = 1`
  8. Zero accumulators (`grow_dir = 0`, `grow_count = 0`) for next frame

- **Pre-allocation:** buffer of size `num_tree_nodes` (worst case: every node grows). Most slots unused. VEX pass compacts.

### Pass 4: `tree_growth_cull.cl` — Attractor culling
- **@KERNEL, runs over:** attractors
- **Reads:** tree nodes and grid buffers via `.data` raw pointers
- **Per attractor:**
  1. Skip if `active == 0`
  2. Query grid for tree nodes within `kill_radius`
  3. If any found → `active = 0`

### Shared include: `ocl/include/tree_growth.cl`
- Grid helper functions (cell ID from position, neighbor cell iteration)
- Fixed-point atomic accumulation helpers
- `tg_safe_normalize()` utility

---

## Files to Create

| File | Purpose |
|------|---------|
| `ocl/include/tree_growth.cl` | Shared structs, grid helpers, atomic float utils |
| `ocl/sop/tree_growth_grid.cl` | Pass 1A + 1C: spatial grid build (count + scatter @KERNEL); prefix sum in VEX detail wrangle |
| `ocl/sop/tree_growth_attract.cl` | Pass 2: attractor → closest node + atomic direction accumulation |
| `ocl/sop/tree_growth_grow.cl` | Pass 3: node growth (decode, normalize, step, write child) |
| `ocl/sop/tree_growth_cull.cl` | Pass 4: attractor culling via grid |
| `vex/cvex/tree_growth_topo.vfl` | Topology only: compact new nodes, connect to parents as polylines |

---

## VEX Topology Pass (minimal)

`vex/cvex/tree_growth_topo.vfl` — **no branching logic, no randomness**. Just mechanical point/prim creation from GPU results:

- Iterate new_nodes buffer
- Skip slots where `did_grow == 0`
- For each valid new node: add point at `new_nodes_P`, create 2-point polyline from `parent_P` to `child_P`
- Merge new nodes into the tree point cloud for next frame

This pass is thin and deterministic — all growth decisions were made on GPU.

---

## Initial Setup (Before Solver, Frame 1)

**Branches:**
1. Define crown envelope (sphere, VDB, custom shape — use density gradients: denser at periphery)
2. Scatter attractors inside — set `active = 1`
3. Create single seed node at trunk base: `P = origin`, `parent = -1`

**Roots:**
1. Define underground volume (density gradient toward moisture/nutrients)
2. Scatter attractors inside — set `active = 1`
3. Seed node at trunk base: `P = origin`, `parent = -1`

**Tropism direction (spare parms on solver):**
- Branches: `tropism = {0, +bias, 0}` (phototropism)
- Roots: `tropism = {0, -1, 0}` (geotropism)

**Key parameter: `perception_radius / kill_distance` ratio** — this controls branching density and space-filling character more than anything else. Start with kill ~= perception/3.

---

## Post-Simulation

Solver outputs clean polylines with `parent` and `birth_time` attributes. Meshing is downstream — sim cached once, look iterated independently.

1. **Smooth tip animation** — handled in-sim via `target_P` lerp (see Phase 2). No post-process reveal needed.
2. **Radius attribute** — VEX point wrangle walks `parent` hierarchy to compute depth, maps to radius via ramp parm
3. **Sweep SOP** — sweeps circle cross-section along polylines scaled by `radius`
4. **OCL displacement** — noise displacement after Sweep using `ocl/include/noises_iq.cl` (future)
5. **UVs** — along branch length for bark texturing

---

## Design Decisions

| Decision | Rationale |
|----------|-----------|
| Original SCA (not tip-only) | Emergent branching, natural root laterals, faithful to literature, better render quality |
| Grid hash from day one | O(attractors × tree_nodes) grows every frame — mandatory, not optional |
| Int atomic accumulation | OpenCL 1.2 has no float atomics; fixed-point int encoding (×10000) is standard workaround |
| In-sim lerp for smooth animation | Child spawns at parent P, lerps to `target_P` each frame. Retime produces stop-motion — in-sim is the only clean solution. `reveal_speed` parm controls timing. |
| VEX for topology only | OCL can't create prims/verts; VEX pass is thin, no growth decisions |
| @KERNEL style (not manual kernel) | `@attrib.data` exposes raw `__global*` pointer for any bound attribute including cross-input point attribs — confirmed working. Avoids verbose manual kernel boilerplate. |
| SOP Solver (not For-Loop) | No per-iteration overhead; natural per-frame growth |
| Density-graded attractor scatter | Crown periphery denser than interior — drives realistic canopy surface growth |

---

## Academic References

### Foundational

**Runions, Lane, Prusinkiewicz (2007)** — *Modeling Trees with a Space Colonization Algorithm*
Eurographics Workshop on Natural Phenomena — University of Calgary
The original paper. Extends the open leaf venation model to 3D. Core idea: scatter attractor points in a crown envelope, iteratively grow branch tips toward nearest attractors, remove attractors when reached. Parameters map to visually relevant tree characteristics from landscaping (crown shape, branch density, opening angle). Defines the perception radius / kill distance / step size framework we're implementing.
PDF: https://algorithmicbotany.org/papers/colonization.egwnp2007.pdf

**Runions (2008)** — *Modeling Biological Patterns using the Space Colonization Algorithm*
MSc Thesis, University of Calgary
Extends SCA to network topologies (loops, not just branching trees). Unifies leaf venation and tree architecture under the same "competition for space" mechanism. Introduces auxin-based signal model for veins. Key insight: the same marker-based colonization logic drives both 2D vascular patterns and 3D tree structures.
https://algorithmicbotany.org/papers/runionsa.th2008.html

**Palubicki et al. (2009)** — *Self-organizing tree models for image synthesis*
ACM SIGGRAPH / Transactions on Graphics
Extends SCA with biologically motivated bud fate model: competition for light + internal signaling (auxin transport) determines which buds grow, go dormant, or die. Produces more realistic asymmetric crowns and response to environment than pure SCA. Foundation for the GPU implementation below.
https://algorithmicbotany.org/papers/selforg.sig2009.html

### GPU Implementation

**Pirk et al. (2015)** — *Interactive synthesis of self-organizing tree models on the GPU*
Computing (Springer)
Full **OpenCL** implementation of Palubicki's self-organizing model. Parallelizes the computationally intensive steps (light computation, bud fate, space colonization) on GPU. Achieves interactive rates for tree-populated scenes with shadows. Directly relevant to our SOP Solver + OpenCL approach.
https://link.springer.com/article/10.1007/s00607-014-0424-7

**Kuth et al. (2025)** — *Real-Time GPU Tree Generation*
High-Performance Graphics (HPG) 2025 — Eurographics
Uses **GPU work graphs with mesh nodes** to procedurally generate and render trees entirely on GPU. Generates gigabytes of tree geometry from ~52 kB of procedural code each frame. Renders to G-buffer in 3.13ms on AMD RX 7900 XTX. Includes continuous LOD, animation, seasonal details. Not SCA-based but shows state of the art for GPU tree rendering.
https://diglib.eg.org/items/93fc78c0-71fa-4511-8564-a7e5268bf27a

### Recent Extensions (2020-2024)

**Lee et al. (2024)** — *Tree-D Fusion: Simulation-Ready Tree Dataset from Single Images with Diffusion Priors*
ECCV 2024 — Purdue University, MIT, Google
Combines diffusion models with SCA: reconstructs a 3D tree envelope from a single street-view image using NeRF + diffusion priors, then fills it with attractors and runs **genus-conditioned space colonization** (branching angles, internode lengths, radii parameterized per tree genus). Produces 600,000 simulation-ready tree models from Google's Auto Arborist dataset.
https://arxiv.org/abs/2407.10330

**Liu et al. (2024)** — *DeepTreeSketch: Neural Graph Prediction for Faithful 3D Tree Modeling from Sketches*
ACM CHI 2024
TGP-Net (Tree Graph Prediction Network) learns structural patterns from 3D tree collections and progressively builds tree skeletons bottom-up, simulating iterative botanical growth. From a 2D freehand sketch, generates a 3D skeleton then propagates branchlets procedurally. Not SCA directly, but the growth network mirrors SCA's iterative tip-extension logic.
https://dl.acm.org/doi/10.1145/3613904.3642125

**Tanaka, Ito, Kikuchi (2021)** — *Out-Tree Generation Using Controllable Field Space Colonization*
American Journal of Computer Science and Technology — Tokyo Univ. of Technology
Extends SCA by applying quaternion-rotated vector fields to manipulate branch segment positions after generation. Adds parametric artistic control over branching structure shape. Demonstrates generalization beyond trees: frost, lightning, blood vessels, rivers.
https://www.sciencepublishinggroup.com/article/10.11648/j.ajcst.20210402.11

**Zhao & Wang (2024)** — *A Multiple Criteria Decision-Making Method Generated by the Space Colonization Algorithm for Automated Pruning Strategies of Trees*
AgriEngineering 6(1), 539-554
Extends SCA to 3D cherry tree modeling for autonomous robotic pruning. Exports tree models as normalized point clouds, applies multi-criteria decision analysis for pruning strategy selection (species, life cycle, branch priority). Applied robotics use of SCA.
https://www.mdpi.com/2624-7402/6/1/33

### Relevance to Our Implementation

| Paper | What we take from it |
|-------|---------------------|
| Runions 2007 | Core algorithm: perception radius, kill distance, attractor-based growth direction |
| Runions 2008 | Same logic for roots (underground venation analogy) and branches |
| Palubicki 2009 | Bud competition / light model — potential v2 enhancement for asymmetric crowns |
| Pirk 2015 | Validates OpenCL as viable for SCA; parallelization strategy for growth + light |
| Lee 2024 (Tree-D Fusion) | Genus-conditioned parameters — could parameterize our growth by species |
| Tanaka 2021 | Post-generation vector field deformation — could add as post-sim artistic control |
| Kuth 2025 | GPU work graphs for rendering — potential post-sim rendering optimization |

---

---

## Phase 2: VDB Constraints & Environmental Influences

### Design principle
**Everything is a VDB.** All constraints and environmental influences are sampled from VDB volumes on the GPU inside a single `constrain` OCL kernel. Scalable, precise, artist-controllable. New constraints = new VDB input + a few lines in the kernel.

### Pipeline (full with Phase 1 + Phase 2)
```
grow (OCL) → constrain (OCL, NEW) → cull → topology → del_unactive → del_grid_attr → OUT
```
(Walking lerp is now inside the `grow` kernel via `is_arrived` — no separate tip_lerp node. The `constrain` OCL pass should slot in between `grow` and `cull`.)

### Self-collision via VDB feedback (outside solver)
Polylines can't feed `VDB from Polygons` directly — needs a closed mesh surface:
```
solver OUT → [tree_nodes partition]
           → [Sweep SOP, low-res proxy, 4-6 sides]
           → [VDB from Polygons, bandwidth = clearance_radius]
           → Input 3 (obstacle)
```
One-frame lag acceptable for offline rendering. Self-collision = obstacle at clearance radius, no separate code path.

### VDB binding pattern (SOP @KERNEL, from fan_reduction.cl)
```cl
#bind vdb obstacle float

cnanovdb_readaccessor acc;
cnanovdb_getreadaccessor(@obstacle.data, &acc);
const global cnanovdb_griddata* grid = (const global cnanovdb_griddata*)@obstacle.data;

float sdf   = cnanovdb_sampleF(grid, &acc, new_pos);
float3 grad = @obstacle.worldGradient(new_pos);
```

### `constrain` OCL @KERNEL — bindings
```cl
#include "$HIP/scripts/ocl/include/tree_growth.cl"
#include "CVDBUtil.h"

#bind point &P            float3
#bind point is_tree_node  int    read
#bind point &new_P        float3
#bind point &did_grow     int
#bind point surface_blend float  read

#bind vdb obstacle float   // SDF: +outside, -inside (also used for self-collision)
#bind vdb surface  float   // SDF: zero isosurface = target surface
#bind vdb density  float   // fog 0-1: 0=loose soil, 1=hard rock
#bind vdb light    float   // irradiance fog: 0=dark, 1=bright

#bind parm obstacle_strength  float val=1.0
#bind parm obstacle_offset    float val=0.0
#bind parm density_deflect    float val=1.0
#bind parm density_hard_block float val=0.95
#bind parm light_strength     float val=0.0
```

### `constrain` kernel logic
```cl
if (@is_tree_node < 0.5) return;
if (@did_grow     < 0.5) return;

float3 new_pos = @new_P;

cnanovdb_readaccessor obs_acc, surf_acc, dens_acc, light_acc;
cnanovdb_getreadaccessor(@obstacle.data, &obs_acc);
cnanovdb_getreadaccessor(@surface.data,  &surf_acc);
cnanovdb_getreadaccessor(@density.data,  &dens_acc);
cnanovdb_getreadaccessor(@light.data,    &light_acc);
const global cnanovdb_griddata* obs_grid   = (const global cnanovdb_griddata*)@obstacle.data;
const global cnanovdb_griddata* surf_grid  = (const global cnanovdb_griddata*)@surface.data;
const global cnanovdb_griddata* dens_grid  = (const global cnanovdb_griddata*)@density.data;
const global cnanovdb_griddata* light_grid = (const global cnanovdb_griddata*)@light.data;

// Obstacle / self-collision
float obs_sdf = cnanovdb_sampleF(obs_grid, &obs_acc, new_pos);
if (obs_sdf < @obstacle_offset) {
    float3 g = @obstacle.worldGradient(new_pos);
    if (length(g) > 1e-5f)
        new_pos += tg_safe_normalize(g) * (fabs(obs_sdf) + @obstacle_offset) * @obstacle_strength;
}

// Density / material strata
float dens = cnanovdb_sampleF(dens_grid, &dens_acc, new_pos);
if (dens > @density_hard_block) { @did_grow.set(0); return; }
float3 dg = @density.worldGradient(new_pos);
if (length(dg) > 1e-5f)
    new_pos -= tg_safe_normalize(dg) * dens * @density_deflect;

// Light tropism
if (@light_strength > 1e-5f) {
    float3 lg = @light.worldGradient(new_pos);
    if (length(lg) > 1e-5f) {
        float3 dir  = tg_safe_normalize(new_pos - @P);
        float  step = length(new_pos - @P);
        dir = tg_safe_normalize(dir + tg_safe_normalize(lg) * @light_strength);
        new_pos = @P + dir * step;
    }
}

// Surface projection (blendable per node)
if (@surface_blend > 0.001f) {
    float  ss = cnanovdb_sampleF(surf_grid, &surf_acc, new_pos);
    float3 sg = @surface.worldGradient(new_pos);
    if (length(sg) > 1e-5f) {
        float3 proj = new_pos - ss * tg_safe_normalize(sg);
        new_pos = mix(new_pos, proj, @surface_blend);
    }
}

@new_P.set(new_pos);
```

### New attribute: `surface_blend`
- `f@surface_blend = 0.0` in `set_seed` and `set_attractor`
- Topology wrangle: `setpointattrib(0, "surface_blend", child, f@surface_blend);`
- Propagates from seed to all descendants automatically

### New solver inputs
| Input | Content |
|---|---|
| Input 3 | obstacle VDB (SDF) — external geometry + self-collision feedback |
| Input 4 | surface VDB (SDF) — target surface for projection |
| Input 5 | density VDB (fog 0-1) — soil/material strata |
| Input 6 | light VDB (fog) — irradiance/exposure |

All optional — strength parms = 0 to disable. Same VDB can wire to multiple inputs.

### Guards
- `length(grad) > 1e-5f` before all gradient normalizations (avoid NaN at isosurface)
- Density hard-block: `@did_grow.set(0)` — topology skips child creation
- All features individually disableable via parms

---

## Phase 3: Post-sim Meshing (outside solver)

Solver outputs clean polylines with `parent` int attribute. Mesh downstream — sim cached once, look iterated independently.

### Step 1 — Compute `radius` (VEX point wrangle)
Walk `parent` hierarchy to compute branch depth, map to radius via ramp:
```vex
int depth = 0;
int p = i@parent;
while (p >= 0 && depth < 10000) { depth++; p = point(0, "parent", p); }
f@radius = fit(depth, 0, chf("max_depth"), chf("radius_root"), chf("radius_tip"));
```

### Step 2 — Sweep SOP
- Input: polylines with `radius` attribute
- Cross-section: circle (resample as needed)
- Scale by `radius`
- Output: renderable tubes

### Step 3 — OCL displacement kernel (future)
After Sweep — displace mesh using `ocl/include/noises_iq.cl`, `noises.cl`. Flattening near surface via surface VDB sample + normal push.

---

## Future Enhancements (not v1)

- **Light competition (Palubicki 2009)** — shadow-based bud dormancy + auxin signaling for asymmetric crowns and self-thinning. The biggest realism upgrade after v1. Pirk 2015 validated this in OpenCL.
- **VDB collision** — sample SDF in growth kernel (pass 3) to deflect growth around obstacles (rocks, ground surface, buildings)
- **Adaptive step size** — shorter steps near dense attractors for finer detail in cluttered regions
- **Multiple tropisms** — gravity + light direction + wind as weighted vector field, varying by depth
- **Genus-conditioned parameters** — per-species presets for perception radius, kill distance, step size, tropism weights (cf. Tree-D Fusion, ECCV 2024)
- **Vector field deformation** — post-generation quaternion-rotated fields for artistic shape control (cf. Tanaka 2021)
