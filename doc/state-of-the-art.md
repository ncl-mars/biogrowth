# State of the Art — Growth Simulation for Art-Directed VFX

Survey as of **2026-11-27**: production tools (Houdini and beyond) and research, compared to BioGrowth, to decide whether and how to keep developing it. Supersedes the Houdini-only survey of early 2026 ([archive/existing_houdini_tools.md](archive/existing_houdini_tools.md)).

## TL;DR

- **Tree generation is a crowded, funded market.** Natsura (Houdini, early access), The Grove (Blender + Houdini), SpeedTree and the free SideFX Labs tools already cover species, foliage, game export and parametric trees. BioGrowth should not compete there: it has no leaves, no species library, no engine export.
- **"Growth as the shot" is much less served.** The Grove records year-by-year timelapses; SpeedTree fakes growth by animating a finished tree; Natsura simulates growth but its pages do not mention per-frame animation export. We found no tool that runs a per-frame, physics-integrated growth simulation on the GPU, steered by VDB fields and colliders, inside Houdini.
- **Space colonization on the GPU is not new in itself** — there is an OpenCL self-organizing-tree paper from 2015 and compute-shader tutorials — so don't claim "first GPU SCA". The defensible claim is the *combination*: GPU scale + tip physics + a broad biology rule set + field / collider art direction + roots, in one Houdini solver.
- **Verdict: worth continuing — as an art-directable growth-FX engine** (vines, roots, organic networks on and around designed objects and terrain), not as a tree generator. The roadmap (portable package, scale robustness, canonical units, render setup, heightfield) fits that position.
- **Self-shading is the main biology gap.** The Grove and Pałubicki-style models compute light from the tree's own foliage, which drives self-pruning; BioGrowth only reads authored light. Planned as an optional rule that multiplies authored light, after the portability work.
- **Shading outputs matter for the audience** — technical artists who shade it themselves: competitors export growth-based UVs, thickness and strain maps. BioGrowth now delivers a documented output contract (age, distances along the tree, growth rate, vitality, dead-wood mask, arc-length UVs — [network.md](network.md#output-contract-public)).

---

## 1. Reference point: BioGrowth today

GPU space colonization in a Houdini SOP Solver (OpenCL). Tips integrate under physics (semi-implicit Euler); interior nodes freeze. Rules: vigor, apical dominance, Murray's rule, reaction wood, allometric limit, senescence, branch autonomy (light debt), phyllotaxis + Leonardo, damage bus, self-collide. Steering through fields bound by name on one objects input (avoid / surface-follow / density / light direction / irradiance / damage; collision SDF with per-region stop / slide / bounce, radius-aware) and an optional native heightfield ground (collision, hug, downhill, flow channels; attractors scattered from a map). Canonical units; a public output contract for shading; a Houdini package. ~1 s/frame at 800k tree nodes. Proven in production scenes; no HDA yet, by choice. Details: [network.md](network.md), [guide.md](guide.md).

*§1 updated 2026-11-30; the survey below is as of 2026-11-27.*

---

## 2. Production tools

### 2.1 Inside Houdini

**Natsura** — the main Houdini contender.
- Plant modeling + growth simulation toolkit by ex-Square Enix developers; used on SideFX's Project Elderwood.
- Simulation: plants "respond to light and shade to steer away from obstacles as they grow"; gravitropism / phototropism; collision objects shape growth; exports branch thickness and strain maps. Effectors, mappings and wrangles steer growth.
- Not stated on its pages: per-frame animation export, roots, GPU, performance numbers.
- Status: early access. 0.6 (spring 2026) added effectors + Nanite assemblies; 0.7.4 released Nov 2026, 0.8 in progress; species resource packs (beech, oak, sweet chestnut) on sale since Nov 2026. 1.0 targeted around Q2 2027. Tiered licences (free Apprentice, Indie, Pro, Studio…), subscription or perpetual.
- Positioning: hero trees to forests for games and VFX — a full vegetation pipeline.

**The Grove** (F12) — botanical simulator with a Houdini plugin.
- Grows trees "through time", year by year: raytraced light-to-shade, competition between neighbours, branches bending under their own weight, shedding of weak branches, pruning tools. Growth can be recorded as a timelapse.
- Environment can "attract, deflect, or stop new branches"; trees can grow inside a shape; branches can be drawn.
- No roots mentioned. Wind is animation, not simulation.
- Houdini plugin since 2.0 (2023, Studio edition); 2.3 (Feb 2026) brought Houdini Indie support, a Draw tool for whole trees, 32-bit simulation (~20% faster, ~40% less memory), smaller timelapse data.
- Positioning: botanically faithful *trees*; time step is a growing season, not a shot frame.

**GGro** (Gio Gargiulo) — free, non-commercial beta (Jan 2026).
- Organic growth toolkit: space-colonization solver, mesh-based reaction-diffusion, coral growth, growth from guides / velocity fields, colliders, self-collision.
- Explicitly not about physical accuracy; little documentation yet. CPU (VEX).

**GrowInfinite** (Mojtaba Oriuee, 2020) — ~37 HDAs for *growth animation* effects: one growth keyframe drives density / rotation / scale, gravity and twist deformers, growth-based UVs and displacement, growth into target shapes. Parametric, not a simulation; Houdini 17.5-era; $500 perpetual at launch.

**SideFX native.**
- Labs Tree Tools (free): parametric trunk / branch / leaf generators, KineFX rig for wind and growth animation.
- Houdini 21 (Aug 2025): tree and bush presets, climate-based vegetation growth for biome scattering.
- Houdini 22 (Jul 2026): no plant-growth system; Copernicus gains cellular automata for organic patterns and a Walk on Surface node that grows curves over meshes; Solaris gets paint-based scattering.

**Ivy / vine HDAs.** Many single-purpose tools: Anna Komitska's Ivy Generator (shortest-path growth, guide curves, hanging vines; UE 5.6), Noah Gunther's Creeping Vines (light- and geometry-seeking), Stian Halvorsen's Ivy Generator, an open HDA implementation of Hädrich et al. 2017 (`suxie/plantsim`). Mostly shortest-path or particle growth over a support mesh; no biology rules beyond phototropism.

**Space-colonization references** (from the early-2026 survey): TreeGen (Runions SCA as HDA, VEX), Entagma's VEX SCA tutorial, Bailey3D's SCA root generator. All CPU.

### 2.2 Outside Houdini

- **SpeedTree 10** (Unity): procedural generator; "in-place growth" animation exported as Alembic since v7 (2013). 2025–2026 releases only fix growth export bugs. Growth is an animation of a finished tree, not a simulation.
- **The Grove for Blender** — same core as the Houdini plugin.
- **Blender ivy tools**: Baga Ivy Generator V3 (simulation mode to animate ivy growth), Casey_Sheep's Ivy Generator (Geometry Nodes, animated assets), MGH Ivy Kit (point-based growth over a timeline), open-source Ivy Generator Controller.
- **PlantFactory / Vue** (Bentley / e-on): discontinued — last releases 2023, now free perpetual; Bentley is weighing an open-source release (Dec 2025).
- **Real-time GPU vegetation**: AMD's HPG 2025 work-graphs paper generates and renders forests every frame from kilobytes of code — parametric (Weber–Penn), for rendering, not growth simulation.

---

## 3. Research

### 3.1 Foundations BioGrowth already builds on
- **Space colonization** — Runions, Lane, Prusinkiewicz, *Modeling Trees with a Space Colonization Algorithm* (2007).
- **Self-organizing trees** — Pałubicki et al., *Self-organizing tree models for image synthesis* (SIGGRAPH 2009): bud fate driven by light (shadow propagation) and resource allocation. BioGrowth's vigor + dominance approximate the allocation side; the light side is missing (see §5).
- **Radius and branching laws** — Murray (1926), McMahon's allometry (1973), Leonardo's rule; all present in BioGrowth.

### 3.2 Environment-sensitive and editable plants
- **Plastic Trees** — Pirk et al., SIGGRAPH 2012: trees adapt to changing light and obstacles interactively.
- **Climbing plants** — Hädrich, Benes, Deussen, Pirk, *Interactive Modeling and Authoring of Climbing Plants* (Eurographics 2017): plants as connected anisotropic particles with light sensitivity, wind and obstacle response, coupled to Lagrangian fluids; real time, up to 20 plants / 25k branches. The closest academic match to "vines on designed objects".
- **Inverse modeling** — Stava et al. 2014; **ecosystems** — Makowski et al., *Synthetic Silviculture* (SIGGRAPH 2019).
- **Light models** — Nauber & Mäder, *Light Distribution Models for Tree Growth Simulation* (CGF 2025): compact functional-structural plant model, botanically consistent.

### 3.3 Roots
- **Rhizomorph** — Li, Klein, Michels, Benes, Pirk, Pałubicki (SIGGRAPH 2023): shoots and roots co-developing through long-distance signalling; physically plausible soil with water / nutrient gradients; heart, lateral, sinker and taproot systems. No production tool we found simulates roots.

### 3.4 GPU
- **Kohek & Strnad**, *Interactive synthesis of self-organizing tree models on the GPU* (Computing, 2015): full OpenCL implementation of Pałubicki's model, growth cycle split into kernels, all data resident on the GPU, interactive rates; extended to forest succession in 2018. Direct prior art for BioGrowth's architecture.
- Compute-shader SCA implementations exist as tutorials (Unity Graphics Programming book) and hobby projects (GPU spatial hash + radix sort).

### 3.5 Learning-based
- **DeepTree** (2023), **Autoregressive Generation of Static and Growing Trees** (SIGGRAPH Asia 2025: 4D growing trees, image / point-cloud conditioned, trained on a botanical growth model), **Foliager** (SIGGRAPH 2025 poster: LLM front-end to a 3-PG growth model), **Interactive Invigoration** (SIGGRAPH 2024: volumetric strand-based tree modeling).
- Trend: learned models trained on procedural / botanical simulators — they need simulators as data sources rather than replacing them. Strand-based geometry is relevant to junction meshing.

---

## 4. Comparison

✓ yes · ~ partial · ✗ no · ? not stated

| | Growth = the shot (per-frame sim) | Env. response | Field / collider steering | Surfaces / climbing | Roots | GPU | Houdini-native | Status |
|---|---|---|---|---|---|---|---|---|
| **BioGrowth** | ✓ physics-integrated | ~ light via authored VDB, gravity tropism, collision, damage | ✓ VDB buses + SDF, per-region response | ~ surface-follow contributor | ✓ same solver | ✓ OpenCL | ✓ | in-house, unpackaged |
| **Natsura** | ~ simulation; animation export ? | ✓ light / shade, gravi- / phototropism | ✓ effectors, mappings, colliders | ? | ? | ? | ✓ | early access, 1.0 ~Q2 2027 |
| **The Grove** | ~ year-scale timelapse | ✓ raytraced light, competition, weight bending, shedding | ~ attract / deflect / stop, grow-in-shape | ✗ | ✗ | ? | ~ plugin | commercial |
| **GGro** | ✓ solvers | ~ colliders, self-collision | ~ guides, velocity fields | ✓ mesh-based | ? | ✗ | ✓ | free beta, non-commercial |
| **GrowInfinite** | ~ keyframed, parametric | ~ gravity / noise deformers | ~ target shapes | ? | ? | ✗ | ✓ | 2020 |
| **Labs / H21 trees** | ~ KineFX growth rig | ✗ | ✗ | ✗ | ✗ | ✗ | ✓ | free |
| **Ivy / vine HDAs** | ~ | ~ light-seeking (some) | ~ support mesh, guide curves | ✓ focus | ✗ | ✗ | ✓ | free – paid |
| **SpeedTree 10** | ~ in-place growth of a finished tree | ✗ | ~ forces | ~ | ? | ✗ | ✗ export | commercial |
| **Research (Pałubicki / Hädrich / Rhizomorph / Kohek)** | ✓ | ✓ self-shading, competition, soil | ~ | ✓ Hädrich | ✓ Rhizomorph | ✓ Kohek–Strnad | ✗ | papers |

---

## 5. Where BioGrowth stands

**Duplicates (don't compete):**
- Tree modeling, species libraries, foliage and leaf systems, game / Nanite export, LODs — Natsura, The Grove and SpeedTree do this with full-time teams.
- Plain SCA — commodity (TreeGen, GGro, Entagma, tutorials).

**Distinctive (as far as this survey found):**
- **Per-frame growth as the final render**, at shot time scales, with physics-integrated tips (inertia, organic S-curves) rather than a timelapse of seasons or an animated finished tree.
- **Art direction through fields** — every behaviour can be painted or simulated as a VDB (pyro heat as damage, light fields, density, surface iso-levels) plus a hard collider with per-region stop / slide / bounce, now radius-aware.
- **GPU scale** for dense structures (roots, mycelium-like networks, overgrowth on large surfaces): 800k nodes at ~1 s/frame.
- **Breadth of biology in one solver**: Murray, reaction wood, Leonardo, phyllotaxis, dominance-driven reiteration after damage, light debt, senescence — none of the production tools document this combination.
- **Roots** in the same framework — only research (Rhizomorph) and a CPU SCA root generator cover them.

**Gaps vs the state of the art:**
- **Self-shading.** Crowns don't self-organize by their own shade as in Pałubicki 2009 / The Grove, so there is no emergent self-pruning. Fits the existing kernels as an optional rule feeding branch autonomy: splat occupancy → propagate along the light direction (Kohek & Strnad did it in OpenCL) → multiply authored irradiance.
- **Shading outputs.** GrowInfinite exports growth-based UVs and displacement, Natsura branch thickness and strain maps. BioGrowth carries age, order, radius, distances, damage, vitality, but they aren't normalized, time-stable or documented as a render contract.
- **Climbing.** Surface-follow pulls tips to an iso-level; there is no adhesion / attachment model (Hädrich 2017) or tendril contact response (collision hook in [todo.md](todo.md)).
- **Packaging and presets** — Natsura and The Grove ship species presets; BioGrowth has ~90 parameters and no presets yet (canonical units make presets portable; HDAs later).
- **Meshing** — sweep with seam workaround; strand-based and VDB approaches exist (watertight junctions in [todo.md](todo.md)).
- **Soil for roots** — Rhizomorph-style resource gradients; maps naturally onto the `density` field and the heightfield driver.

---

## 6. Recommendations

1. **Keep developing, positioned as a growth-FX engine** for animation: vines, roots and organic networks growing on and around designed objects and terrain. Avoid feature-chasing the tree generators.
2. **Portability first** — package, scale robustness, canonical units, use across projects: it is what turns proven production use into reuse. HDAs come once the interface is stable. The heightfield driver directly serves the roots / terrain niche.
3. **Ship a shading output contract** (done): time-stable attributes in raw units (age, order, radius, distance from root / to tip, branch id, vitality, dead, arc-length UVs) — the audience shades it themselves.
4. **Add to the roadmap, after the render setup:**
   - **Self-shading** — optional, multiplies authored light; drives emergent self-pruning through branch autonomy (Pałubicki 2009; Kohek & Strnad 2015).
   - **Climbing adhesion** — attach / detach behaviour on surfaces, combined with the planned contact hook (Hädrich 2017).
   - **Soil resources for roots** — resource-gradient VDBs via the heightfield driver (Rhizomorph 2023).
5. **When communicating**: show production shots, lead with "growth as the shot" and field-driven art direction, and don't claim "first GPU space colonization".
6. **Watch**: Natsura's 1.0 (simulation scope, animation export, Houdini 22 support) and whether SideFX bundles growth simulation natively.

---

## Sources

Production tools
- Natsura — [simulation](https://www.natsura.com/features/simulation), [pricing / FAQ](https://www.natsura.com/pricing), [0.6 early access (CG Channel)](https://www.cgchannel.com/2026/04/houdini-plant-generation-toolkit-natsura-is-now-in-early-access/), [0.6 effectors + Nanite (Digital Production)](https://digitalproduction.com/2026/04/21/natsura-0-6-adds-effectors-and-nanite-export-for-houdini-foliage/)
- The Grove — [homepage](https://www.thegrove3d.com/), [2.3 (CG Channel)](https://www.cgchannel.com/?p=174250), [2.3 (Digital Production)](https://digitalproduction.com/2026/03/02/the-grove-2-3/), [2.1 secondary growth (80.lv)](https://80.lv/articles/the-grove-2-1-is-out-featuring-realistic-secondary-growth-simulation), [2.0 Houdini plugin (CG Channel)](https://www.cgchannel.com/2023/07/f12-releases-the-grove-2-0)
- GGro — [Gumroad](https://giogargiulo.gumroad.com/l/ggro), [Digital Production](https://digitalproduction.com/2026/02/03/ggro-grows-strange-things-in-houdini-for-free/)
- GrowInfinite — [CG Channel](https://www.cgchannel.com/2020/08/check-out-neat-new-procedural-tree-toolset-growinfinite/), [80.lv](https://80.lv/articles/growinfinite-toolkit-for-houdini)
- SideFX — [Foliage tools](https://www.sidefx.com/products/houdini/world-building/foliage/), [Houdini 21 key features (CG Channel)](https://www.cgchannel.com/2025/08/sidefx-just-released-houdini-21-check-out-its-5-key-features/), [H22 world building](https://www.sidefx.com/products/whats-new-in-h22/world-building/), [Here comes Houdini 22 (Digital Production)](https://digitalproduction.com/2026/06/23/here-comes-houdini-22/)
- Ivy / vine HDAs — [Komitska Ivy Generator](https://annakomitska.co.uk/ivy-generator-hda), [Gunther Creeping Vines](https://noahgunther.com/houdini/vines/index.html), [plantsim (Hädrich 2017 HDA)](https://github.com/suxie/plantsim)
- SpeedTree — [growth docs](https://docs.unity.com/en-us/speedtree-modeler/10/growth), [release notes](https://docs.unity.com/en-us/speedtree-modeler/10/release-notes)
- PlantFactory / Vue — [may go open source (CG Channel)](https://www.cgchannel.com/2025/12/vue-and-plantfactory-may-be-going-open-source/)
- Blender ivy — [Baga Ivy V3](https://antbaga.github.io/BagaIvy_Documentation), [Ivy Generator (Superhive)](https://superhivemarket.com/products/244533/)
- AMD — [Real-Time GPU Tree Generation (HPG 2025)](https://gpuopen.com/download/Real-Time_GPU_Tree_Generation.pdf)

Research
- [Rhizomorph (SIGGRAPH 2023)](https://www.cs.purdue.edu/cgvlab/www/publications/Li23ToG)
- [Interactive Modeling and Authoring of Climbing Plants (EG 2017)](https://graphics.uni-konstanz.de/publikationen/Haedrich2017InteractiveModelingAuthoring/index.html)
- [Interactive synthesis of self-organizing tree models on the GPU (Computing 2015)](https://link.springer.com/article/10.1007/s00607-014-0424-7)
- [Plastic Trees (SIGGRAPH 2012)](https://cs.purdue.edu/homes/bbenes/papers/Pirk12ToG.pdf)
- [Autoregressive Generation of Static and Growing Trees](https://arxiv.org/pdf/2502.04762)
- [Light Distribution Models for Tree Growth Simulation (CGF 2025)](https://onlinelibrary.wiley.com/doi/abs/10.1111/cgf.15268)
- [Foliager (SIGGRAPH 2025 poster)](https://dl.acm.org/doi/10.1145/3721250.3743024)
- [DeepTree](https://arxiv.org/pdf/2305.05153)
- [GPU-Based Space Colonization (Unity Graphics Programming)](https://freder.github.io/UnityGraphicsProgrammingBook1/html-translated/vol4/Chapter%201%20_%20GPU-Based%20Space%20Colonization%20Algorithm.html)
- Runions et al. 2007, Pałubicki et al. 2009, Stava et al. 2014, Makowski et al. 2019 — standard references, cited from their published titles.
