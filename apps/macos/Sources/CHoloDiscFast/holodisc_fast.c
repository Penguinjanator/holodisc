#include "holodisc_fast.h"

#include <math.h>
#include <pthread.h>
#include <string.h>

#if defined(__aarch64__) || defined(__ARM_NEON)
#include <arm_neon.h>
#define HD_USE_NEON 1
#else
#define HD_USE_NEON 0
#endif

/* =========================================================================
 * ISO/IEC 30190 §13.4 LFSR Scrambler — 8-Way Parallel GF(2) Jump Tables
 * ========================================================================= */

static uint16_t g_step8_hi[256];
static uint16_t g_step8_lo[256];
static uint16_t g_step256_hi[256];
static uint16_t g_step256_lo[256];
static pthread_once_t g_lfsr_once = PTHREAD_ONCE_INIT;

static inline uint16_t lfsr_step1(uint16_t state) {
    uint32_t s = (uint32_t)state;
    uint32_t fb = ((s >> 15) ^ (s >> 14) ^ (s >> 12) ^ (s >> 3)) & 1u;
    return (uint16_t)((s << 1) | fb);
}

static void lfsr_init_tables(void) {
    for (int i = 0; i < 256; i++) {
        uint16_t h = (uint16_t)(i << 8);
        uint16_t l = (uint16_t)i;
        for (int b = 0; b < 8; b++) {
            h = lfsr_step1(h);
            l = lfsr_step1(l);
        }
        g_step8_hi[i] = h;
        g_step8_lo[i] = l;
    }
    for (int i = 0; i < 256; i++) {
        uint16_t h = (uint16_t)(i << 8);
        uint16_t l = (uint16_t)i;
        for (int k = 0; k < 256; k++) {
            h = g_step8_hi[h >> 8] ^ g_step8_lo[h & 0xFFu];
            l = g_step8_hi[l >> 8] ^ g_step8_lo[l & 0xFFu];
        }
        g_step256_hi[i] = h;
        g_step256_lo[i] = l;
    }
}

void hd_sector_keystream_fast(uint32_t psn, uint8_t *out_2052) {
    pthread_once(&g_lfsr_once, lfsr_init_tables);

    uint16_t s0 = (uint16_t)(0x8000u | ((psn >> 5) & 0x7FFFu));
    uint16_t s1 = g_step256_hi[s0 >> 8] ^ g_step256_lo[s0 & 0xFFu];
    uint16_t s2 = g_step256_hi[s1 >> 8] ^ g_step256_lo[s1 & 0xFFu];
    uint16_t s3 = g_step256_hi[s2 >> 8] ^ g_step256_lo[s2 & 0xFFu];
    uint16_t s4 = g_step256_hi[s3 >> 8] ^ g_step256_lo[s3 & 0xFFu];
    uint16_t s5 = g_step256_hi[s4 >> 8] ^ g_step256_lo[s4 & 0xFFu];
    uint16_t s6 = g_step256_hi[s5 >> 8] ^ g_step256_lo[s5 & 0xFFu];
    uint16_t s7 = g_step256_hi[s6 >> 8] ^ g_step256_lo[s6 & 0xFFu];

    const uint16_t *hi = g_step8_hi;
    const uint16_t *lo = g_step8_lo;

    for (int i = 0; i < 256; i++) {
        out_2052[i +    0] = (uint8_t)s0; s0 = hi[s0 >> 8] ^ lo[s0 & 0xFFu];
        out_2052[i +  256] = (uint8_t)s1; s1 = hi[s1 >> 8] ^ lo[s1 & 0xFFu];
        out_2052[i +  512] = (uint8_t)s2; s2 = hi[s2 >> 8] ^ lo[s2 & 0xFFu];
        out_2052[i +  768] = (uint8_t)s3; s3 = hi[s3 >> 8] ^ lo[s3 & 0xFFu];
        out_2052[i + 1024] = (uint8_t)s4; s4 = hi[s4 >> 8] ^ lo[s4 & 0xFFu];
        out_2052[i + 1280] = (uint8_t)s5; s5 = hi[s5 >> 8] ^ lo[s5 & 0xFFu];
        out_2052[i + 1536] = (uint8_t)s6; s6 = hi[s6 >> 8] ^ lo[s6 & 0xFFu];
        out_2052[i + 1792] = (uint8_t)s7; s7 = hi[s7 >> 8] ^ lo[s7 & 0xFFu];
    }

    for (int i = 2048; i < HD_DATA_FRAME_BYTES; i++) {
        out_2052[i] = (uint8_t)s7;
        s7 = hi[s7 >> 8] ^ lo[s7 & 0xFFu];
    }
}

/* =========================================================================
 * ARM NEON Cluster XOR & Constant Fill Kernels
 * ========================================================================= */

void hd_xor_cluster_neon(uint8_t *dst_65536,
                         const uint8_t *plain_65536,
                         const uint8_t *key_2048,
                         uint32_t holo_sector_mask) {
    if (holo_sector_mask == 0u) return;

    for (uint32_t s = 0; s < HD_SECTORS_PER_CLUSTER; s++) {
        if (!((holo_sector_mask >> s) & 1u)) continue;
        uint8_t *d = dst_65536 + (size_t)s * HD_BYTES_PER_SECTOR;
        const uint8_t *p = plain_65536 + (size_t)s * HD_BYTES_PER_SECTOR;
        const uint8_t *k = key_2048;

#if HD_USE_NEON
        for (size_t o = 0; o < HD_BYTES_PER_SECTOR; o += 64) {
            uint8x16_t p0 = vld1q_u8(p + o +  0);
            uint8x16_t p1 = vld1q_u8(p + o + 16);
            uint8x16_t p2 = vld1q_u8(p + o + 32);
            uint8x16_t p3 = vld1q_u8(p + o + 48);

            uint8x16_t k0 = vld1q_u8(k + o +  0);
            uint8x16_t k1 = vld1q_u8(k + o + 16);
            uint8x16_t k2 = vld1q_u8(k + o + 32);
            uint8x16_t k3 = vld1q_u8(k + o + 48);

            vst1q_u8(d + o +  0, veorq_u8(p0, k0));
            vst1q_u8(d + o + 16, veorq_u8(p1, k1));
            vst1q_u8(d + o + 32, veorq_u8(p2, k2));
            vst1q_u8(d + o + 48, veorq_u8(p3, k3));
        }
#else
        for (size_t o = 0; o < HD_BYTES_PER_SECTOR; o += 8) {
            uint64_t pv, kv, dv;
            memcpy(&pv, p + o, 8);
            memcpy(&kv, k + o, 8);
            dv = pv ^ kv;
            memcpy(d + o, &dv, 8);
        }
#endif
    }
}

void hd_fill_constant_cluster_neon(uint8_t *dst_65536,
                                   uint8_t fill_byte,
                                   const uint8_t *key_2048,
                                   uint32_t holo_sector_mask) {
    if (holo_sector_mask == 0u) return;

    uint8_t sector_buf[HD_BYTES_PER_SECTOR] __attribute__((aligned(16)));

#if HD_USE_NEON
    uint8x16_t vfill = vdupq_n_u8(fill_byte);
    for (size_t o = 0; o < HD_BYTES_PER_SECTOR; o += 64) {
        uint8x16_t k0 = vld1q_u8(key_2048 + o +  0);
        uint8x16_t k1 = vld1q_u8(key_2048 + o + 16);
        uint8x16_t k2 = vld1q_u8(key_2048 + o + 32);
        uint8x16_t k3 = vld1q_u8(key_2048 + o + 48);

        vst1q_u8(sector_buf + o +  0, veorq_u8(vfill, k0));
        vst1q_u8(sector_buf + o + 16, veorq_u8(vfill, k1));
        vst1q_u8(sector_buf + o + 32, veorq_u8(vfill, k2));
        vst1q_u8(sector_buf + o + 48, veorq_u8(vfill, k3));
    }
#else
    uint64_t fill64 = (uint64_t)fill_byte * 0x0101010101010101ULL;
    for (size_t o = 0; o < HD_BYTES_PER_SECTOR; o += 8) {
        uint64_t kv, dv;
        memcpy(&kv, key_2048 + o, 8);
        dv = fill64 ^ kv;
        memcpy(sector_buf + o, &dv, 8);
    }
#endif

    for (uint32_t s = 0; s < HD_SECTORS_PER_CLUSTER; s++) {
        if (!((holo_sector_mask >> s) & 1u)) continue;
        memcpy(dst_65536 + (size_t)s * HD_BYTES_PER_SECTOR, sector_buf, HD_BYTES_PER_SECTOR);
    }
}

static inline void hd_fill_plain_neon(uint8_t *plain_65536,
                                      uint8_t fill_byte,
                                      uint32_t holo_sector_mask) {
    if (holo_sector_mask == 0xFFFFFFFFu) {
#if HD_USE_NEON
        uint8x16_t v = vdupq_n_u8(fill_byte);
        for (size_t o = 0; o < HD_CLUSTER_BYTES; o += 64) {
            vst1q_u8(plain_65536 + o +  0, v);
            vst1q_u8(plain_65536 + o + 16, v);
            vst1q_u8(plain_65536 + o + 32, v);
            vst1q_u8(plain_65536 + o + 48, v);
        }
#else
        memset(plain_65536, fill_byte, HD_CLUSTER_BYTES);
#endif
        return;
    }

    for (uint32_t s = 0; s < HD_SECTORS_PER_CLUSTER; s++) {
        if (!((holo_sector_mask >> s) & 1u)) continue;
        uint8_t *d = plain_65536 + (size_t)s * HD_BYTES_PER_SECTOR;
#if HD_USE_NEON
        uint8x16_t v = vdupq_n_u8(fill_byte);
        for (size_t o = 0; o < HD_BYTES_PER_SECTOR; o += 64) {
            vst1q_u8(d + o +  0, v);
            vst1q_u8(d + o + 16, v);
            vst1q_u8(d + o + 32, v);
            vst1q_u8(d + o + 48, v);
        }
#else
        memset(d, fill_byte, HD_BYTES_PER_SECTOR);
#endif
    }
}

/* =========================================================================
 * Per-Cluster Quadratic Spiral Expansion
 * ========================================================================= */

void hd_spiral_eval_offset(double r0_c,
                           double theta0_c,
                           double spiral_r0,
                           double spiral_r1,
                           double spiral_b,
                           double arc_delta_mm,
                           double *out_r,
                           double *out_theta) {
    const double inv_r = 1.0 / sqrt(r0_c * r0_c + spiral_b * spiral_b);
    const double inv_r2 = inv_r * inv_r;
    const double inv_r4 = inv_r2 * inv_r2;
    const double dr1 = spiral_b * inv_r;
    const double dr2 = -0.5 * spiral_b * spiral_b * r0_c * inv_r4;
    const double dth1 = -inv_r;
    const double dth2 = 0.5 * spiral_b * r0_c * inv_r4;

    double r = r0_c + arc_delta_mm * (dr1 + arc_delta_mm * dr2);
    double theta;
    if (r >= spiral_r1) {
        r = spiral_r1;
        theta = -(r - spiral_r0) / spiral_b;
    } else if (r <= spiral_r0) {
        r = spiral_r0;
        theta = -(r - spiral_r0) / spiral_b;
    } else {
        theta = theta0_c + arc_delta_mm * (dth1 + arc_delta_mm * dth2);
    }
    *out_r = r;
    *out_theta = theta;
}

/* =========================================================================
 * Tight Scatter & Span Fill Helpers
 * ========================================================================= */

static inline void hd_scatter_const(uint8_t * __restrict plain,
                                    const uint16_t * __restrict offs,
                                    int32_t k0,
                                    int32_t k1,
                                    uint8_t byte_val) {
    int32_t k = k0;
    for (; k + 3 < k1; k += 4) {
        plain[offs[k + 0]] = byte_val;
        plain[offs[k + 1]] = byte_val;
        plain[offs[k + 2]] = byte_val;
        plain[offs[k + 3]] = byte_val;
    }
    for (; k < k1; k++) {
        plain[offs[k]] = byte_val;
    }
}

static inline void hd_fill_span(const hd_cluster_plan_t * __restrict plan,
                                int32_t cell,
                                uint8_t kind,
                                const uint16_t * __restrict offs,
                                int32_t k0,
                                int32_t k1,
                                uint32_t holo_sector_mask,
                                int all_holo,
                                uint8_t * __restrict plain,
                                uint32_t * __restrict err_acc_ptr,
                                double * __restrict anim_err) {
    switch (kind) {
    case HD_CELL_CONST_BYTE: {
        hd_scatter_const(plain, offs, k0, k1, plan->cell_byte[cell]);
        return;
    }
    case HD_CELL_DITHER_SINGLE: {
        const uint8_t cbyte = plan->cell_byte[cell];
        const uint8_t filler = plan->filler;
        const uint32_t step = plan->cell_step[cell];
        uint32_t acc = *err_acc_ptr;
        if (all_holo) {
            for (int32_t k = k0; k < k1; k++) {
                uint32_t next = acc + step;
                plain[offs[k]] = (next < acc) ? cbyte : filler;
                acc = next;
            }
        } else {
            for (int32_t k = k0; k < k1; k++) {
                uint16_t idx = offs[k];
                if (!((holo_sector_mask >> (idx >> 11)) & 1u)) continue;
                uint32_t next = acc + step;
                plain[idx] = (next < acc) ? cbyte : filler;
                acc = next;
            }
        }
        *err_acc_ptr = acc;
        return;
    }
    case HD_CELL_CONST_MULTI: {
        const uint8_t *pat = plan->carrier_pool + plan->cell_carrier_offset[cell];
        const uint32_t plen = (uint32_t)plan->cell_carrier_len[cell];
        if (plen == 0u) return;
        uint32_t p = (uint32_t)k0 % plen;
        for (int32_t k = k0; k < k1; k++) {
            plain[offs[k]] = pat[p];
            if (++p == plen) p = 0u;
        }
        return;
    }
    case HD_CELL_DITHER_MULTI: {
        const uint8_t *pat = plan->carrier_pool + plan->cell_carrier_offset[cell];
        const uint32_t plen = (uint32_t)plan->cell_carrier_len[cell];
        if (plen == 0u) return;
        const uint32_t step = plan->cell_step[cell];
        uint32_t acc = *err_acc_ptr;
        int32_t k = k0;
        if (all_holo) {
            while (k < k1) {
                int32_t run = (int32_t)plen;
                if (k + run > k1) run = k1 - k;
                uint32_t next = acc + step;
                if (next < acc) {
                    for (int32_t j = 0; j < run; j++) {
                        plain[offs[k + j]] = pat[j];
                    }
                }
                acc = next;
                k += run;
            }
        } else {
            while (k < k1) {
                int32_t run = (int32_t)plen;
                if (k + run > k1) run = k1 - k;
                uint32_t next = acc + step;
                if (next < acc) {
                    for (int32_t j = 0; j < run; j++) {
                        uint16_t idx = offs[k + j];
                        if ((holo_sector_mask >> (idx >> 11)) & 1u) {
                            plain[idx] = pat[j];
                        }
                    }
                }
                acc = next;
                k += run;
            }
        }
        *err_acc_ptr = acc;
        return;
    }
    case HD_CELL_ANIM: {
        uint16_t pat_id = plan->anim_pattern_index[cell];
        if (pat_id == 0u || (int32_t)pat_id >= plan->anim_pattern_count) return;
        const int32_t stride = plan->anim_carrier_count;
        const int32_t ac = stride > 64 ? 64 : stride;
        const float *w = plan->anim_pattern_weights + (size_t)pat_id * (size_t)stride;
        const uint8_t filler = plan->filler;
        /* Coherent grating bursts of 28 bytes (~25 µm, >= 4 full periods even
         * for 7-byte 7T 1-7PP motifs) preserve sharp Bragg tilt separation
         * while keeping exact sigma-delta DC conservation of w[j]. */
        static const int32_t HD_ANIM_BURST_BYTES = 28;
        int32_t k = k0;
        while (k < k1) {
            const int32_t rem = k1 - k;
            const int32_t step = rem < HD_ANIM_BURST_BYTES ? rem : HD_ANIM_BURST_BYTES;
            const double dstep = (double)step;
            int32_t pick = -1;
            double best = 0.5 * dstep;
            for (int32_t j = 0; j < ac; j++) {
                double e = anim_err[j] + dstep * (double)w[j];
                anim_err[j] = e;
                if (e >= best) {
                    best = e;
                    pick = j;
                }
            }
            if (pick >= 0) {
                anim_err[pick] -= dstep;
                const uint16_t plen = plan->anim_carrier_lens[pick];
                const uint8_t *pat = plan->anim_carrier_pool + plan->anim_carrier_offsets[pick];
                if (plen <= 1u) {
                    const uint8_t cb = (plen == 1u) ? pat[0] : filler;
                    if (all_holo) {
                        for (int32_t o = 0; o < step; o++) {
                            plain[offs[k + o]] = cb;
                        }
                    } else {
                        for (int32_t o = 0; o < step; o++) {
                            uint16_t idx = offs[k + o];
                            if ((holo_sector_mask >> (idx >> 11)) & 1u) plain[idx] = cb;
                        }
                    }
                } else {
                    uint32_t p = (uint32_t)k % (uint32_t)plen;
                    if (all_holo) {
                        for (int32_t o = 0; o < step; o++) {
                            plain[offs[k + o]] = pat[p];
                            if (++p == (uint32_t)plen) p = 0u;
                        }
                    } else {
                        for (int32_t o = 0; o < step; o++) {
                            uint16_t idx = offs[k + o];
                            if ((holo_sector_mask >> (idx >> 11)) & 1u) plain[idx] = pat[p];
                            if (++p == (uint32_t)plen) p = 0u;
                        }
                    }
                }
            } else {
                if (all_holo) {
                    for (int32_t o = 0; o < step; o++) {
                        plain[offs[k + o]] = filler;
                    }
                } else {
                    for (int32_t o = 0; o < step; o++) {
                        uint16_t idx = offs[k + o];
                        if ((holo_sector_mask >> (idx >> 11)) & 1u) plain[idx] = filler;
                    }
                }
            }
            k += step;
        }
        return;
    }
    default:
        return;
    }
}

/* =========================================================================
 * Main Per-Cluster Design + Scramble Entry Point
 * ========================================================================= */

void hd_design_and_scramble_cluster_neon(const hd_cluster_plan_t *plan,
                                         uint32_t cluster_index,
                                         uint32_t first_psn,
                                         double r0_c,
                                         double theta0_c,
                                         uint32_t holo_sector_mask,
                                         uint8_t *scratch_plain_65536,
                                         uint8_t *dst_65536) {
    if (holo_sector_mask == 0u) return;

    uint8_t key[HD_DATA_FRAME_BYTES] __attribute__((aligned(16)));
    hd_sector_keystream_fast(first_psn, key);

    const double b = plan->spiral_b;
    const double inv_r = 1.0 / sqrt(r0_c * r0_c + b * b);
    const double inv_r2 = inv_r * inv_r;
    const double inv_r4 = inv_r2 * inv_r2;
    const double dr1 = b * inv_r;
    const double dr2 = -0.5 * b * b * r0_c * inv_r4;
    const double dth1 = -inv_r;
    const double dth2 = 0.5 * b * r0_c * inv_r4;

    const double r_min = plan->r_min;
    const double r_max = plan->r_max;
    const double max_r_design = r_max - 1e-9;
    const int32_t radial_bins = plan->radial_bins;
    const int32_t angular_bins = plan->angular_bins;
    if (radial_bins <= 0 || angular_bins <= 0 || r_max <= r_min) return;
    const double r_span_inv = (double)radial_bins / (r_max - r_min);
    const uint8_t filler = plan->filler;

    /* Ultra-fast uniform-row / out-of-band check across the cluster span */
    {
        const double ds_first = plan->frame_base_arc_mm[0];
        const double ds_last  = plan->frame_base_arc_mm[HD_RECORDING_FRAMES - 1];
        double r_first = r0_c + ds_first * (dr1 + ds_first * dr2);
        double r_last  = r0_c + ds_last  * (dr1 + ds_last  * dr2);
        if (r_first < plan->spiral_r0) r_first = plan->spiral_r0;
        if (r_first > plan->spiral_r1) r_first = plan->spiral_r1;
        if (r_last  < plan->spiral_r0) r_last  = plan->spiral_r0;
        if (r_last  > plan->spiral_r1) r_last  = plan->spiral_r1;

        if (r_last < plan->covered_lo || r_first > plan->covered_hi) {
            hd_fill_constant_cluster_neon(dst_65536, filler, key, holo_sector_mask);
            return;
        }
        if (r_first >= plan->covered_lo && r_last <= plan->covered_hi) {
            double rd_first = plan->r_design_offset + r_first * plan->r_design_scale;
            double rd_last  = plan->r_design_offset + r_last  * plan->r_design_scale;
            if (rd_last < r_min) {
                hd_fill_constant_cluster_neon(dst_65536, filler, key, holo_sector_mask);
                return;
            }
            if (rd_first >= r_min) {
                if (rd_first > max_r_design) rd_first = max_r_design;
                if (rd_last  > max_r_design) rd_last  = max_r_design;
                int32_t ri_first = (int32_t)((rd_first - r_min) * r_span_inv);
                int32_t ri_last  = (int32_t)((rd_last  - r_min) * r_span_inv);
                if (ri_first < 0) ri_first = 0;
                if (ri_first >= radial_bins) ri_first = radial_bins - 1;
                if (ri_last < 0) ri_last = 0;
                if (ri_last >= radial_bins) ri_last = radial_bins - 1;

                int16_t u0 = plan->row_uniform_byte[ri_first];
                if (u0 >= 0) {
                    int uniform = 1;
                    for (int32_t ri = ri_first + 1; ri <= ri_last; ri++) {
                        if (plan->row_uniform_byte[ri] != u0) {
                            uniform = 0;
                            break;
                        }
                    }
                    if (uniform) {
                        hd_fill_constant_cluster_neon(dst_65536, (uint8_t)u0, key, holo_sector_mask);
                        return;
                    }
                }
            }
        }
    }

    /* Non-uniform cluster: pre-fill active sectors with filler via NEON */
    hd_fill_plain_neon(scratch_plain_65536, filler, holo_sector_mask);

    static const double TWO_PI     = 6.283185307179586476925286766559;
    static const double INV_TWO_PI = 0.15915494309189533576888376337251;
    const double bins_per_rad = (double)angular_bins * INV_TWO_PI;
    const int all_holo = (holo_sector_mask == 0xFFFFFFFFu);

    double theta0_c_mod = theta0_c - TWO_PI * floor(theta0_c * INV_TWO_PI);
    if (theta0_c_mod < 0.0) theta0_c_mod += TWO_PI;
    if (theta0_c_mod >= TWO_PI) theta0_c_mod -= TWO_PI;

    /* Deterministic Golden-Ratio R1 per-cluster error seed (100% independent) */
    double seed_frac = fmod((double)cluster_index * 0.6180339887498949, 1.0);
    if (seed_frac < 0.0) seed_frac += 1.0;
    uint32_t err_acc = (uint32_t)(seed_frac * 4294967296.0);

    double anim_err[64];
    if (plan->has_animation) {
        int32_t ac = plan->anim_carrier_count;
        if (ac > 64) ac = 64;
        for (int32_t j = 0; j < ac; j++) {
            double sf = fmod((double)((uint64_t)cluster_index * (uint64_t)ac + (uint64_t)j) * 0.6180339887498949, 1.0);
            if (sf < 0.0) sf += 1.0;
            anim_err[j] = (sf - 0.5) * 28.0;
        }
    }

    const int32_t  *frame_start      = plan->frame_start;
    const double   *frame_base_arc   = plan->frame_base_arc_mm;
    const double   *frame_first_bit  = plan->frame_first_bit;
    const double   *frame_last_bit   = plan->frame_last_bit;
    const uint16_t *payload_offsets  = plan->payload_offsets;
    const double   *bit_in_frame     = plan->bit_in_frame;
    const uint8_t  *cell_kind        = plan->cell_kind;
    const int16_t  *row_uniform_byte = plan->row_uniform_byte;

    for (int32_t f = 0; f < HD_RECORDING_FRAMES; f++) {
        const double ds = frame_base_arc[f];
        double r_phys = r0_c + ds * (dr1 + ds * dr2);
        double d_theta;
        if (r_phys >= plan->spiral_r1) {
            r_phys = plan->spiral_r1;
            d_theta = -(r_phys - r0_c) / b;
        } else if (r_phys <= plan->spiral_r0) {
            r_phys = plan->spiral_r0;
            d_theta = -(r_phys - r0_c) / b;
        } else {
            d_theta = ds * (dth1 + ds * dth2);
        }

        if (r_phys < plan->covered_lo || r_phys > plan->covered_hi) {
            continue;
        }
        double r_design = plan->r_design_offset + r_phys * plan->r_design_scale;
        if (r_design > max_r_design) r_design = max_r_design;
        if (r_design < r_min) {
            continue;
        }

        int32_t ri = (int32_t)((r_design - r_min) * r_span_inv);
        if (ri >= radial_bins) ri = radial_bins - 1;
        if (ri < 0) ri = 0;

        int16_t ubyte = row_uniform_byte[ri];
        if (ubyte >= 0) {
            if ((uint8_t)ubyte == filler) continue;
            int32_t fs = frame_start[f];
            int32_t fe = frame_start[f + 1];
            hd_scatter_const(scratch_plain_65536, payload_offsets + fs, 0, fe - fs, (uint8_t)ubyte);
            continue;
        }

        double theta0 = theta0_c_mod + d_theta;
        if (theta0 < 0.0) {
            theta0 += TWO_PI;
            if (theta0 < 0.0) {
                theta0 -= TWO_PI * floor(theta0 * INV_TWO_PI);
            }
        } else if (theta0 >= TWO_PI) {
            theta0 -= TWO_PI;
        }

        const double denom_r = r_phys > 1.0 ? r_phys : 1.0;
        const double d_bin_per_bit = -(HD_CHANNEL_BIT_LENGTH_MM / denom_r) * bins_per_rad;
        const double bin0 = theta0 * bins_per_rad;
        const int32_t row_base = ri * angular_bins;

        const int32_t b_first = (int32_t)floor(bin0 + frame_first_bit[f] * d_bin_per_bit);
        const int32_t b_last  = (int32_t)floor(bin0 + frame_last_bit[f]  * d_bin_per_bit);

        const int32_t f_start = frame_start[f];
        const int32_t f_count = frame_start[f + 1] - f_start;
        const uint16_t *offs = payload_offsets + f_start;

        if (b_first == b_last) {
            int32_t ai = b_first;
            if (ai < 0) ai += angular_bins;
            if (ai >= angular_bins) ai = angular_bins - 1;
            if (ai < 0) ai = 0;
            const int32_t cell = row_base + ai;
            const uint8_t kind = cell_kind[cell];
            if (kind == HD_CELL_DARK) continue;
            hd_fill_span(plan, cell, kind, offs, 0, f_count, holo_sector_mask, all_holo,
                         scratch_plain_65536, &err_acc, anim_err);
        } else {
            const double *bits = bit_in_frame + f_start;
            int32_t k0 = 0;
            for (int32_t b_cur = b_first; b_cur >= b_last && k0 < f_count; b_cur--) {
                int32_t k1;
                if (b_cur == b_last) {
                    k1 = f_count;
                } else {
                    const double thresh = (double)b_cur;
                    int32_t lo = k0;
                    int32_t hi = f_count;
                    while (lo < hi) {
                        int32_t mid = lo + ((hi - lo) >> 1);
                        if (bin0 + bits[mid] * d_bin_per_bit >= thresh) {
                            lo = mid + 1;
                        } else {
                            hi = mid;
                        }
                    }
                    k1 = lo;
                }
                if (k1 > k0) {
                    int32_t ai = b_cur;
                    if (ai < 0) ai += angular_bins;
                    if (ai >= angular_bins) ai = angular_bins - 1;
                    if (ai < 0) ai = 0;
                    const int32_t cell = row_base + ai;
                    const uint8_t kind = cell_kind[cell];
                    if (kind != HD_CELL_DARK) {
                        hd_fill_span(plan, cell, kind, offs, k0, k1, holo_sector_mask, all_holo,
                                     scratch_plain_65536, &err_acc, anim_err);
                    }
                    k0 = k1;
                }
            }
        }
    }

    hd_xor_cluster_neon(dst_65536, scratch_plain_65536, key, holo_sector_mask);
}

/* =========================================================================
 * RayInk-Class 17PP Viterbi Trellis Cluster Synthesizer
 * (Track x Frame R2 area mixing + Azimuthal Cosine Pre-Warp + Phase Diversity)
 * ========================================================================= */

static pthread_key_t g_tls_planner_key;
static pthread_once_t g_tls_planner_once = PTHREAD_ONCE_INIT;

static void tls_planner_dtor(void *ptr) {
    if (ptr) bd_planner_destroy((bd_planner_t *)ptr);
}

static void tls_planner_key_init(void) {
    pthread_key_create(&g_tls_planner_key, tls_planner_dtor);
}

static bd_planner_t *get_thread_planner(void) {
    pthread_once(&g_tls_planner_once, tls_planner_key_init);
    bd_planner_t *pl = (bd_planner_t *)pthread_getspecific(g_tls_planner_key);
    if (!pl) {
        bd_lock_params_t lp = bd_lock_params_default();
        pl = bd_planner_create(&lp, 1);
        pthread_setspecific(g_tls_planner_key, pl);
    }
    return pl;
}

static inline uint32_t trellis_phase_hash(uint32_t a, uint32_t b, uint32_t c) {
    uint64_t x = ((uint64_t)a << 32) ^ ((uint64_t)b << 16) ^ (uint64_t)c;
    x ^= x >> 30;
    x *= 0xBF58476D1CE4E5B9ULL;
    x ^= x >> 27;
    x *= 0x94D049BB133111EBULL;
    x ^= x >> 31;
    return (uint32_t)x;
}

static inline double wrap_centered_rad(double x) {
    static const double TWO_PI = 6.283185307179586476925286766559;
    static const double PI     = 3.1415926535897932384626433832795;
    double w = fmod(x + PI, TWO_PI);
    if (w < 0.0) w += TWO_PI;
    return w - PI;
}

bd_plan_stats_t hd_trellis_design_cluster(const hd_cluster_plan_t *plan,
                                          uint32_t cluster_index,
                                          uint32_t first_psn,
                                          double r0_c,
                                          double theta0_c,
                                          uint32_t holo_sector_mask,
                                          uint8_t *scratch_user_65536,
                                          uint8_t *dst_65536) {
    bd_plan_stats_t empty_stats;
    memset(&empty_stats, 0, sizeof(empty_stats));
    if (holo_sector_mask == 0u || !plan) return empty_stats;
    if (plan->radial_bins <= 0 || plan->angular_bins <= 0 || plan->r_max <= plan->r_min) return empty_stats;

    bd_planner_t *pl = get_thread_planner();
    if (!pl) return empty_stats;
    uint8_t *target_buf = (holo_sector_mask == 0xFFFFFFFFu) ? dst_65536 : scratch_user_65536;

    const double dark_um = (plan->trellis_dark_period_um > 0.25) ? plan->trellis_dark_period_um : 0.4470;
    const int bg = (plan->trellis_block_group > 0) ? plan->trellis_block_group : 4;

    const double b = plan->spiral_b;
    const double inv_r = 1.0 / sqrt(r0_c * r0_c + b * b);
    const double inv_r2 = inv_r * inv_r;
    const double inv_r4 = inv_r2 * inv_r2;
    const double dr1 = b * inv_r;
    const double dr2 = -0.5 * b * b * r0_c * inv_r4;
    const double dth1 = -inv_r;
    const double dth2 = 0.5 * b * r0_c * inv_r4;

    const double r_min = plan->r_min;
    const double r_max = plan->r_max;
    const double max_r_design = r_max - 1e-9;
    const int32_t radial_bins = plan->radial_bins;
    const int32_t angular_bins = plan->angular_bins;
    if (radial_bins <= 0 || angular_bins <= 0 || r_max <= r_min) return empty_stats;
    const double r_span_inv = (double)radial_bins / (r_max - r_min);
    const uint8_t filler = plan->filler;

    /* Fast uniform dark-field cluster check (out-of-band or all touched rows uniform dark) */
    int cluster_all_dark = 0;
    {
        const double ds_first = plan->frame_base_arc_mm[0];
        const double ds_last  = plan->frame_base_arc_mm[BD_DESIGN_FRAMES - 1];
        double r_first = r0_c + ds_first * (dr1 + ds_first * dr2);
        double r_last  = r0_c + ds_last  * (dr1 + ds_last  * dr2);
        if (r_first < plan->spiral_r0) r_first = plan->spiral_r0;
        if (r_first > plan->spiral_r1) r_first = plan->spiral_r1;
        if (r_last  < plan->spiral_r0) r_last  = plan->spiral_r0;
        if (r_last  > plan->spiral_r1) r_last  = plan->spiral_r1;

        if (r_last < plan->covered_lo || r_first > plan->covered_hi) {
            cluster_all_dark = 1;
        } else if (r_first >= plan->covered_lo && r_last <= plan->covered_hi) {
            double rd_first = plan->r_design_offset + r_first * plan->r_design_scale;
            double rd_last  = plan->r_design_offset + r_last  * plan->r_design_scale;
            if (rd_last < r_min) {
                cluster_all_dark = 1;
            } else if (rd_first >= r_min) {
                if (rd_first > max_r_design) rd_first = max_r_design;
                if (rd_last  > max_r_design) rd_last  = max_r_design;
                int32_t ri0 = (int32_t)((rd_first - r_min) * r_span_inv);
                int32_t ri1 = (int32_t)((rd_last  - r_min) * r_span_inv);
                if (ri0 < 0) ri0 = 0;
                if (ri0 >= radial_bins) ri0 = radial_bins - 1;
                if (ri1 < 0) ri1 = 0;
                if (ri1 >= radial_bins) ri1 = radial_bins - 1;
                cluster_all_dark = 1;
                for (int32_t ri = ri0; ri <= ri1; ri++) {
                    if (plan->row_uniform_byte[ri] != (int16_t)filler) {
                        cluster_all_dark = 0;
                        break;
                    }
                }
            }
        }
    }

    if (cluster_all_dark) {
        bd_plan_stats_t st = bd_synthesize_uniform_cluster(pl, first_psn, 0, dark_um, 0, bg, target_buf);
        if (holo_sector_mask != 0xFFFFFFFFu) {
            for (uint32_t s = 0; s < HD_SECTORS_PER_CLUSTER; s++) {
                if ((holo_sector_mask >> s) & 1u) {
                    memcpy(dst_65536 + (size_t)s * HD_BYTES_PER_SECTOR,
                           scratch_user_65536 + (size_t)s * HD_BYTES_PER_SECTOR,
                           HD_BYTES_PER_SECTOR);
                }
            }
        }
        return st;
    }

    static const double TWO_PI     = 6.283185307179586476925286766559;
    static const double INV_TWO_PI = 0.15915494309189533576888376337251;
    static const double R2_A1      = 0.7548776662466927; /* 1 / phi_2 */
    static const double R2_A2      = 0.5698402909980532; /* 1 / phi_2^2 */
    const double bins_per_rad = (double)angular_bins * INV_TWO_PI;
    const int32_t ac = plan->anim_carrier_count;
    const double *periods_um = plan->anim_carrier_periods_um;

    uint8_t bis[BD_FRAMES * 3];
    bd_bis_cluster(first_psn, 0, bis);

    double dark_dp = 0.0745 / dark_um;
    int32_t dark_dbin = 0;
    double dark_dq = 0.0;
    bd_phase_bin(dark_dp, &dark_dbin, &dark_dq);

    bd_frame_job_t *jobs = bd_planner_jobs_buf(pl);
    for (int f = 0; f < BD_DESIGN_FRAMES; f++) {
        jobs[f].frame_no = f;
        jobs[f].bis[0] = bis[f * 3 + 0];
        jobs[f].bis[1] = bis[f * 3 + 1];
        jobs[f].bis[2] = bis[f * 3 + 2];

        const double ds = plan->frame_base_arc_mm[f];
        double r_phys = r0_c + ds * (dr1 + ds * dr2);
        double d_theta;
        if (r_phys >= plan->spiral_r1) {
            r_phys = plan->spiral_r1;
            d_theta = -(r_phys - r0_c) / b;
        } else if (r_phys <= plan->spiral_r0) {
            r_phys = plan->spiral_r0;
            d_theta = -(r_phys - r0_c) / b;
        } else {
            d_theta = ds * (dth1 + ds * dth2);
        }

        double dark_phase0 = fmod((double)f * (double)BD_FRAME_CBS * dark_dp, 1.0);
        int frame_dark = 0;
        int32_t ri = 0;
        if (r_phys < plan->covered_lo || r_phys > plan->covered_hi) {
            frame_dark = 1;
        } else {
            double r_design = plan->r_design_offset + r_phys * plan->r_design_scale;
            if (r_design > max_r_design) r_design = max_r_design;
            if (r_design < r_min) {
                frame_dark = 1;
            } else {
                ri = (int32_t)((r_design - r_min) * r_span_inv);
                if (ri >= radial_bins) ri = radial_bins - 1;
                if (ri < 0) ri = 0;
                if (plan->row_uniform_byte[ri] == (int16_t)filler) {
                    frame_dark = 1;
                }
            }
        }

        if (frame_dark) {
            for (int j = 0; j < BD_DC_PER_FRAME; j++) {
                jobs[f].blocks[j].phase_b = dark_phase0 + (double)(j * BD_BLOCK_CBS) * dark_dp;
                jobs[f].blocks[j].dphase = dark_dp;
                jobs[f].blocks[j].dbin = dark_dbin;
                jobs[f].blocks[j].dq = dark_dq;
            }
            continue;
        }

        double theta_unwrapped = theta0_c + d_theta;
        int64_t rev = (int64_t)floor(fabs(theta_unwrapped) * INV_TWO_PI);
        double theta0 = theta_unwrapped - TWO_PI * floor(theta_unwrapped * INV_TWO_PI);
        if (theta0 < 0.0) theta0 += TWO_PI;
        if (theta0 >= TWO_PI) theta0 -= TWO_PI;
        const double d_theta_per_cb = -HD_CHANNEL_BIT_LENGTH_MM / (r_phys > 1.0 ? r_phys : 1.0);
        const int32_t row_base = ri * angular_bins;

        for (int j0 = 0; j0 < BD_DC_PER_FRAME; j0 += bg) {
            int j1 = j0 + bg;
            if (j1 > BD_DC_PER_FRAME) j1 = BD_DC_PER_FRAME;
            double cb_mid = 0.5 * (double)(j0 + j1) * (double)BD_BLOCK_CBS;
            double th = theta0 + cb_mid * d_theta_per_cb;
            if (th < 0.0) th += TWO_PI;
            else if (th >= TWO_PI) th -= TWO_PI;

            int32_t ai = (int32_t)floor(th * bins_per_rad);
            if (ai < 0) ai += angular_bins;
            if (ai >= angular_bins) ai = angular_bins - 1;
            if (ai < 0) ai = 0;
            int32_t cell = row_base + ai;
            uint8_t kind = plan->cell_kind[cell];

            double lam0 = dark_um;
            if (kind == HD_CELL_ANIM && plan->has_animation && periods_um != NULL) {
                uint16_t pat_id = plan->anim_pattern_index[cell];
                if (pat_id > 0u && (int32_t)pat_id < plan->anim_pattern_count) {
                    const float *w = plan->anim_pattern_weights + (size_t)pat_id * (size_t)ac;
                    int64_t tang_slot = (int64_t)floor(th * INV_TWO_PI * 4096.0);
                    double u_raw = 0.5 + R2_A1 * (double)rev + R2_A2 * (double)tang_slot;
                    double u = u_raw - floor(u_raw);
                    double acc = 0.0;
                    for (int32_t cidx = 0; cidx < ac; cidx++) {
                        acc += (double)w[cidx];
                        if (u < acc) {
                            lam0 = periods_um[cidx];
                            break;
                        }
                    }
                }
            } else if (kind != HD_CELL_DARK) {
                lam0 = 0.894;
            }

            int is_dark = (lam0 <= dark_um + 0.005);
            double lam_eff = lam0;
            if (!is_dark && plan->stereo_cosine_warp) {
                double center_rad;
                if (plan->stereo_sector_count <= 1) {
                    center_rad = plan->stereo_sector_center_rad;
                } else {
                    double step = TWO_PI / (double)plan->stereo_sector_count;
                    double anchor = plan->stereo_sector_center_rad;
                    center_rad = anchor + floor((th - anchor) / step + 0.5) * step;
                }
                double d = wrap_centered_rad(th - center_rad);
                double cos_d = fabs(cos(d));
                double cos_min = 0.60;
                if (plan->stereo_max_base_period_um > 0.5) {
                    double lock_min = plan->stereo_max_base_period_um / 1.1920;
                    if (lock_min > cos_min) cos_min = lock_min;
                }
                if (cos_d < cos_min) cos_d = cos_min;
                lam_eff = lam0 / cos_d;
                if (plan->stereo_max_base_period_um < -0.5) {
                    if (lam_eff > 1.1920) {
                        /* Per-carrier no-alias warp: drop clipped outer carrier to dark rather than
                         * clamping onto an adjacent view's frequency and creating stereo ghosting. */
                        is_dark = 1;
                        lam_eff = dark_um;
                    } else {
                        /* Snap continuous warped frequency onto a 32-step geometric ladder (3.1% step,
                         * finer than 4.2% white-light FWHM) so all 8 full-band carriers stay 100%
                         * memo-resident across the full 25 GB disc without shard thrashing. */
                        if (lam_eff < 0.4470) lam_eff = 0.4470;
                        static const double LOG_MIN_UM = -0.8051966849621559; /* log(0.4470) */
                        static const double INV_LOG_SPAN = 1.0198066402190264; /* 1 / log(1.1920 / 0.4470) */
                        static const double LOG_STEP = 0.03163149576369322; /* log(1.1920 / 0.4470) / 31 */
                        int32_t qidx = (int32_t)llround((log(lam_eff) - LOG_MIN_UM) * INV_LOG_SPAN * 31.0);
                        if (qidx < 0) qidx = 0;
                        if (qidx > 31) qidx = 31;
                        lam_eff = exp(LOG_MIN_UM + (double)qidx * LOG_STEP);
                    }
                } else {
                    if (lam_eff < 0.2980) lam_eff = 0.2980;
                    if (lam_eff > 1.1920) lam_eff = 1.1920;
                }
            }

            int32_t dbin;
            double dq;
            double dp_exact = is_dark ? dark_dp : (0.0745 / lam_eff);
            if (is_dark) {
                dbin = dark_dbin;
                dq = dark_dq;
            } else {
                bd_phase_bin(dp_exact, &dbin, &dq);
            }

            double g_phi = is_dark
                ? (dark_phase0 + (double)(j0 * BD_BLOCK_CBS) * dark_dp)
                : ((double)(trellis_phase_hash(cluster_index, (uint32_t)f, (uint32_t)(j0 / bg)) & 7u) / 8.0);
            for (int j = j0; j < j1; j++) {
                jobs[f].blocks[j].phase_b = g_phi + (double)((j - j0) * BD_BLOCK_CBS) * dp_exact;
                jobs[f].blocks[j].dphase = dp_exact;
                jobs[f].blocks[j].dbin = dbin;
                jobs[f].blocks[j].dq = dq;
            }
        }
    }

    bd_plan_stats_t st = bd_plan_cluster_user(pl, jobs, first_psn, target_buf);
    if (holo_sector_mask != 0xFFFFFFFFu) {
        for (uint32_t s = 0; s < HD_SECTORS_PER_CLUSTER; s++) {
            if ((holo_sector_mask >> s) & 1u) {
                memcpy(dst_65536 + (size_t)s * HD_BYTES_PER_SECTOR,
                       scratch_user_65536 + (size_t)s * HD_BYTES_PER_SECTOR,
                       HD_BYTES_PER_SECTOR);
            }
        }
    }
    return st;
}

static inline void hd_spiral_point(const hd_cluster_plan_t *plan,
                                   double channel_bit,
                                   double *out_r,
                                   double *out_theta) {
    const double r0 = plan->spiral_r0;
    const double r1 = plan->spiral_r1;
    const double b  = plan->spiral_b;
    const double inner_prim = plan->spiral_inner_primitive;
    const double arc_mm = channel_bit * HD_CHANNEL_BIT_LENGTH_MM;
    double r = sqrt(r0 * r0 + 2.0 * b * arc_mm);
    for (int iter = 0; iter < 3; iter++) {
        double root = sqrt(r * r + b * b);
        double prim = (r * root + b * b * asinh(r / b)) / (2.0 * b);
        double f = prim - inner_prim - arc_mm;
        double d = root / b;
        r -= f / d;
    }
    if (r < r0) r = r0;
    if (r > r1) r = r1;
    *out_r = r;
    *out_theta = -(r - r0) / b;
}

void hd_worker_process_batch(const hd_cluster_plan_t *plan,
                             uint32_t start_cluster,
                             int32_t cluster_count,
                             uint32_t first_layer0_psn,
                             const uint32_t *holo_sector_masks,
                             int32_t *next_index_atomic,
                             int32_t chunk_stride,
                             uint8_t *scratch_plain_65536,
                             uint8_t *batch_dst) {
    const int32_t stride = chunk_stride > 0 ? chunk_stride : 1;
    while (1) {
        int32_t begin = __atomic_fetch_add(next_index_atomic, stride, __ATOMIC_RELAXED);
        if (begin >= cluster_count) break;
        int32_t end = begin + stride;
        if (end > cluster_count) end = cluster_count;
        for (int32_t i = begin; i < end; i++) {
            uint32_t mask = holo_sector_masks[i];
            if (mask == 0u) continue;
            uint32_t c = start_cluster + (uint32_t)i;
            double r0_c = 0.0, theta0_c = 0.0;
            hd_spiral_point(plan, (double)c * HD_CHANNEL_BITS_PER_RUB, &r0_c, &theta0_c);
            uint32_t psn = first_layer0_psn + c * HD_SECTORS_PER_CLUSTER;
            if (plan->use_viterbi_trellis) {
                hd_trellis_design_cluster(plan, c, psn, r0_c, theta0_c, mask,
                                          scratch_plain_65536,
                                          batch_dst + (size_t)i * HD_CLUSTER_BYTES);
            } else {
                hd_design_and_scramble_cluster_neon(plan, c, psn, r0_c, theta0_c, mask,
                                                    scratch_plain_65536,
                                                    batch_dst + (size_t)i * HD_CLUSTER_BYTES);
            }
        }
    }
}
