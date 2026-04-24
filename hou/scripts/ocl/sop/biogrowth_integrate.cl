#include "$HIP/scripts/ocl/include/biogrowth.cl"
#include "$HIP/scripts/ocl/include/utils.cl"

// ---------------------------------------------------------------------------
// integrate — fused tip physics + interior vigor accumulation.
//
// Runs over every tree node. Tips get the full physics pipeline
// (external forces → avoid → Euler → collision → writeback). Interior
// nodes accumulate attract-signal pressure for vigor-gated lateral
// spawning downstream in topology.
//
// Both branches reset their att_* accumulators at the end, so the
// same node is clean for next frame regardless of which role it had.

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
#bind point  &lateral_pressure    float
#bind point  &last_att_force      float3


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

#bind point   branch_radius           float read

#bind parm allometric_enable   int   val=1
#bind parm allometric_k        float val=1.0
#bind parm allometric_exponent float val=0.6667
#bind parm allometric_curve    float val=2.0


@KERNEL
{
    // ----- filter -----
    if (@is_tree_node < 0.5) return;
    
    if (@is_tip       > 0.5){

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

        if(@allometric_enable > 0.5){

            float L_max = @allometric_k * pow(@branch_radius, @allometric_exponent);
            if (L_max > 0.0f) {
                float ratio = clamp(@arc_total_since_lateral / L_max, 0.0f, 1.0f);
                float gf    = 1.0f - pow(ratio, @allometric_curve);   // 1→0 as ratio→1
                v *= gf;
            }
        }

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

    else{

        if (@att_count   <= 0)   return;

        float3 f = bg_decode_dir(@att_ix, @att_iy, @att_iz);   // raw sum, no averaging

        @lateral_pressure.set(@lateral_pressure + length(f) * @TimeInc);
        @last_att_force.set(f);

        // Reset interior accumulators (see header).
        @att_ix.set(0); @att_iy.set(0); @att_iz.set(0); 
        // @att_count.set(0); // reset in topology
    }
}
