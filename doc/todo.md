# TODO

## Next: VDB constraints (Phase 2)

Branch: `feature/vdb-constraints`. Current plan lives in [vdb-constraints.md](vdb-constraints.md) (force-contributor chain on the physics model — each constraint atomic-adds into the shared `acc_*` accumulator between `attract` and `integrate`).

Answer the three open questions at the bottom of that doc (gradient support, input routing, strength viz), then start Stage 0: `vdb.cl` helper + no-op contributor node in the chain.

## Then: Vigor + lateral branching

Branch: `feature/vigor` (to be cut from `develop` after VDB constraints land). Plan in [vigor.md](vigor.md). Two coupled mechanisms gated on `i@split_depth` (bifurcations only): depth-cycled grid participation filter + `lateral_pressure` accumulator that sprouts laterals when it crosses a depth-scaled threshold. Sequenced after VDB constraints so the environmental-response layer is stable before layering in a qualitatively new growth behaviour (frontier-only → frontier + reactive interior).

## Then: Phase 3 — Self-collision + meshing

Inside-solver: `self_collide` OCL contributor — per-tip 27-cell nearest-node repulsion with short-hop ancestor exclusion via `parent_id`. Replaces the earlier Sweep→voxelize→feedback-VDB approach (too heavy, per-frame stale). Branch radius attribute driven by taper, shared with downstream Sweep.

Outside-solver: taper radius per node + Sweep SOP meshing → tubes. See `vdb-constraints.md` "Phase 3 (out of scope)" section.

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
