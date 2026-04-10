#include "$HIP/scripts/ocl/include/tree_growth.cl"

#bind point &P           float3
#bind point is_tree_node int    read
#bind point &grow_dir_ix int
#bind point &grow_dir_iy int
#bind point &grow_dir_iz int
#bind point &grow_count  int
#bind point &did_grow    int
#bind point &new_P       float3
#bind point &new_parent  int

#bind parm step_size        float  val=0.05
#bind parm tropism          float3 val={0.0, -1.0, 0.0}
#bind parm tropism_strength float  val=0.0

@KERNEL
{
    if (@is_tree_node < 0.5) return;
    if (@grow_count   < 1  ) return;

    float3 dir = tg_decode_dir(@grow_dir_ix, @grow_dir_iy, @grow_dir_iz);
    dir = tg_safe_normalize(dir / (float)@grow_count);

    float3 trop = tg_safe_normalize(@tropism);
    dir = tg_safe_normalize(dir + trop * @tropism_strength);

    @grow_dir_ix.set(0);
    @grow_dir_iy.set(0);
    @grow_dir_iz.set(0);
    @grow_count.set(0);

    if (length(dir) < 1e-6f) return;

    @new_P.set(@P + dir * @step_size);
    @new_parent.set(@elemnum);
    @did_grow.set(1);
}
