# TODO

## Landed

- **VDB constraints** (feature/vdb-constraints, 2026-04-19/20): Stage 1 avoid+collision fused into integrate, Stages 2–4 surface / density / photo as plugin contributors. Plan in [vdb-constraints.md](vdb-constraints.md).
- **Vigor** (feature/vigor, 2026-04-20): depth-cycled grid filter + pressure-gated lateral branching. Plan in [vigor.md](vigor.md).
- **Self-collide** (feature/self-collide, 2026-04-20): per-tip 27-cell repulsion with bidirectional `parent_id` ancestor walk; per-node `branch_radius` with geometric taper. Plan in [self-collide.md](self-collide.md).
- **Sweep meshing** (feature/sweep-meshing, 2026-04-20): per-frame tube meshing outside solver — Resample → AttribBlur → set_pscale → Sweep. Plan in [sweep-meshing.md](sweep-meshing.md).
- **Murray's rule** (feature/murray-rule, 2026-04-20): per-frame tips→root `r_parent = (Σ r_child^p)^(1/p)` propagation replacing geometric per-depth taper. Required a stable-id refactor (parent_id rebuilt each frame from `parent_stable_id` via a scatter/gather detail array) because `blast_unactive` shifts ptnums across frames. Plan in [murray-rule.md](murray-rule.md).

## Later: lateral start offset (mesh junctions)

Push each lateral polyline's first vertex along its initial direction by a fraction of `branch_radius` so the lateral's tube starts inside the parent tube. Cleaner Y-junctions; fewer holes for VDB convert later. `i@is_lateral_start` is already authored. Defer until meshing artefacts bite. See `sweep-meshing.md` "Future extensions".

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
