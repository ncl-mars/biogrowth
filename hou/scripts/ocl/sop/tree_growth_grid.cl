// Pass 1 — Spatial grid build
// Two OCL nodes use this file:
//   Node grid_count   (sub-pass A): no defines
//   Node grid_scatter (sub-pass C): preprocessor define TG_SCATTER
//
// Between A and C, a VEX detail wrangle runs the prefix sum:
//   cell_start[i] = sum of cell_count[0..i-1]
//   reset cell_offset[] = 0
//
// Grid arrays live as detail int[] on the main geometry (tree_nodes + attractors).
// All kernels run over all points — early exit for wrong group.

#include "$HIP/scripts/ocl/include/tree_growth.cl"

#bind point &P float3
#bind point is_tree_node int read

#ifndef TG_SCATTER

// --- sub-pass A: count nodes per cell ---
#bind detail &cell_count  int[]
#bind detail grid_min     float3 read
#bind detail grid_res     float3 read
#bind detail cell_size    float  read

@KERNEL
{
    if (!@is_tree_node) return;

    int3 gres  = convert_int3(@grid_res);
    int3 coord = tg_cell_coord(@P, @grid_min, @cell_size);

    if (!tg_cell_valid(coord, gres)) return;

    int cell_lin = tg_cell_linear(coord, gres);
    __global int* counts = (__global int*)@cell_count.data;
    atomic_inc(&counts[cell_lin]);
}

#else

// --- sub-pass C: scatter node indices into sorted slots ---
#bind detail &cell_start  int[]
#bind detail &cell_offset int[]
#bind detail &sorted_idx  int[]
#bind detail grid_min     float3 read
#bind detail grid_res     float3 read
#bind detail cell_size    float  read

@KERNEL
{
    if (!@is_tree_node) return;

    int3 gres  = convert_int3(@grid_res);
    int3 coord = tg_cell_coord(@P, @grid_min, @cell_size);

    if (!tg_cell_valid(coord, gres)) return;

    int cell_lin = tg_cell_linear(coord, gres);

    __global int* starts  = (__global int*)@cell_start.data;
    __global int* offsets = (__global int*)@cell_offset.data;
    __global int* sorted  = (__global int*)@sorted_idx.data;

    int slot = starts[cell_lin] + atomic_inc(&offsets[cell_lin]);
    sorted[slot] = get_global_id(0);
}

#endif
