/*
 * bd_ecc.c — ISO/IEC 30190 GF(256) RS(248,216) LDC, RS(62,30) BIS,
 * CRC-32 EDC (0x80000011), and GF(2) EDC bridge solver.
 *
 * Ported from RayInk (https://github.com/r-value/RayInk)
 * Copyright (c) 2026 RayInk Contributors
 * Licensed under the MIT License.
 */

#include "bd_ecc.h"
#include "hd_port.h"
#include "holodisc_fast.h"

#include <stdlib.h>
#include <string.h>

static const int BD_BIS_BYTE_POS[3] = {38, 77, 116};

/* =========================================================================
 * CRC-32 EDC (poly 0x80000011, slicing-by-8)
 * ========================================================================= */

#define BD_EDC_POLY 0x80000011u

static uint32_t g_edc_tab[8][256];
static hd_once_t g_edc_once = HD_ONCE_INIT;

static void edc_init(void) {
    for (uint32_t i = 0; i < 256u; i++) {
        uint32_t c = i << 24;
        for (int b = 0; b < 8; b++) {
            c = (c & 0x80000000u) ? ((c << 1) ^ BD_EDC_POLY) : (c << 1);
        }
        g_edc_tab[0][i] = c;
    }
    for (int k = 1; k < 8; k++) {
        for (int i = 0; i < 256; i++) {
            uint32_t prev = g_edc_tab[k - 1][i];
            g_edc_tab[k][i] = (prev << 8) ^ g_edc_tab[0][(prev >> 24) & 0xFFu];
        }
    }
}

uint32_t bd_edc(const uint8_t *data, size_t len) {
    hd_call_once(&g_edc_once, edc_init);
    uint32_t c = 0u;
    size_t i = 0;
    for (; i + 8 <= len; i += 8) {
        uint64_t w = ((uint64_t)data[i + 0] << 56) |
                     ((uint64_t)data[i + 1] << 48) |
                     ((uint64_t)data[i + 2] << 40) |
                     ((uint64_t)data[i + 3] << 32) |
                     ((uint64_t)data[i + 4] << 24) |
                     ((uint64_t)data[i + 5] << 16) |
                     ((uint64_t)data[i + 6] <<  8) |
                     ((uint64_t)data[i + 7]);
        uint64_t top = ((uint64_t)c << 32) ^ w;
        c = g_edc_tab[7][(top >> 56) & 0xFFu]
          ^ g_edc_tab[6][(top >> 48) & 0xFFu]
          ^ g_edc_tab[5][(top >> 40) & 0xFFu]
          ^ g_edc_tab[4][(top >> 32) & 0xFFu]
          ^ g_edc_tab[3][(top >> 24) & 0xFFu]
          ^ g_edc_tab[2][(top >> 16) & 0xFFu]
          ^ g_edc_tab[1][(top >>  8) & 0xFFu]
          ^ g_edc_tab[0][ top        & 0xFFu];
    }
    for (; i < len; i++) {
        c = (c << 8) ^ g_edc_tab[0][((c >> 24) ^ data[i]) & 0xFFu];
    }
    return c;
}

static inline uint32_t edc_shift_zero_bytes(uint32_t c, size_t n) {
    for (size_t i = 0; i < n; i++) {
        c = (c << 8) ^ g_edc_tab[0][(c >> 24) & 0xFFu];
    }
    return c;
}

/* =========================================================================
 * GF(256) (poly 0x11D) & Systematic Reed-Solomon RS32 / RS4
 * ========================================================================= */

static uint8_t  g_gf_exp[512];
static uint16_t g_gf_log[256];
static uint8_t  g_rs32_tab[256][32];
static uint64_t g_rs32_tab64[256][4];
static uint8_t  g_rs4_tab[256][4];
static hd_once_t g_rs_once = HD_ONCE_INIT;

static inline uint8_t gf_mul(uint8_t a, uint8_t b) {
    if (a == 0u || b == 0u) return 0u;
    return g_gf_exp[(size_t)g_gf_log[a] + (size_t)g_gf_log[b]];
}

static void rs_build_table(int nroots, uint8_t *out_flat, int stride) {
    uint8_t gen[33];
    memset(gen, 0, sizeof(gen));
    gen[0] = 1u;
    int deg = 0;
    for (int i = 0; i < nroots; i++) {
        uint8_t root = g_gf_exp[i];
        uint8_t next[33];
        memset(next, 0, sizeof(next));
        for (int j = 0; j <= deg; j++) {
            next[j] ^= gen[j];
            next[j + 1] ^= gf_mul(gen[j], root);
        }
        deg += 1;
        memcpy(gen, next, (size_t)(deg + 1));
    }
    for (int fb = 0; fb < 256; fb++) {
        for (int j = 0; j < nroots; j++) {
            out_flat[fb * stride + j] = gf_mul((uint8_t)fb, gen[j + 1]);
        }
    }
}

static void rs_init(void) {
    uint16_t x = 1u;
    for (int i = 0; i < 255; i++) {
        g_gf_exp[i] = (uint8_t)x;
        g_gf_log[x] = (uint16_t)i;
        x <<= 1;
        if (x & 0x100u) x ^= 0x11Du;
    }
    for (int i = 255; i < 510; i++) {
        g_gf_exp[i] = g_gf_exp[i - 255];
    }

    rs_build_table(32, &g_rs32_tab[0][0], 32);
    for (int fb = 0; fb < 256; fb++) {
        for (int j = 0; j < 4; j++) {
            uint64_t w = 0;
            for (int k = 0; k < 8; k++) {
                w |= ((uint64_t)g_rs32_tab[fb][8 * j + k]) << (8 * k);
            }
            g_rs32_tab64[fb][j] = w;
        }
    }
    rs_build_table(4, &g_rs4_tab[0][0], 4);
}

void bd_rs32_parity(const uint8_t *data, size_t len, uint8_t out_32[32]) {
    hd_call_once(&g_rs_once, rs_init);
    uint64_t w0 = 0, w1 = 0, w2 = 0, w3 = 0;
    for (size_t i = 0; i < len; i++) {
        uint8_t fb = data[i] ^ (uint8_t)(w0 & 0xFFu);
        const uint64_t *t = g_rs32_tab64[fb];
        w0 = ((w0 >> 8) | (w1 << 56)) ^ t[0];
        w1 = ((w1 >> 8) | (w2 << 56)) ^ t[1];
        w2 = ((w2 >> 8) | (w3 << 56)) ^ t[2];
        w3 = (w3 >> 8) ^ t[3];
    }
    uint64_t words[4] = {w0, w1, w2, w3};
    for (int j = 0; j < 4; j++) {
        uint64_t w = words[j];
        for (int k = 0; k < 8; k++) {
            out_32[8 * j + k] = (uint8_t)((w >> (8 * k)) & 0xFFu);
        }
    }
}

void bd_rs4_parity(const uint8_t *data, size_t len, uint8_t out_4[4]) {
    hd_call_once(&g_rs_once, rs_init);
    uint8_t reg[4] = {0, 0, 0, 0};
    for (size_t i = 0; i < len; i++) {
        uint8_t fb = data[i] ^ reg[0];
        const uint8_t *t = g_rs4_tab[fb];
        reg[0] = reg[1] ^ t[0];
        reg[1] = reg[2] ^ t[1];
        reg[2] = reg[3] ^ t[2];
        reg[3] = t[3];
    }
    memcpy(out_4, reg, 4);
}

/* =========================================================================
 * BIS, LDC & Full Cluster Assembly
 * ========================================================================= */

void bd_bis_cluster(uint32_t psn, uint8_t flags, uint8_t *out_bis_496x3) {
    hd_call_once(&g_rs_once, rs_init);
    uint8_t blk[BD_BIS_N][BD_BIS_CW];
    memset(blk, 0, sizeof(blk));

    for (int m = 0; m < 16; m++) {
        uint32_t aun = (psn & ~31u) + (uint32_t)(2 * m);
        uint8_t af[9];
        af[0] = (uint8_t)((aun >> 24) & 0xFFu);
        af[1] = (uint8_t)((aun >> 16) & 0xFFu);
        af[2] = (uint8_t)((aun >>  8) & 0xFFu);
        af[3] = (uint8_t)( aun        & 0xFFu);
        af[4] = flags;
        bd_rs4_parity(af, 5, af + 5);
        for (int x = 0; x < 9; x++) {
            int n, c;
            bd_af_pos(m, x, &n, &c);
            blk[n][c] = af[x];
        }
    }

    uint8_t col_in[BD_BIS_K];
    uint8_t par[32];
    for (int c = 0; c < BD_BIS_CW; c++) {
        for (int n = 0; n < BD_BIS_K; n++) {
            col_in[n] = blk[n][c];
        }
        bd_rs32_parity(col_in, BD_BIS_K, par);
        for (int j = 0; j < 32; j++) {
            blk[BD_BIS_K + j][c] = par[j];
        }
    }

    for (int n = 0; n < BD_BIS_N; n++) {
        for (int c = 0; c < BD_BIS_CW; c++) {
            int row, e;
            bd_bis_pos(n, c, &row, &e);
            out_bis_496x3[row * 3 + e] = blk[n][c];
        }
    }
}

void bd_scrambled_stream(const uint8_t *user_65536, uint32_t psn, uint8_t *out_stream_65664) {
    uint8_t seq[BD_SECTOR_BYTES];
    hd_sector_keystream_fast(psn, seq);
    for (int s = 0; s < BD_SECTORS; s++) {
        const uint8_t *src = user_65536 + (size_t)s * BD_SECTOR_USER;
        uint8_t *dst = out_stream_65664 + (size_t)s * BD_SECTOR_BYTES;
        uint32_t c = bd_edc(src, BD_SECTOR_USER);
        for (int j = 0; j < BD_SECTOR_USER; j++) {
            dst[j] = src[j] ^ seq[j];
        }
        dst[2048] = (uint8_t)((c >> 24) & 0xFFu) ^ seq[2048];
        dst[2049] = (uint8_t)((c >> 16) & 0xFFu) ^ seq[2049];
        dst[2050] = (uint8_t)((c >>  8) & 0xFFu) ^ seq[2050];
        dst[2051] = (uint8_t)( c        & 0xFFu) ^ seq[2051];
    }
}

void bd_ldc_cluster(const uint8_t *stream_65664, uint8_t *out_ldc_496x152) {
    uint8_t par[32];
    for (int l = 0; l < BD_LDC_CW; l++) {
        const uint8_t *col = stream_65664 + (size_t)l * BD_LDC_K;
        for (int n = 0; n < BD_LDC_K; n++) {
            int u, v;
            bd_ldc_pos(n, l, &u, &v);
            out_ldc_496x152[u * BD_LDC_COLS + v] = col[n];
        }
        bd_rs32_parity(col, BD_LDC_K, par);
        for (int j = 0; j < 32; j++) {
            int u, v;
            bd_ldc_pos(BD_LDC_K + j, l, &u, &v);
            out_ldc_496x152[u * BD_LDC_COLS + v] = par[j];
        }
    }
}

void bd_merge_rows(const uint8_t *ldc_496x152, const uint8_t *bis_496x3, uint8_t *out_rows_496x155) {
    for (int u = 0; u < BD_FRAMES; u++) {
        uint8_t *row = out_rows_496x155 + (size_t)u * BD_FRAME_BYTES;
        const uint8_t *lrow = ldc_496x152 + (size_t)u * BD_LDC_COLS;
        for (int v = 0; v < BD_LDC_COLS; v++) {
            row[bd_ldc_byte_pos(v)] = lrow[v];
        }
        row[38]  = bis_496x3[u * 3 + 0];
        row[77]  = bis_496x3[u * 3 + 1];
        row[116] = bis_496x3[u * 3 + 2];
    }
}

void bd_ecc_cluster(const uint8_t *user_65536, uint32_t psn, uint8_t flags, uint8_t *out_rows_496x155) {
    uint8_t *tmp = (uint8_t *)malloc(BD_DATA_BLOCK_BYTES + BD_FRAMES * BD_LDC_COLS + BD_FRAMES * 3);
    if (!tmp) return;
    uint8_t *stream = tmp;
    uint8_t *ldc = stream + BD_DATA_BLOCK_BYTES;
    uint8_t *bis = ldc + BD_FRAMES * BD_LDC_COLS;
    bd_scrambled_stream(user_65536, psn, stream);
    bd_ldc_cluster(stream, ldc);
    bd_bis_cluster(psn, flags, bis);
    bd_merge_rows(ldc, bis, out_rows_496x155);
    free(tmp);
}

/* =========================================================================
 * GF(2) 32x32 EDC Bridge Fixer Tables & Inverse Solver
 * ========================================================================= */

typedef struct {
    int offs[BD_SECTORS][4];
    uint32_t inv[BD_SECTORS][32];
} bd_fixers_t;

static bd_fixers_t g_fixers;
static hd_once_t g_fixers_once = HD_ONCE_INIT;

static int invert32_gf2(const uint32_t m[32], uint32_t out_inv[32]) {
    uint64_t a[32];
    for (int i = 0; i < 32; i++) {
        uint64_t row = 0;
        for (int j = 0; j < 32; j++) {
            if ((m[j] >> i) & 1u) {
                row |= (1ULL << j);
            }
        }
        a[i] = row | (1ULL << (32 + i));
    }
    for (int col = 0; col < 32; col++) {
        int piv = -1;
        for (int r = col; r < 32; r++) {
            if ((a[r] >> col) & 1ULL) {
                piv = r;
                break;
            }
        }
        if (piv < 0) return 0;
        if (piv != col) {
            uint64_t tmp = a[col];
            a[col] = a[piv];
            a[piv] = tmp;
        }
        for (int r = 0; r < 32; r++) {
            if (r != col && ((a[r] >> col) & 1ULL)) {
                a[r] ^= a[col];
            }
        }
    }
    memset(out_inv, 0, sizeof(uint32_t) * 32);
    for (int j = 0; j < 32; j++) {
        uint32_t mask = (uint32_t)(a[j] >> 32);
        for (int i = 0; i < 32; i++) {
            if ((mask >> i) & 1u) {
                out_inv[i] |= (1u << j);
            }
        }
    }
    return 1;
}

static void fixers_init(void) {
    hd_call_once(&g_edc_once, edc_init);
    for (int s = 0; s < BD_SECTORS; s++) {
        int cand[32];
        int ncand = 0;
        for (int j = 0; j < BD_SECTOR_USER; j++) {
            int u, v;
            bd_db_pos(s * BD_SECTOR_BYTES + j, &u, &v);
            if (u == BD_DESIGN_FRAMES) {
                cand[ncand++] = j;
            }
        }
        for (int start = 0; start <= ncand - 4; start++) {
            int o[4] = {cand[start], cand[start + 1], cand[start + 2], cand[start + 3]};
            uint32_t m[32];
            for (int q = 0; q < 4; q++) {
                int j = o[q];
                for (int b = 0; b < 8; b++) {
                    uint8_t single = (uint8_t)(1u << (7 - b));
                    uint32_t c = bd_edc(&single, 1);
                    m[q * 8 + b] = edc_shift_zero_bytes(c, (size_t)(BD_SECTOR_USER - 1 - j));
                }
            }
            if (invert32_gf2(m, g_fixers.inv[s])) {
                memcpy(g_fixers.offs[s], o, sizeof(o));
                break;
            }
        }
    }
}

static inline void solve_user_sector(const uint8_t *ldc_wanted,
                                     const uint8_t seq[BD_SECTOR_BYTES],
                                     int s,
                                     uint8_t out_sector[BD_SECTOR_USER]) {
    uint8_t sec[BD_SECTOR_BYTES];
    const int base = s * BD_SECTOR_BYTES;
    for (int j = 0; j < BD_SECTOR_BYTES; j++) {
        int u, v;
        bd_db_pos(base + j, &u, &v);
        sec[j] = ldc_wanted[u * BD_LDC_COLS + v] ^ seq[j];
    }
    const int *fo = g_fixers.offs[s];
    sec[fo[0]] = 0;
    sec[fo[1]] = 0;
    sec[fo[2]] = 0;
    sec[fo[3]] = 0;

    uint32_t target = ((uint32_t)sec[2048] << 24) |
                      ((uint32_t)sec[2049] << 16) |
                      ((uint32_t)sec[2050] <<  8) |
                      ((uint32_t)sec[2051]);
    uint32_t e = bd_edc(sec, BD_SECTOR_USER) ^ target;
    const uint32_t *iv = g_fixers.inv[s];
    uint32_t x = 0;
    while (e != 0u) {
        int i = hd_ctz32(e);
        x ^= iv[i];
        e &= e - 1u;
    }
    for (int q = 0; q < 4; q++) {
        uint8_t b = 0;
        uint32_t byte_bits = (x >> (q * 8)) & 0xFFu;
        for (int k = 0; k < 8; k++) {
            if ((byte_bits >> k) & 1u) {
                b |= (uint8_t)(1u << (7 - k));
            }
        }
        sec[fo[q]] = b;
    }
    memcpy(out_sector, sec, BD_SECTOR_USER);
}

void bd_solve_user(const uint8_t *ldc_wanted, uint32_t psn, uint8_t *out_user_65536) {
    hd_call_once(&g_fixers_once, fixers_init);
    uint8_t seq[BD_SECTOR_BYTES];
    hd_sector_keystream_fast(psn, seq);
    for (int s = 0; s < BD_SECTORS; s++) {
        solve_user_sector(ldc_wanted, seq, s, out_user_65536 + (size_t)s * BD_SECTOR_USER);
    }
}

void bd_prepare_user_and_tail(const uint8_t *ldc_base,
                              const uint8_t *bis_496x3,
                              uint32_t psn,
                              uint8_t *out_user_65536,
                              uint8_t *out_rows_tail_66x155) {
    hd_call_once(&g_fixers_once, fixers_init);
    hd_call_once(&g_rs_once, rs_init);
    uint8_t seq[BD_SECTOR_BYTES];
    hd_sector_keystream_fast(psn, seq);

    uint8_t *stream = (uint8_t *)malloc(BD_DATA_BLOCK_BYTES);
    if (!stream) return;
    for (int s = 0; s < BD_SECTORS; s++) {
        uint8_t *out_sec = out_user_65536 + (size_t)s * BD_SECTOR_USER;
        solve_user_sector(ldc_base, seq, s, out_sec);
        uint8_t *st_sec = stream + (size_t)s * BD_SECTOR_BYTES;
        for (int j = 0; j < BD_SECTOR_USER; j++) {
            st_sec[j] = out_sec[j] ^ seq[j];
        }
        for (int j = BD_SECTOR_USER; j < BD_SECTOR_BYTES; j++) {
            int u, v;
            bd_db_pos(s * BD_SECTOR_BYTES + j, &u, &v);
            st_sec[j] = ldc_base[u * BD_LDC_COLS + v];
        }
    }

    memset(out_rows_tail_66x155, 0, (size_t)BD_TAIL_FRAMES * BD_FRAME_BYTES);
    uint8_t par[32];
    const int base_frame = BD_DESIGN_FRAMES - 1; /* 430 */
    for (int l = 0; l < BD_LDC_CW; l++) {
        const uint8_t *col = stream + (size_t)l * BD_LDC_K;
        for (int n = 0; n < BD_LDC_K; n++) {
            int u, v;
            bd_ldc_pos(n, l, &u, &v);
            if (u >= base_frame) {
                out_rows_tail_66x155[(u - base_frame) * BD_FRAME_BYTES + bd_ldc_byte_pos(v)] = col[n];
            }
        }
        bd_rs32_parity(col, BD_LDC_K, par);
        for (int j = 0; j < 32; j++) {
            int u, v;
            bd_ldc_pos(BD_LDC_K + j, l, &u, &v);
            if (u >= base_frame) {
                out_rows_tail_66x155[(u - base_frame) * BD_FRAME_BYTES + bd_ldc_byte_pos(v)] = par[j];
            }
        }
    }
    for (int u = base_frame; u < BD_FRAMES; u++) {
        uint8_t *row = out_rows_tail_66x155 + (size_t)(u - base_frame) * BD_FRAME_BYTES;
        for (int e = 0; e < 3; e++) {
            row[BD_BIS_BYTE_POS[e]] = bis_496x3[u * 3 + e];
        }
    }
    free(stream);
}

/* =========================================================================
 * Precomputed 20-byte Frame-0 Bridge Delta LUT
 * ========================================================================= */

typedef struct {
    int      user_offs[5];
    uint8_t  user_vals[256][5];
    int      nt;
    uint16_t *tail_offs;
    uint8_t  *tail_vals; /* [256 * nt] */
} bd_bridge_col_lut_t;

static bd_bridge_col_lut_t g_bridge_lut[20];
static hd_once_t g_bridge_once = HD_ONCE_INIT;

static void bridge_lut_init(void) {
    hd_call_once(&g_fixers_once, fixers_init);
    hd_call_once(&g_rs_once, rs_init);
    const int base_frame = BD_DESIGN_FRAMES - 1;
    const int tail_len = BD_TAIL_FRAMES * BD_FRAME_BYTES;

    int *tail_idx = (int *)malloc((size_t)tail_len * sizeof(int));
    if (!tail_idx) abort();
    uint8_t sec[BD_SECTOR_BYTES];
    uint8_t col[BD_LDC_K];
    uint8_t par[32];

    for (int k = 0; k < 20; k++) {
        int found_s = -1, found_j = 0;
        for (int s = 0; s < BD_SECTORS && found_s < 0; s++) {
            for (int j = 0; j < BD_SECTOR_USER; j++) {
                int u, v;
                bd_db_pos(s * BD_SECTOR_BYTES + j, &u, &v);
                if (u == 0 && v == k) {
                    found_s = s;
                    found_j = j;
                    break;
                }
            }
        }
        const int *fo = g_fixers.offs[found_s];
        g_bridge_lut[k].user_offs[0] = found_s * BD_SECTOR_USER + found_j;
        g_bridge_lut[k].user_offs[1] = found_s * BD_SECTOR_USER + fo[0];
        g_bridge_lut[k].user_offs[2] = found_s * BD_SECTOR_USER + fo[1];
        g_bridge_lut[k].user_offs[3] = found_s * BD_SECTOR_USER + fo[2];
        g_bridge_lut[k].user_offs[4] = found_s * BD_SECTOR_USER + fo[3];

        int cols[5];
        int ncols = 0;
        int raw_cols[5] = {
            (found_s * BD_SECTOR_BYTES + found_j) / BD_LDC_K,
            (found_s * BD_SECTOR_BYTES + fo[0]) / BD_LDC_K,
            (found_s * BD_SECTOR_BYTES + fo[1]) / BD_LDC_K,
            (found_s * BD_SECTOR_BYTES + fo[2]) / BD_LDC_K,
            (found_s * BD_SECTOR_BYTES + fo[3]) / BD_LDC_K,
        };
        for (int i = 0; i < 5; i++) {
            int dup = 0;
            for (int j = 0; j < ncols; j++) {
                if (cols[j] == raw_cols[i]) { dup = 1; break; }
            }
            if (!dup) cols[ncols++] = raw_cols[i];
        }

        for (int i = 0; i < tail_len; i++) tail_idx[i] = -1;
        uint16_t offs_tmp[512];
        int nt = 0;
        for (int ci = 0; ci < ncols; ci++) {
            int l = cols[ci];
            for (int n = 0; n < BD_LDC_K; n++) {
                int u, v;
                bd_ldc_pos(n, l, &u, &v);
                if (u >= base_frame) {
                    int to = (u - base_frame) * BD_FRAME_BYTES + bd_ldc_byte_pos(v);
                    if (tail_idx[to] < 0) {
                        tail_idx[to] = nt;
                        offs_tmp[nt++] = (uint16_t)to;
                    }
                }
            }
            for (int j = 0; j < 32; j++) {
                int u, v;
                bd_ldc_pos(BD_LDC_K + j, l, &u, &v);
                if (u >= base_frame) {
                    int to = (u - base_frame) * BD_FRAME_BYTES + bd_ldc_byte_pos(v);
                    if (tail_idx[to] < 0) {
                        tail_idx[to] = nt;
                        offs_tmp[nt++] = (uint16_t)to;
                    }
                }
            }
        }

        g_bridge_lut[k].nt = nt;
        g_bridge_lut[k].tail_offs = (uint16_t *)malloc((size_t)nt * sizeof(uint16_t));
        g_bridge_lut[k].tail_vals = (uint8_t *)calloc((size_t)(256 * nt), 1);
        if (nt > 0 && (!g_bridge_lut[k].tail_offs || !g_bridge_lut[k].tail_vals)) abort();
        memcpy(g_bridge_lut[k].tail_offs, offs_tmp, (size_t)nt * sizeof(uint16_t));
        memset(g_bridge_lut[k].user_vals, 0, sizeof(g_bridge_lut[k].user_vals));

        for (int val = 1; val < 256; val++) {
            memset(sec, 0, sizeof(sec));
            sec[found_j] = (uint8_t)val;
            uint32_t e = bd_edc(sec, BD_SECTOR_USER);
            const uint32_t *iv = g_fixers.inv[found_s];
            uint32_t x = 0;
            while (e != 0u) {
                int i = hd_ctz32(e);
                x ^= iv[i];
                e &= e - 1u;
            }
            uint8_t fbytes[4];
            for (int q = 0; q < 4; q++) {
                uint8_t b = 0;
                uint32_t byte_bits = (x >> (q * 8)) & 0xFFu;
                for (int bit = 0; bit < 8; bit++) {
                    if ((byte_bits >> bit) & 1u) b |= (uint8_t)(1u << (7 - bit));
                }
                fbytes[q] = b;
                sec[fo[q]] = b;
            }
            g_bridge_lut[k].user_vals[val][0] = (uint8_t)val;
            g_bridge_lut[k].user_vals[val][1] = fbytes[0];
            g_bridge_lut[k].user_vals[val][2] = fbytes[1];
            g_bridge_lut[k].user_vals[val][3] = fbytes[2];
            g_bridge_lut[k].user_vals[val][4] = fbytes[3];

            uint8_t *dst = g_bridge_lut[k].tail_vals + (size_t)val * (size_t)nt;
            for (int ci = 0; ci < ncols; ci++) {
                int l = cols[ci];
                for (int n = 0; n < BD_LDC_K; n++) {
                    int lin = l * BD_LDC_K + n;
                    int cs = lin / BD_SECTOR_BYTES;
                    int cj = lin % BD_SECTOR_BYTES;
                    uint8_t b = (cs == found_s) ? sec[cj] : 0u;
                    col[n] = b;
                    if (b != 0u) {
                        int u, v;
                        bd_ldc_pos(n, l, &u, &v);
                        if (u >= base_frame) {
                            int to = (u - base_frame) * BD_FRAME_BYTES + bd_ldc_byte_pos(v);
                            dst[tail_idx[to]] ^= b;
                        }
                    }
                }
                bd_rs32_parity(col, BD_LDC_K, par);
                for (int j = 0; j < 32; j++) {
                    if (par[j] != 0u) {
                        int u, v;
                        bd_ldc_pos(BD_LDC_K + j, l, &u, &v);
                        if (u >= base_frame) {
                            int to = (u - base_frame) * BD_FRAME_BYTES + bd_ldc_byte_pos(v);
                            dst[tail_idx[to]] ^= par[j];
                        }
                    }
                }
            }
        }
    }
    free(tail_idx);
}

void bd_apply_bridge_delta_b20(const uint8_t b20[20],
                               uint8_t *user_65536,
                               uint8_t *rows_tail_66x155) {
    hd_call_once(&g_bridge_once, bridge_lut_init);
    for (int k = 0; k < 20; k++) {
        uint8_t v = b20[k];
        if (v == 0u) continue;
        const bd_bridge_col_lut_t *lut = &g_bridge_lut[k];
        const uint8_t *uv = lut->user_vals[v];
        for (int i = 0; i < 5; i++) {
            user_65536[lut->user_offs[i]] ^= uv[i];
        }
        int nt = lut->nt;
        const uint8_t *tv = lut->tail_vals + (size_t)v * (size_t)nt;
        for (int idx = 0; idx < nt; idx++) {
            rows_tail_66x155[lut->tail_offs[idx]] ^= tv[idx];
        }
    }
}

void bd_db_pos_c(int k, int *out_u, int *out_v) {
    bd_db_pos(k, out_u, out_v);
}

void bd_ldc_pos_c(int n, int l, int *out_u, int *out_v) {
    bd_ldc_pos(n, l, out_u, out_v);
}
