# Sweep Meshing — Plan

Turns the solver's polyline output into tubes by sweeping a circular cross-section scaled by each node's `branch_radius` (authored by the self-collide feature). Lives **outside the solver** — the growth sim is unchanged.

Branch: `feature/sweep-meshing` (cut from `develop` 2026-04-20 after `feature/self-collide` merged).

## Context

Until now the viewport showed raw polylines — useful for debugging growth, useless for rendering. `branch_radius` has been authored per-node since Phase 3a and was already shared downstream by design ("authored once, consumed twice"). This phase is the second consumer.

Mesh is rebuilt **every frame** (not gated to final frame). Reasons: live preview during sim iteration, meshing cost is small relative to the solver at current scale, and a per-frame mesh lets the user see bifurcation tapering and self-collide behaviour cosmetically without waiting.

## Design decisions (user-confirmed)

- **Round cross-section, 6 sides.** Cheap; later displacement will hide the low poly count. Column count exposed as a parm for hero/background trade-offs.
- **Attribute Blur on `branch_radius`.** Raw attribute has hard steps at bifurcations (lateral child drops by `taper_decay` instantly). Blur along polylines smooths the visible join without destroying the overall taper profile. Few iterations (2–3) is enough.
- **Offset lateral's first vertex along its initial direction.** Without this, the lateral polyline starts exactly at the parent's position, producing an intersecting-tubes fork when swept. Offsetting by a fraction of the lateral's radius pulls the start point into the parent's tube, giving a cleaner Y that converts to VDB with fewer holes.
- **Marker via `i@is_lateral_start` on the child.** Set in topology's interior-branching spawn block; zero for mainline children and seed. One line, no downstream graph walk.
- **Per-frame mesh rebuild.** No Switch-If gate. Keep the chain fast by (a) bypassable Resample, (b) bounded Attribute Blur iterations, (c) low poly column count by default.

## Schema delta

**Tree nodes — add:**
- `i@is_lateral_start` (int, seed=0). Written on spawn:
  - Mainline arc-spawn: `child.is_lateral_start = 0`.
  - Lateral spawn: `child.is_lateral_start = 1`.

Defensively zero-init in `set_attractor` to keep compile-block merges happy.

## Mesh chain (outside solver, downstream of `tree_nodes`)

```
tree_nodes
  → Resample (maxlen, optional)                        // smooth polylines before blur
  → Attribute Blur (@branch_radius, 2–3 iters)         // soften bifurcation steps
  → Wrangle: offset_lateral_start                      // shift first vertex of each lateral
  → Sweep (round, cols=6, scale by @branch_radius)     // the actual tubes
  → mesh_out
```

### offset_lateral_start (Attribute Wrangle, point)

Only points with `is_lateral_start==1` have a non-zero shift. The lateral polyline is a 2-point prim at spawn time, but Resample may have inserted intermediate samples — the lateral's direction is still well-defined by `vertex[1].P - vertex[0].P` at the polyline this point belongs to.

Pseudocode:
```vex
if (i@is_lateral_start < 1) return;

int prim = pointprims(0, @ptnum)[0];      // assume 1 prim per lateral-start point
int vcount = primvertexcount(0, prim);
if (vcount < 2) return;

int vtx0 = vertexindex(0, prim, 0);
int vtx1 = vertexindex(0, prim, 1);
vector P0 = point(0, "P", vertexpoint(0, vtx0));
vector P1 = point(0, "P", vertexpoint(0, vtx1));
vector dir = normalize(P1 - P0);

float r = f@branch_radius;
v@P += dir * r * chf("lateral_offset_fraction");
```

Parm: `lateral_offset_fraction` (float, default 0.5 — half a branch_radius into the parent tube).

Caveat: if a lateral-start point belongs to multiple polyprims (unusual but possible if the topology ever merges them), only the first one is used. Should never happen with current topology, but noted for safety.

### Sweep SOP

- Surface Shape: Round
- Columns: `sweep_columns` parm (default 6)
- Scale: `Use Point Attribute` = `branch_radius`
- Open polylines → closed tubes (open-ended). Endcaps optional — default off (tips are thin, caps would poke out).

## Parms (promote on a null/OUT node or dedicated controller)

| Parm | Default | Notes |
|---|---|---|
| `resample_enable` | 0 | off by default — solver polylines are already fine-grained |
| `resample_maxlen` | 0.5 × step_size | if resample on |
| `blur_iters` | 3 | Attribute Blur iterations on `branch_radius` |
| `lateral_offset_fraction` | 0.5 | shift as fraction of `branch_radius` |
| `sweep_columns` | 6 | Sweep cross-section resolution |

## Staging

### Stage 0 — schema
- Add `i@is_lateral_start` to `set_seed` (= 0) and `set_attractor` (= 0).
- Update topology:
  - Tip extension block: `setpointattrib(0, "is_lateral_start", child, 0);`
  - Interior branching block: `setpointattrib(0, "is_lateral_start", child, 1);`
- **Commit as** `refactor(sweep): schema — is_lateral_start (no-op)`.

### Stage 1 — mesh chain
- Build the chain outside the solver downstream of `tree_nodes`.
- Add parms above on a dedicated controller null.
- Verify: mesh appears, tapers with depth, lateral forks look non-degenerate.
- **Commit as** `feat(sweep): per-frame tube meshing from branch_radius`.

### Stage 2 — polish + docs
- Sync tracking copies if any OCL involved (none expected).
- Update `doc/network.md` with the downstream mesh chain (outside-solver section).
- Update `project_biogrowth.md` memory: Phase 3b landed.
- Remove "Phase 3b" from `doc/todo.md`.
- **Commit as** `docs(sweep): network + memory sync`.

## Tuning / caveats

- **Blur iterations × polyline length** — too many iterations across a very long trunk will wash out the taper entirely. 2–3 iters is a starting point; if trunks look uniformly thick, drop to 1.
- **Lateral offset stability** — `lateral_offset_fraction` larger than 1.0 can push the lateral start past the parent's tube boundary, which defeats the purpose. Keep in [0, 1].
- **Self-intersection** — dense bifurcations with similar radii can still self-intersect around the Y. Phase 3c idea (future): small Boolean-union or VDB-reconstruct pass to weld. Not done here.
- **Performance at 600k+ points** — Sweep SOP is generally fast but scales with columns × polyprims × average polyprim length. Watch frame time; drop columns first if it regresses.

## Future extensions (out of scope)

- **Junction welding** via VDB-from-polys → Convert VDB at high voxel res. Would close all internal holes. Defer until meshing artefacts show up in renders.
- **Cross-section profile curves** for hero shots (bark ridges, elliptical cross-sections).
- **Murray's rule radius propagation** (already tracked in `doc/todo.md` from Phase 3a). Would make the trunk/lateral radius relationship biologically faithful before the sweep consumes it.
