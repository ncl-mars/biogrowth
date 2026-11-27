#ifndef __BIOGROWTH_CL__
#define __BIOGROWTH_CL__

// ---------------------------------------------------------------------------
// Safe normalize
// could be a ternary op such as (len > 1e-6f) ? v / len : 0
// ---------------------------------------------------------------------------
inline float3 bg_safe_normalize(float3 v) {
    return v * rsqrt(dot(v, v) + 1e-12f);
}

// ---------------------------------------------------------------------------
// Clamp a vector's length to max_len, keeping its direction (velocity clamp).
// ---------------------------------------------------------------------------
inline float3 bg_limit(float3 v, float max_len) {
    float sp = length(v);
    return v * fmin(1.0f, max_len / (sp + 1e-12f));
}

// ---------------------------------------------------------------------------
// Uniform grid helpers
// cell_size = perception_radius
// Neighbor search is always +-1 in each dim (27 cells), covers any radius <= cell_size
// ---------------------------------------------------------------------------
inline int3 bg_cell_coord(float3 pos, float3 grid_min, float cell_size) {
    return convert_int3(floor((pos - grid_min) / cell_size));
}

inline int bg_cell_linear(int3 coord, int3 grid_res) {
    return coord.x
         + coord.y * grid_res.x
         + coord.z * grid_res.x * grid_res.y;
}

inline int bg_cell_valid(int3 coord, int3 grid_res) {
    return coord.x >= 0 && coord.x < grid_res.x
        && coord.y >= 0 && coord.y < grid_res.y
        && coord.z >= 0 && coord.z < grid_res.z;
}

// ---------------------------------------------------------------------------
// Fixed-point scale for atomic float3 accumulation.(OpenCL 1.2 — int atomics only)
// int32 saturates at ~2.14e9; at scale 1e4 each axis can hold ~214k unit-vectors
// before overflow — safe for hotspot nodes picked by many contributors.
// Force contract: every contributor must emit `normalized_dir * strength_parm`
// before calling bg_atomic_add_dir so the accumulator stays O(n_contributors).
// ---------------------------------------------------------------------------
#define BG_DIR_SCALE 10000.0f

// ---------------------------------------------------------------------------
// Float atomic add via compare-and-swap (OpenCL 1.2 has int atomics only).
// Retries while another work item wrote the slot in between, so cost grows
// with contention: use it where few writers share a slot (children -> parent:
// direct children only). Hotspot accumulators (att_*) stay on fixed-point.
// Scale-free: no quantum, no int32 overflow — Murray's r^p spans many orders
// of magnitude between sub-mm tips and thick trunks.
// ---------------------------------------------------------------------------
inline void bg_atomic_add_float(volatile __global float* addr, float val) {
    union { unsigned int u; float f; } old_v, new_v;
    do {
        old_v.f = *addr;
        new_v.f = old_v.f + val;
    } while (atomic_cmpxchg((volatile __global unsigned int*)addr,
                            old_v.u, new_v.u) != old_v.u);
}


inline void bg_atomic_add_dir(global int* gx, global int* gy, global int* gz,
                               int idx, float3 dir) {
    atomic_add(&gx[idx], (int)(dir.x * BG_DIR_SCALE));
    atomic_add(&gy[idx], (int)(dir.y * BG_DIR_SCALE));
    atomic_add(&gz[idx], (int)(dir.z * BG_DIR_SCALE));
}

inline float3 bg_decode_dir(int ix, int iy, int iz) {
    return (float3)((float)ix, (float)iy, (float)iz) / BG_DIR_SCALE;
}

// ---------------------------------------------------------------------------
// Vigor — grid-participation filter.
//
// Interior tree nodes re-enter the uniform grid (and hence attract's search
// space) on a duty cycle keyed by their bifurcation depth. Depth 0 every
// frame, depth 1 every 2, depth 2 every 4, … capped at 2^depth_cap.
//
// `phase = depth * phase_stride` staggers which depth-N nodes appear on
// which frame, so populations don't pulse (all-in / all-out per period).
//
// Tips are exempt — the growth frontier is maximally vigorous by definition
// and always participates. Callers should test `is_tip` separately before
// invoking this helper.
//
// Both `grid_count` and `grid_scatter` MUST apply the same predicate with
// the same parameters — the scatter relies on offsets laid out by count;
// disagreement corrupts the grid.
// ---------------------------------------------------------------------------
inline bool bg_grid_eligible(int split_depth, int frame,
                             int depth_cap, int phase_stride) {
    int d      = min(split_depth, depth_cap);
    int period = 1 << d;
    int phase  = split_depth * phase_stride;
    return ((frame + phase) % period) == 0;
}


#define BG_DOMINANCE_SCALE 1000.0f


// ---------------------------------------------------------------------------
// Heightfield ground (optional). Kernels bind the 2D `height` layer as a
// native volume, read from a point kernel (see hou/scripts/ocl/refs/inputs.cl):
//   #bind volume height float input=1 read optional xformtovoxel resolution voxelsize noforcealign
// and sample it with  @height.sample2d(bg_hf_index(P, @height.xformtovoxel)).
// SOP -> index treats P as a ROW vector (verified against VEX volumesample,
// 2026-11-27: max diff 1.2e-4). The height doesn't depend on P.y.
// Assumes the standard heightfield orientation: ground in world XZ, up = +Y.
// ---------------------------------------------------------------------------
inline float2 bg_hf_index(float3 p, float16 m) {
    return (float2)(p.x * m.s0 + p.y * m.s4 + p.z * m.s8 + m.sc,
                    p.x * m.s1 + p.y * m.s5 + p.z * m.s9 + m.sd);
}

// Is the index (from bg_hf_index) over the terrain? sample2d clamps outside, which
// would extend the border forever; callers skip the ground when this is false.
// xres / yres come from the `resolution` bind flag (@height.xres / @height.yres).
inline int bg_hf_inside(float2 idx, int xres, int yres) {
    return idx.x >= 0.0f && idx.y >= 0.0f && idx.x <= (float)xres && idx.y <= (float)yres;
}

// Signed distance to the ground, positive above, and the ground normal, from
// five bilinear heights: h at P, hx0 / hx1 at P -/+ d along world X, hz0 / hz1
// along world Z. First order: vertical gap divided by the slope factor,
// exact on planes, close near the surface (where collision and hugging act).
inline float bg_ground_sdf(float py, float h, float hx0, float hx1,
                           float hz0, float hz1, float d, float3 *n) {
    float gx  = (hx1 - hx0) / (2.0f * d);
    float gz  = (hz1 - hz0) / (2.0f * d);
    float inv = rsqrt(1.0f + gx * gx + gz * gz);
    *n = (float3)(-gx, 1.0f, -gz) * inv;
    return (py - h) * inv;
}


#endif // __BIOGROWTH_CL__
