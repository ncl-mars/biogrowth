#include "$HIP/scripts/ocl/include/biogrowth.cl"

// ---------------------------------------------------------------------------
// allometric_cull — McMahon length limit (L_max ∝ r^(2/3)).
//
// Deactivates tips whose accumulated branch length exceeds the elastic-
// stability budget implied by their birth radius. Thin laterals self-limit;
// trunks persist. Reads arc_total_since_lateral (accumulated per-frame in
// `integrate`), branch_radius (constant-per-branch: set at spawn by
// topology, Murray only mutates interior nodes).
//
// Runs over every point, early-returns on non-tips. Single writer of
// `active`. Slot between `integrate` and `topology` so a crossing tip
// won't spawn a child this frame.
// ---------------------------------------------------------------------------

#bind point  &P                       float3
#bind point   is_tree_node            int   read
#bind point   is_tip                  int   read
#bind point   branch_radius           float read
#bind point   arc_total_since_lateral float read
#bind point  &active                  int

#bind parm   allometric_enable   int   val=1
#bind parm   allometric_k        float val=4.6
#bind parm   allometric_exponent float val=0.6667

@KERNEL
{
    if (@allometric_enable < 1)  return;
    if (@is_tree_node < 0.5)     return;
    if (@is_tip       < 0.5)     return;

    float L_max = @allometric_k * pow(@branch_radius, @allometric_exponent);
    if (@arc_total_since_lateral > L_max) {
        @active.set(0);
    }
}
