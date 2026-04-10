#include "$HIP/scripts/ocl/include/tree_growth.cl"

#bind point &P float3
#bind point is_tree_node int read


#bind detail &cell_count int[]
#bind detail grid_min    float3 read
#bind detail grid_res    float3 read
#bind detail cell_size   float  read

@KERNEL
{
    //-- RUN OVER NODE_TREE
    if (@is_tree_node < 0.5) return;

    int3 gres  = convert_int3(@grid_res);
    int3 coord = tg_cell_coord(@P, @grid_min, @cell_size);

    if (!tg_cell_valid(coord, gres)) return;

    int cell_lin = tg_cell_linear(coord, gres);
    __global int* counts = (__global int*)@cell_count.data;
    atomic_inc(&counts[cell_lin]);
}
