# TODO

## Houdini Project Snapshot Tool

Build a shelf tool (Houdini Python) that dumps the full node network to disk so Claude can read the project without needing the .hip open.

### What it should output

- **One file per snippet node** — VEX wrangles, OCL kernels, Python SOPs
  - Named by node path: e.g. `obj_geo1_solver_grid_count_kernelcode.cl`
  - Written to `$HIP/scripts/dump/` (or `.claude/dump/`)
- **`_network.md`** — full graph in readable form:
  - Node name, type, connections (inputs/outputs), key parameters (parms that aren't snippets)
  - Ordered top-to-bottom to reflect the network flow

### How it works (Python API)

- `hou.node().parm("snippet").eval()` — reads any code snippet
- `hou.node().outputs()` / `.inputs()` — connection graph
- `hou.node().parmTemplateGroup()` — enumerate all parms
- Walk from a root node (e.g. `/obj/geo1`) recursively

### Usage

- Run the shelf tool before any session with Claude
- Commit or leave the dump folder — Claude reads it at session start
- Re-run whenever the network changes significantly
