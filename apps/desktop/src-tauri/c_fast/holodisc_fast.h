#ifndef HOLODISC_FAST_H
#define HOLODISC_FAST_H

#include "bd_ecc.h"
#include "trellis_17pp.h"

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define HD_BYTES_PER_SECTOR      2048
#define HD_DATA_FRAME_BYTES      2052
#define HD_SECTORS_PER_CLUSTER   32
#define HD_CLUSTER_BYTES         65536
#define HD_RECORDING_FRAMES      432
#define HD_CHANNEL_BITS_PER_RUB  962136.0
#define HD_CHANNEL_BIT_LENGTH_MM 74.5e-6

/* Cell kind tags for precomputed HologramField LUT */
#define HD_CELL_DARK          0  /* always filler byte, no error advance */
#define HD_CELL_CONST_BYTE    1  /* always single carrier byte, no error advance */
#define HD_CELL_DITHER_SINGLE 2  /* fixed-point error diffusion with single carrier byte */
#define HD_CELL_CONST_MULTI   3  /* constant multi-byte carrier pattern */
#define HD_CELL_DITHER_MULTI  4  /* fixed-point error diffusion with multi-byte carrier */
#define HD_CELL_ANIM          5  /* tilt-animation multi-level error diffusion */

typedef struct {
    /* Pre-flattened BluRayPayloadLayout (process-wide immutable) */
    const int32_t  *frame_start;          /* [433] */
    const double   *frame_base_arc_mm;    /* [432] (2760 + f*1932 + 30) * 74.5e-6 */
    const double   *frame_first_bit;      /* [432] bitInFrame of first byte in frame */
    const double   *frame_last_bit;       /* [432] bitInFrame of last byte in frame */
    const uint16_t *payload_offsets;      /* [65536] */
    const double   *bit_in_frame;         /* [65536] */

    /* Precomputed HologramField cell LUTs */
    int32_t         radial_bins;
    int32_t         angular_bins;
    const uint8_t  *cell_kind;            /* [radial_bins * angular_bins] */
    const uint8_t  *cell_byte;            /* [radial_bins * angular_bins] */
    const uint32_t *cell_step;            /* [radial_bins * angular_bins] Q32 brightness */
    const uint32_t *cell_carrier_offset;  /* [radial_bins * angular_bins] optional */
    const uint16_t *cell_carrier_len;     /* [radial_bins * angular_bins] optional */
    const uint8_t  *carrier_pool;         /* flattened multi-byte carrier bytes, optional */
    const int16_t  *row_uniform_byte;     /* [radial_bins], >= 0 if uniform constant row, else -1 */

    /* Optional tilt-animation tables (NULL when static) */
    int32_t         has_animation;
    int32_t         anim_carrier_count;
    int32_t         anim_pattern_count;
    const uint16_t *anim_pattern_index;   /* [radial_bins * angular_bins] */
    const float    *anim_pattern_weights; /* [anim_pattern_count * anim_carrier_count] */
    const uint32_t *anim_carrier_offsets; /* [anim_carrier_count] */
    const uint16_t *anim_carrier_lens;    /* [anim_carrier_count] */
    const uint8_t  *anim_carrier_pool;

    /* Spiral & radial mapping scalars */
    double          spiral_r0;
    double          spiral_r1;
    double          spiral_b;
    double          spiral_inner_primitive;
    double          covered_lo;
    double          covered_hi;
    double          r_min;
    double          r_max;
    double          r_design_scale;       /* 1.0 for exact 1:1 direct physical */
    double          r_design_offset;      /* 0.0 for exact 1:1 direct physical */
    uint8_t         filler;

    /* RayInk-class 17PP Viterbi trellis synthesis path */
    int32_t         use_viterbi_trellis;
    const double   *anim_carrier_periods_um; /* [anim_carrier_count] exact period in um */
    int32_t         stereo_cosine_warp;      /* 1 = azimuthal cosine pre-warp */
    int32_t         stereo_sector_count;     /* 1 = uprightTopArc, N = sectorUpright(N) */
    double          stereo_sector_center_rad;/* pi/2 for uprightTopArc */
    double          trellis_dark_period_um;  /* deep-UV dark field (e.g. 0.3315 um = 4.45T or 0.4470 um = 6.00T) */
    int32_t         trellis_block_group;     /* 4 DC blocks = 20.6 um phase diversity */
    double          stereo_max_base_period_um; /* >0: ratio-lock cos(d) floor; <0: per-carrier no-alias drop (>1.192um -> dark) */
} hd_cluster_plan_t;

/// Fast 8-way GF(2) table-driven ISO/IEC 30190 §13.4 LFSR keystream.
/// Writes 2052 bytes matching BDChannel.sectorKeystream(psn:) bit-for-bit.
void hd_sector_keystream_fast(uint32_t psn, uint8_t *out_2052);

/// 4x-unrolled 128-bit ARM NEON (with portable scalar fallback) XOR of
/// plain_65536 ^ key_2048 -> dst_65536 across all active hologram sectors.
void hd_xor_cluster_neon(uint8_t *dst_65536,
                         const uint8_t *plain_65536,
                         const uint8_t *key_2048,
                         uint32_t holo_sector_mask);

/// XOR fill_byte with key_2048 once into a 2048-byte stack buffer via NEON
/// and memcpy into every active hologram sector of dst_65536.
void hd_fill_constant_cluster_neon(uint8_t *dst_65536,
                                   uint8_t fill_byte,
                                   const uint8_t *key_2048,
                                   uint32_t holo_sector_mask);

/// Per-cluster linearized + quadratic spiral evaluation at offset arc_delta_mm
/// from cluster start (r0_c, theta0_c).
void hd_spiral_eval_offset(double r0_c,
                           double theta0_c,
                           double spiral_r0,
                           double spiral_r1,
                           double spiral_b,
                           double arc_delta_mm,
                           double *out_r,
                           double *out_theta);

/// Design and scramble one 64 KiB BD-R hologram cluster directly into dst_65536.
void hd_design_and_scramble_cluster_neon(const hd_cluster_plan_t *plan,
                                         uint32_t cluster_index,
                                         uint32_t first_psn,
                                         double r0_c,
                                         double theta0_c,
                                         uint32_t holo_sector_mask,
                                         uint8_t *scratch_plain_65536,
                                         uint8_t *dst_65536);

/// Synthesize one 64 KiB BD-R cluster using the 17PP Viterbi trellis + active DC lock (g_m=3),
/// Track x Frame R2 area mixing, azimuthal cosine pre-warp, tangential phase diversity,
/// and GF(2) EDC bridge.
bd_plan_stats_t hd_trellis_design_cluster(const hd_cluster_plan_t *plan,
                                          uint32_t cluster_index,
                                          uint32_t first_psn,
                                          double r0_c,
                                          double theta0_c,
                                          uint32_t holo_sector_mask,
                                          uint8_t *scratch_user_65536,
                                          uint8_t *dst_65536);

/// Work-stealing worker entry point for a batch of clusters.
/// Multiple threads call this concurrently with a shared `next_index_atomic`
/// (initialized to 0) and per-worker 64 KiB `scratch_plain_65536`.
void hd_worker_process_batch(const hd_cluster_plan_t *plan,
                             uint32_t start_cluster,
                             int32_t cluster_count,
                             uint32_t first_layer0_psn,
                             const uint32_t *holo_sector_masks,
                             int32_t *next_index_atomic,
                             int32_t chunk_stride,
                             uint8_t *scratch_plain_65536,
                             uint8_t *batch_dst);

#ifdef __cplusplus
}
#endif

#endif /* HOLODISC_FAST_H */
