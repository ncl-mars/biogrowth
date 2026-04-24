#include "$HIP/scripts/ocl/include/biogrowth.cl"

#bind point  &P              float3
#bind point   is_tree_node   int read
#bind point   stable_id      int read
#bind detail &sid_to_ptnum   int[]

@KERNEL
{
    if (@is_tree_node < 0.5) return;
    __global int* arr = (__global int*)@sid_to_ptnum.data;
    arr[@stable_id] = @elemnum;
}
