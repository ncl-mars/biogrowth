# TODO

## Landed

- **VDB constraints** (feature/vdb-constraints, 2026-04-19/20): Stage 1 avoid+collision fused into integrate, Stages 2–4 surface / density / photo as plugin contributors. Plan in [vdb-constraints.md](vdb-constraints.md).
- **Vigor** (feature/vigor, 2026-04-20): depth-cycled grid filter + pressure-gated lateral branching. Plan in [vigor.md](vigor.md).

## Next: Phase 3a — self-collision (inside solver)

`self_collide` OCL contributor — per-tip 27-cell nearest-node repulsion with short-hop ancestor exclusion via `parent_id`. Replaces the earlier Sweep→voxelize→feedback-VDB approach (too heavy, per-frame stale). Branch radius attribute driven by taper, shared with downstream Sweep.

## Then: Phase 3b — meshing (outside solver)

Taper radius per node + Sweep SOP meshing → tubes. `branch_radius` is authored in Phase 3a (self_collide); Phase 3b just consumes it. See `vdb-constraints.md` "Phase 3 (out of scope)" section.

## Planned: Murray's rule radius propagation

Replace geometric-per-depth taper (`base_radius * pow(taper_decay, split_depth)`) with Murray's rule: `r_parent² = sum(r_child²)` via post-topology tips→root walk. More biologically faithful — trunks thicken only where they actually feed many children. Deferred from Phase 3a so we can see geometric taper break under real scenes first. See `self-collide.md` "Future extensions".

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
