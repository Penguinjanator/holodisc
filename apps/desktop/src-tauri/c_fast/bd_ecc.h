/*
 * bd_ecc.h — ISO/IEC 30190 GF(256) RS(248,216) LDC, RS(62,30) BIS,
 * CRC-32 EDC (0x80000011), and GF(2) EDC bridge solver.
 *
 * Ported from RayInk (https://github.com/r-value/RayInk)
 * Copyright (c) 2026 RayInk Contributors
 * Licensed under the MIT License.
 */

#ifndef HOLODISC_BD_ECC_H
#define HOLODISC_BD_ECC_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define BD_FRAME_BYTES       155
#define BD_FRAME_DATA_BITS   1240
#define BD_FRAME_IN_BITS     1268
#define BD_FRAME_CBS         1932
#define BD_SYNC_CBS          30
#define BD_DC_PER_FRAME      28
#define BD_BLOCK_CBS         69
#define BD_FRAMES            496
#define BD_FRAMES_PER_AU     31
#define BD_DESIGN_FRAMES     431
#define BD_TAIL_FRAMES       66      /* frames 430..495 */
#define BD_CLUSTER_CBS       958272  /* 1932 * 496 */
#define BD_RUN_IN_CBS        2760
#define BD_RUN_OUT_CBS       1104
#define BD_LINK_CBS          3864    /* 1104 + 2760 */
#define BD_RUB_CBS           962136  /* 958272 + 3864 */

#define BD_SECTOR_USER       2048
#define BD_SECTOR_BYTES      2052
#define BD_SECTORS           32
#define BD_CLUSTER_USER      65536   /* 2048 * 32 */
#define BD_DATA_BLOCK_BYTES  65664   /* 2052 * 32 */

#define BD_LDC_N             248
#define BD_LDC_K             216
#define BD_LDC_CW            304
#define BD_LDC_COLS          152
#define BD_BIS_N             62
#define BD_BIS_K             30
#define BD_BIS_CW            24

static inline int bd_dc_pos(int j) {
    return 25 + 46 * j;
}

static inline int bd_ldc_byte_pos(int v) {
    return v + v / 38;
}

static inline int bd_stream_of_data(int d) {
    return (d < 25) ? d : (d + 1 + (d - 25) / 45);
}

static inline void bd_ldc_pos(int n, int l, int *out_u, int *out_v) {
    *out_u = 2 * n + (l & 1);
    *out_v = (l / 2 + 3 * BD_LDC_COLS * 2 - 3 * n) % BD_LDC_COLS;
}

static inline void bd_db_pos(int k, int *out_u, int *out_v) {
    bd_ldc_pos(k % BD_LDC_K, k / BD_LDC_K, out_u, out_v);
}

static inline void bd_bis_pos(int n, int c, int *out_row, int *out_col) {
    int r = n / 2;
    int unit = (r + 64 - c / 3) % 8 + 8 * (n & 1);
    *out_row = BD_FRAMES_PER_AU * unit + r;
    *out_col = (c + r) % 3;
}

static inline void bd_af_pos(int m, int x, int *out_row, int *out_col) {
    int g = x / 3;
    *out_row = 2 * g + m / 8;
    *out_col = 3 * ((g + 16 - m) % 8) + (x % 3 + 3 - g) % 3;
}

/// ISO/IEC 30190 CRC-32 EDC (poly 0x80000011, MSB-first, init 0).
uint32_t bd_edc(const uint8_t *data, size_t len);

/// RS(248,216) systematic 32-byte parity over GF(256) poly 0x11D.
void bd_rs32_parity(const uint8_t *data, size_t len, uint8_t out_32[32]);

/// RS(9,5) systematic 4-byte parity over GF(256) poly 0x11D.
void bd_rs4_parity(const uint8_t *data, size_t len, uint8_t out_4[4]);

/// Compute the 3 BIS bytes for every frame [496][3] of the cluster starting at `psn`.
void bd_bis_cluster(uint32_t psn, uint8_t flags, uint8_t *out_bis_496x3);

/// User data [65536] -> scrambled data block stream [65664] (with CRC-32 EDC per sector).
void bd_scrambled_stream(const uint8_t *user_65536, uint32_t psn, uint8_t *out_stream_65664);

/// Scrambled stream [65664] -> LDC cluster row-major [496 * 152].
void bd_ldc_cluster(const uint8_t *stream_65664, uint8_t *out_ldc_496x152);

/// Merge LDC [496 * 152] and BIS [496 * 3] into ECC cluster rows [496 * 155].
void bd_merge_rows(const uint8_t *ldc_496x152, const uint8_t *bis_496x3, uint8_t *out_rows_496x155);

/// Full drive-side ECC encoding: user [65536] -> ECC cluster rows [496 * 155].
void bd_ecc_cluster(const uint8_t *user_65536, uint32_t psn, uint8_t flags, uint8_t *out_rows_496x155);

/// Inverse GF(2) EDC bridge solver: given wanted LDC rows (at least 432 * 152 bytes;
/// rows 0..430 are reproduced bit-for-bit; 4 fixer bytes per sector in row 431 are solved
/// so every sector's CRC-32 EDC lands exactly), writes 65536 user bytes.
void bd_solve_user(const uint8_t *ldc_wanted, uint32_t psn, uint8_t *out_user_65536);

/// Combined baseline Stage-2 ECC preparation: computes `out_user_65536` AND
/// `out_rows_tail` (66 * 155 bytes covering frames 430..495) in one pass.
void bd_prepare_user_and_tail(const uint8_t *ldc_base,
                              const uint8_t *bis_496x3,
                              uint32_t psn,
                              uint8_t *out_user_65536,
                              uint8_t *out_rows_tail_66x155);

/// Apply the 20-byte frame-0 bridge delta (`ldc[0..19]` XORed from 0) onto
/// baseline `user_65536` and `rows_tail_66x155` using precomputed GF(2) linear tables.
void bd_apply_bridge_delta_b20(const uint8_t b20[20],
                               uint8_t *user_65536,
                               uint8_t *rows_tail_66x155);

/// Helper for unit testing: expose `bd_db_pos` / `bd_ldc_pos` as non-inline C symbols.
void bd_db_pos_c(int k, int *out_u, int *out_v);
void bd_ldc_pos_c(int n, int l, int *out_u, int *out_v);

#ifdef __cplusplus
}
#endif

#endif /* HOLODISC_BD_ECC_H */
