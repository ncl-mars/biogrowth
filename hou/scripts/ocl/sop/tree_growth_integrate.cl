#include "$HIP/scripts/ocl/include/tree_growth.cl"
#include "$HIP/scripts/ocl/include/utils.cl"

#bind point  &P                 float3
#bind point   is_tree_node      int    read
#bind point   is_tip            int    read
#bind point  &velocity          float3
#bind point  &arc_since_spawn   float
#bind point  &att_ix            int
#bind point  &att_iy            int
#bind point  &att_iz            int
#bind point  &att_count         int
#bind point  &acc_ix            int
#bind point  &acc_iy            int
#bind point  &acc_iz            int

#bind parm damping          float  val=2.0
#bind parm max_speed        float  val=10.0
#bind parm tropism          float3 val={0.0, -1.0, 0.0}
#bind parm tropism_strength float  val=0.0

@KERNEL
{
    if (@is_tree_node < 0.5) return;
    if (@is_tip       < 0.5) return;

    float3 att_force = (float3)(0.0f, 0.0f, 0.0f);
    if (@att_count > 0) {
        att_force = tg_decode_dir(@att_ix, @att_iy, @att_iz) / (float)@att_count;
    }

    float3 shared_force  = tg_decode_dir(@acc_ix, @acc_iy, @acc_iz);
    float3 tropism_force = tg_safe_normalize(@tropism) * @tropism_strength;

    float3 a = att_force + shared_force + tropism_force;

    float  dt   = @TimeInc;
    float  damp = max(0.0f, 1.0f - @damping * dt);
    float3 v    = (@velocity + a * dt) * damp;
    v = limit(v, @max_speed);

    float3 dP = v * dt;
    @P.set(@P + dP);
    @velocity.set(v);
    @arc_since_spawn.set(@arc_since_spawn + length(dP));

    @att_ix.set(0); @att_iy.set(0); @att_iz.set(0); @att_count.set(0);
    @acc_ix.set(0); @acc_iy.set(0); @acc_iz.set(0);
}
