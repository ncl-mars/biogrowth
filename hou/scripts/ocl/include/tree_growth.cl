#ifndef __TREE_GROWTH_CL__
#define __TREE_GROWTH_CL__

// ---------------------------------------------------------------------------
// Safe normalize
// ---------------------------------------------------------------------------

// inline float3 tg_safe_normalize(float3 v) {
//     float len = length(v);
//     return (len > 1e-6f) ? v / len : (float3)(0.0f, 0.0f, 0.0f);
// }

inline float3 tg_safe_normalize(float3 v) {
    return v * rsqrt(dot(v, v) + 1e-12f);
}


// ---------------------------------------------------------------------------
// Uniform grid helpers
// cell_size = perception_radius
// Neighbor search is always +-1 in each dim (27 cells), covers any radius <= cell_size
// ---------------------------------------------------------------------------

inline int3 tg_cell_coord(float3 pos, float3 grid_min, float cell_size) {
    return convert_int3(floor((pos - grid_min) / cell_size));
}

inline int tg_cell_linear(int3 coord, int3 grid_res) {
    return coord.x
         + coord.y * grid_res.x
         + coord.z * grid_res.x * grid_res.y;
}

inline int tg_cell_valid(int3 coord, int3 grid_res) {
    return coord.x >= 0 && coord.x < grid_res.x
        && coord.y >= 0 && coord.y < grid_res.y
        && coord.z >= 0 && coord.z < grid_res.z;
}


// ---------------------------------------------------------------------------
// Fixed-point scale for atomic float3 accumulation.(OpenCL 1.2 — int atomics only)
// int32 saturates at ~2.14e9; at scale 1e4 each axis can hold ~214k unit-vectors
// before overflow — safe for hotspot nodes picked by many contributors.
// Force contract: every contributor must emit `normalized_dir * strength_parm`
// before calling tg_atomic_add_dir so the accumulator stays O(n_contributors).
// ---------------------------------------------------------------------------
#define TG_DIR_SCALE 10000.0f


inline void tg_atomic_add_dir(global int* gx, global int* gy, global int* gz,
                               int idx, float3 dir) {
    atomic_add(&gx[idx], (int)(dir.x * TG_DIR_SCALE));
    atomic_add(&gy[idx], (int)(dir.y * TG_DIR_SCALE));
    atomic_add(&gz[idx], (int)(dir.z * TG_DIR_SCALE));
}

inline float3 tg_decode_dir(int ix, int iy, int iz) {
    return (float3)((float)ix, (float)iy, (float)iz) / TG_DIR_SCALE;
}

#endif // __TREE_GROWTH_CL__
