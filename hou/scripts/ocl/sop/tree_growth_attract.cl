#include "$HIP/scripts/ocl/include/tree_growth.cl"

#bind point &P           float3
#bind point is_attractor int    read
#bind point active       int    read
#bind point &closest_node int
#bind point &grow_dir_ix  int
#bind point &grow_dir_iy  int
#bind point &grow_dir_iz  int
#bind point &grow_count   int

#bind detail cell_count int[] read
#bind detail cell_start int[] read
#bind detail sorted_idx int[] read
#bind detail grid_min   float3 read
#bind detail grid_res   float3 read
#bind detail cell_size  float  read

#bind parm perception_radius float val=0.2

@KERNEL
{
    if (@is_attractor < 0.5) return;
    if (@active       < 0.5) return;

    float3 apos = @P;
    float  pr   = @perception_radius;
    int3   gres = convert_int3(@grid_res);
    int3   center = tg_cell_coord(apos, @grid_min, @cell_size);

    __global const int*   counts = (const __global int*)  @cell_count.data;
    __global const int*   starts = (const __global int*)  @cell_start.data;
    __global const int*   sorted = (const __global int*)  @sorted_idx.data;
    __global const float* all_P  = (const __global float*)@P.data;

    __global int* gdx = (__global int*)@grow_dir_ix.data;
    __global int* gdy = (__global int*)@grow_dir_iy.data;
    __global int* gdz = (__global int*)@grow_dir_iz.data;
    __global int* gc  = (__global int*)@grow_count.data;

    int   best    = -1;
    float best_d2 = pr * pr;

    for (int dz = -1; dz <= 1; dz++)
    for (int dy = -1; dy <= 1; dy++)
    for (int dx = -1; dx <= 1; dx++)
    {
        int3 nc = center + (int3)(dx, dy, dz);
        if (!tg_cell_valid(nc, gres)) continue;

        int cell_lin = tg_cell_linear(nc, gres);
        int start    = starts[cell_lin];
        int count    = counts[cell_lin];

        for (int i = 0; i < count; i++)
        {
            int    node_idx = sorted[start + i];
            float3 npos     = vload3(node_idx, all_P);
            float3 delta    = apos - npos;
            float  d2       = dot(delta, delta);

            if (d2 < best_d2) { best_d2 = d2; best = node_idx; }
        }
    }

    if (best < 0) return;

    @closest_node.set(best);

    float3 dir = tg_safe_normalize(apos - vload3(best, all_P));
    tg_atomic_add_dir(gdx, gdy, gdz, best, dir);
    atomic_inc(&gc[best]);
}
