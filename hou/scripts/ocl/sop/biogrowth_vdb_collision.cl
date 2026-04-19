#include "$HIP/scripts/ocl/include/biogrowth.cl"

// ---------------------------------------------------------------------------
// VDB collision — repulsion contributor.
// Samples an SDF (negative inside, positive outside). Emits outward force
// that ramps up as tips approach the surface, zero past collision_range.
//
// dir    = normalize(grad_sdf)                    // points outward
// weight = 1 - smoothstep(0, collision_range, sdf) // 1 at surface, 0 at range
// acc_* += dir * collision_strength * weight
// ---------------------------------------------------------------------------

#bind point  &P            float3
#bind point   is_tree_node int    read
#bind point   is_tip       int    read
#bind point  &acc_ix       int
#bind point  &acc_iy       int
#bind point  &acc_iz       int

#bind vdb    collision_sdf float  input=1 read

#bind parm collision_strength float val=1.0
#bind parm collision_range    float val=0.1

@KERNEL
{
    if (@is_tree_node < 0.5) return;
    if (@is_tip       < 0.5) return;

    float sdf = @collision_sdf.worldSample(@P);
    if (sdf >= @collision_range) return;       // outside influence band

    float3 grad   = @collision_sdf.worldGradient(@P);
    float3 dir    = bg_safe_normalize(grad);
    float  weight = 1.0f - smoothstep(0.0f, @collision_range, sdf);
    float3 force  = dir * (@collision_strength * weight);

    __global int* adx = (__global int*)@acc_ix.data;
    __global int* ady = (__global int*)@acc_iy.data;
    __global int* adz = (__global int*)@acc_iz.data;
    bg_atomic_add_dir(adx, ady, adz, get_global_id(0), force);
}
