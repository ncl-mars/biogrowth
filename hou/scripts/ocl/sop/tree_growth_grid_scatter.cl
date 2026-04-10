#include "$HIP/scripts/ocl/include/tree_growth.cl"

#bind point &P float3
#bind point is_tree_node int read

#bind detail &cell_start  int[]
#bind detail &cell_offset int[]
#bind detail &sorted_idx  int[]
#bind detail grid_min     float3 read
#bind detail grid_res     float3 read
#bind detail cell_size    float  read

@KERNEL
{
    //-- RUNS OVER NODE_TREE
    if (@is_tree_node < 0.5) return;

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
