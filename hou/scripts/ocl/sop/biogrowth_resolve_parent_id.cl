#include "$HIP/scripts/ocl/include/biogrowth.cl"

#bind point  &parent_id         int
#bind point   is_tree_node      int read
#bind point   parent_stable_id  int read
#bind detail  sid_to_ptnum      int[] read

@KERNEL
{
    if (@is_tree_node < 0.5) return;
    if (@parent_stable_id < 0) return;
    __global const int* arr = (const __global int*)@sid_to_ptnum.data;
    @parent_id.set(arr[@parent_stable_id]);
}
