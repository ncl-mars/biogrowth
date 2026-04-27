# TODO

## Landed

- **VDB constraints** (feature/vdb-constraints, 2026-04-19/20): Stage 1 avoid+collision fused into integrate, Stages 2–4 surface / density / photo as plugin contributors. Plan in [vdb-constraints.md](vdb-constraints.md).
- **Vigor** (feature/vigor, 2026-04-20): depth-cycled grid filter + pressure-gated lateral branching. Plan in [vigor.md](vigor.md).
- **Self-collide** (feature/self-collide, 2026-04-20): per-tip 27-cell repulsion with bidirectional `parent_id` ancestor walk; per-node `branch_radius` with geometric taper. Plan in [self-collide.md](self-collide.md).
- **Sweep meshing** (feature/sweep-meshing, 2026-04-20): per-frame tube meshing outside solver — Resample → AttribBlur → set_pscale → Sweep. Plan in [sweep-meshing.md](sweep-meshing.md).
- **Murray's rule** (feature/murray-rule, 2026-04-20): per-frame tips→root `r_parent = (Σ r_child^p)^(1/p)` propagation replacing geometric per-depth taper. Required a stable-id refactor (parent_id rebuilt each frame from `parent_stable_id` via a scatter/gather detail array) because `blast_unactive` shifts ptnums across frames. Plan in [murray-rule.md](murray-rule.md).
- **Lateral start offset** (feature/lateral-offset, 2026-04-21): `offset_lateral_start` wrangle before polypath pulls each lateral's first vertex toward its parent by `branch_radius × lateral_offset_frac`, hiding Y-junction seams inside the parent tube. Also: polypath + resample added to mesh chain; blur bypassed (Murray's propagation already smooth enough).
- **acc float3 simplification + rename** (feature/acc-float3, 2026-04-22): shared-contributor accumulator switched from three-int fixed-point (`acc_ix/iy/iz` + `bg_atomic_add_dir`) to plain float3 with direct `.set(... + force)`. Every writer (self_collide, surface, density, photo) targets its own point — single-writer, no race, no atomic needed. `att_*` kept on the int-atomic pattern because attractors genuinely write cross-point (many attractors → one tip). `BG_DIR_SCALE` + helpers remain in biogrowth.cl for `att_*`. Same-session rename `v@acc → v@force_acc`; new convention: `_acc` suffix = **accumulator** (persistent per-point attribs written by contributors, consumed/reset per frame — `force_acc`, `murray_acc`, future `dominance_acc`, `damage_acc`). Acceleration is only ever a local var inside integrate, never an attribute. Revival recipe for cross-point contributors: [acc-int-atomic-revival.md](acc-int-atomic-revival.md).
- **Allometric length limit** (feature/allometric-length, 2026-04-22): McMahon `L_max = k × r^exp` on tips via new `allometric_cull` OCL SOP between `integrate` and `topology`. Per-tip `f@arc_total_since_lateral` accumulated in integrate, inherited on tip-extension / reset on lateral spawn. Also landed: `active` guard at top of topology (skip dead nodes so allometric-killed tips don't orphan their would-be children), vigor-accumulate kernel fused into integrate (tip branch / interior branch in one dispatch), and Switch-SOP enable pattern for feature toggles (replaces in-kernel `_enable` parms for allometric / murray / vigor / self_collide / VDB contributors — zero dispatch cost when off, graph-level visibility). Plan in [allometric.md](allometric.md). *(Later refactored: allometric now zeros tip velocity inside `integrate` instead of a standalone cull kernel — gentler, composes with Murray/dominance.)*
- **Phyllotaxis + per-node lateral cap + Leonardo** (feature/phyllotaxis, 2026-04-23/24): golden-angle azimuth rotation (`phyllo_angle × phyllo_index`) around parent tangent; per-node `max_laterals_per_node` cap on `i@lateral_count` to prevent node crowding when `kill_radius` is small; SCA `att_count > 0` guard restored on interior-branch spawn; Leonardo pitch `cos(θ) = (r_lat / r_parent)²` as independent override for `lateral_pitch` (four-mode matrix of phyllo/Leonardo toggles); both decoupled so Leonardo-only uses attractor-projected azimuth. Toggles in-VEX (multiply by enable flag collapses factor to 1) rather than Switch-SOP.
- **Reaction wood** (feature/reaction-wood, 2026-04-24): gravity-biased Murray contribution inside `murray_propagate` — `mult = 1 + reaction_k × max(0, -dot(axis, up))` on the `r^p` push-to-parent. In-kernel `reaction_wood_enable` toggle. One-line tweak. Plan in [reaction-wood.md](reaction-wood.md).
- **Apical dominance** (feature/apical-dominance, 2026-04-24): auxin-like suppression signal; tips emit `dominance_strength` into parent's `i@dominance_acc`, interiors propagate own-`dominance × dominance_decay` into parent's acc (cross-point int atomics — first `att_*` revival, see [acc-int-atomic-revival.md](acc-int-atomic-revival.md)). Finalize mirrors Murray's pattern. Consumed by topology threshold as a third multiplier stacked on `lateral_base_threshold` alongside vigor. Also landed: Murray + dominance moved *before* topology/cull so threshold reads this-frame values (no lag); `vigor_base_threshold` renamed `lateral_base_threshold`; vigor/dominance factors collapse to 1 when their enable flag is off (in-VEX, no Switch-SOP). Plan in [apical-dominance.md](apical-dominance.md).
- **Branch autonomy** (feature/branch-autonomy, 2026-04-24): light-debt growth scaling fused into `integrate`. Per-tree-node `f@light_credit` accumulates from a scalar `irradiance` VDB on the constraints bus (distinct from float3 `photo` used by phototropism), decays over time. Tip velocity scaled by `gf = pow(light_credit / mortality, curve)` — shade-stressed tips dim smoothly (no deletion, no polyline damage). Stacks multiplicatively with allometric. In-kernel `branch_autonomy_enable` toggle, default off. Also landed: in-kernel `avoid_enable` / `collision_enable` parms inside `integrate` for independent control of the wall-handling stages. Plan in [branch-autonomy.md](branch-autonomy.md).
- **Split-streams refactor** (refactor/split-streams, 2026-04-25): tree_nodes and attractors split into separate streams inside the solver between `attract` and the merge at output. Tree-only stream runs all tree-only kernels (soft contributors, integrate, Murray, dominance, topology); attractor stream runs cull + blast. Topology appends children at the end of the tree-only ptnum range, which is preserved through the tree-first re-merge — **tree_node ptnums are now permanently stable across all frames**. The entire stable-id resolve chain (`assign_sids`, `resize_sid_lookup`, `resolve_sid_scatter`, `resolve_parent_id`) deleted. Attributes removed: `i@stable_id`, `i@parent_stable_id`, `i[]@sid_to_ptnum`, `i@next_stable_id` (detail). Cull moved to attractor-only stream with cross-input `tree_P` bind to read tree positions from Input 1. Blast group guarded `active==0 && is_attractor==1` to enforce the no-tree-node-deletion invariant. **Massive perf win**: 800k tree_nodes at frame 240 in ~1s. Invariant comment in topology: tree_node ptnums must never be deleted or reordered.

## Later: avoid as separate soft contributor

Extract `avoid` from `integrate`'s stage 2 into its own OCL SOP among the other VDB soft contributors (`surface` / `density` / `photo` / `self_collide`), reading from a **dedicated `avoid_sdf` VDB on the constraints bus** (decoupled from `collision_sdf` which stays on the collision bus for snap-out only). Avoid is steering, collision is precision — different resolutions, different intents, different authoring contracts. The 2026-04-19 fusion was justified by costs that no longer apply (`acc_*` int atomics replaced by `force_acc`; split-streams removed `is_tree_node` filter cost). Net: one extra kernel dispatch + a separate VDB to author, in exchange for a uniform contributor contract, Switch-SOP toggle, smaller integrate, and conceptual clarity. **Collision stays fused** — it's a position correction, not a force; tightly coupled to the Euler step. Plan in [avoid.md](avoid.md).

## Later: arc_total_since_seed attribute

Cumulative path length from root to each node — complements `arc_total_since_lateral` (which resets per segment) and `arc_since_spawn` (which resets per step). Init 0 on seed, accumulate per-frame in integrate, inherit on both tip extension and lateral spawn (no reset). Useful for age-like proxies, apical-dominance decay, depth/length-based thickness curves, or length-scaled variants of the per-node lateral cap.

## Later: second pass on biological realism

Four remaining candidate rules in the Murray spirit — phyllotaxis (golden-angle laterals), Leonardo's branching-angle rule, reaction/compression wood, branch autonomy (self-pruning by light debt). Plus damage accumulator as an orthogonal event bus. Ranked and sketched in [biological-rules.md](biological-rules.md). Next recommended: phyllotaxis (cheapest visible gain — angle-pick in topology's lateral spawn) or dominance suppression (needs the int-atomic cross-point revival — see [acc-int-atomic-revival.md](acc-int-atomic-revival.md)).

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
