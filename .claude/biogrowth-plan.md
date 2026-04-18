# Physics System Refactor — BioGrowth SCA

## Context

The current Space Colonization implementation moves tips by direct position stepping: `attract` accumulates a normalized direction per tree node, `grow` writes `new_P = P + dir * step_size`, and `topology` spawns a child at parent's P. New children walk toward `target_P` via a `is_arrived`-gated lerp inside `grow`. This model has no memory — each step is independent of the previous step's heading — and every new force contributor (future VDB constraints: obstacle, surface, density, light, spatial tropism) has to directly mutate `new_P` in sequence, making composition order-dependent.

We are replacing the direct-step model with a **velocity/acceleration integrator**. Each **tip** tree node carries `v@velocity`. `attract` atomic-adds into its own accumulator `att_*`. All other force producers (tropism v1; future VDB obstacle, surface, density, light, wander, …) atomic-add into a shared `acc_*` accumulator. An `integrate` kernel sums both and runs the semi-implicit Euler step on tips only. Children are spawned when a tip has traveled `step_size` of arc length (not when it "arrives" at a pre-chosen target). The walking stage and `is_arrived` disappear — motion and growth are one thing.

**Two-era model — this plan covers era one only.**

1. **Growth era (this plan).** The SCA solver grows the tree. Only **tips** integrate under physics; interior nodes are frozen once they lose tip status. Polyline coherence is preserved by construction (parent and child segments cannot drift apart). Growth-era bending — curving around obstacles, phototropism, gravitropism — is a tip-steering phenomenon, and the curved trunk is laid down curved. This matches real biology: wood is much stiffer than the growing meristem, so during growth the tree body really is frozen at the timescale of tip extension.
2. **Mechanical era (out of scope; see Future Extensions).** A downstream deformer runs on finished polylines to produce mature-branch sag, wind animation, and collision response. Kept separate from the growth solver to avoid feedback instabilities (force pulls trunk → trunk moves → attractor cells reassign → different growth) and to allow re-deforming one grown tree under many conditions.

The rest of this plan is about the **growth-era** solver. Global forces (tropism, future VDB fields) act **only on tips**. The tree body inherits its geometry from the path each tip traced.

**Why this matters:**
- **Steering behaviours** (Reynolds 1999) — seek, arrive, pursue, wander, flocking — all compose as force contributions on the tip integrator. Enables inertia-driven organic curves, persistent "staring" at a target, smooth S-bends.
- **Modularity for VDB constraints** — each future constraint node atomic-adds a tip force; ordering is commutative. No more `new_P` hand-off between serialized nodes.
- **Animated attractors / moving targets** — velocity model naturally does `pursue` without extra logic.
- **Coherent polylines by construction** — no mid-sim stretching or crossings, clean input for downstream meshing and the mechanical deformer.

Branch: `feature/physics` (already checked out, branched from `feature/vdb-constraints`).

## Design Decisions (user-confirmed)

- **Only tips integrate.** The integrate kernel early-returns on non-tips. Interior nodes are frozen. This makes the whole plan robust by construction: no drift → no broken polylines. Force contributors are expected to skip non-tips on their side too (cheap early-return in the inner loop) — writing to non-tip accumulators is harmless but wasteful.
- **Child velocity inheritance is configurable.** Expose `child_velocity_inherit` (float parm, 0..1, default 0.5) on the solver. `child.v = parent.v * child_velocity_inherit`. Leaves room later for an envelope/falloff generator driving this per-node by depth, local density, or age.
- **Attract has its own accumulator; all other contributors share a second one.** `attract` writes to `att_ix/iy/iz` and increments `att_count`. Integrate averages attract's sum by `att_count` so a tip chosen by 50 attractors doesn't get 50× the force of a tip chosen by 1. **All other contributors** (tropism v1; future VDB chain) atomic-add `normalized_dir × strength_parm` into a shared `acc_ix/iy/iz` — no count, no averaging, just raw vector sum. Each contributor's strength parm is its own knob; composition is linear addition. This keeps attract's coverage-averaging semantics intact without diluting other contributors.
- **`attract` is winner-take-all, restricted to tips, with a fallback search.** Each attractor picks the **closest tree-node that is a tip** within `perception_radius`, not the overall closest. During the 27-cell search, skip any candidate where `is_tip<1`; track `best_d2` over tips only. If no tip falls inside `perception_radius`, this attractor contributes nothing this frame (waits for a tip to enter range). This preserves the coverage logic of classical SCA (each attractor consumed by exactly one tip-growth event).
- **Tip detection via `i@is_tip`** maintained in `topology`: seed has `is_tip=1`; on spawn, parent → `is_tip=0`, child → `is_tip=1`. O(1), no graph walk.
- **Semi-implicit Euler** with damping and velocity clamp: `v = (v + a*dt) * max(0, 1 - damping*dt); |v| = min(|v|, max_speed); P += v*dt`. See Integrator Survey section for why this over Verlet / RK4 / explicit Euler.
- **Arc-length spawning** replaces `did_grow`: each node accumulates `arc_since_spawn += length(v*dt)`; topology spawns when `>= step_size` and subtracts `step_size` (preserves overshoot, drift-free under variable `dt`).
- **`is_arrived`, `target_P`, `did_grow`, `new_P` all disappear.** Walking and arrived collapse into "integrate under physics."
- **`grid_dirty` flag — decision deferred to measurement.** Under physics, tips move every frame, so the gate is effectively always true. Removing the flag and rebuilding every frame is likely sub-ms (attract's 27-cell search dominates regardless), but Stage 1 keeps the flag in place and only deletes it after a measured timing check confirms no meaningful regression. See Stage 1 for the deferral.
- **Force contract:** contributors emit `normalized_direction × strength_parm` before atomic-add, and skip non-tips. Decouples each field's internal scale from user tuning. Documented in `tree_growth.cl` as a comment block.
- **Fixed-point scale for force sums:** drop from `TG_DIR_SCALE=1e6` to `1e4`. At 1e6, int32 saturates at ~2140 unit-vectors — hotspot nodes near the seed can exceed this. 1e4 gives ~214k headroom with plenty of precision for force directions.

## Integrator Survey

(This section will be spun out into `.claude/physics.md` at Stage 2 for reference.)

We need a numerical integration scheme to advance each tree node's `(P, v)` under accumulated acceleration `a`. Axes we care about: **stability** (no blow-up at our `dt ≈ 0.04s`), **cost per step** (force evaluations = attract passes, which are our pipeline's dominant cost), **energy behaviour** (symplectic integrators stay bounded; non-symplectic drift), **ease of adding damping and velocity clamping**.

### Candidates

**1. Forward (Explicit) Euler**
```
v' = v + a*dt
P' = P + v*dt       // uses OLD velocity
```
- Cost: 1 force eval.
- Stability: poor. Unstable for any oscillatory force (springs, attract pull near targets). Energy grows frame-over-frame. "Explicit Euler gains energy over time" — Gaffer.
- **Rejected.**

**2. Semi-implicit (Symplectic) Euler**  ← **PROPOSED**
```
v' = v + a*dt
P' = P + v'*dt      // uses NEW velocity
```
- Cost: 1 force eval. Same as explicit Euler.
- Stability: dramatically better than explicit Euler despite identical order (O(1) local). **Symplectic** — energy stays bounded on average, no secular drift.
- Damping/clamp: trivially composable around the velocity update.
- Gaffer's recommendation; Box2D, Unity rigidbody, Bullet all use variants of this. Forum evidence: handles stiff springs *better* than Verlet in practice.

**3. Velocity Verlet**
```
P' = P + v*dt + 0.5*a*dt²
compute a' at P'
v' = v + 0.5*(a + a')*dt
```
- Cost: **2 force evals per step** (need `a` at old P *and* `a'` at new P).
- Stability: symplectic, O(2) local accuracy. Better long-horizon energy conservation than semi-implicit Euler.
- Problem: 2 force evals = 2× attract kernel cost = 2× dominant pipeline cost per frame. Non-starter unless we split across frames (breaks physics).
- Forum note: goes unstable with stiff forces unless velocity is clamped (which we already do, so not a blocker — but the perf cost is).
- **Rejected on cost.**

**4. RK4 (Runge-Kutta 4th order)**
```
4 weighted force evaluations per step, combined as 1/6(k1 + 2k2 + 2k3 + k4)
```
- Cost: **4 force evals per step.**
- Stability: high O(4) local accuracy, but **not symplectic** — energy drifts on long oscillators (RK4 "maintains frequency but loses energy" — Gaffer).
- 4× attract cost is prohibitive.
- **Rejected on cost and energy behaviour.**

**5. Leapfrog**
- Algebraically equivalent to semi-implicit Euler in our configuration (we never store half-step velocity separately).
- **No improvement over proposed.**

### Decision

**Semi-implicit Euler.** Reasons, in order of importance:
1. **One force eval per frame** matches our pipeline cost model. Attract (the dominant kernel) runs once; future VDB contributors run once each. Verlet would double all of this.
2. **Symplectic + bounded energy** means we don't need to tune for long-horizon drift. Damping bleeds any residual drift further.
3. **Composes cleanly with damping and max_speed clamp** — both go around the velocity update, nothing tricky.
4. **Battle-tested in game physics** at comparable dt. The regimes we care about (bounded forces, cosmetic growth, ~200 frame sims) are squarely where semi-implicit Euler shines.

### Tuning parameters and their limits

- **`damping * dt < 1`** — otherwise `(1 - damping*dt) < 0` and velocity flips sign. At 24fps (`dt ≈ 0.0417`), safe damping < 24. Document on the solver parm.
- **`max_speed * dt ≥ step_size`** — otherwise topology never spawns children (arc_since_spawn never reaches threshold). Recommend default `max_speed = 2 * step_size / dt`.
- **`max_speed * dt` not too large** — if one frame traverses many node-lengths, polylines zig-zag visually. Keep `max_speed * dt` in O(step_size).
- **No stiff forces** — our attract/tropism strengths are bounded by user parms, no spring-like `1/d² → ∞` behaviour once `kill_radius` clamps the falloff. Semi-implicit Euler is stable in this regime without further precaution.

### Future: if we later need higher accuracy

- If users report visible jitter at low damping or want perfectly smooth inertia, revisit Velocity Verlet and accept the 2× cost. Cheapest mitigation first: increase substeps (run integrate twice per frame with `dt/2`) — only doubles integrate cost, not force-eval cost (same attract result reused). This is a drop-in upgrade that doesn't change the architecture.

### Sources
- [Integration Basics — Gaffer on Games](https://gafferongames.com/post/integration_basics/)
- [Semi-implicit Euler method — Wikipedia](https://en.wikipedia.org/wiki/Semi-implicit_Euler_method)
- [Verlet integration — Wikipedia](https://en.wikipedia.org/wiki/Verlet_integration)
- Forum discussion: [Stiff Springs, Velocity Verlet vs Semi-Implicit Euler — GameDev.net](https://comic.gamedev.net/forums/topic/586988-stiff-springs-velocity-verlet-vs-semi-implicit-euler/)

---

## Attribute Schema Delta

**Tree nodes — add:**
- `v@velocity` (float3, init 0)
- `f@arc_since_spawn` (float, init 0)
- `i@is_tip` (int, seed init 1)
- `i@att_ix, i@att_iy, i@att_iz, i@att_count` — attract-only accumulator (winner-sum + count for averaging)
- `i@acc_ix, i@acc_iy, i@acc_iz` — shared accumulator for all other contributors (raw vector sum, no count)

**Tree nodes — rename:**
- `grow_dir_ix/iy/iz` → `att_ix/iy/iz` (the existing attract accumulator is now attract-only, hence the `att_` prefix)
- `grow_count` → `att_count`

**Tree nodes — remove:**
- `is_arrived`, `target_P`, `did_grow`, `new_P`

**Detail — conditionally remove (pending Stage 1 perf measurement):**
- `grid_dirty[]` and all its writes (`set_grid_dirty`, inner clear wrangle, `grow`'s atomic_xchg, `topology`'s set). Keep through Stage 1. Remove only if the measured cost of every-frame grid rebuild is within budget.

**Topology propagation on spawn:**
- child: `P` = parent.P, `v` = parent.v × `child_velocity_inherit`, `arc_since_spawn=0`, `att_*=0`, `acc_*=0`, `is_tip=1`, `is_tree_node=1`, `active=1`, `birth_time=@Time`
- parent: `is_tip=0`, `arc_since_spawn -= step_size`, `velocity={0,0,0}` (no longer a tip → won't integrate → freeze explicitly to avoid stale v leaking into any debug viz)

## Pipeline

```
grid_bounds → grid_count → prefix_sum → grid_scatter
  → attract → integrate → topology → cull → del_unactive → del_grid_attr
```

No `grid_dirty` clear step. `grow` renamed to `integrate`. Order `integrate → topology → cull` (integrate must finish writing P before topology reads it; cull reads attractor distances to the newly-moved tree nodes).

## Per-Kernel Changes

### `attract` (force contributor — winner-take-all on tips, with fallback)
- Bindings: same as today, plus `is_tip int read` (of the candidate tree nodes, via an `all_is_tip` pointer derived from `@is_tip.data`), plus attract-only writable accumulator `&att_ix/iy/iz int` and `&att_count int`.
- Filter: `is_attractor < 0.5 return; active < 0.5 return;`.
- Loop: 27-cell search as today, but **skip non-tips during candidate evaluation** — `best_d2` tracks the closest *tip* only. Pseudo-code:
  ```
  int   best    = -1;
  float best_d2 = perception_radius * perception_radius;
  for each neighbor cell (27-cell loop):
    for each node_idx in cell:
      if (all_is_tip[node_idx] < 1) continue;      // SCA coverage: tips only
      float3 npos  = vload3(node_idx, all_P);
      float  d2    = dot(apos - npos, apos - npos);
      if (d2 < best_d2) { best_d2 = d2; best = node_idx; }
  if (best < 0) return;                            // no tip in perception_radius → skip frame
  float3 dir = tg_safe_normalize(vload3(best, all_P) - apos);   // pull TOWARD attractor (tip → attractor)
  // NOTE the sign: current code writes `apos - node.P` (away from attractor).
  // We're flipping it here so `dir` is a true seek-direction.
  // Verify against the live attract kernel before edit — preserve whatever sign works today.
  tg_atomic_add_dir(att_ix, att_iy, att_iz, best, dir * attract_strength);
  atomic_inc(&att_count[best]);
  ```
- Parms: single `attract_strength` (float, default 1.0).
- If the overall-closest tree-node is an interior segment (non-tip), the skip-non-tips rule means we keep scanning the same 27 cells for the closest *tip* instead. If no tip is in `perception_radius` of the attractor, this attractor sits idle this frame — it will contribute next frame when a growing tip enters its range.
- `closest_node` write is preserved only if you still want it for debug/viz; can be dropped.

### `integrate` (new — replaces `grow`)
- Bindings: `&P, &velocity, &att_ix/iy/iz, &att_count, &acc_ix/iy/iz, &arc_since_spawn, is_tree_node int read, is_tip int read`, plus `&grid_dirty int[]` detail (see Stage 1 deferral — bind only while the flag is still alive).
- Parms: `damping` (float, default 2.0), `max_speed` (float, default `2 * step_size / nominal_dt`), `tropism` (float3, default {0,-1,0}), `tropism_strength` (float, default 0.0 — off by default, since default behaviour should be SCA-driven shape, not biased), `step_size` (kept as topology rhythm parm).
- Body:
  ```
  if (@is_tree_node < 0.5) return;
  if (@is_tip       < 0.5) return;    // interior nodes never move

  // Attract: averaged over the N attractors that picked this tip
  float3 att_force = (float3)(0, 0, 0);
  if (@att_count > 0) {
      att_force = tg_decode_dir(@att_ix, @att_iy, @att_iz) / (float)@att_count;
  }

  // Shared contributors (future VDB chain): raw vector sum, each already scaled
  float3 shared_force = tg_decode_dir(@acc_ix, @acc_iy, @acc_iz);

  // Built-in tropism — inline because it's cheap and needs no grid access
  float3 tropism_force = tg_safe_normalize(@tropism) * @tropism_strength;

  float3 a = att_force + shared_force + tropism_force;

  // Semi-implicit Euler
  float3 v = (@velocity + a * @TimeInc) * max(0.0f, 1.0f - @damping * @TimeInc);
  float sp = length(v);
  if (sp > @max_speed) v *= @max_speed / sp;

  float3 dP = v * @TimeInc;
  @P.set(@P + dP);
  @velocity.set(v);
  @arc_since_spawn.set(@arc_since_spawn + length(dP));

  // Reset accumulators for next frame
  @att_ix.set(0); @att_iy.set(0); @att_iz.set(0); @att_count.set(0);
  @acc_ix.set(0); @acc_iy.set(0); @acc_iz.set(0);

  // Mark grid dirty (tips moved). Remove this + binding if grid_dirty is deleted post-measurement.
  __global int* gd = (__global int*)@grid_dirty.data;
  atomic_xchg(&gd[0], 1);
  ```
- Invariant: single writer per node; no cross-point reads.
- Composition math: `a = (att_sum / att_count) + Σ_i (contributor_i_dir × contributor_i_strength) + (trop_dir × trop_strength)`. Each contributor owns its strength; attract's coverage-averaging is isolated to the `att_*` slot.

### `topology` (arc-length spawning)
- Filter: `if (i@is_tree_node < 1) return; if (i@is_tip < 1) return; if (f@arc_since_spawn < chf("step_size")) return;`
- Spawn child at `v@P` (parent's current position — tail), polyline parent→child.
- Child attribs: `v=parent.velocity * chf("child_velocity_inherit"), arc_since_spawn=0, att_*=0, att_count=0, acc_*=0, is_tip=1, is_tree_node=1, active=1, birth_time=@Time`.
- Parent: `i@is_tip=0; f@arc_since_spawn -= chf("step_size"); v@velocity={0,0,0};` (parent freezes — interior node, never integrates again).
- No `did_grow` / `new_P` / `grid_dirty` writes.

### `cull` (unchanged logic + dead-tip cull)
- Existing attractor stall/kill logic unchanged.
- Add dead-tip cull for tree nodes: if `is_tree_node==1 AND is_tip==1 AND length(velocity) < v_min_tip AND att_count==0` for `tip_stall_frames`, set `active=0`. Reuse `stall_count` mechanism with `|v|` threshold instead of distance delta, or add `tip_stall_count`.
- Rationale for `att_count==0` (rather than shared `acc`): a tip that has no attractor pulling it is a dead end for SCA coverage purposes; tropism or VDB-field pushes alone shouldn't keep an otherwise-uncolonized tip alive indefinitely.
- New parms: `v_min_tip` (float, default 0.01), `tip_stall_frames` (int, default 20).

### `grid_count`, `grid_scatter`
- Keep the `grid_dirty[0] < 1` early-return through Stage 1 (flag is still alive; integrate sets it dirty every frame because tips always move, so the gate is effectively always-true but stays a cheap safety net). Delete the early-return only if the Stage 1 perf measurement confirms every-frame rebuild is within budget.
- Remove `is_arrived<1` filter (attribute gone). Replace with `is_tree_node<0.5` only. Attract searches over all tree nodes (not just arrived ones) because every tree node exists in "final" state now — no walking.

### `grid_dirty` (clear wrangle) — DEFER
### `set_grid_dirty` (outside solver) — DEFER
Keep both through Stage 1. Delete only after the measured timing check in Stage 1 shows the every-frame grid rebuild is within budget. If the check fails, they stay — `integrate` sets the dirty flag each frame (tips always move), which makes the gate effectively always-true without surrendering the safety net.

### `set_seed` (outside solver)
- Remove: `is_arrived=1`, `target_P=P`, `new_P=0`, `did_grow=0`, `grow_count=0`, `grow_dir_ix/iy/iz=0`.
- Add: `v@velocity={0,0,0}`, `f@arc_since_spawn=0`, `i@is_tip=1`, `i@att_ix=0; i@att_iy=0; i@att_iz=0; i@att_count=0;`, `i@acc_ix=0; i@acc_iy=0; i@acc_iz=0;`.
- Keep: `is_tree_node=1, is_attractor=0, active=1`.

### `set_attractor` (outside solver)
- Unchanged.

### `del_grid_attr`
- Stops stripping `grid_dirty` (no longer exists). Detail attribs stripped: unchanged list (`cell_count, cell_start, cell_offset, sorted_idx, cell_size, total_cells, grid_min, grid_res`).

### `tree_growth.cl` include
- `TG_DIR_SCALE` drop from `1000000.0f` to `10000.0f`. Add block comment documenting the **force contract** (contributors emit `normalized_dir × strength_parm`).

## Numerical Stability & Tuning Guardrails

- **Damping × dt < 1.** Clamp via `max(0, 1 - damping*dt)`. At 24fps (`dt≈0.0417`), safe damping < 24. Document on solver parm.
- **max_speed × dt ≥ step_size.** Otherwise topology never spawns. Recommend default `max_speed = 2 * step_size / expected_dt`.
- **max_speed × dt ≪ many node-lengths.** Otherwise one frame traverses far and polylines zig-zag visually.
- **TG_DIR_SCALE=1e4** — gives ~214k unit-vectors of headroom at int32 max; safe for hotspot nodes.
- **First-frame bootstrap.** Seed has `v=0` and `is_tip=1`. Attract writes `att_*` → integrate produces v. Works as long as attractors exist within `perception_radius` of the seed on frame 1.
- **Force contract enforcement.** Every contributor must pre-normalize and scale by its own strength parm, and skip non-tips. Violations → magnitude blow-up near strong gradients (e.g. a raw `1/d²` obstacle field written into `acc_*` would dominate other contributors in the shared sum).
- **Two-era boundary.** Nothing in the growth-era solver should try to move interior nodes. That work belongs to the downstream mechanical deformer. If you find yourself wanting to, add it to the deformer, not here.

## Staged Sequence

### Stage 0 — Schema migration, no behaviour change
- Update `set_seed` snippet: add `velocity`, `arc_since_spawn`, `is_tip=1` init; rename `grow_dir_*/grow_count` → `att_*/att_count` in the init list; add `acc_*=0` (new, inert in Stage 0).
- Update `topology` snippet: set `is_tip=1` on child, `is_tip=0` on parent (no other behavior change).
- Rename `grow_dir_ix/iy/iz` → `att_ix/iy/iz` and `grow_count` → `att_count` in `attract` and `grow` kernels (find/replace in snippets).
- Drop `TG_DIR_SCALE` to `1e4` in `tree_growth.cl`. Re-render a frame — visual identical (scale is internal to accumulator, decoded before normalize).

**Exit criteria:** sim output identical to `feature/vdb-constraints` reference. Commit as `refactor: physics schema migration (no-op)`.

### Stage 1 — Core physics swap
- Replace `grow` snippet with `integrate` kernel (new body per spec above, with early-return on `is_tip<1`). Rename the node.
- Rewrite `attract` to write attract-only accumulator `att_* += normalized_dir × attract_strength; att_count += 1`, skipping non-tips during the 27-cell search.
- Rewrite `topology`: arc-length spawning, child velocity inheritance, `is_tip` maintenance, parent `velocity={0,0,0}` freeze. Remove all `did_grow` / `new_P` / `target_P` writes.
- Keep `grid_dirty` flag through Stage 1 for perf safety: before deleting it, time frame 175 with the gate on (current behaviour — rebuild only when dirty) vs. off (rebuild every frame). If the regression is sub-ms, delete; otherwise keep the flag and just make sure `integrate` always sets it dirty (since tips always move). This postpones a potentially costly perf assumption until it's been measured.
- Remove `is_arrived` filter in `grid_count` / `grid_scatter` (attribute gone).
- Promote new solver parms: `damping`, `max_speed`, `attract_strength`, `child_velocity_inherit`, `tropism_strength`. Remove/retire the old `tropism_strength` if it had a different meaning.

**Exit criteria:** full sim runs end-to-end with physics. Tune `damping`/`max_speed`/`step_size` until tree looks plausible. Compare frame 175 shape to reference — shape will differ (that's the point) but behaviour should be "tree-like": tips advance toward attractors, spawn laterals, cull works.

**Commit as** `feat: physics integrator replaces direct-step motion`.

### Stage 2 — Polish & cleanup
- Dead-tip cull in `cull` kernel (velocity-based stall). Add `v_min_tip`, `tip_stall_frames` parms.
- Delete dead attribs from `del_grid_attr` if any remain; verify `grid_dirty` and `is_arrived` don't leak via feedback.
- Update `tree_growth.cl` comment block with force-contract documentation (contributors emit `normalized_dir × strength_parm`, skip non-tips, write to shared `acc_*` — attract is the only exception and owns its own `att_*` accumulator).
- **Spin out the Integrator Survey section of this plan into `.claude/physics.md`** so it lives alongside `network.md` and `tree_growth_plan.md` as a reference doc. Link from `.claude/network.md`.
- Update tracking copies under `d:/SPEC/BioGrowth/hou/scripts/ocl/sop/*.cl` to match live snippets.
- Update `.claude/network.md` and `.claude/tree_growth_plan.md` to document the physics pipeline (new attribs, new kernels, force-scope policy, arc-length spawning). Update `project_biogrowth.md` memory.

**Commit as** `refactor: physics cleanup, docs, dead-tip cull`.

## Critical Files

Live code (AppData\Temp\*, current session prefixes — will change on reboot):
- `55_set_seed_snippet.vfl` — add physics attribs
- `41_topology_snippet.vfl` — arc-length spawn, is_tip, child v inheritance
- `46_attract_kernelcode.cl` — force contributor
- `47_grow_kernelcode.cl` → rename to `integrate` — full rewrite
- `40_cull_kernelcode.cl` — add dead-tip cull
- `37_grid_count_kernelcode.cl`, `39_grid_scatter_kernelcode.cl`, `38_prefix_sum_snippet.vfl` — drop is_arrived filter in Stage 1; grid_dirty guards stay until the Stage 1 perf measurement clears removal
- `48_grid_dirty_snippet.vfl` — **keep through Stage 1; delete only if the measured timing check confirms it's safe**
- `61_set_grid_dirty_snippet.vfl` (outside solver) — **same: keep through Stage 1, delete pending perf measurement**

Real files:
- `d:/SPEC/BioGrowth/hou/scripts/ocl/include/tree_growth.cl` — drop `TG_DIR_SCALE` to 1e4, add force-contract doc comment
- `d:/SPEC/BioGrowth/hou/scripts/ocl/sop/*.cl` — tracking copies, sync after live code stabilizes
- `.claude/network.md`, `.claude/tree_growth_plan.md`, `.claude/todo.md` — post-refactor updates

Solver spare parms to add/promote:
- `damping` (float, default 2.0)
- `max_speed` (float, default `2 * step_size / nominal_dt`)
- `attract_strength` (float, default 1.0)
- `tropism_strength` (float, default 0.0 — off by default; turn on for biased growth)
- `child_velocity_inherit` (float, default 0.5)
- `v_min_tip` (float, default 0.01), `tip_stall_frames` (int, default 20)

Kept as-is: `step_size`, `perception_radius`, `kill_radius`, `tropism` (float3 direction), `stall_frames`.

## Verification

End-to-end on the sim timeline:
1. **Stage 0 check** — cook frame 175 before and after; diff P/attributes. Must be byte-identical.
2. **Stage 1 sanity** — seed → advances under attract force; laterals spawn at arc distances ≈ `step_size`; no NaN/inf in `P` or `velocity`; `|v|` stays bounded at `max_speed`.
3. **Polyline coherence** — cook to frame 175, inspect segments: no two linked points should ever be farther apart than `~step_size + ε`, and no segment should cross itself. This is the safety net for "only tips integrate." If any segment stretches, `is_tip` maintenance is broken somewhere and interior nodes are drifting. Hard failure.
4. **Physics parameter sweep** — vary `damping` 0.5 / 2 / 8: low damping should show overshoot/oscillation, high damping should look nearly-quasistatic. Confirms integrator responds.
5. **Child inheritance sweep** — `child_velocity_inherit = 0 / 0.5 / 1.0`: visible branching character shift (crisp angles → smooth continuation).
6. **Attract tip-only fallback** — place an attractor whose overall-closest tree node is an interior segment but which has a tip somewhere else in its perception_radius: pull must go to that tip, not the segment. Confirms the skip-non-tips rule works and the interior segment does NOT drift under attract. Conversely: attractor with no tip in range → no contribution, attractor sits idle until a tip enters.
7. **Attractor-less region** — tip entering a volume with no attractors: should damp to stop within `tip_stall_frames`, then cull.
8. **Tropism biases tips only** — set `tropism_strength=2`, default direction `{0,-1,0}`: all tips bend downward as they grow; existing interior segments stay exactly where they were spawned (visible as a dataset-diff against a `tropism_strength=0` cook — interior point positions should match bit-for-bit).
9. **Perf** — compare ms/frame at frame 175 vs `feature/vdb-constraints` baseline (~300ms). If `grid_dirty` flag is kept, cost should be flat; if removed, confirm the every-frame rebuild is within budget. Attract kernel cost is essentially unchanged (same 27-cell search, same single-winner atomic-add pattern; only change is the skip-non-tips filter inside the loop).

## Future Extensions (out of scope for this plan)

- **Envelope / falloff generator** driving `child_velocity_inherit` per node by age, depth, or local density.
- **Wander force** (persistent random walk for organic S-curves).
- **Flocking** between nearby tips (branches gently avoid each other without self-collision VDB).
- **Arrive / pursue** steering for animated targets (ties into animated-attractors direction).
- **VDB spatial tropism / obstacle / surface / density / light** — resume the original `feature/vdb-constraints` plan on top of this physics model; each becomes a force-contributor OCL node in a chain between `attract` and `integrate`.

### Mechanical Deformation — Downstream Pass (not part of the SCA solver)

Global body deformation (mature-branch sag under gravity, wind animation, collision with moving objects) is a distinct physical regime from growth and belongs in a separate solver *after* polylines are finalised, not inside the growth loop.

**Why separation matters:**
- **Biologically accurate.** Real wood is much stiffer than the growing tip. During growth, the tree body is effectively frozen on the timescale of tip extension. Growth-era bending (curving around obstacles, phototropism) is a tip-steering phenomenon; the curved trunk is laid down curved, not retroactively deformed. The tip-only integrator already captures this faithfully.
- **Mechanical-era behaviour is what actually sells render realism:** willow droop, oak-limb arc under weight, wind displacement, snow load. This is *post-growth static/dynamic equilibrium on a finished structure*, not growth dynamics.
- **Coupling global forces back into the SCA growth loop risks feedback instabilities** (force pulls trunk → trunk moves → attractor cells reassign → different growth → different forces) and couples two concerns that want independent tuning.

**Proposed architecture:**

```
SCA solver (tip-only physics)  →  polylines + per-node attributes
                                            ↓
                                Branch-thickness + age pass
                                            ↓
                                  Mechanical deformer
                                  (Cosserat rod / PBD beam)
                                    - gravity sag (per-segment)
                                    - wind displacement
                                    - contact with moving kin objects
                                    - stiffness scales with age/diameter
                                            ↓
                                      deformed polylines
                                            ↓
                                         meshing
```

**Design sketch** (not implemented here, just to pin intent):
- Input: the SCA output polylines with `birth_time` + derived `branch_diameter` per node.
- Attributes needed for deformer: `parent_idx` per node (add at cheap cost during SCA or derive from polyline primitives post-hoc), `stiffness` per segment (function of diameter, age), `mass` per segment (function of diameter² × length).
- Solver: either (a) Discrete Elastic Rods (Bergou et al.) for highest fidelity including torsion, or (b) PBD with distance + bending constraints for simpler tuning and better GPU mapping. Branching junctions handled as multi-child constraints at each interior node.
- Root is pinned (seed position held fixed); everything downstream hangs from it.
- Runs per-frame for animation (wind) or once-baked for static renders (gravity sag equilibrium).

**Why this also unlocks more workflow value:**
- **Re-deform under many conditions from one grown tree** — morning-calm vs. evening-wind, summer-leafed vs. bare winter — without re-growing.
- **Per-shot animation** decoupled from the multi-minute growth sim.
- **Meshing thickness data is shared** with the deformer's stiffness model — one attribute system, two consumers.

**When to pick this up:** after the SCA physics refactor ships and meshing begins. It replaces any temptation to sneak mechanical realism into the growth solver and sets up clean foundations for wind/dynamic animation on finished trees.
