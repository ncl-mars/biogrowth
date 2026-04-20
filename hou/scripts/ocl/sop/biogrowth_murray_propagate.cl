#include "$HIP/scripts/ocl/include/biogrowth.cl"

// ---------------------------------------------------------------------------
// murray_propagate — single-hop tips->root radius propagation.
// Each tree node pushes its branch_radius^p into its direct parent's
// murray_acc (int fixed-point atomic accumulator). Transitive tip->root
// propagation happens over successive frames as the tree grows —
// one hop per frame is enough to stay in sync with growth.
//
// Sibling children race-safe via atomic_add on int fixed-point.
// ---------------------------------------------------------------------------

#bind point  &murray_acc    int
#bind point   is_tree_node  int    read
#bind point   parent_id     int    read
#bind point   branch_radius float  read

#bind parm murray_exponent  float val=2.0

@KERNEL
{
    if (@is_tree_node < 0.5) return;
    if (@parent_id    <  0 ) return;   // seed has no parent

    __global int* acc = (__global int*)@murray_acc.data;

    float v = pow(@branch_radius, @murray_exponent);
    int   q = (int)(v * BG_MURRAY_SCALE + 0.5f);
    atomic_add(&acc[@parent_id], q);
}
