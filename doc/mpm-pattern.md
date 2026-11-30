# The MPM pattern — how SideFX builds a SOP solver family, and how BioGrowth maps onto it

BioGrowth follows the layout of Houdini's SOP-level solvers (**sources → objects → solver → surface**). This note records how SideFX actually builds the MPM family, read from the HDAs shipped with Houdini 22.0.368 (`$HFS/houdini/otls/OPlibSop.hda`, expanded with `hotl -X <dest> OPlibSop.hda`), and what it means for BioGrowth. Observed 2026-11-30.

## The family

| Node | Inputs | Role |
|---|---|---|
| **MPM Container** | 1 domain geometry | the simulation's **scale and domain**: start frame, particle separation, grid scale, domain size / center / padding, boundaries per side |
| **MPM Source** | 1 geometry to fill, **2 MPM Container** | **placement** (points from a volume or surface, separation from the container unless overridden), **material** (behaviour preset + physical properties), **emission** (Once / Continuous) |
| **MPM Collider** | 1 collider geometry, **2 MPM Container** | colliders by **motion type** (Static / Animated (Rigid) / Animated (Deforming)), response (Bounce / Delete), builds its own SDF (voxel size from the container unless overridden) and velocity, friction / sticky |
| **MPM Solver** | 1 sources, 2 colliders, **3 container** | the simulation; folders Solver, Forces, Collision, Ground Plane, Simulation, OpenCL, Checkpoints, Visualize, **Output (Point Attributes, Detail Attributes)** |
| **MPM Surface** | 1 particles, 2 surface + velocity, 3 rest model, 4 mask | meshing, separate from the solver |
| MPM Post-Fracture, Deform Pieces, Debris Source | — | post-processing on the solver output |

## Patterns worth copying

1. **The scale lives in one node and travels by input, never by path.** The Container holds particle separation and the domain; Sources, Colliders and the Solver each take it as an **input**. Nothing reaches across the network through a parameter path, so renaming or moving nodes never breaks a link.
2. **Sources own placement, user-facing properties and emission — the solver owns its internal state.** MPM Source writes the material (type, density, stiffness…) and emission settings on the points; per-particle simulation state is created by the solver itself (a native DOP, `mpmsolver` / `mpmobject`).
3. **Every material property has the same three parms: value · scale mode · attribute.** Scale mode is *No Scaling* or *Scale by Attribute*: the property is a constant, optionally multiplied per point by a named attribute. Per-point variation without one parm per variation.
4. **Emission is a source setting**: *Once* or *Continuous*.
5. **Colliders are one node type, typed by motion** (static / rigid animated / deforming), and prepare their own fields (SDF, velocity) at a resolution derived from the container.
6. **The SOP wrapper routes and toggles; it doesn't simulate.** The MPM Solver HDA's seven Switch-Ifs are all display or option toggles driven by expressions on panel parms (display colliders, domain, ground plane, mass grid, pin-to-animation, enable ground plane, orient from F) — no frame gates. The solving happens in the native DOP.
7. **What the solver outputs is chosen on the solver** (Output › Point Attributes / Detail Attributes).
8. **Meshing is a separate node** with its own inputs (particles, surface, rest model, mask).

## BioGrowth against it

| MPM | BioGrowth | Status / next |
|---|---|---|
| Solver owns internal state | `init_seeds` (gated) + `init_attractors` at the solver entry | **done** 2026-11-30 — sources only place points |
| Source: placement | `bg_attractors` (Input Points / Scatter From Map); `bg_seeds` | seeds from a map: planned |
| Source: emission Once / Continuous | attractors: frame-1 `switchif` outside the solver | emission menu on the sources (start frames for seeds, streaming attractors) |
| Source: value · scale mode · attribute | — | per-point overrides (e.g. seed radius, attractor weight) on the same three-parm pattern |
| Container: scale + domain, by input | `base_radius` on the solver panel; sources and colliders carry their own world-unit sizes | a small `bg_container` (base radius, domain) fed to sources and objects would let them size themselves (scatter density, voxel sizes) without paths — for the kit / HDA era |
| Collider: one node, typed by motion | the `objects` merge (VDBs by name + heightfield) | `bg_objects` with a role menu and static / animated (roadmap, Later) |
| Solver: native, wrapper only toggles | SOP Solver of OpenCL kernels — the network *is* the solver | the Switch-SOP feature gates are BioGrowth's equivalent of MPM's option toggles |
| Output chosen on the solver | `bg_output` (fixed public contract) | fine as is |
| Surface separate | `bg_surface` | done |

One place BioGrowth can't copy MPM literally: MPM initialises particles in compiled DOP code, BioGrowth in a SOP network — hence a node (`init_seeds`), gated by a Switch-If so it costs nothing after the first frame.
