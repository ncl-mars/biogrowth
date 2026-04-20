#include "$HIP/scripts/ocl/include/biogrowth.cl"

// ---------------------------------------------------------------------------
// vigor_accumulate — per-interior-node attract pressure bookkeeping.
//
// Runs between integrate and topology. For each tree node where is_tip==0
// and att_count>0, reads the raw attract sum from att_* (NOT averaged —
// hotspots should branch faster), accumulates its magnitude into
// lateral_pressure, and stores the direction in last_acc_force so topology's
// future lateral-spawn path can orient the new tip.
//
// Does NOT reset att_*. Topology's classical SCA interior-branching path
// still consumes those as before. Stage 3 will swap topology's trigger for
// a lateral_pressure threshold and take over the reset.
//
// Why att_* and not acc_*:
//   Soft contributors (surface/density/photo) early-return on is_tip<0.5,
//   so interior acc_* is always zero. Attract is the only writer to
//   interior accumulators today.
//
// Pipeline: … integrate → vigor_accumulate → topology → …
// ---------------------------------------------------------------------------

#bind point  &P                   float3
#bind point   is_tree_node        int    read
#bind point   is_tip              int    read
#bind point   att_ix              int    read
#bind point   att_iy              int    read
#bind point   att_iz              int    read
#bind point   att_count           int    read
#bind point  &lateral_pressure    float
#bind point  &last_acc_force      float3

@KERNEL
{
    if (@is_tree_node < 0.5) return;
    if (@is_tip       > 0.5) return;
    if (@att_count   <= 0)   return;

    float3 f = bg_decode_dir(@att_ix, @att_iy, @att_iz);   // raw sum, no averaging

    @lateral_pressure.set(@lateral_pressure + length(f) * @TimeInc);
    @last_acc_force.set(f);
}
