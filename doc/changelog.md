# Changelog

One line per landing, newest last. Detail lives in the commit messages; per-rule reference in [network.md](network.md); original per-feature plans in [archive/](archive/).

- **Physics integrator** (feature/physics, 2026-04-18): direct-step motion replaced by semi-implicit Euler on tips only; arc-length spawning; interior nodes frozen. [archive/biogrowth-plan.md](archive/biogrowth-plan.md), [archive/physics.md](archive/physics.md).
- **VDB constraints** (feature/vdb-constraints, 2026-04-19/20): avoid + collision fused into integrate; surface / density / photo as plug-in contributors on the constraints bus. [archive/vdb-constraints.md](archive/vdb-constraints.md).
- **Vigor** (feature/vigor, 2026-04-20): depth-cycled grid filter + pressure-gated lateral branching. [archive/vigor.md](archive/vigor.md).
- **Self-collide** (feature/self-collide, 2026-04-20): per-tip 27-cell repulsion with bidirectional `parent_id` ancestor walk. [archive/self-collide.md](archive/self-collide.md).
- **Sweep meshing** (feature/sweep-meshing, 2026-04-20): per-frame tube meshing outside the solver. [archive/sweep-meshing.md](archive/sweep-meshing.md).
- **Murray's rule** (feature/murray-rule, 2026-04-20): tips → root `r_parent = (Σ r_child^p)^(1/p)` propagation. [archive/murray-rule.md](archive/murray-rule.md).
- **Lateral start offset** (feature/lateral-offset, 2026-04-21): `offset_lateral_start` wrangle hides Y-junction seams; polypath + resample added to the mesh chain.
- **`force_acc`** (feature/acc-float3, 2026-04-22): plain float3 accumulator replaces the int-atomic `acc_*` pattern (single writer per point). `_acc` suffix convention. Cross-point revival recipe: [archive/acc-int-atomic-revival.md](archive/acc-int-atomic-revival.md).
- **Allometric length limit** (feature/allometric-length, 2026-04-22): McMahon `L_max = k × r^exp`. [archive/allometric.md](archive/allometric.md).
- **Phyllotaxis + per-node cap + Leonardo** (feature/phyllotaxis, 2026-04-23/24): golden-angle azimuth + force-balance pitch + `max_laterals_per_node`.
- **Reaction wood** (feature/reaction-wood, 2026-04-24): gravity-biased Murray contribution. [archive/reaction-wood.md](archive/reaction-wood.md).
- **Apical dominance** (feature/apical-dominance, 2026-04-24): auxin-like child → parent suppression signal. [archive/apical-dominance.md](archive/apical-dominance.md).
- **Branch autonomy** (feature/branch-autonomy, 2026-04-24): light-debt growth scaling from a scalar `irradiance` VDB. [archive/branch-autonomy.md](archive/branch-autonomy.md).
- **Split-streams** (refactor/split-streams, 2026-04-25): tree nodes and attractors on separate streams inside the solver; stable-id chain deleted; `parent_id` permanently valid. ~1 s/frame at 800k tree nodes.
- **Damage event bus** (feature/damage, 2026-04-26/27): `f@damage` bus; `damage_field` + `damage_propagate` sources; consumers in dominance, Murray, growth, light credit. [archive/damage.md](archive/damage.md).
- **Avoid extraction** (refactor/avoid-extraction, 2026-04-29): `avoid` is its own soft contributor on a dedicated `avoid_sdf`; collision stays fused. [archive/avoid.md](archive/avoid.md).
- **Velocity modifiers** (refactor/velocity-modifiers, 2026-04-29): integrate split into force → v + modifier chain (allometric, branch_autonomy, damage_growth) + apply (v → P + collision + writeback).
- **Senescence** (feature/senescence, 2026-04-29): per-lineage maturity modifier; `f@arc_total_since_seed`.
- **Scale robustness** (feature/sim-scale, 2026-11-27): Murray accumulates on float CAS atomics (`bg_atomic_add_float`, `f@murray_acc`) instead of int fixed-point, which rounded sub-mm radii to 0 and forced scenes to run radii in a hidden 320× unit fixed at render. `branch_radius` is now the real tube radius in world units (`scale_radius` = sweep radius = 1); compensated parms rescaled (`allometric_k`, `self_collide_range`, `lateral_offset_frac`). Same look, verified.
- **Houdini package** (feature/package, 2026-11-27): `hou/package/` goes on `HOUDINI_PATH` via `biogrowth.json`; kernels include `<biogrowth/biogrowth.cl>` instead of `$HIP/...`, so any project can use the solver. `limit()` folded into `biogrowth.cl` as `bg_limit()` — no dependency on the generic `utils.cl`.
- **Radius-aware collision** (2026-11-27, ported from a production scene): `apply` keeps the tube surface (`surface_band + branch_radius`) off the collider and accumulates arc from the post-snap displacement; new `interior_collision_snap` pushes Murray-thickened interior nodes back out (Switch `collision_snap_enable`).
