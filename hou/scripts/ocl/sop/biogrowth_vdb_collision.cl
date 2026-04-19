#include "$HIP/scripts/ocl/include/biogrowth.cl"

// ---------------------------------------------------------------------------
// collision — post-integrate hard surface resolver.
//
// Runs AFTER integrate. If the tip has crossed the surface (sdf < 0) or
// sits inside the thin `surface_band`, snap P back along the outward
// normal and apply a velocity response:
//   type 0 : none    — position snap only (physics keeps moving along the wall)
//   type 1 : stop    — zero velocity (tip sticks)
//   type 2 : slide   — remove normal component, scale tangent by (1 - friction)
//   type 3 : rebound — reflect velocity across the normal, scale by restitution
//
// Response type is sampled per-voxel from `response_type` on the collision
// bus (solver Input 3) so different colliders can carry different behaviors.
//
// Arc correction: the position snap teleports the tip by (surface_band - sdf)
// along the normal. That teleport is NOT traveled distance, so subtract it
// from arc_since_spawn to keep topology's spawn rhythm honest.
// ---------------------------------------------------------------------------

#bind point  &P                 float3
#bind point   is_tree_node      int   read
#bind point   is_tip            int   read
#bind point  &velocity          float3
#bind point  &arc_since_spawn   float

#bind vdb    collision_sdf      float input=1 read
#bind vdb    response_type      float input=1 read

#bind parm surface_band float val=0.0
#bind parm friction     float val=0.3
#bind parm restitution  float val=0.5

@KERNEL
{
    if (@is_tree_node < 0.5) return;
    if (@is_tip       < 0.5) return;

    float sdf = @collision_sdf.worldSample(@P);
    if (sdf >= @surface_band) return;

    float3 n = bg_safe_normalize(@collision_sdf.worldGradient(@P));

    // Position snap: push outward so sdf(P) ≈ surface_band.
    float push = @surface_band - sdf;           // >= 0
    @P.set(@P + n * push);
    @arc_since_spawn.set(@arc_since_spawn - push);

    int type = (int)round(@response_type.worldSample(@P));
    if (type == 0) return;

    float3 v  = @velocity;
    float  vn = dot(v, n);
    if (vn >= 0.0f) return;                     // already moving away

    if (type == 1) {
        @velocity.set((float3)(0.0f, 0.0f, 0.0f));
    } else if (type == 2) {
        float3 v_t = v - vn * n;
        @velocity.set(v_t * (1.0f - @friction));
    } else if (type == 3) {
        float3 v_r = v - 2.0f * vn * n;
        @velocity.set(v_r * @restitution);
    }
}
