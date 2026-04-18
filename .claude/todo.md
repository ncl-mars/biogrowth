# TODO

## Next session: VDB constraints (Phase 2)

Branch: `feature/vdb-constraints`. Design lives in [tree_growth_plan.md](tree_growth_plan.md) under "Phase 2: VDB Constraints & Environmental Influences". Do it in stages — each stage ends at a testable sim.

### Stage 1 — Validate the VDB binding pattern (obstacle only)
Minimum viable constrain kernel, one VDB, one feature.

- [ ] Add OCL node `constrain` between `grow` and `cull` in the solver (new pipeline: `grow → constrain → cull → topology → …`)
- [ ] Add solver Input 3 for the obstacle VDB (outside solver: a test SDF, e.g. Sphere → VDB from Polygons)
- [ ] Implement `constrain` with:
  - `#bind vdb obstacle float` (SDF convention: +outside, −inside)
  - Filter: `is_tree_node < 0.5 return; did_grow < 0.5 return;`
  - Sample SDF at `new_P`, if `< obstacle_offset` deflect along `@obstacle.worldGradient(new_P)` scaled by `(fabs(sdf) + obstacle_offset) * obstacle_strength`
  - Guard: `length(grad) > 1e-5f` before normalizing
  - Writeback: `@new_P.set(new_pos)`
- [ ] Parms on solver: `obstacle_strength` (default 1.0), `obstacle_offset` (default 0.0)
- [ ] Test: place obstacle mid-growth-path, confirm branches deflect without z-fighting at isosurface

**Exit criteria:** one OCL node reads a VDB through cnanovdb and bends `new_P` off its isosurface. This is the hard part — every remaining constraint is the same pattern.

### Stage 2 — Surface projection
Blendable, per-node. Roots project onto a rock surface; branches can stay off.

- [ ] Add `f@surface_blend = 0.0` in `set_attractor` and `set_seed`
- [ ] In `topology`: `setpointattrib(0, "surface_blend", child, f@surface_blend);` so it propagates from seed to all descendants
- [ ] Add Input 4 for surface VDB; bindings + sampler in `constrain`
- [ ] When `@surface_blend > 0.001f`: project `new_pos` onto zero isosurface, mix by `surface_blend`
- [ ] Test: seed with `surface_blend=1.0` → all roots hug the surface; `surface_blend=0` → free growth

### Stage 3 — Density strata
Two behaviors from one VDB: hard block + soft deflect.

- [ ] Input 5 for density fog VDB (0–1, 0=loose, 1=hard)
- [ ] Bindings + sampler in `constrain`
- [ ] `dens > density_hard_block` → `@did_grow.set(0); return;` (topology won't create child)
- [ ] Else soft deflect opposite the density gradient, scaled by `dens * density_deflect`
- [ ] Test: roots avoid a "rock" region, slow as they approach

### Stage 4 — Light tropism
Branches lean toward light.

- [ ] Input 6 for light fog VDB
- [ ] Only if `light_strength > 1e-5f`: blend step direction with `tg_safe_normalize(light_gradient) * light_strength`, preserve step length
- [ ] Test: bias visible in a shadowed-vs-lit scene

### Stage 5 — Self-collision via VDB feedback (outside solver)
No new kernel — reuses the obstacle input.

- [ ] After solver: `split_attractors` → tree_nodes branch → low-res Sweep (4–6 sides, surfacing only) → VDB from Polygons (bandwidth = clearance_radius) → feeds back into Input 3
- [ ] Accept 1-frame lag
- [ ] Test: branches avoid colliding with each other at crossings

---

## Then: Phase 3 — Post-sim meshing

See tree_growth_plan.md. Radius via `parent` walk in VEX → Sweep → OCL noise displacement (later).

---

## Background: Houdini Project Snapshot Tool

Shelf tool that dumps the full node network to disk so Claude can read the project without needing the .hip open. Needed eventually — would let future sessions start cold without me having to ask for every Temp file.

### Output
- One file per snippet node — VEX wrangles, OCL kernels, Python SOPs. Named by node path (e.g. `obj_geo1_solver_grid_count_kernelcode.cl`), written to `$HIP/scripts/dump/` or `.claude/dump/`.
- `_network.md` — full graph: node name, type, connections, key non-snippet parms, ordered top-to-bottom.

### Python
- `hou.node().parm("snippet").eval()` — reads any code snippet
- `hou.node().outputs()` / `.inputs()` — connection graph
- `hou.node().parmTemplateGroup()` — enumerate parms
- Walk recursively from a root node

### Usage
- Run before a Claude session. Optionally commit the dump, or add `.claude/dump/` back to .gitignore and regenerate on demand.
- Re-run when the network changes.
