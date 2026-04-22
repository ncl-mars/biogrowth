#include "$HIP/scripts/ocl/include/biogrowth.cl"

#bind point  &P                       float3
#bind point   is_tree_node            int   read
#bind point   is_tip                  int   read
#bind point   branch_radius           float read
#bind point   arc_total_since_lateral float read
#bind point  &active                  int

#bind parm   allometric_k        float val=4.6
#bind parm   allometric_exponent float val=0.6667

@KERNEL
{
    if (@is_tree_node < 0.5)     return;
    if (@is_tip       < 0.5)     return;

    float L_max = @allometric_k * pow(@branch_radius, @allometric_exponent);
    if (@arc_total_since_lateral > L_max) {
        @active.set(0);
    }
}
