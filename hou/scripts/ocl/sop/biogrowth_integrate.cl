#include "$HIP/scripts/ocl/include/biogrowth.cl"
#include "$HIP/scripts/ocl/include/utils.cl"

// ---------------------------------------------------------------------------
// integrate — fused tip physics: soft forces + Euler step + hard collision.
//
// Runs over every point, early-returns on non-tips. For each tip:
//   1. sum external force contributors (att_*, force_acc_*, inline tropism)
//   2. inline `avoid` — velocity-reflection soft push within avoid_range
//   3. semi-implicit Euler: v' = (v + a·dt)·(1 - damping·dt), clamp, P += v·dt
//   4. inline `collision` — post-step hard resolve: snap P out of surface_band,
//      correct arc_since_spawn, dispatch response_type (0 none / 1 stop /
//      2 slide / 3 rebound)
//   5. reset att_* / force_acc_* accumulators
//
// Inputs:
//   0 — main geometry stream (tree nodes + attractors; defines work items).
//   1 — collision bus (collision_sdf, avoid_weight, response_type).
//
// Why fused. Avoid and collision are a single "wall handling" subsystem
// sharing the same SDF. As separate nodes they paid 3× kernel dispatch,
// 3× full-point filter, and avoid wrote into force_acc_* via int-fixed-point
// atomics only to be decoded one node later. Fused, it's one dispatch,
// one filter, register-resident v/P/a across all stages, one SDF sample
// pre-integrate + one post-integrate (both unavoidable — P moves).
//
// External soft contributors (future surface/density/photo) still write
// to `force_acc_*` via their own nodes — the commutative plugin pattern is
// preserved for the general case. Avoid is inlined because it is uniquely
// glued to collision; it never composes with non-collision forces.
// ---------------------------------------------------------------------------

#bind point  &P                 float3
#bind point   is_tree_node      int    read
#bind point   is_tip            int    read
#bind point  &velocity          float3
#bind point  &arc_since_spawn   float
#bind point  &att_ix            int
#bind point  &att_iy            int
#bind point  &att_iz            int
#bind point  &att_count         int
#bind point  &force_acc               float3
#bind point  &arc_total_since_lateral float

#bind vdb    collision_sdf      float  input=1 read optional
#bind vdb    avoid_weight       float  input=1 read optional
#bind vdb    response_type      float  input=1 read optional

#bind parm damping          float  val=2.0
#bind parm max_speed        float  val=10.0
#bind parm tropism          float3 val={0.0, -1.0, 0.0}
#bind parm tropism_strength float  val=0.0

#bind parm avoid_strength   float  val=1.0
#bind parm avoid_range      float  val=0.1

#bind parm surface_band     float  val=0.0
#bind parm friction         float  val=0.3
#bind parm restitution      float  val=0.5

@KERNEL
{
    // ----- filter -----
    if (@is_tree_node < 0.5) return;
    if (@is_tip       < 0.5) return;

    // ----- 1. external force contributors -----
    float3 att_force = (float3)(0.0f, 0.0f, 0.0f);
    if (@att_count > 0) {
        att_force = bg_decode_dir(@att_ix, @att_iy, @att_iz) / (float)@att_count;
    }
    float3 shared_force  = @force_acc;
    float3 tropism_force = bg_safe_normalize(@tropism) * @tropism_strength;

    float3 a = att_force + shared_force + tropism_force;

    // ----- 2. inline avoid (soft SDF-anticipation) -----
    //  Entire wall subsystem (avoid + collision) is optional — disabled when
    //  collision_sdf is not wired. avoid_weight / response_type default to 1.0
    //  and 2.0 (slide) respectively if their VDBs are absent.
    float3 v = @velocity;
    if (@collision_sdf.bound) {
        float sdf = @collision_sdf.worldSample(@P);
        if (sdf < @avoid_range) {
            float3 n  = bg_safe_normalize(@collision_sdf.worldGradient(@P));
            float  vn = dot(v, n);
            if (vn < 0.0f) {                                  // moving into surface
                float3 r       = v - 2.0f * vn * n;           // reflect v across surface
                float3 dir     = bg_safe_normalize(r);
                float  falloff = 1.0f - smoothstep(0.0f, @avoid_range, sdf);
                float  wsample = @avoid_weight.bound ? @avoid_weight.worldSample(@P) : 1.0f;
                a += dir * (@avoid_strength * falloff * wsample);
            }
        }
    }

    // ----- 3. semi-implicit Euler -----
    float dt   = @TimeInc;
    float damp = max(0.0f, 1.0f - @damping * dt);
    v = (v + a * dt) * damp;
    v = limit(v, @max_speed);

    float3 dP     = v * dt;
    float  dP_len = length(dP);
    float3 P_new  = @P + dP;
    float  arc    = @arc_since_spawn + dP_len;

    // ----- 4. inline collision (hard post-step resolve) -----
    if (@collision_sdf.bound) {
        float sdf_new = @collision_sdf.worldSample(P_new);
        if (sdf_new < @surface_band) {
            float3 n    = bg_safe_normalize(@collision_sdf.worldGradient(P_new));
            float  push = @surface_band - sdf_new;            // >= 0
            P_new += n * push;
            arc   -= push;                                    // teleport isn't traveled

            int type = @response_type.bound
                       ? (int)round(@response_type.worldSample(P_new))
                       : 2;                                   // default: slide
            if (type != 0) {
                float vn = dot(v, n);
                if (vn < 0.0f) {
                    if (type == 1) {
                        v = (float3)(0.0f, 0.0f, 0.0f);
                    } else if (type == 2) {
                        v = (v - vn * n) * (1.0f - @friction);
                    } else if (type == 3) {
                        v = (v - 2.0f * vn * n) * @restitution;
                    }
                }
            }
        }
    }

    // ----- 5. writeback + reset -----
    @P.set(P_new);
    @velocity.set(v);
    @arc_since_spawn.set(arc);
    @arc_total_since_lateral.set(@arc_total_since_lateral + dP_len);

    @att_ix.set(0); @att_iy.set(0); @att_iz.set(0); @att_count.set(0);
    @force_acc.set(0.0f);
}
