#include "$HIP/scripts/ocl/include/biogrowth.cl"

// ---------------------------------------------------------------------------
// avoid — soft SDF-anticipation force contributor.
//
// Pre-integrate. Reads the same `collision_sdf` that the post-integrate
// `collision` node hard-enforces, plus an `avoid_weight` scalar for
// per-region response shaping.
//
// Force direction is the tip's velocity REFLECTED across the outward
// surface normal (not the normal itself). Rationale: a pure normal push
// drives head-on tips straight back and over-pushes grazing tips. The
// reflected-velocity direction naturally bends motion ALONG the wall —
// head-on impact gets full reversal, grazing impact passes through with
// minimal correction, oblique approach deflects smoothly. Matches the
// geometry of the hard `collision` rebound but applied as a soft force.
//
//   n        = normalize(grad_sdf)                 // outward
//   vn       = dot(velocity, n)                    // signed approach speed
//   if vn >= 0 → tip moving away, skip
//   r        = velocity - 2·vn·n                   // reflection
//   dir      = normalize(r)
//   falloff  = 1 - smoothstep(0, avoid_range, sdf) // 1 at surface, 0 at range
//   scale    = avoid_strength × falloff × sample(avoid_weight)
//   acc_*   += dir × scale
// ---------------------------------------------------------------------------

#bind point  &P              float3
#bind point   is_tree_node   int    read
#bind point   is_tip         int    read
#bind point   velocity       float3 read
#bind point  &acc_ix         int
#bind point  &acc_iy         int
#bind point  &acc_iz         int

#bind vdb    collision_sdf   float  input=1 read
#bind vdb    avoid_weight    float  input=1 read

#bind parm avoid_strength float val=1.0
#bind parm avoid_range    float val=0.1

@KERNEL
{
    if (@is_tree_node < 0.5) return;
    if (@is_tip       < 0.5) return;

    float sdf = @collision_sdf.worldSample(@P);
    if (sdf >= @avoid_range) return;          // outside influence band

    float3 n  = bg_safe_normalize(@collision_sdf.worldGradient(@P));
    float3 v  = @velocity;
    float  vn = dot(v, n);
    if (vn >= 0.0f) return;                   // moving away — no push needed

    float3 r       = v - 2.0f * vn * n;       // reflect velocity across surface
    float3 dir     = bg_safe_normalize(r);
    float  falloff = 1.0f - smoothstep(0.0f, @avoid_range, sdf);
    float  wsample = @avoid_weight.worldSample(@P);
    float3 force   = dir * (@avoid_strength * falloff * wsample);

    __global int* adx = (__global int*)@acc_ix.data;
    __global int* ady = (__global int*)@acc_iy.data;
    __global int* adz = (__global int*)@acc_iz.data;
    bg_atomic_add_dir(adx, ady, adz, get_global_id(0), force);
}
