# VDB Constraints — Plan

Resumes the pre-physics VDB plan (commit 46fe457, which stored notes inside the .hiplc) on top of the landed physics model. Branch: `feature/vdb-constraints` (rebased on `develop` post-physics merge, 2026-04-18).

## Context

The physics refactor (`feat: physics integrator...`) was built specifically to host this plan. Each VDB constraint becomes an OCL force-contributor node in the chain between `attract` and `integrate`. Ordering is commutative — they all atomic-add `normalized_dir × strength` into the shared `acc_*` accumulator. `integrate` sums `acc_*` with `att_*` and tropism on the next pass.

**Force contract** (from biogrowth-plan.md, repeated here):
1. Inner loop skips non-tips (`is_tip < 0.5 continue`).
2. Emit pre-normalized direction scaled by this contributor's own `<name>_strength` parm.
3. Atomic-add via `bg_atomic_add_dir(acc_ix, acc_iy, acc_iz, ptnum, dir)`. No count, no averaging.

Violating (1) wastes writes; violating (2) produces magnitude blow-up near strong gradients.

## Contributors

### 1. Collision SDF — *repulsion with per-region strength*
**Inputs:** two scalar VDBs on the bus, `collision_sdf` (negative inside, positive outside) and `collision_weight` (per-region strength modulation).
**Kernel:** for each tip, sample SDF value + gradient at `P`. If `sdf < collision_range`, emit outward force modulated by the sampled weight:
```
dir     = normalize(grad_sdf)                       // outward
falloff = 1 - smoothstep(0, collision_range, sdf)   // 1 at surface, 0 at range
scale   = collision_strength × falloff × sample(collision_weight)
acc_*  += dir × scale
```
**Parms:** `collision_strength` (float), `collision_range` (float — distance at which repulsion begins).

**Upstream authoring (unified-SDF pattern):** multiple logical colliders combine *outside* the solver into two VDBs. No DOP wrapping, no kernel duplication, unbounded collider count:
- `collision_sdf` = VDB Combine (min / union) of every collider SDF.
- `collision_weight` = scalar VDB covering the same domain. Uniform response: constant 1. Per-region variation: paint, voronoi-key by collider id, noise, keyframe animation. Fast to compute upstream (OCL-friendly) and bakable.

**Why first:** single-contributor, easy to verify (tips should curve around a sphere). Unified-SDF pattern also generalizes cleanly: the same two-VDB bus can host Phase 3 self-collision by compositing the swept-tubes proxy SDF into `collision_sdf` upstream.

### 2. Surface-project — *attract to isosurface*
**Input:** SDF VDB (reuse or separate — parm-bound).
**Kernel:** pull tips toward the `target_iso` level (default 0). Sign flips across the surface:
```
delta  = sdf_value - target_iso
dir    = normalize(-grad_sdf) × sign(delta)   // toward the surface
weight = smoothstep(surface_range, 0, |delta|)
acc_* += dir × surface_strength × weight
```
**Parms:** `surface_strength`, `surface_range`, `target_iso` (float, default 0).
**Use:** grow on/near a rock face. Can be combined with collision (same SDF, surface_range ≪ collision_range) to make "grow near, don't penetrate."

### 3. Density follow — *up-gradient steering*
**Input:** scalar density VDB (`density`, float).
**Kernel:**
```
grad   = grad_density(P)
dir    = bg_safe_normalize(grad)
weight = saturate((sample_density(P) - density_threshold) / density_range)
acc_* += dir × density_strength × weight
```
**Parms:** `density_strength`, `density_threshold`, `density_range`.
**Use:** nutrients, humidity, soil depth.

### 4. Phototropism / spatial tropism — *direct vector sample*
**Input:** vector VDB (`light_dir`, float3). Authored up-gradient by an upstream volume network (or computed from light source geometry).
**Kernel:**
```
v      = sample_vector(light_dir, P)
dir    = bg_safe_normalize(v)
acc_* += dir × photo_strength
```
**Parms:** `photo_strength`.
**Use:** global light direction, custom biased tropism fields. Equivalent to scalar tropism with per-location direction.

## Cross-cutting

### VDB binding in SOP OCL
Houdini binds volumes with `#bind volume name float[3] read`. Sampling with `vdb_sample_vec(volume, P)` or the scalar equivalent. Gradient: check if the OCL runtime exposes `vdb_sample_gradient` — if not, fall back to central differences (6 samples per tip, more expensive but fine).

### Node placement
Inside solver, insert contributors between `attract` and `integrate`:
```
... → attract → [collision] → [surface] → [density] → [photo] → integrate → ...
```
Order is commutative; visual ordering is for clarity only. Each node has its own strength parm so any contributor can be zeroed to disable.

### Input routing
VDBs enter the solver via additional inputs (Input 3+) or `Object Merge` from outside. Prefer Object Merge — keeps the solver wiring clean and lets VDBs change per-frame without re-wiring.

### Performance
- One VDB sample per tip per contributor (maybe +6 for central-diff gradient) — cheap vs. attract's 27-cell search.
- Gradient cost is the main concern; reuse gradient across co-located contributors (collision + surface share SDF grad) if profiling warrants.

## Staging

### Stage 0 — plumbing
- Add a `vdb_sample` helper to `biogrowth.cl` (or a new `vdb.cl` include) wrapping `#bind volume` access patterns and the central-diff gradient. Document the force-contract reminder at the top.
- Verify a trivial "no-op contributor" node compiles and runs in the solver chain (reads a VDB, atomic-adds zero into `acc_*`). Proves routing works.

### Stage 1 — collision
- Build `collision` OCL node. Single sphere SDF test.
- Promote `collision_strength` + `collision_range` as solver spare parms.
- Verify: tips curve around sphere; no tip's `P` ends up inside the SDF (except transiently during a high-step frame).

### Stage 2 — surface-project
- Build `surface` OCL node reusing the SDF input.
- Verify: tips stick to a plane's surface.
- Combined test: sphere collision + plane surface — tips grow along the plane, route around sphere.

### Stage 3 — density follow
- Build `density` OCL node. Gaussian blob scalar field test.
- Verify: tips concentrate in high-density regions.

### Stage 4 — photo / spatial tropism
- Build `photo` OCL node. Uniform direction field test (should match scalar tropism).
- Then: radial field from a point light (tips curve toward the light).

### Stage 5 — cleanup
- Sync `hou/scripts/ocl/sop/*.cl` tracking copies.
- Update `doc/network.md` with the new contributor chain.
- Update `project_biogrowth.md` memory.

## Phase 3 (out of scope for this plan)

Mentioned for continuity, not built here:
- **Taper radius per node** — per-node float attribute driven by depth/age, consumed by the downstream Sweep SOP to give each polyline a thickness profile.
- **Sweep meshing** — outside the solver, turns polylines into tubes. Material/render setup downstream.
- **Self-collision via Sweep-proxy VDB** — feedback loop: every N frames, voxelize the swept tubes into an "occupied" VDB and feed it back in as an extra collision SDF. Prevents branches from crossing each other at scale.

## Open questions

- **Gradient support in your Houdini OCL runtime** — does it expose a built-in VDB gradient sample, or do we implement central differences? Affects Stage 0 helper.
- **VDB input count** — are we OK adding Input 3, 4, 5 to the solver, or consolidate via Object Merge from a dedicated "vdb_inputs" null outside the solver?
- **Strength normalization across contributors** — today each contributor picks its own scale. Are we fine with that, or should the plan include a per-contributor weight visualization tool for tuning (e.g., color tips by which force dominated this frame)?
