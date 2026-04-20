#include "$HIP/scripts/ocl/include/biogrowth.cl"

// ---------------------------------------------------------------------------
// grid_scatter — write each tree node's index into its cell's sorted slot
// (pass 3 of 3 for the uniform grid). Filter predicate MUST match grid_count
// exactly — the cell_start offsets laid out by prefix_sum assume the same
// population, so any disagreement corrupts the grid.
// ---------------------------------------------------------------------------

#bind point  &P                    float3
#bind point   is_tree_node         int    read
#bind point   is_tip               int    read
#bind point   split_depth          int    read

#bind detail &cell_start           int[]
#bind detail &cell_offset          int[]
#bind detail &sorted_idx           int[]
#bind detail  grid_min             float3 read
#bind detail  grid_res             float3 read
#bind detail  cell_size            float  read

#bind parm    vigor_filter_enable  int    val=1
#bind parm    vigor_depth_cap      int    val=2
#bind parm    vigor_phase_stride   int    val=1

@KERNEL
{
    if (@is_tree_node < 0.5) return;

    int tick = (int)(@Time / @TimeInc + 0.5f);
    if (@vigor_filter_enable && @is_tip < 0.5
        && !bg_grid_eligible(@split_depth, tick,
                             @vigor_depth_cap, @vigor_phase_stride)) return;

    int3 gres  = convert_int3(@grid_res);
    int3 coord = bg_cell_coord(@P, @grid_min, @cell_size);
    if (!bg_cell_valid(coord, gres)) return;

    int cell_lin = bg_cell_linear(coord, gres);

    __global int* starts  = (__global int*)@cell_start.data;
    __global int* offsets = (__global int*)@cell_offset.data;
    __global int* sorted  = (__global int*)@sorted_idx.data;

    int slot = starts[cell_lin] + atomic_inc(&offsets[cell_lin]);
    sorted[slot] = get_global_id(0);
}
