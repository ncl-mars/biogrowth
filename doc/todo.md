# TODO

## Landed

- **VDB constraints** (feature/vdb-constraints, 2026-04-19/20): Stage 1 avoid+collision fused into integrate, Stages 2–4 surface / density / photo as plugin contributors. Plan in [vdb-constraints.md](vdb-constraints.md).
- **Vigor** (feature/vigor, 2026-04-20): depth-cycled grid filter + pressure-gated lateral branching. Plan in [vigor.md](vigor.md).
- **Self-collide** (feature/self-collide, 2026-04-20): per-tip 27-cell repulsion with bidirectional `parent_id` ancestor walk; per-node `branch_radius` with geometric taper. Plan in [self-collide.md](self-collide.md).
- **Sweep meshing** (feature/sweep-meshing, 2026-04-20): per-frame tube meshing outside solver — Resample → AttribBlur → set_pscale → Sweep. Plan in [sweep-meshing.md](sweep-meshing.md).
- **Murray's rule** (feature/murray-rule, 2026-04-20): per-frame tips→root `r_parent = (Σ r_child^p)^(1/p)` propagation replacing geometric per-depth taper. Required a stable-id refactor (parent_id rebuilt each frame from `parent_stable_id` via a scatter/gather detail array) because `blast_unactive` shifts ptnums across frames. Plan in [murray-rule.md](murray-rule.md).
- **Lateral start offset** (feature/lateral-offset, 2026-04-21): `offset_lateral_start` wrangle before polypath pulls each lateral's first vertex toward its parent by `branch_radius × lateral_offset_frac`, hiding Y-junction seams inside the parent tube. Also: polypath + resample added to mesh chain; blur bypassed (Murray's propagation already smooth enough). **Still uncommitted** — `.hiplc` modified on this branch. Docs not yet synced (`sweep-meshing.md`, memory still list this under Future/Pending).

## Next: simplify `acc_*` → `v@acc`

The shared-contributor accumulator is currently three int attributes (`acc_ix/iy/iz`) encoded via `BG_DIR_SCALE` fixed-point for atomic-adds. This was applied symmetrically with `att_*` but is unnecessary: every current writer (`self_collide`, `surface`, `density`, `photo`) writes to its **own** point's `acc_*` — single writer per destination, no race. Convert to plain `v@acc` with `@acc.set(@acc + force)`. Simpler code, easier debugging, one attribute instead of three.

Keep `att_*` as-is — attractors write into tree-nodes' `att_*`, which is a genuine multi-writer race.

**Scope:**
- Schema: rename `i@acc_ix/iy/iz` → `v@acc` in `set_seed`, `set_attractor`, topology spawn paths, `del_grid_attr`.
- Writers: `self_collide`, `surface`, `density`, `photo` — replace `bg_atomic_add_dir(acc_ix, acc_iy, acc_iz, ...)` with `@acc.set(@acc + force)`.
- Reader: `integrate` — replace `bg_decode_dir(@acc_ix, @acc_iy, @acc_iz)` with `@acc`. Reset to `{0,0,0}` on writeback instead of three int zeros.
- Docs: update network.md schema, force contract section.

If pairwise self_collide (Newton's 3rd law) or any cross-point force contributor ever ships, it can reintroduce the atomic-int pattern locally on that kernel's contribution — no need to keep it global.

## Later: second pass on biological realism

Five candidate rules in the Murray spirit — phyllotaxis (golden-angle laterals), allometric length limit (McMahon `L ∝ r^(2/3)`), Leonardo's branching-angle rule, reaction/compression wood, branch autonomy (self-pruning by light debt). Ranked and sketched in [biological-rules.md](biological-rules.md). Recommended order: allometric limit (biggest architectural win — closes Murray-radius → growth-extent feedback) then phyllotaxis (cheapest visible gain).

## Later: branch seams / Y-junction holes

`offset_lateral_start` (landed on `feature/lateral-offset`) hides the seams by tucking the lateral's first vertex inside the parent tube. Watertight meshing at junctions still requires a `sweep → VDB from Polygons → Convert VDB (high voxel res)` post-pass. Defer until direct-sweep cosmetics bite (glancing angles, alpha compositing, displacement).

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
