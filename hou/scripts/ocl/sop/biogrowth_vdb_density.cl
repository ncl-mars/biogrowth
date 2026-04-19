#include "$HIP/scripts/ocl/include/biogrowth.cl"

// ---------------------------------------------------------------------------
// density — up-gradient steering toward regions of higher scalar density.
//
// For each tip, if local density exceeds `density_threshold` the contributor
// adds a force along the density gradient (ascent):
//   weight = saturate((sample - density_threshold) / density_range)
//   dir    = normalize(+grad_density)                 // toward higher density
//   acc_* += dir * density_strength * weight
//
// Sign: gradient points from low → high density, so `+grad` is up-hill. No
// sign flip compared to surface (which used `-grad × sign(delta)` to converge
// on an iso-level).
//
// Inputs:
//   0 — main geometry stream.
//   1 — constraints bus (solver Input 2, imported via import_constraints).
//       Reads `density`.
//
// Uses: nutrient fields, humidity, soil depth, canopy light-pooling — any
// scalar field where "grow toward more" is the desired behaviour. Combine
// with photo for directional light + density for resource concentration.
//
// Force contract: contributors emit `normalized_dir × strength × weight`
// before atomic-add. See biogrowth.cl.
// Optional binding: contributor is inert when `density` is not wired.
// ---------------------------------------------------------------------------

#bind point  &P                  float3
#bind point   is_tree_node       int    read
#bind point   is_tip             int    read
#bind point  &acc_ix             int
#bind point  &acc_iy             int
#bind point  &acc_iz             int

#bind vdb    density             float  input=1 read optional

#bind parm density_strength      float  val=1.0
#bind parm density_threshold     float  val=0.0
#bind parm density_range         float  val=1.0

@KERNEL
{
    if (@is_tree_node < 0.5) return;
    if (@is_tip       < 0.5) return;
    if (!@density.bound)      return;

    float sample = @density.worldSample(@P);
    float weight = clamp((sample - @density_threshold) / max(@density_range, 1e-6f),
                         0.0f, 1.0f);
    if (weight <= 0.0f) return;     // below threshold — skip the expensive gradient

    float3 grad = @density.worldGradient(@P);
    float3 dir  = bg_safe_normalize(grad);
    float3 f    = dir * (@density_strength * weight);

    __global int* adx = (__global int*)@acc_ix.data;
    __global int* ady = (__global int*)@acc_iy.data;
    __global int* adz = (__global int*)@acc_iz.data;
    bg_atomic_add_dir(adx, ady, adz, get_global_id(0), f);
}
