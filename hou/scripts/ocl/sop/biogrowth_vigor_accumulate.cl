#include "$HIP/scripts/ocl/include/biogrowth.cl"

// ---------------------------------------------------------------------------
// vigor_accumulate — per-interior-node attract pressure bookkeeping.
//
// Runs between integrate and topology. For each tree node where is_tip==0
// and att_count>0, reads the raw attract sum from att_* (NOT averaged —
// hotspots should branch faster), accumulates its magnitude into
// lateral_pressure, and stores the direction in last_att_force so topology's
// future lateral-spawn path can orient the new tip.
//
// Resets att_* after reading. Under vigor, topology's lateral-spawn gate
// is the threshold (not att_count>0), so it only fires every N frames —
// att_* would compound across frames if we didn't reset here. Classical
// SCA used topology's per-frame interior branching as the reset mechanism;
// vigor owns the interior-accumulator lifecycle now.
//
// Why att_* and not force_acc:
//   Soft contributors (surface/density/photo) early-return on is_tip<0.5,
//   so interior force_acc is always zero. Attract is the only writer to
//   interior accumulators today.
//
// Pipeline: … integrate → vigor_accumulate → topology → …
// ---------------------------------------------------------------------------

#bind point  &P                   float3
#bind point   is_tree_node        int    read
#bind point   is_tip              int    read
#bind point  &att_ix              int
#bind point  &att_iy              int
#bind point  &att_iz              int
#bind point  &att_count           int
#bind point  &lateral_pressure    float
#bind point  &last_att_force      float3

@KERNEL
{
    if (@is_tree_node < 0.5) return;
    if (@is_tip       > 0.5) return;
    if (@att_count   <= 0)   return;

    float3 f = bg_decode_dir(@att_ix, @att_iy, @att_iz);   // raw sum, no averaging

    @lateral_pressure.set(@lateral_pressure + length(f) * @TimeInc);
    @last_att_force.set(f);

    // Reset interior accumulators (see header).
    @att_ix.set(0); @att_iy.set(0); @att_iz.set(0); @att_count.set(0);
}
