#include "$HIP/scripts/ocl/include/biogrowth.cl"

// ---------------------------------------------------------------------------
// grid_count — count tree-node population per cell (pass 1 of 3 for the
// uniform grid attract uses for 27-cell nearest-node search).
//
// Filters:
//   - is_tree_node < 0.5  → skip attractors / dead points
//   - Vigor grid filter (optional): interior tree nodes re-enter the grid
//     on a duty cycle keyed by their bifurcation depth (see bg_grid_eligible
//     in biogrowth.cl). Tips always participate. `vigor_filter_enable = 0`
//     disables the filter for A/B comparison with classical SCA.
//
// The SAME predicate must be applied in grid_scatter with the SAME parms,
// otherwise cell offsets laid out here won't match scatter's writes and
// the grid corrupts.
// ---------------------------------------------------------------------------

#bind point  &P                    float3
#bind point   is_tree_node         int    read
#bind point   is_tip               int    read
#bind point   split_depth          int    read

#bind detail &cell_count           int[]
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
    __global int* counts = (__global int*)@cell_count.data;
    atomic_inc(&counts[cell_lin]);
}
