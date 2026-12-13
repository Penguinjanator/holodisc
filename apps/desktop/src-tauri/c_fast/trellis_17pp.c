/*
 * trellis_17pp.c — ISO/IEC 30190 17PP modulator (16 greedy-DC drive variants),
 * compact 234-state 1-DC-block Viterbi trellis with active DC lock (g_m = 3),
 * BIS-bridged inter-block DP, and sharded memoization.
 *
 * Ported from RayInk (https://github.com/r-value/RayInk)
 * Copyright (c) 2026 RayInk Contributors
 * Licensed under the MIT License.
 */

#include "trellis_17pp.h"
#include "hd_port.h"

#include <limits.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

#define BD_NCODES       16
#define BD_C11          2
#define BD_W_SUB        12
#define BD_RDS_OFF      64
#define BD_NSTATE_WIDE  (1 << 14)
#define BD_RING         8
#define BD_MAXL         24
#define BD_N_CLS_DP     18
#define BD_N_CLS_START  26
#define BD_N_RDS        13
#define BD_N_STATES_START (BD_N_CLS_START * BD_N_RDS) /* 338 */
#define BD_END_SLOTS    1024
#define BD_MERGE_SLOTS  1024
#define BD_BRIDGE_BLOCKS 4
#define BD_MAX_TKEEP    8
#define BD_SHARDS       256
#define BD_NEG_INF      (-1e30f)

static const int BD_BIS_BYTE_POS[3] = {38, 77, 116};

static const uint8_t SYNC_ORDER[31] = {
    0, 1, 2, 3, 3, 1, 4, 1, 5, 5, 4, 3, 4, 6, 6, 3,
    5, 3, 2, 2, 5, 6, 5, 1, 1, 6, 2, 6, 4, 4, 2
};

static const uint8_t SYNC_ID[7][6] = {
    {0, 0, 0, 0, 0, 1},
    {0, 1, 0, 0, 1, 0},
    {1, 0, 1, 0, 0, 0},
    {1, 0, 0, 0, 0, 1},
    {0, 0, 0, 1, 0, 0},
    {0, 0, 1, 0, 0, 1},
    {0, 1, 0, 0, 0, 0},
};

static const uint8_t SYNC_BODY_TAIL[23] = {
    0, 1, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0
};

static const uint8_t GUARD20[20] = {
    1, 0, 0, 1, 0, 0, 1, 0, 1, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0
};

/* =========================================================================
 * 17PP Code Tables (CODES[16], WORDS[13], DCW[12]) & Compact State Tables
 * ========================================================================= */

typedef struct {
    int     len;
    uint8_t c[12];
    int     end;
    int     pre;
    int     lo;
    int     hi;
    int     flip;
    uint8_t last;
    int     s010;
} code_t;

typedef struct {
    uint8_t bits;
    int     n;
    int     code;
    int     s00;
} word_t;

typedef struct {
    uint8_t bits;
    int     n;
    int     a;
    int     b;
} dcword_t;

static const word_t WORDS[13] = {
    {0x01, 2, 0,      0},
    {0x02, 2, 1,      0},
    {0x03, 2, BD_C11, 0},
    {0x01, 4, 4,      1},
    {0x02, 4, 5,      1},
    {0x03, 4, 6,      1},
    {0x00, 6, 7,      1},
    {0x01, 6, 8,      1},
    {0x02, 6, 9,      1},
    {0x03, 6, 10,     1},
    {0x00, 8, 11,     1},
    {0x08, 8, 12,     1},
    {0x37, 6, 13,     0}, /* 110111 substitution */
};

static const dcword_t DCW[12] = {
    {0x02, 2, 1,      BD_C11},
    {0x03, 2, BD_C11, 1},
    {0x02, 4, 5,      6},
    {0x03, 4, 6,      5},
    {0x02, 6, 9,      10},
    {0x03, 6, 10,     9},
    {0x00, 6, 7,      8},
    {0x01, 6, 8,      7},
    {0x00, 8, 11,     14},
    {0x01, 8, 14,     11},
    {0x08, 8, 12,     15},
    {0x09, 8, 15,     12},
};

static code_t   g_codes[BD_NCODES];
static uint16_t g_classmask[128];
static uint8_t  g_w_code[2][13];
static int      g_w_lo[4][13];
static int      g_w_hi[4][13];
static int      g_w_end[4][13];
static uint32_t g_w_base[4][4][13];
static uint16_t g_wfit_free[46];
static uint16_t g_dmask_free[46];

static int8_t   g_raw_to_compact[128];
static uint8_t  g_compact_to_raw[BD_N_CLS_START];
static uint16_t g_cls_mask[BD_N_CLS_START];
static uint8_t  g_w_pl[BD_N_CLS_START];
static uint8_t  g_w_next_cls[BD_N_CLS_START][13];
static int8_t   g_w_drds[BD_N_CLS_START][13];
static int8_t   g_w_lo_c[BD_N_CLS_START][13];
static int8_t   g_w_hi_c[BD_N_CLS_START][13];
static uint8_t  g_w_nl[13];

static bd_chan_state_t g_initial_state;
static uint8_t         g_link_raw[BD_LINK_CBS];
static hd_once_t  g_tables_once = HD_ONCE_INIT;

static code_t make_code(const uint8_t *bits, int len) {
    code_t out;
    memset(&out, 0, sizeof(out));
    out.len = len;
    int end = 0, pre = 0, lo = 0, hi = 0, lv = 1;
    for (int k = 0; k < len; k++) {
        out.c[k] = bits[k];
        if (bits[k] != 0) lv = -lv;
        end += lv;
        if (end < lo) lo = end;
        if (end > hi) hi = end;
        if (k + 4 == len) pre = end;
    }
    out.end = end;
    out.pre = pre;
    out.lo = lo;
    out.hi = hi;
    out.flip = (lv < 0);
    out.last = bits[len - 1];
    out.s010 = (bits[0] == 0 && bits[1] == 1);
    return out;
}

static inline int resolve_w_code(int prev, int wi) {
    return (WORDS[wi].code == BD_C11) ? (BD_C11 + prev) : WORDS[wi].code;
}

static void build_linking(void) {
    int p = 0;
    uint8_t s[BD_SYNC_CBS];
    /* Run-Out: Sync_3 (FS0) + 6 x 9T + 51 x GUARD20 = 30 + 54 + 1020 = 1104 */
    bd_sync_bits(0, 0, s);
    s[0] = 0;
    memcpy(g_link_raw + p, s, BD_SYNC_CBS); p += BD_SYNC_CBS;
    static const uint8_t nine_t[9] = {1, 0, 0, 0, 0, 0, 0, 0, 0};
    for (int i = 0; i < 6; i++) { memcpy(g_link_raw + p, nine_t, 9); p += 9; }
    for (int i = 0; i < 51; i++) { memcpy(g_link_raw + p, GUARD20, 20); p += 20; }
    /* Run-In: 132 x GUARD20 + Sync_1 (FS4) + 2 x GUARD20 + Sync_2 (FS6) + GUARD20 = 2760 */
    for (int i = 0; i < 132; i++) { memcpy(g_link_raw + p, GUARD20, 20); p += 20; }
    s[0] = 0;
    memcpy(s + 1, SYNC_BODY_TAIL, 23);
    memcpy(s + 24, SYNC_ID[4], 6);
    memcpy(g_link_raw + p, s, BD_SYNC_CBS); p += BD_SYNC_CBS;
    for (int i = 0; i < 2; i++) { memcpy(g_link_raw + p, GUARD20, 20); p += 20; }
    memcpy(s + 24, SYNC_ID[6], 6);
    memcpy(g_link_raw + p, s, BD_SYNC_CBS); p += BD_SYNC_CBS;
    memcpy(g_link_raw + p, GUARD20, 20); p += 20;

    bd_chan_state_t st = {1, 0, 0, 0};
    for (int i = BD_RUN_OUT_CBS; i < BD_LINK_CBS; i++) {
        if (g_link_raw[i] != 0) st.level = (int8_t)(-st.level);
        st.rds += st.level;
    }
    st.prev = g_link_raw[BD_LINK_CBS - 1];
    st.term = 0;
    g_initial_state = st;
}

static void tables_init(void) {
    static const uint8_t c0[3]  = {0, 1, 0};
    static const uint8_t c1[3]  = {0, 0, 1};
    static const uint8_t c2[3]  = {1, 0, 1};
    static const uint8_t c3[3]  = {0, 0, 0};
    static const uint8_t c4[6]  = {0, 0, 0, 1, 0, 0};
    static const uint8_t c5[6]  = {0, 1, 0, 0, 0, 0};
    static const uint8_t c6[6]  = {0, 1, 0, 1, 0, 0};
    static const uint8_t c7[9]  = {0, 1, 0, 1, 0, 0, 0, 0, 0};
    static const uint8_t c8[9]  = {0, 1, 0, 1, 0, 0, 1, 0, 0};
    static const uint8_t c9[9]  = {0, 0, 0, 1, 0, 0, 0, 0, 0};
    static const uint8_t c10[9] = {0, 0, 0, 1, 0, 0, 1, 0, 0};
    static const uint8_t c11[12] = {0, 1, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0};
    static const uint8_t c12[12] = {0, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0};
    static const uint8_t c13[9]  = {0, 0, 1, 0, 0, 0, 0, 0, 0};
    static const uint8_t c14[12] = {0, 1, 0, 1, 0, 0, 0, 0, 0, 0, 1, 0};
    static const uint8_t c15[12] = {0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 1, 0};

    g_codes[0]  = make_code(c0, 3);
    g_codes[1]  = make_code(c1, 3);
    g_codes[2]  = make_code(c2, 3);
    g_codes[3]  = make_code(c3, 3);
    g_codes[4]  = make_code(c4, 6);
    g_codes[5]  = make_code(c5, 6);
    g_codes[6]  = make_code(c6, 6);
    g_codes[7]  = make_code(c7, 9);
    g_codes[8]  = make_code(c8, 9);
    g_codes[9]  = make_code(c9, 9);
    g_codes[10] = make_code(c10, 9);
    g_codes[11] = make_code(c11, 12);
    g_codes[12] = make_code(c12, 12);
    g_codes[13] = make_code(c13, 9);
    g_codes[14] = make_code(c14, 12);
    g_codes[15] = make_code(c15, 12);

    for (int prev = 0; prev < 2; prev++) {
        for (int wi = 0; wi < 13; wi++) {
            g_w_code[prev][wi] = (uint8_t)resolve_w_code(prev, wi);
        }
    }

    for (int c = 0; c < 128; c++) {
        int prev = c & 1;
        int a    = (c >> 2) & 3;
        int need = (c >> 4) & 1;
        int fl   = (c >> 5) & 3;
        uint16_t m = 0;
        for (int wi = 0; wi < 13; wi++) {
            const word_t *w = &WORDS[wi];
            const code_t *k = &g_codes[resolve_w_code(prev, wi)];
            int ok = (need == 0 || k->s010)
                  && (a != 3 || !k->s010)
                  && (fl != 1 || !w->s00)
                  && (fl != 2 || wi != 2)
                  && (a != 2 || wi != BD_W_SUB);
            if (ok) m |= (uint16_t)(1u << wi);
        }
        g_classmask[c] = m;
    }

    for (int pl = 0; pl < 4; pl++) {
        int prev = pl / 2;
        int lv = pl % 2;
        for (int wi = 0; wi < 13; wi++) {
            const code_t *k = &g_codes[resolve_w_code(prev, wi)];
            g_w_lo[pl][wi]  = (lv == 0) ? k->lo : -k->hi;
            g_w_hi[pl][wi]  = (lv == 0) ? k->hi : -k->lo;
            g_w_end[pl][wi] = (lv == 0) ? k->end : -k->end;
            for (int a = 0; a < 4; a++) {
                uint32_t na = 0;
                if (wi == 2) na = (a == 2) ? 3u : 1u;
                else if (wi == 0) na = (a == 1 || a == 3) ? 2u : 0u;
                uint32_t nneg  = (uint32_t)(lv ^ (k->flip ? 1 : 0));
                uint32_t nneed = (wi == BD_W_SUB) ? 1u : 0u;
                uint32_t nfl   = (wi == 6 || wi == 8) ? 1u : 0u;
                g_w_base[pl][a][wi] = (uint32_t)k->last | (nneg << 1) | (na << 2) | (nneed << 4) | (nfl << 5);
            }
        }
    }

    for (int r = 0; r < 46; r++) {
        uint16_t wm = 0, dm = 0;
        for (int wi = 0; wi < 13; wi++) {
            if (WORDS[wi].n <= r) wm |= (uint16_t)(1u << wi);
        }
        for (int di = 0; di < 12; di++) {
            if (DCW[di].n == r + 2) dm |= (uint16_t)(1u << di);
        }
        g_wfit_free[r] = wm;
        g_dmask_free[r] = dm;
    }

    /* Compact state class mapping (18 DP classes + 8 start-only classes = 26). */
    for (int i = 0; i < 128; i++) g_raw_to_compact[i] = -1;
    int idx = 0;
    for (int a = 0; a < 4; a++) {
        for (int prev = 0; prev < 2; prev++) {
            if (a == 2 && prev == 1) continue;
            for (int lv = 0; lv < 2; lv++) {
                int raw = prev | (lv << 1) | (a << 2);
                g_raw_to_compact[raw] = (int8_t)idx;
                g_compact_to_raw[idx++] = (uint8_t)raw;
            }
        }
    }
    for (int lv = 0; lv < 2; lv++) {
        int raw = (lv << 1) | (1 << 4);
        g_raw_to_compact[raw] = (int8_t)idx;
        g_compact_to_raw[idx++] = (uint8_t)raw;
    }
    for (int lv = 0; lv < 2; lv++) {
        int raw = (lv << 1) | (1 << 5);
        g_raw_to_compact[raw] = (int8_t)idx;
        g_compact_to_raw[idx++] = (uint8_t)raw;
    }
    for (int prev = 0; prev < 2; prev++) {
        for (int lv = 0; lv < 2; lv++) {
            int raw = prev | (lv << 1) | (1 << 2) | (2 << 5);
            g_raw_to_compact[raw] = (int8_t)idx;
            g_compact_to_raw[idx++] = (uint8_t)raw;
        }
    }
    for (int prev = 0; prev < 2; prev++) {
        for (int lv = 0; lv < 2; lv++) {
            int raw = prev | (lv << 1) | (3 << 2) | (2 << 5);
            g_raw_to_compact[raw] = (int8_t)idx;
            g_compact_to_raw[idx++] = (uint8_t)raw;
        }
    }

    for (int wi = 0; wi < 13; wi++) g_w_nl[wi] = (uint8_t)(WORDS[wi].n / 2);
    for (int c_cls = 0; c_cls < BD_N_CLS_START; c_cls++) {
        int raw = g_compact_to_raw[c_cls];
        int prev = raw & 1;
        int lv = (raw >> 1) & 1;
        int a = (raw >> 2) & 3;
        int pl = prev * 2 + lv;
        g_w_pl[c_cls] = (uint8_t)pl;
        g_cls_mask[c_cls] = g_classmask[raw];
        for (int wi = 0; wi < 13; wi++) {
            if ((g_cls_mask[c_cls] >> wi) & 1u) {
                int dst_raw = (int)(g_w_base[pl][a][wi] & 0x7Fu);
                g_w_next_cls[c_cls][wi] = (uint8_t)g_raw_to_compact[dst_raw];
                g_w_drds[c_cls][wi] = (int8_t)g_w_end[pl][wi];
                g_w_lo_c[c_cls][wi] = (int8_t)g_w_lo[pl][wi];
                g_w_hi_c[c_cls][wi] = (int8_t)g_w_hi[pl][wi];
            }
        }
    }

    build_linking();
}

void bd_sync_bits(int frame_no, int terminated, uint8_t out_30[BD_SYNC_CBS]) {
    out_30[0] = (uint8_t)(terminated ? 1 : 0);
    memcpy(out_30 + 1, SYNC_BODY_TAIL, 23);
    memcpy(out_30 + 24, SYNC_ID[SYNC_ORDER[frame_no % BD_FRAMES_PER_AU]], 6);
}

static inline void sync_bits_for_order(int sync_id, int terminated, uint8_t out_30[BD_SYNC_CBS]) {
    out_30[0] = (uint8_t)(terminated ? 1 : 0);
    memcpy(out_30 + 1, SYNC_BODY_TAIL, 23);
    memcpy(out_30 + 24, SYNC_ID[sync_id], 6);
}

void bd_linking_bits(uint8_t out_3864[BD_LINK_CBS]) {
    hd_call_once(&g_tables_once, tables_init);
    memcpy(out_3864, g_link_raw, BD_LINK_CBS);
}

bd_chan_state_t bd_initial_state(void) {
    hd_call_once(&g_tables_once, tables_init);
    return g_initial_state;
}

/* =========================================================================
 * 16-Drive-Variant Greedy DC-Control 17PP Modulator
 * ========================================================================= */

static inline int next_starts_010(const uint8_t *b, int n, int i) {
    if (i >= n) return 0;
    if (b[i] == 0 && b[i + 1] == 1) return 1;
    if (b[i] == 1) return 0;
    if (i + 4 > n) return 0;
    if (b[i + 2] == 1) return 1;
    if (b[i + 3] == 1) return 0;
    if (i + 6 > n) return 1;
    return b[i + 4] == 0;
}

static inline int encode_word_ref(const uint8_t *b, int n, int i, uint8_t prev,
                                  uint8_t out_c[12], int *out_used, int *out_term) {
    int r = n - i;
    memset(out_c, 0, 12);
    *out_term = 0;
    uint8_t b0 = b[i], b1 = b[i + 1];
    if (b0 == 0 && b1 == 1) { out_c[1] = 1; *out_used = 2; return 3; }
    if (b0 == 1 && b1 == 0) { out_c[2] = 1; *out_used = 2; return 3; }
    if (b0 == 1) {
        if (r >= 6 && b[i + 2] == 0 && b[i + 3] == 1 && b[i + 4] == 1 && b[i + 5] == 1
            && next_starts_010(b, n, i + 6)) {
            out_c[2] = 1;
            *out_used = 6;
            return 9;
        }
        if (prev == 0) { out_c[0] = 1; out_c[2] = 1; }
        *out_used = 2;
        return 3;
    }
    if (r >= 4) {
        uint8_t b2 = b[i + 2], b3 = b[i + 3];
        if (b2 == 1 || b3 == 1) {
            if (b2 == 1) out_c[1] = 1;
            if (b3 == 1) out_c[3] = 1;
            *out_used = 4;
            return 6;
        }
        if (r >= 6) {
            uint8_t b4 = b[i + 4], b5 = b[i + 5];
            if (r >= 8 && b5 == 0 && b[i + 6] == 0 && b[i + 7] == 0) {
                if (b4 == 0) out_c[1] = 1;
                out_c[3] = 1; out_c[6] = 1; out_c[9] = 1;
                *out_used = 8;
                return 12;
            }
            if (b4 == 0) out_c[1] = 1;
            out_c[3] = 1;
            if (b5 == 1) out_c[6] = 1;
            *out_used = 6;
            return 9;
        }
        out_c[1] = 1; out_c[3] = 1;
        *out_used = 4;
        *out_term = 1;
        return 6;
    }
    *out_used = 2;
    *out_term = 1;
    return 3;
}

static inline void unpack_frame_bits(const uint8_t row[BD_FRAME_BYTES], uint8_t out_bits[BD_FRAME_IN_BITS]) {
    memset(out_bits, 0, BD_FRAME_IN_BITS);
    for (int d = 0; d < BD_FRAME_DATA_BITS; d++) {
        out_bits[bd_stream_of_data(d)] = (uint8_t)((row[d >> 3] >> (7 - (d & 7))) & 1u);
    }
}

static int64_t simulate_strategy_score(const uint8_t *cur_bits,
                                       const uint8_t *next_bits,
                                       int f_cur,
                                       const uint8_t *link_raw,
                                       int link_len,
                                       int i_start,
                                       const bd_chan_state_t *st,
                                       int limit,
                                       uint32_t crit) {
    int32_t track[256];
    int tlen = 0;
    int level = st->level;
    int rds = st->rds;
    uint8_t prev = st->prev;
    int term = st->term;
    int si = 0;
    int i = i_start;
    int at_start = 0;

    while (tlen < limit) {
        if ((si == 1 && next_bits == NULL) || si >= 2) {
            if (link_raw == NULL || link_len <= 0) break;
            int take = limit - tlen;
            if (take > link_len) take = link_len;
            for (int k = 0; k < take; k++) {
                if (link_raw[k] != 0) level = -level;
                rds += level;
                track[tlen++] = rds;
            }
            break;
        }
        const uint8_t *b = (si == 0) ? cur_bits : next_bits;
        if (at_start) {
            uint8_t s[BD_SYNC_CBS];
            bd_sync_bits(f_cur + si, term, s);
            term = 0;
            for (int k = 0; k < BD_SYNC_CBS && tlen < limit; k++) {
                if (s[k] != 0) level = -level;
                rds += level;
                track[tlen++] = rds;
            }
            prev = s[BD_SYNC_CBS - 1];
            i = 0;
            at_start = 0;
            continue;
        }
        if (i >= BD_FRAME_IN_BITS) {
            si += 1;
            at_start = 1;
            continue;
        }
        uint8_t code[12];
        int used = 0, t = 0;
        int clen = encode_word_ref(b, BD_FRAME_IN_BITS, i, prev, code, &used, &t);
        for (int k = 0; k < clen && tlen < limit; k++) {
            if (code[k] != 0) level = -level;
            rds += level;
            track[tlen++] = rds;
        }
        prev = code[clen - 1];
        term = t;
        i += used;
    }

    if (tlen < 4) return 0;
    int w0 = (tlen > BD_BLOCK_CBS) ? (tlen - BD_BLOCK_CBS) : 0;
    switch (crit) {
    case 0: return llabs((int64_t)track[tlen - 1]);
    case 1: return llabs((int64_t)track[tlen - 4]);
    case 2: {
        int64_t mx = 0;
        for (int k = w0; k < tlen; k++) {
            int64_t a = llabs((int64_t)track[k]);
            if (a > mx) mx = a;
        }
        return mx;
    }
    default: {
        int64_t sq = 0;
        for (int k = w0; k < tlen; k++) {
            int64_t x = (int64_t)track[k];
            sq += x * x;
        }
        return sq;
    }
    }
}

size_t bd_modulate_frames(const uint8_t *rows,
                          int nframes,
                          int frame0,
                          bd_chan_state_t *st,
                          uint32_t strategy_code,
                          const uint8_t *link_raw,
                          int link_len,
                          uint8_t *out_cbs,
                          uint8_t *out_dc_opt) {
    hd_call_once(&g_tables_once, tables_init);
    const uint32_t crit = strategy_code & 3u;
    const uint8_t placeholder = (uint8_t)((strategy_code >> 2) & 1u);
    const uint8_t tie = (uint8_t)((strategy_code >> 3) & 1u);

    uint8_t buf_a[BD_FRAME_IN_BITS];
    uint8_t buf_b[BD_FRAME_IN_BITS];
    uint8_t *cur = buf_a;
    uint8_t *nxt = buf_b;
    if (nframes > 0) unpack_frame_bits(rows, cur);

    size_t out_pos = 0;
    for (int f = 0; f < nframes; f++) {
        if (f + 1 < nframes) {
            unpack_frame_bits(rows + (size_t)(f + 1) * BD_FRAME_BYTES, nxt);
        }
        uint8_t s[BD_SYNC_CBS];
        bd_sync_bits(frame0 + f, st->term, s);
        st->term = 0;
        for (int k = 0; k < BD_SYNC_CBS; k++) {
            if (s[k] != 0) st->level = (int8_t)(-st->level);
            st->rds += st->level;
            out_cbs[out_pos++] = s[k];
        }
        st->prev = s[BD_SYNC_CBS - 1];

        int decided = 0;
        int i = 0;
        while (i < BD_FRAME_IN_BITS) {
            while (decided < BD_DC_PER_FRAME && bd_dc_pos(decided) < i + 16) {
                int j = decided;
                int q = bd_dc_pos(j);
                int limit;
                const uint8_t *next_ptr = (f + 1 < nframes) ? nxt : NULL;
                if (j + 1 < BD_DC_PER_FRAME) {
                    int nq = q + 46;
                    limit = (nq + 1) * 3 / 2 - i * 3 / 2;
                    cur[nq] = placeholder;
                } else {
                    limit = (BD_FRAME_IN_BITS - i) * 3 / 2 + BD_BLOCK_CBS;
                    if (next_ptr != NULL) nxt[bd_dc_pos(0)] = placeholder;
                }
                int64_t sc[2];
                for (uint8_t v = 0; v < 2; v++) {
                    cur[q] = v;
                    sc[v] = simulate_strategy_score(cur, next_ptr, frame0 + f, link_raw, link_len,
                                                    i, st, limit, crit);
                }
                uint8_t chosen = (sc[0] == sc[1]) ? tie : (sc[0] < sc[1] ? 0u : 1u);
                cur[q] = chosen;
                if (out_dc_opt != NULL) out_dc_opt[f * BD_DC_PER_FRAME + j] = chosen;
                decided += 1;
            }
            uint8_t code[12];
            int used = 0, t = 0;
            int clen = encode_word_ref(cur, BD_FRAME_IN_BITS, i, st->prev, code, &used, &t);
            for (int k = 0; k < clen; k++) {
                if (code[k] != 0) st->level = (int8_t)(-st->level);
                st->rds += st->level;
                out_cbs[out_pos++] = code[k];
            }
            st->prev = code[clen - 1];
            st->term = (uint8_t)t;
            i += used;
        }
        uint8_t *tmp = cur; cur = nxt; nxt = tmp;
    }

    if (link_raw != NULL && link_len > 0) {
        for (int k = 0; k < link_len; k++) {
            if (link_raw[k] != 0) st->level = (int8_t)(-st->level);
            st->rds += st->level;
            out_cbs[out_pos++] = link_raw[k];
        }
        st->prev = link_raw[link_len - 1];
        st->term = 0;
    }
    return out_pos;
}

size_t bd_modulate_cluster(const uint8_t *rows_496x155,
                           bd_chan_state_t *st,
                           uint32_t strategy_code,
                           uint8_t *out_cbs,
                           uint8_t *out_dc_opt) {
    hd_call_once(&g_tables_once, tables_init);
    return bd_modulate_frames(rows_496x155, BD_FRAMES, 0, st, strategy_code,
                              g_link_raw, BD_LINK_CBS, out_cbs, out_dc_opt);
}

/* =========================================================================
 * Block State, Helpers & Compact 234-State / Wide Block Trellis Solver
 * ========================================================================= */

static inline uint32_t bstate_pack(bd_bstate_t st) {
    return (uint32_t)st.prev
         | (((uint32_t)(st.level < 0)) << 1)
         | (((uint32_t)st.a) << 2)
         | (((uint32_t)st.fl) << 4)
         | (((uint32_t)((int32_t)st.rds + 512)) << 6)
         | ((((uint32_t)((int32_t)st.m2 + 32768)) & 0xFFFFu) << 16);
}

static inline int bstate_eq(bd_bstate_t a, bd_bstate_t b) {
    return a.prev == b.prev && a.level == b.level && a.a == b.a && a.fl == b.fl
        && a.rds == b.rds && a.m2 == b.m2;
}

static inline int r_min_p(int p, int rmax) {
    int lo = -rmax;
    return (((lo & 1) != p) ? (lo + 1) : lo);
}

static inline uint32_t wide_sid(uint8_t prev, int level, uint32_t a, uint32_t need, uint32_t fl, int rds) {
    return (uint32_t)prev | (((uint32_t)(level < 0)) << 1) | (a << 2) | (need << 4)
         | (fl << 5) | (((uint32_t)(rds + BD_RDS_OFF)) << 7);
}

bd_lock_params_t bd_lock_params_default(void) {
    bd_lock_params_t lp;
    lp.g_m          = 3;
    lp.g_s          = 0;
    lp.rds_max      = 12;
    lp.emargin      = 2;
    lp.keep         = 4;
    lp.tkeep        = 4;
    lp.beam         = 3.0f;
    lp.beam_in      = 0.0f;
    lp.penalty      = 30.0f;
    lp.repair       = 1;
    lp.sigma0       = 1;
    lp.phi_bins     = 24;
    lp.bis_phi_bins = 8;
    lp.super_block  = 1;
    return lp;
}

bd_bstate_t bd_canon_state(int32_t g_m) {
    int s = -(g_m | 1);
    bd_bstate_t st;
    st.prev  = 1;
    st.level = 1;
    st.a     = 1;
    st.fl    = 0;
    st.rds   = (int16_t)(s - 1);
    st.m2    = (int16_t)(2 * s);
    return st;
}

void bd_phase_bin(double dphase, int32_t *out_dbin, double *out_dq) {
    static const double DELTA_BIN = 4e-3;
    int32_t dbin = (int32_t)llround(log(dphase) / DELTA_BIN);
    *out_dbin = dbin;
    *out_dq = exp((double)dbin * DELTA_BIN);
}

static inline void block_range(int j, int *out_b0, int *out_b1, int *out_cb0) {
    if (j == 0) {
        *out_b0 = 0; *out_b1 = 26; *out_cb0 = 0;
    } else {
        int b0 = 26 + 46 * (j - 1);
        *out_b0 = b0;
        *out_b1 = b0 + 46;
        *out_cb0 = BD_SYNC_CBS + b0 * 3 / 2;
    }
}

static inline void fill_cbuf(float cbuf[BD_BLOCK_CBS], double p0, double dp) {
    static const double TWO_PI = 6.283185307179586476925286766559;
    double ang0 = TWO_PI * p0;
    double angd = TWO_PI * dp;
    double s = sin(ang0), c = cos(ang0);
    double sd = sin(angd), cd = cos(angd);
    for (int k = 0; k < BD_BLOCK_CBS; k++) {
        cbuf[k] = (float)c;
        double nc = c * cd - s * sd;
        s = s * cd + c * sd;
        c = nc;
    }
}

typedef struct {
    const float   *c;
    int            c_len;
    int            has_sync;
    uint8_t        sync[BD_SYNC_CBS];
    const uint8_t *fixed;
    int            nbits;
    int            sig;
    int            gm;
    int            gs;
    int            rds_max;
    int            has_cap;
    int            cap_side;
    int            cap_bound;
    int            has_m2_in;
    int            m2_in;
    int            emargin;
    int            has_end_req;
    bd_bstate_t    end_req;
    int            has_end_level;
    int            end_level;
    float          beam;
} block_spec_t;

typedef struct {
    bd_bstate_t st;
    float       score;
    uint16_t    from_layer;
    uint16_t    from_idx;
    uint8_t     dcw;
} end_info_t;

typedef struct {
    int      start;
    int      nbits;
    uint64_t bits;
    int      track_len;
    int      track[BD_BLOCK_CBS + BD_SYNC_CBS];
    int      alt_len;
    int      alt[12];
} path_info_t;

typedef struct {
    float    score;
    uint32_t bp; /* from(16) | word(8) | src(8) */
} dp_cell_t;

static inline uint32_t pack_bp(uint16_t from, uint8_t word, uint8_t src) {
    return (uint32_t)from | ((uint32_t)word << 16) | ((uint32_t)src << 24);
}

typedef struct {
    uint32_t states[2048];
    uint16_t back_from[2048];
    uint8_t  back_word[2048];
    uint8_t  src_layer[2048];
    int      count;
} dp_layer_t;

typedef struct {
    dp_cell_t  cell_c[BD_RING][BD_N_STATES_START];
    uint16_t   touched_c[BD_RING][BD_N_STATES_START];
    int        touched_c_len[BD_RING];
    float      scores_buf[BD_N_STATES_START];
    uint16_t   bmask_c[4][2][BD_N_RDS];
    int        bmask_c_rmax;

    /* Wide fallback (for bridge blocks with rds_max > 12) */
    dp_cell_t *cell_w[BD_RING]; /* lazily allocated [BD_NSTATE_WIDE] */
    uint32_t   touched_w[BD_RING][2048];
    int        touched_w_len[BD_RING];
    uint16_t   bmask_w[4][128];
    int        bmask_w_rmax;

    dp_layer_t layers[BD_MAXL];

    end_info_t ends[BD_END_SLOTS];
    int        ends_len;
    uint64_t   end_keys[BD_END_SLOTS];
    uint16_t   end_idx[BD_END_SLOTS];
    uint32_t   end_gen;

    int        sync_len;
    int        nbits;
    int        start_level[64];
    int        start_rds[64];
    uint8_t    sync[BD_SYNC_CBS];
} block_solver_t;

static void block_solver_init(block_solver_t *bs) {
    memset(bs, 0, sizeof(*bs));
    for (int s = 0; s < BD_RING; s++) {
        for (int i = 0; i < BD_N_STATES_START; i++) bs->cell_c[s][i].score = BD_NEG_INF;
        bs->cell_w[s] = NULL;
    }
    bs->bmask_c_rmax = INT_MIN;
    bs->bmask_w_rmax = INT_MIN;
}

static void block_solver_free(block_solver_t *bs) {
    for (int s = 0; s < BD_RING; s++) {
        free(bs->cell_w[s]);
        bs->cell_w[s] = NULL;
    }
}

static inline void ensure_bmask_c(block_solver_t *bs, int rmax) {
    if (bs->bmask_c_rmax == rmax) return;
    for (int pl = 0; pl < 4; pl++) {
        for (int p = 0; p < 2; p++) {
            int rmin = r_min_p(p, rmax);
            for (int r_idx = 0; r_idx < BD_N_RDS; r_idx++) {
                int rds = rmin + 2 * r_idx;
                uint16_t m = 0;
                if (abs(rds) <= rmax) {
                    for (int wi = 0; wi < 13; wi++) {
                        if (rds + g_w_lo[pl][wi] >= -rmax && rds + g_w_hi[pl][wi] <= rmax) {
                            m |= (uint16_t)(1u << wi);
                        }
                    }
                }
                bs->bmask_c[pl][p][r_idx] = m;
            }
        }
    }
    bs->bmask_c_rmax = rmax;
}

static inline void relax_c(block_solver_t *bs, int slot, uint16_t cid, float sc,
                           uint16_t from, uint8_t word, uint8_t src) {
    dp_cell_t *c = &bs->cell_c[slot][cid];
    if (sc > c->score) {
        if (c->score == BD_NEG_INF) {
            bs->touched_c[slot][bs->touched_c_len[slot]++] = cid;
        }
        c->score = sc;
        c->bp = pack_bp(from, word, src);
    }
}

static inline void offer_end_dedup(block_solver_t *bs, end_info_t e) {
    uint32_t key = bstate_pack(e.st);
    uint32_t i = (uint32_t)((key * 0x9E3779B1u) >> 22) & (BD_END_SLOTS - 1);
    uint64_t tag = ((uint64_t)bs->end_gen) << 32;
    for (;;) {
        uint64_t cur = bs->end_keys[i];
        if ((uint32_t)(cur >> 32) != bs->end_gen) {
            if (bs->ends_len >= BD_END_SLOTS) return;
            bs->end_keys[i] = tag | (uint64_t)key;
            bs->end_idx[i] = (uint16_t)bs->ends_len;
            bs->ends[bs->ends_len++] = e;
            return;
        }
        if ((uint32_t)cur == key) {
            int ei = bs->end_idx[i];
            if (e.score > bs->ends[ei].score) bs->ends[ei] = e;
            return;
        }
        i = (i + 1) & (BD_END_SLOTS - 1);
    }
}

static int fits_fixed(const uint8_t *fixed, int i, uint8_t bits, int n, int skip_last) {
    int m = skip_last ? (n - 1) : n;
    for (int k = 0; k < m; k++) {
        uint8_t f = fixed[i + k];
        if (f != 2 && f != ((bits >> (n - 1 - k)) & 1u)) return 0;
    }
    return 1;
}

static int solve_beam_compact(block_solver_t *bs,
                              const block_spec_t *sp,
                              const bd_bstate_t *starts,
                              const float *start_scores,
                              int nstarts,
                              float beam) {
    const int rmax = sp->rds_max;
    if (rmax > 12 || nstarts <= 0 || nstarts > 64) return 0;
    const int nbits = sp->nbits;
    const int nl = nbits / 2;
    const int sync_len = sp->has_sync ? BD_SYNC_CBS : 0;

    int p0 = -1;
    uint16_t init_cid[64];
    float init_sc[64];
    int init_k[64];
    int n_init = 0;

    for (int k = 0; k < nstarts; k++) {
        bd_bstate_t st = starts[k];
        int level = st.level;
        int rds = st.rds;
        float sc = start_scores[k];
        uint8_t prev = st.prev;
        uint32_t a = st.a;
        uint32_t fl = st.fl;
        if (sp->has_sync) {
            for (int t = 0; t < BD_SYNC_CBS; t++) {
                if (sp->sync[t] != 0) level = -level;
                rds += level;
                sc += (float)level * sp->c[t];
            }
            prev = sp->sync[BD_SYNC_CBS - 1];
            a = 0;
            fl = 0;
        }
        if (abs(rds) > rmax) continue;
        int p = rds & 1;
        if (p0 < 0) p0 = p;
        else if (p0 != p) return 0;

        int raw_cls = (int)(prev & 1u) | ((level < 0 ? 1 : 0) << 1) | ((int)a << 2) | ((int)fl << 5);
        int c_cls = g_raw_to_compact[raw_cls];
        if (c_cls < 0) return 0;
        int r_idx = (rds - r_min_p(p, rmax)) >> 1;
        init_cid[n_init] = (uint16_t)(c_cls * BD_N_RDS + r_idx);
        init_sc[n_init] = sc;
        init_k[n_init] = k;
        n_init++;
    }

    bs->nbits = nbits;
    bs->sync_len = sync_len;
    bs->ends_len = 0;
    for (int k = 0; k < nstarts; k++) {
        bs->start_level[k] = starts[k].level;
        bs->start_rds[k] = starts[k].rds;
    }
    if (sp->has_sync) memcpy(bs->sync, sp->sync, BD_SYNC_CBS);
    for (int s = 0; s < BD_RING; s++) {
        for (int t = 0; t < bs->touched_c_len[s]; t++) {
            bs->cell_c[s][bs->touched_c[s][t]].score = BD_NEG_INF;
        }
        bs->touched_c_len[s] = 0;
    }
    if (n_init == 0 || p0 < 0) return 1;

    bs->end_gen++;
    if (bs->end_gen == 0) {
        memset(bs->end_keys, 0, sizeof(bs->end_keys));
        bs->end_gen = 1;
    }
    ensure_bmask_c(bs, rmax);

    for (int i = 0; i < n_init; i++) {
        relax_c(bs, 0, init_cid[i], init_sc[i], (uint16_t)init_k[i], 0, 0);
    }

    int all_free = 1;
    for (int i = 0; i < nbits; i++) {
        if (sp->fixed[i] != 2) { all_free = 0; break; }
    }
    const int rmin_pair[2] = {r_min_p(0, rmax), r_min_p(1, rmax)};
    const int diff_rmin_pair[2] = {rmin_pair[0] - rmin_pair[1], rmin_pair[1] - rmin_pair[0]};

    for (int li = 0; li < nl; li++) {
        int slot = li & (BD_RING - 1);
        int p_cur = p0 ^ (li & 1);
        int rmin_cur = rmin_pair[p_cur];
        int i = li * 2;
        int pcb = sync_len + li * 3;
        dp_layer_t *L = &bs->layers[li];
        int ntouched = bs->touched_c_len[slot];
        L->count = ntouched;
        float layer_best = BD_NEG_INF;

        for (int idx = 0; idx < ntouched; idx++) {
            uint16_t cid = bs->touched_c[slot][idx];
            dp_cell_t c = bs->cell_c[slot][cid];
            bs->cell_c[slot][cid].score = BD_NEG_INF;
            int c_cls = cid / BD_N_RDS;
            int r_idx = cid - c_cls * BD_N_RDS;
            int rds = rmin_cur + 2 * r_idx;
            L->states[idx] = (uint32_t)g_compact_to_raw[c_cls] | ((uint32_t)(rds + BD_RDS_OFF) << 7);
            L->back_from[idx] = (uint16_t)(c.bp & 0xFFFFu);
            L->back_word[idx] = (uint8_t)((c.bp >> 16) & 0xFFu);
            L->src_layer[idx] = (uint8_t)((c.bp >> 24) & 0xFFu);
            bs->scores_buf[idx] = c.score;
            if (c.score > layer_best) layer_best = c.score;
        }

        float thresh = (beam > 0.0f) ? (layer_best - beam) : BD_NEG_INF;
        int room = nbits - 2 - i;
        float dot[BD_NCODES];
        memset(dot, 0, sizeof(dot));
        for (int ci = 0; ci < BD_NCODES; ci++) {
            const code_t *code = &g_codes[ci];
            if (pcb + code->len <= sp->c_len) {
                float lv = 1.0f, acc = 0.0f;
                for (int k = 0; k < code->len; k++) {
                    if (code->c[k] != 0) lv = -lv;
                    acc += lv * sp->c[pcb + k];
                }
                dot[ci] = acc;
            }
        }

        uint16_t wfit = g_wfit_free[room];
        uint16_t dmask = g_dmask_free[room];
        if (!all_free) {
            wfit = 0;
            for (int wi = 0; wi < 13; wi++) {
                if (WORDS[wi].n <= room && fits_fixed(sp->fixed, i, WORDS[wi].bits, WORDS[wi].n, 0)) {
                    wfit |= (uint16_t)(1u << wi);
                }
            }
            dmask = 0;
            for (int di = 0; di < 12; di++) {
                if (DCW[di].n == room + 2 && fits_fixed(sp->fixed, i, DCW[di].bits, DCW[di].n, 1)) {
                    dmask |= (uint16_t)(1u << di);
                }
            }
        }

        float wdelta[4][13];
        for (int pl = 0; pl < 4; pl++) {
            float lf = (pl % 2 == 0) ? 1.0f : -1.0f;
            int prev = pl / 2;
            for (int wi = 0; wi < 13; wi++) {
                wdelta[pl][wi] = lf * dot[g_w_code[prev][wi]];
            }
        }

        int diff_rmin = diff_rmin_pair[p_cur];
        for (int idx = 0; idx < ntouched; idx++) {
            float sc = bs->scores_buf[idx];
            if (sc < thresh) continue;
            uint16_t cid = bs->touched_c[slot][idx];
            int c_cls = cid / BD_N_RDS;
            int r_idx = cid - c_cls * BD_N_RDS;
            int rds = rmin_cur + 2 * r_idx;
            uint8_t raw = g_compact_to_raw[c_cls];
            uint8_t prev = raw & 1u;
            int lv = (raw >> 1) & 1;
            int level = lv ? -1 : 1;
            uint32_t a = (raw >> 2) & 3u;
            uint32_t need = (raw >> 4) & 1u;
            uint32_t fl = (raw >> 5) & 3u;
            float lf = (float)level;
            int pl = g_w_pl[c_cls];

            uint16_t dm = dmask;
            while (dm != 0u) {
                int di = hd_ctz32(dm);
                dm &= (uint16_t)(dm - 1u);
                const dcword_t *d = &DCW[di];
                int two = (d->n == 2);
                int ca = (d->a == BD_C11) ? (BD_C11 + prev) : d->a;
                int cb = (d->b == BD_C11) ? (BD_C11 + prev) : d->b;
                const code_t *ka = &g_codes[ca];
                const code_t *kb = &g_codes[cb];
                if (need == 1u && !(ka->s010 && kb->s010)) continue;
                if (a == 3u && (ka->s010 || kb->s010)) continue;
                if (fl == 1u && !two) continue;
                int ea = rds + level * ka->end;
                int eb = rds + level * kb->end;
                if (sp->sig * (ea + eb) < 2 * sp->gm) continue;
                int pa = rds + level * ka->pre;
                int pb = rds + level * kb->pre;
                if (sp->has_m2_in) {
                    int m2 = sp->m2_in;
                    int em = sp->emargin;
                    if (abs(m2 - ea) - abs(ea) < em || abs(m2 - eb) - abs(eb) < em ||
                        abs(m2 - pa) - abs(pa) < em || abs(m2 - pb) - abs(pb) < em) {
                        continue;
                    }
                } else {
                    if (sp->sig * ea < sp->gs || sp->sig * eb < sp->gs ||
                        sp->sig * pa < sp->gs || sp->sig * pb < sp->gs) {
                        continue;
                    }
                }
                int lo = (level > 0) ? (rds + ka->lo) : (rds - ka->hi);
                int hi = (level > 0) ? (rds + ka->hi) : (rds - ka->lo);
                if (lo < -rmax || hi > rmax) continue;
                if (sp->has_cap) {
                    if ((sp->cap_side > 0 ? hi : -lo) > sp->cap_bound) continue;
                }
                int nlevel = ka->flip ? -level : level;
                if (sp->has_end_level && nlevel != sp->end_level) continue;
                uint8_t na, nfl;
                if (two) {
                    na = (a == 2u) ? 3u : 1u;
                    nfl = (prev == 1u) ? 2u : 0u;
                } else {
                    na = 0u;
                    nfl = (d->n == 6) ? 1u : 0u;
                }
                bd_bstate_t st = {ka->last, (int8_t)nlevel, na, nfl, (int16_t)ea, (int16_t)(ea + eb)};
                if (sp->has_end_req && !bstate_eq(st, sp->end_req)) continue;
                end_info_t ei = {st, sc + lf * dot[ca], (uint16_t)li, (uint16_t)idx, (uint8_t)di};
                offer_end_dedup(bs, ei);
            }

            uint16_t m = g_cls_mask[c_cls] & wfit & bs->bmask_c[pl][p_cur][r_idx];
            while (m != 0u) {
                int wi = hd_ctz32(m);
                m &= (uint16_t)(m - 1u);
                int dl = g_w_nl[wi];
                if (li + dl > nl) continue;
                if (sp->has_cap) {
                    int lo = rds + g_w_lo_c[c_cls][wi];
                    int hi = rds + g_w_hi_c[c_cls][wi];
                    if ((sp->cap_side > 0 ? hi : -lo) > sp->cap_bound) continue;
                }
                int drds = g_w_drds[c_cls][wi];
                int dr_idx = ((dl & 1) == 0) ? (drds >> 1) : ((drds + diff_rmin) >> 1);
                int nr_idx = r_idx + dr_idx;
                uint16_t ncid = (uint16_t)((int)g_w_next_cls[c_cls][wi] * BD_N_RDS + nr_idx);
                relax_c(bs, (li + dl) & (BD_RING - 1), ncid, sc + wdelta[pl][wi],
                        (uint16_t)idx, (uint8_t)wi, (uint8_t)li);
            }
        }
        bs->touched_c_len[slot] = 0;
    }
    return 1;
}

static void solve_beam_wide(block_solver_t *bs,
                            const block_spec_t *sp,
                            const bd_bstate_t *starts,
                            const float *start_scores,
                            int nstarts,
                            float beam) {
    for (int s = 0; s < BD_RING; s++) {
        if (bs->cell_w[s] == NULL) {
            bs->cell_w[s] = (dp_cell_t *)malloc(sizeof(dp_cell_t) * BD_NSTATE_WIDE);
            for (int i = 0; i < BD_NSTATE_WIDE; i++) bs->cell_w[s][i].score = BD_NEG_INF;
        }
        for (int t = 0; t < bs->touched_w_len[s]; t++) {
            bs->cell_w[s][bs->touched_w[s][t]].score = BD_NEG_INF;
        }
        bs->touched_w_len[s] = 0;
    }

    const int nbits = sp->nbits;
    const int nl = nbits / 2;
    const int sync_len = sp->has_sync ? BD_SYNC_CBS : 0;
    const int rmax = (sp->rds_max < BD_RDS_OFF - 14) ? sp->rds_max : (BD_RDS_OFF - 14);
    bs->nbits = nbits;
    bs->sync_len = sync_len;
    bs->ends_len = 0;
    bs->end_gen++;
    if (bs->end_gen == 0) {
        memset(bs->end_keys, 0, sizeof(bs->end_keys));
        bs->end_gen = 1;
    }

    if (bs->bmask_w_rmax != rmax) {
        for (int pl = 0; pl < 4; pl++) {
            for (int r = 0; r < 128; r++) {
                int rds = r - BD_RDS_OFF;
                uint16_t m = 0;
                for (int wi = 0; wi < 13; wi++) {
                    if (rds + g_w_lo[pl][wi] >= -rmax && rds + g_w_hi[pl][wi] <= rmax) {
                        m |= (uint16_t)(1u << wi);
                    }
                }
                bs->bmask_w[pl][r] = m;
            }
        }
        bs->bmask_w_rmax = rmax;
    }

    int all_free = 1;
    for (int i = 0; i < nbits; i++) {
        if (sp->fixed[i] != 2) { all_free = 0; break; }
    }
    if (sp->has_sync) memcpy(bs->sync, sp->sync, BD_SYNC_CBS);

    for (int k = 0; k < nstarts && k < 64; k++) {
        bd_bstate_t st = starts[k];
        int level = st.level;
        int rds = st.rds;
        bs->start_level[k] = level;
        bs->start_rds[k] = rds;
        float sc = start_scores[k];
        uint8_t prev = st.prev;
        uint32_t a = st.a, fl = st.fl;
        if (sp->has_sync) {
            for (int t = 0; t < BD_SYNC_CBS; t++) {
                if (sp->sync[t] != 0) level = -level;
                rds += level;
                sc += (float)level * sp->c[t];
            }
            prev = sp->sync[BD_SYNC_CBS - 1];
            a = 0; fl = 0;
        }
        if (abs(rds) > rmax) continue;
        uint32_t id = wide_sid(prev, level, a, 0, fl, rds);
        dp_cell_t *c = &bs->cell_w[0][id];
        if (sc > c->score) {
            if (c->score == BD_NEG_INF && bs->touched_w_len[0] < 2048) {
                bs->touched_w[0][bs->touched_w_len[0]++] = id;
            }
            c->score = sc;
            c->bp = pack_bp((uint16_t)k, 0, 0);
        }
    }

    for (int li = 0; li < nl; li++) {
        int slot = li & (BD_RING - 1);
        int i = li * 2;
        int pcb = sync_len + li * 3;
        dp_layer_t *L = &bs->layers[li];
        int ntouched = bs->touched_w_len[slot];
        L->count = ntouched;
        float layer_best = BD_NEG_INF;
        for (int idx = 0; idx < ntouched; idx++) {
            uint32_t id = bs->touched_w[slot][idx];
            dp_cell_t c = bs->cell_w[slot][id];
            L->states[idx] = id;
            L->back_from[idx] = (uint16_t)(c.bp & 0xFFFFu);
            L->back_word[idx] = (uint8_t)((c.bp >> 16) & 0xFFu);
            L->src_layer[idx] = (uint8_t)((c.bp >> 24) & 0xFFu);
            if (c.score > layer_best) layer_best = c.score;
        }
        float thresh = (beam > 0.0f) ? (layer_best - beam) : BD_NEG_INF;
        int room = nbits - 2 - i;
        float dot[BD_NCODES];
        memset(dot, 0, sizeof(dot));
        for (int ci = 0; ci < BD_NCODES; ci++) {
            const code_t *code = &g_codes[ci];
            if (pcb + code->len <= sp->c_len) {
                float lv = 1.0f, acc = 0.0f;
                for (int k = 0; k < code->len; k++) {
                    if (code->c[k] != 0) lv = -lv;
                    acc += lv * sp->c[pcb + k];
                }
                dot[ci] = acc;
            }
        }
        uint16_t wfit = g_wfit_free[room];
        uint16_t dmask = g_dmask_free[room];
        if (!all_free) {
            wfit = 0;
            for (int wi = 0; wi < 13; wi++) {
                if (WORDS[wi].n <= room && fits_fixed(sp->fixed, i, WORDS[wi].bits, WORDS[wi].n, 0)) {
                    wfit |= (uint16_t)(1u << wi);
                }
            }
            dmask = 0;
            for (int di = 0; di < 12; di++) {
                if (DCW[di].n == room + 2 && fits_fixed(sp->fixed, i, DCW[di].bits, DCW[di].n, 1)) {
                    dmask |= (uint16_t)(1u << di);
                }
            }
        }
        float wdelta[4][13];
        for (int pl = 0; pl < 4; pl++) {
            float lf = (pl % 2 == 0) ? 1.0f : -1.0f;
            int prev = pl / 2;
            for (int wi = 0; wi < 13; wi++) wdelta[pl][wi] = lf * dot[g_w_code[prev][wi]];
        }

        for (int idx = 0; idx < ntouched; idx++) {
            uint32_t id = L->states[idx];
            float sc = bs->cell_w[slot][id].score;
            if (sc < thresh) continue;
            uint8_t prev = (uint8_t)(id & 1u);
            int lv = (int)((id >> 1) & 1u);
            int level = lv ? -1 : 1;
            uint32_t a = (id >> 2) & 3u;
            uint32_t need = (id >> 4) & 1u;
            uint32_t fl = (id >> 5) & 3u;
            int rds = (int)(id >> 7) - BD_RDS_OFF;
            float lf = (float)level;
            int pl = (int)prev * 2 + lv;

            uint16_t dm = dmask;
            while (dm != 0u) {
                int di = hd_ctz32(dm);
                dm &= (uint16_t)(dm - 1u);
                const dcword_t *d = &DCW[di];
                int two = (d->n == 2);
                int ca = (d->a == BD_C11) ? (BD_C11 + prev) : d->a;
                int cb = (d->b == BD_C11) ? (BD_C11 + prev) : d->b;
                const code_t *ka = &g_codes[ca];
                const code_t *kb = &g_codes[cb];
                if (need == 1u && !(ka->s010 && kb->s010)) continue;
                if (a == 3u && (ka->s010 || kb->s010)) continue;
                if (fl == 1u && !two) continue;
                int ea = rds + level * ka->end;
                int eb = rds + level * kb->end;
                if (sp->sig * (ea + eb) < 2 * sp->gm) continue;
                int pa = rds + level * ka->pre;
                int pb = rds + level * kb->pre;
                if (sp->has_m2_in) {
                    int m2 = sp->m2_in, em = sp->emargin;
                    if (abs(m2 - ea) - abs(ea) < em || abs(m2 - eb) - abs(eb) < em ||
                        abs(m2 - pa) - abs(pa) < em || abs(m2 - pb) - abs(pb) < em) continue;
                } else {
                    if (sp->sig * ea < sp->gs || sp->sig * eb < sp->gs ||
                        sp->sig * pa < sp->gs || sp->sig * pb < sp->gs) continue;
                }
                int lo = (level > 0) ? (rds + ka->lo) : (rds - ka->hi);
                int hi = (level > 0) ? (rds + ka->hi) : (rds - ka->lo);
                if (lo < -rmax || hi > rmax) continue;
                if (sp->has_cap && (sp->cap_side > 0 ? hi : -lo) > sp->cap_bound) continue;
                int nlevel = ka->flip ? -level : level;
                if (sp->has_end_level && nlevel != sp->end_level) continue;
                uint8_t na, nfl;
                if (two) { na = (a == 2u) ? 3u : 1u; nfl = (prev == 1u) ? 2u : 0u; }
                else { na = 0u; nfl = (d->n == 6) ? 1u : 0u; }
                bd_bstate_t st = {ka->last, (int8_t)nlevel, na, nfl, (int16_t)ea, (int16_t)(ea + eb)};
                if (sp->has_end_req && !bstate_eq(st, sp->end_req)) continue;
                end_info_t ei = {st, sc + lf * dot[ca], (uint16_t)li, (uint16_t)idx, (uint8_t)di};
                offer_end_dedup(bs, ei);
            }

            uint16_t m = g_classmask[id & 0x7Fu] & wfit & bs->bmask_w[pl][id >> 7];
            while (m != 0u) {
                int wi = hd_ctz32(m);
                m &= (uint16_t)(m - 1u);
                if (sp->has_cap) {
                    int lo = rds + g_w_lo[pl][wi];
                    int hi = rds + g_w_hi[pl][wi];
                    if ((sp->cap_side > 0 ? hi : -lo) > sp->cap_bound) continue;
                }
                int nr = (int)(id >> 7) + g_w_end[pl][wi];
                uint32_t nid = g_w_base[pl][a][wi] | ((uint32_t)nr << 7);
                int nslot = (li + WORDS[wi].n / 2) & (BD_RING - 1);
                dp_cell_t *c = &bs->cell_w[nslot][nid];
                float nsc = sc + wdelta[pl][wi];
                if (nsc > c->score) {
                    if (c->score == BD_NEG_INF && bs->touched_w_len[nslot] < 2048) {
                        bs->touched_w[nslot][bs->touched_w_len[nslot]++] = nid;
                    }
                    c->score = nsc;
                    c->bp = pack_bp((uint16_t)idx, (uint8_t)wi, (uint8_t)li);
                }
            }
        }
        for (int idx = 0; idx < ntouched; idx++) {
            bs->cell_w[slot][bs->touched_w[slot][idx]].score = BD_NEG_INF;
        }
        bs->touched_w_len[slot] = 0;
    }
}

static void block_solver_solve(block_solver_t *bs,
                               const block_spec_t *sp,
                               const bd_bstate_t *starts,
                               const float *start_scores,
                               int nstarts) {
    if (!solve_beam_compact(bs, sp, starts, start_scores, nstarts, sp->beam)) {
        solve_beam_wide(bs, sp, starts, start_scores, nstarts, sp->beam);
    }
    if (bs->ends_len == 0 && sp->beam > 0.0f) {
        if (!solve_beam_compact(bs, sp, starts, start_scores, nstarts, 0.0f)) {
            solve_beam_wide(bs, sp, starts, start_scores, nstarts, 0.0f);
        }
    }
}

static void block_solver_path_into(const block_solver_t *bs, int e_idx, path_info_t *out) {
    const end_info_t *end = &bs->ends[e_idx];
    uint8_t  w_layer[BD_MAXL + 1];
    uint16_t w_idx[BD_MAXL + 1];
    uint8_t  w_word[BD_MAXL + 1];
    int nw = 0;

    int li = end->from_layer;
    int idx = end->from_idx;
    w_layer[nw] = (uint8_t)li;
    w_idx[nw] = (uint16_t)idx;
    w_word[nw] = (uint8_t)(16 + end->dcw);
    nw++;
    while (li > 0) {
        const dp_layer_t *L = &bs->layers[li];
        uint16_t f = L->back_from[idx];
        uint8_t w = L->back_word[idx];
        int s = L->src_layer[idx];
        w_layer[nw] = (uint8_t)s;
        w_idx[nw] = f;
        w_word[nw] = w;
        nw++;
        li = s;
        idx = f;
    }

    int start = bs->layers[0].back_from[idx];
    uint64_t bits = 0;
    int tlen = 0;
    int level = bs->start_level[start];
    int rds = bs->start_rds[start];
    for (int t = 0; t < bs->sync_len; t++) {
        if (bs->sync[t] != 0) level = -level;
        rds += level;
        out->track[tlen++] = rds;
    }
    int alt_len = 0;
    for (int i = nw - 1; i >= 0; i--) {
        uint32_t id = bs->layers[w_layer[i]].states[w_idx[i]];
        int prev = (int)(id & 1u);
        uint8_t word = w_word[i];
        uint8_t wb;
        int n, ca, cb = -1;
        if (word >= 16) {
            const dcword_t *d = &DCW[word - 16];
            wb = d->bits; n = d->n;
            ca = (d->a == BD_C11) ? (BD_C11 + prev) : d->a;
            cb = (d->b == BD_C11) ? (BD_C11 + prev) : d->b;
        } else {
            const word_t *w = &WORDS[word];
            wb = w->bits; n = w->n;
            ca = (w->code == BD_C11) ? (BD_C11 + prev) : w->code;
        }
        bits = (bits << n) | (uint64_t)wb;
        if (cb >= 0) {
            const code_t *kb = &g_codes[cb];
            int lv = level, r2 = rds;
            for (int t = 0; t < kb->len; t++) {
                if (kb->c[t] != 0) lv = -lv;
                r2 += lv;
                out->alt[t] = r2;
            }
            alt_len = kb->len;
        }
        const code_t *ka = &g_codes[ca];
        for (int t = 0; t < ka->len; t++) {
            if (ka->c[t] != 0) level = -level;
            rds += level;
            out->track[tlen++] = rds;
        }
    }
    out->start = start;
    out->nbits = bs->nbits;
    out->bits = bits;
    out->track_len = tlen;
    out->alt_len = alt_len;
}

static uint8_t compute_fail_mask(int m2_in, const path_info_t *p) {
    const int n = p->track_len;
    const int dc_bit = (int)(p->bits & 1ULL);
    const int64_t m2 = (int64_t)m2_in;
    uint8_t mask = 0;
    int e[BD_BLOCK_CBS + BD_SYNC_CBS];
    for (int ph = 0; ph < 2; ph++) {
        memcpy(e, p->track, (size_t)n * sizeof(int));
        if (ph != dc_bit) {
            memcpy(e + n - p->alt_len, p->alt, (size_t)p->alt_len * sizeof(int));
        }
        int mn = INT_MAX, mx = INT_MIN;
        int64_t s1 = 0, sq_a = 0;
        for (int k = 0; k < n; k++) {
            int x = e[k];
            if (x < mn) mn = x;
            if (x > mx) mx = x;
            s1 += x;
            sq_a += (int64_t)x * (int64_t)x;
        }
        int64_t pk_a = llabs((int64_t)mn);
        if (llabs((int64_t)mx) > pk_a) pk_a = llabs((int64_t)mx);
        int64_t pk_b = llabs(m2 - (int64_t)mn);
        if (llabs(m2 - (int64_t)mx) > pk_b) pk_b = llabs(m2 - (int64_t)mx);
        int64_t sq_b = sq_a - 2 * m2 * s1 + (int64_t)n * m2 * m2;
        int64_t e_end = e[n - 1];
        int64_t e_pre = e[n - 4];
        if (llabs(e_end) >= llabs(m2 - e_end)) mask |= (uint8_t)(1u << (4 * ph));
        if (llabs(e_pre) >= llabs(m2 - e_pre)) mask |= (uint8_t)(1u << (1 + 4 * ph));
        if (pk_a >= pk_b)                      mask |= (uint8_t)(1u << (2 + 4 * ph));
        if (sq_a >= sq_b)                      mask |= (uint8_t)(1u << (3 + 4 * ph));
    }
    return mask;
}

/* =========================================================================
 * Sharded Open-Addressing Memo Tables (Single-Block, Super-Block, BIS, Bridge)
 * ========================================================================= */

typedef struct {
    bd_bstate_t end;
    float       score;
    uint64_t    bits;
    uint8_t     fail;
} trans_t;

typedef struct {
    uint8_t count;
    trans_t items[BD_MAX_TKEEP];
} trans_list_t;

typedef struct {
    bd_bstate_t end;
    float       score;
    uint64_t    bits[4];
    uint8_t     fail[4];
} super_trans_t;

typedef struct {
    uint8_t       count;
    super_trans_t items[BD_MAX_TKEEP];
} super_list_t;

static inline uint64_t mix64(uint64_t x) {
    x ^= x >> 30;
    x *= 0xBF58476D1CE4E5B9ULL;
    x ^= x >> 27;
    x *= 0x94D049BB133111EBULL;
    x ^= x >> 31;
    return x;
}

/* Generic fixed-capacity open-addressing hash map for fast zero-churn memoization */
#define SINGLE_SHARD_CAP 8192
#define SUPER_SHARD_CAP  8192
#define BIS_SHARD_CAP    8192
#define BRIDGE_CAP       4096

typedef struct {
    uint64_t     k0;
    uint64_t     k1;
    uint8_t      used;
    trans_list_t val;
} single_slot_t;

typedef struct {
    hd_rwlock_t      lock;
    single_slot_t   *slots; /* lazily allocated [SINGLE_SHARD_CAP] */
    int              count;
} single_shard_t;

typedef struct {
    uint64_t     k0;
    uint64_t     k1;
    uint8_t      used;
    super_list_t val;
} super_slot_t;

typedef struct {
    hd_rwlock_t      lock;
    super_slot_t    *slots; /* lazily allocated [SUPER_SHARD_CAP] */
    int              count;
} super_shard_t;

typedef struct {
    uint64_t k0;
    uint64_t k1;
    uint8_t  used;
    uint8_t  ok;
    uint8_t  b20[20];
    float    score;
    uint32_t nonrobust;
} bridge_slot_t;

static single_shard_t  g_single_shards[BD_SHARDS];
static super_shard_t   g_super_shards[BD_SHARDS];
static single_shard_t  g_bis_shards[BD_SHARDS];
static hd_rwlock_t     g_bridge_lock = HD_RWLOCK_INIT;
static bridge_slot_t   g_bridge_cache[BRIDGE_CAP];
static hd_once_t       g_memo_once = HD_ONCE_INIT;

static void memo_init(void) {
    for (int i = 0; i < BD_SHARDS; i++) {
        hd_rwlock_init(&g_single_shards[i].lock);
        g_single_shards[i].slots = NULL;
        g_single_shards[i].count = 0;

        hd_rwlock_init(&g_super_shards[i].lock);
        g_super_shards[i].slots = NULL;
        g_super_shards[i].count = 0;

        hd_rwlock_init(&g_bis_shards[i].lock);
        g_bis_shards[i].slots = NULL;
        g_bis_shards[i].count = 0;
    }
    memset(g_bridge_cache, 0, sizeof(g_bridge_cache));
}

static int single_shard_get(single_shard_t *sh, uint64_t k0, uint64_t k1, trans_list_t *out) {
    hd_rwlock_rdlock(&sh->lock);
    if (sh->slots == NULL) { hd_rwlock_rdunlock(&sh->lock); return 0; }
    uint32_t i = (uint32_t)mix64(k0 ^ (k1 * 0x9E3779B97F4A7C15ULL)) & (SINGLE_SHARD_CAP - 1);
    for (int probe = 0; probe < 32; probe++) {
        const single_slot_t *sl = &sh->slots[i];
        if (!sl->used) break;
        if (sl->k0 == k0 && sl->k1 == k1) {
            *out = sl->val;
            hd_rwlock_rdunlock(&sh->lock);
            return 1;
        }
        i = (i + 1) & (SINGLE_SHARD_CAP - 1);
    }
    hd_rwlock_rdunlock(&sh->lock);
    return 0;
}

static void single_shard_put(single_shard_t *sh, uint64_t k0, uint64_t k1, const trans_list_t *val) {
    hd_rwlock_wrlock(&sh->lock);
    if (sh->slots == NULL) {
        sh->slots = (single_slot_t *)calloc(SINGLE_SHARD_CAP, sizeof(single_slot_t));
        if (sh->slots == NULL) { hd_rwlock_wrunlock(&sh->lock); return; }
    }
    if (sh->count >= (SINGLE_SHARD_CAP * 3) / 4) {
        /* Evict cleanly when shard fills so bounded memory stays O(1). */
        memset(sh->slots, 0, SINGLE_SHARD_CAP * sizeof(single_slot_t));
        sh->count = 0;
    }
    uint32_t i = (uint32_t)mix64(k0 ^ (k1 * 0x9E3779B97F4A7C15ULL)) & (SINGLE_SHARD_CAP - 1);
    for (int probe = 0; probe < 32; probe++) {
        single_slot_t *sl = &sh->slots[i];
        if (!sl->used) {
            sl->k0 = k0; sl->k1 = k1; sl->used = 1; sl->val = *val;
            sh->count++;
            break;
        }
        if (sl->k0 == k0 && sl->k1 == k1) {
            sl->val = *val;
            break;
        }
        i = (i + 1) & (SINGLE_SHARD_CAP - 1);
    }
    hd_rwlock_wrunlock(&sh->lock);
}

static int super_shard_get(super_shard_t *sh, uint64_t k0, uint64_t k1, super_list_t *out) {
    hd_rwlock_rdlock(&sh->lock);
    if (sh->slots == NULL) { hd_rwlock_rdunlock(&sh->lock); return 0; }
    uint32_t i = (uint32_t)mix64(k0 ^ (k1 * 0x9E3779B97F4A7C15ULL)) & (SUPER_SHARD_CAP - 1);
    for (int probe = 0; probe < 32; probe++) {
        const super_slot_t *sl = &sh->slots[i];
        if (!sl->used) break;
        if (sl->k0 == k0 && sl->k1 == k1) {
            *out = sl->val;
            hd_rwlock_rdunlock(&sh->lock);
            return 1;
        }
        i = (i + 1) & (SUPER_SHARD_CAP - 1);
    }
    hd_rwlock_rdunlock(&sh->lock);
    return 0;
}

static void super_shard_put(super_shard_t *sh, uint64_t k0, uint64_t k1, const super_list_t *val) {
    hd_rwlock_wrlock(&sh->lock);
    if (sh->slots == NULL) {
        sh->slots = (super_slot_t *)calloc(SUPER_SHARD_CAP, sizeof(super_slot_t));
        if (sh->slots == NULL) { hd_rwlock_wrunlock(&sh->lock); return; }
    }
    if (sh->count >= (SUPER_SHARD_CAP * 3) / 4) {
        memset(sh->slots, 0, SUPER_SHARD_CAP * sizeof(super_slot_t));
        sh->count = 0;
    }
    uint32_t i = (uint32_t)mix64(k0 ^ (k1 * 0x9E3779B97F4A7C15ULL)) & (SUPER_SHARD_CAP - 1);
    for (int probe = 0; probe < 32; probe++) {
        super_slot_t *sl = &sh->slots[i];
        if (!sl->used) {
            sl->k0 = k0; sl->k1 = k1; sl->used = 1; sl->val = *val;
            sh->count++;
            break;
        }
        if (sl->k0 == k0 && sl->k1 == k1) {
            sl->val = *val;
            break;
        }
        i = (i + 1) & (SUPER_SHARD_CAP - 1);
    }
    hd_rwlock_wrunlock(&sh->lock);
}

/* Lock-free per-worker L1 caches so hot hits never touch an rwlock */
#define L1_SINGLE_CAP 8192
#define L1_SUPER_CAP  8192
#define L1_BIS_CAP    4096

typedef struct {
    bd_bstate_t st;
    float       score;
    uint32_t    from;
    uint64_t    bits;
    uint8_t     fail;
    uint8_t     step_len;
    uint32_t    sup_idx;
} dp_node_t;

typedef struct {
    uint64_t bits[4];
    uint8_t  fail[4];
} super_step_t;

typedef struct {
    uint64_t entries[BD_MERGE_SLOTS];
    uint32_t vals[BD_MERGE_SLOTS];
    uint32_t cur;
} merge_table_t;

static inline void merge_begin(merge_table_t *mt) {
    mt->cur++;
    if (mt->cur == 0) {
        memset(mt->entries, 0, sizeof(mt->entries));
        mt->cur = 1;
    }
}

static inline int merge_slot(merge_table_t *mt, uint32_t key, int next_len, int *out_is_new) {
    uint32_t i = (uint32_t)((key * 0x9E3779B1u) >> 20) & (BD_MERGE_SLOTS - 1);
    uint64_t tag = ((uint64_t)mt->cur) << 32;
    for (;;) {
        uint64_t e = mt->entries[i];
        if ((uint32_t)(e >> 32) != mt->cur) {
            mt->entries[i] = tag | (uint64_t)key;
            mt->vals[i] = (uint32_t)next_len;
            *out_is_new = 1;
            return next_len;
        }
        if ((uint32_t)e == key) {
            *out_is_new = 0;
            return (int)mt->vals[i];
        }
        i = (i + 1) & (BD_MERGE_SLOTS - 1);
    }
}

struct bd_planner {
    bd_lock_params_t lp;
    bd_lock_params_t lp_wide;
    uint32_t         lp_sig;
    int              shared;
    block_solver_t   solver;
    path_info_t      pathbuf;
    merge_table_t    merge;
    merge_table_t    sup_merge;

    /* Per-planner lock-free L1 caches */
    single_slot_t    l1_single[L1_SINGLE_CAP];
    super_slot_t     l1_super[L1_SUPER_CAP];
    single_slot_t    l1_bis[L1_BIS_CAP];

    /* Flat DP arenas sized for 431 * 28 = 12,068 DC blocks */
    dp_node_t       *arena;
    size_t           arena_cap;
    super_step_t    *super_arena;
    size_t           super_cap;
    int             *step_b;
    uint32_t        *step_off;
    size_t           step_cap;

    /* Heap-backed scratch buffers (keeps GCD worker stack usage < 16 KB) */
    bd_frame_job_t   jobs_buf[BD_DESIGN_FRAMES];
    uint8_t          ldc_buf[(BD_DESIGN_FRAMES + 1) * BD_LDC_COLS];
    dp_node_t        next_buf[256];
    dp_node_t        cand_buf[512];

    uint64_t         memo_hits;
    uint64_t         memo_misses;
};

bd_frame_job_t *bd_planner_jobs_buf(bd_planner_t *pl) {
    return pl ? pl->jobs_buf : NULL;
}

static uint32_t compute_lp_sig(const bd_lock_params_t *lp) {
    uint64_t h = 0x517CC1B727220A95ULL;
    h = mix64(h ^ (uint64_t)(uint32_t)lp->g_m);
    h = mix64(h ^ (uint64_t)(uint32_t)lp->g_s);
    h = mix64(h ^ (uint64_t)(uint32_t)lp->rds_max);
    h = mix64(h ^ (uint64_t)(uint32_t)lp->emargin);
    h = mix64(h ^ (uint64_t)(uint32_t)lp->keep);
    h = mix64(h ^ (uint64_t)(uint32_t)lp->tkeep);
    uint32_t fb;
    memcpy(&fb, &lp->beam, 4); h = mix64(h ^ fb);
    memcpy(&fb, &lp->penalty, 4); h = mix64(h ^ fb);
    h = mix64(h ^ (uint64_t)(uint32_t)lp->phi_bins);
    h = mix64(h ^ (uint64_t)(uint32_t)lp->sigma0);
    h = mix64(h ^ (uint64_t)(uint32_t)lp->repair);
    return (uint32_t)(h ^ (h >> 32));
}

bd_planner_t *bd_planner_create(const bd_lock_params_t *lp_in, int use_shared_memo) {
    hd_call_once(&g_tables_once, tables_init);
    hd_call_once(&g_memo_once, memo_init);
    bd_planner_t *pl = (bd_planner_t *)calloc(1, sizeof(bd_planner_t));
    if (!pl) return NULL;
    pl->lp = lp_in ? *lp_in : bd_lock_params_default();
    if (pl->lp.tkeep > BD_MAX_TKEEP) pl->lp.tkeep = BD_MAX_TKEEP;
    pl->lp_wide = pl->lp;
    pl->lp_wide.rds_max = 40;
    pl->lp_wide.keep = 48;
    pl->lp_wide.beam = 30.0f;
    pl->lp_wide.beam_in = 0.0f;
    pl->lp_sig = compute_lp_sig(&pl->lp);
    pl->shared = use_shared_memo;
    block_solver_init(&pl->solver);

    pl->arena_cap = 1u << 17; /* 131072 nodes */
    pl->arena = (dp_node_t *)malloc(pl->arena_cap * sizeof(dp_node_t));
    pl->super_cap = 1u << 16;
    pl->super_arena = (super_step_t *)malloc(pl->super_cap * sizeof(super_step_t));
    pl->step_cap = 16384;
    pl->step_b = (int *)malloc(pl->step_cap * sizeof(int));
    pl->step_off = (uint32_t *)malloc(pl->step_cap * sizeof(uint32_t));
    if (!pl->arena || !pl->super_arena || !pl->step_b || !pl->step_off) {
        bd_planner_destroy(pl);
        return NULL;
    }
    return pl;
}

void bd_planner_destroy(bd_planner_t *pl) {
    if (!pl) return;
    block_solver_free(&pl->solver);
    free(pl->arena);
    free(pl->super_arena);
    free(pl->step_b);
    free(pl->step_off);
    free(pl);
}

/* Sort helpers (descending score) */
static int cmp_end_desc(const void *a, const void *b) {
    float sa = ((const end_info_t *)a)->score;
    float sb = ((const end_info_t *)b)->score;
    return (sa < sb) ? 1 : ((sa > sb) ? -1 : 0);
}

static int cmp_trans_desc(const void *a, const void *b) {
    float sa = ((const trans_t *)a)->score;
    float sb = ((const trans_t *)b)->score;
    return (sa < sb) ? 1 : ((sa > sb) ? -1 : 0);
}

static int cmp_node_desc(const void *a, const void *b) {
    float sa = ((const dp_node_t *)a)->score;
    float sb = ((const dp_node_t *)b)->score;
    return (sa < sb) ? 1 : ((sa > sb) ? -1 : 0);
}

static int cmp_super_desc(const void *a, const void *b) {
    float sa = ((const super_trans_t *)a)->score;
    float sb = ((const super_trans_t *)b)->score;
    return (sa < sb) ? 1 : ((sa > sb) ? -1 : 0);
}

/* =========================================================================
 * Single-Block Transfer Function + Repair + Memoization
 * ========================================================================= */

static void compute_transfer(bd_planner_t *pl,
                             const bd_lock_params_t *lp,
                             const float *c,
                             int c_len,
                             const uint8_t *sync_opt,
                             const uint8_t *fixed,
                             int nbits,
                             int sig,
                             bd_bstate_t start,
                             int has_end_req,
                             bd_bstate_t end_req,
                             int has_end_level,
                             int end_level,
                             trans_list_t *out) {
    block_spec_t sp;
    memset(&sp, 0, sizeof(sp));
    sp.c = c;
    sp.c_len = c_len;
    if (sync_opt) { sp.has_sync = 1; memcpy(sp.sync, sync_opt, BD_SYNC_CBS); }
    sp.fixed = fixed;
    sp.nbits = nbits;
    sp.sig = sig;
    sp.gm = lp->g_m;
    sp.gs = lp->g_s;
    sp.rds_max = lp->rds_max;
    sp.has_m2_in = (start.m2 != BD_NO_M2);
    sp.m2_in = start.m2;
    sp.emargin = lp->emargin;
    sp.has_end_req = has_end_req;
    sp.end_req = end_req;
    sp.has_end_level = has_end_level;
    sp.end_level = end_level;
    sp.beam = lp->beam_in;

    float sc0 = 0.0f;
    block_solver_solve(&pl->solver, &sp, &start, &sc0, 1);
    int nends = pl->solver.ends_len;
    if (nends == 0) { out->count = 0; return; }
    qsort(pl->solver.ends, (size_t)nends, sizeof(end_info_t), cmp_end_desc);

    trans_t buf[256];
    int nbuf = 0;
    int todo_idx[256];
    bd_bstate_t todo_st[256];
    int ntodo = 0;

    float best = pl->solver.ends[0].score;
    float b_clean = BD_NEG_INF;
    for (int k = 0; k < nends && nbuf < 256; k++) {
        end_info_t e = pl->solver.ends[k];
        if (e.score < best - 2.0f * lp->beam || e.score < b_clean - lp->beam) break;
        block_solver_path_into(&pl->solver, k, &pl->pathbuf);
        uint8_t fail = (start.m2 != BD_NO_M2) ? compute_fail_mask(start.m2, &pl->pathbuf) : 0u;
        if (fail == 0u) {
            if (e.score > b_clean) b_clean = e.score;
        } else if (lp->repair && ntodo < 256) {
            todo_idx[ntodo] = nbuf;
            todo_st[ntodo] = e.st;
            ntodo++;
        }
        buf[nbuf].end = e.st;
        buf[nbuf].score = e.score;
        buf[nbuf].bits = pl->pathbuf.bits;
        buf[nbuf].fail = fail;
        nbuf++;
    }

    if (start.m2 != BD_NO_M2 && ntodo > 0) {
        int m2 = start.m2;
        int side = (m2 > 0) ? 1 : -1;
        for (int ti = 0; ti < ntodo; ti++) {
            int oi = todo_idx[ti];
            if (buf[oi].score < b_clean - lp->beam) continue;
            for (int extra = 1; extra >= 0; extra--) {
                block_spec_t rsp = sp;
                rsp.has_cap = 1;
                rsp.cap_side = side;
                rsp.cap_bound = abs(m2) / 2 + extra;
                rsp.has_end_req = 1;
                rsp.end_req = todo_st[ti];
                rsp.beam = 0.0f;
                block_solver_solve(&pl->solver, &rsp, &start, &sc0, 1);
                if (pl->solver.ends_len == 0) continue;
                block_solver_path_into(&pl->solver, 0, &pl->pathbuf);
                if (compute_fail_mask(m2, &pl->pathbuf) == 0u) {
                    float sc = pl->solver.ends[0].score;
                    if (sc > b_clean) b_clean = sc;
                    buf[oi].end = todo_st[ti];
                    buf[oi].score = sc;
                    buf[oi].bits = pl->pathbuf.bits;
                    buf[oi].fail = 0;
                    break;
                }
            }
        }
    }

    float best_final = BD_NEG_INF;
    for (int i = 0; i < nbuf; i++) {
        if (buf[i].fail != 0u) buf[i].score -= lp->penalty;
        if (buf[i].score > best_final) best_final = buf[i].score;
    }

    int kept = 0;
    for (int i = 0; i < nbuf; i++) {
        if (buf[i].score >= best_final - lp->beam) {
            buf[kept++] = buf[i];
        }
    }
    if (kept > lp->tkeep) {
        qsort(buf, (size_t)kept, sizeof(trans_t), cmp_trans_desc);
        kept = lp->tkeep;
    }
    if (kept > BD_MAX_TKEEP) kept = BD_MAX_TKEEP;
    out->count = (uint8_t)kept;
    for (int i = 0; i < kept; i++) out->items[i] = buf[i];
}

static inline uint16_t quantize_phi(double phase_b, int phi_bins) {
    double f = phase_b - floor(phase_b);
    if (f < 0.0) f += 1.0;
    uint32_t q = (uint32_t)llround(f * (double)phi_bins) % (uint32_t)phi_bins;
    return (uint16_t)q;
}

static void get_memo_trans(bd_planner_t *pl,
                           const bd_lock_params_t *lp,
                           int32_t dbin,
                           double dq,
                           uint16_t phi,
                           uint8_t kind,
                           int sig,
                           const uint8_t *sync_opt,
                           const uint8_t *fixed,
                           int nbits,
                           int has_end_level,
                           int end_level,
                           bd_bstate_t start,
                           trans_list_t *out) {
    uint32_t spack = bstate_pack(start);
    uint64_t k0 = ((uint64_t)(uint32_t)dbin << 32) | (uint64_t)spack;
    uint64_t k1 = ((uint64_t)pl->lp_sig << 32) | ((uint64_t)(uint8_t)sig << 24)
                | ((uint64_t)kind << 16) | (uint64_t)phi;

    uint32_t l1_idx = (uint32_t)mix64(k0 ^ (k1 * 0x9E3779B97F4A7C15ULL)) & (L1_SINGLE_CAP - 1);
    if (pl->l1_single[l1_idx].used && pl->l1_single[l1_idx].k0 == k0 && pl->l1_single[l1_idx].k1 == k1) {
        pl->memo_hits++;
        *out = pl->l1_single[l1_idx].val;
        return;
    }
    uint32_t sh_idx = (uint32_t)mix64(((uint64_t)(uint32_t)dbin << 32) | ((uint64_t)phi << 16)
                                      | ((uint64_t)kind << 8) | (uint8_t)sig) & (BD_SHARDS - 1);
    if (pl->shared && single_shard_get(&g_single_shards[sh_idx], k0, k1, out)) {
        pl->memo_hits++;
        pl->l1_single[l1_idx].k0 = k0;
        pl->l1_single[l1_idx].k1 = k1;
        pl->l1_single[l1_idx].used = 1;
        pl->l1_single[l1_idx].val = *out;
        return;
    }

    pl->memo_misses++;
    float cbuf[BD_BLOCK_CBS];
    fill_cbuf(cbuf, (double)phi / (double)lp->phi_bins, dq);
    compute_transfer(pl, lp, cbuf, BD_BLOCK_CBS, sync_opt, fixed, nbits, sig, start,
                     0, start, has_end_level, end_level, out);
    if (pl->shared) single_shard_put(&g_single_shards[sh_idx], k0, k1, out);
    pl->l1_single[l1_idx].k0 = k0;
    pl->l1_single[l1_idx].k1 = k1;
    pl->l1_single[l1_idx].used = 1;
    pl->l1_single[l1_idx].val = *out;
}

static void get_bis_memo_trans(bd_planner_t *pl,
                               const bd_lock_params_t *lp,
                               int32_t dbin,
                               double dq,
                               uint16_t phi_b,
                               uint8_t sk,
                               uint8_t bis_byte,
                               int sig,
                               const uint8_t *fixed,
                               int nbits,
                               bd_bstate_t start,
                               trans_list_t *out) {
    uint32_t spack = bstate_pack(start);
    uint64_t k0 = ((uint64_t)(uint32_t)dbin << 32) | (uint64_t)spack;
    uint64_t k1 = ((uint64_t)pl->lp_sig << 32) | ((uint64_t)bis_byte << 24)
                | ((uint64_t)sk << 16) | (uint64_t)phi_b;

    uint32_t l1_idx = (uint32_t)mix64(k0 ^ (k1 * 0x9E3779B97F4A7C15ULL)) & (L1_BIS_CAP - 1);
    if (pl->l1_bis[l1_idx].used && pl->l1_bis[l1_idx].k0 == k0 && pl->l1_bis[l1_idx].k1 == k1) {
        pl->memo_hits++;
        *out = pl->l1_bis[l1_idx].val;
        return;
    }
    uint32_t sh_idx = (uint32_t)mix64(((uint64_t)(uint32_t)dbin << 32) | ((uint64_t)phi_b << 16)
                                      | ((uint64_t)(30 + sk) << 8) | bis_byte) & (BD_SHARDS - 1);
    if (pl->shared && single_shard_get(&g_bis_shards[sh_idx], k0, k1, out)) {
        pl->memo_hits++;
        pl->l1_bis[l1_idx].k0 = k0;
        pl->l1_bis[l1_idx].k1 = k1;
        pl->l1_bis[l1_idx].used = 1;
        pl->l1_bis[l1_idx].val = *out;
        return;
    }

    pl->memo_misses++;
    float cbuf[BD_BLOCK_CBS];
    fill_cbuf(cbuf, (double)phi_b / (double)lp->bis_phi_bins, dq);
    compute_transfer(pl, lp, cbuf, BD_BLOCK_CBS, NULL, fixed, nbits, sig, start,
                     0, start, 0, 0, out);
    if (pl->shared) single_shard_put(&g_bis_shards[sh_idx], k0, k1, out);
    pl->l1_bis[l1_idx].k0 = k0;
    pl->l1_bis[l1_idx].k1 = k1;
    pl->l1_bis[l1_idx].used = 1;
    pl->l1_bis[l1_idx].val = *out;
}

static void build_super_trans(bd_planner_t *pl,
                              const bd_lock_params_t *lp,
                              int32_t dbin,
                              double dq,
                              uint16_t phi0,
                              uint8_t skind,
                              int len,
                              int sig0,
                              bd_bstate_t start,
                              super_list_t *out) {
    int is_sync0 = (skind >= 1 && skind <= 7);
    int is_end_frame = (skind == 8);
    double base_phase = (double)phi0 / (double)lp->phi_bins;
    uint8_t free46[46];
    memset(free46, 2, sizeof(free46));

    super_trans_t cur_s[64], next_s[64];
    int cur_n = 1;
    memset(&cur_s[0], 0, sizeof(cur_s[0]));
    cur_s[0].end = start;
    cur_s[0].score = 0.0f;

    for (int k = 0; k < len; k++) {
        int sig_k = ((k & 1) == 0) ? sig0 : -sig0;
        double pb_k = base_phase + (double)(k * BD_BLOCK_CBS) * dq;
        uint16_t phi_k = quantize_phi(pb_k, lp->phi_bins);
        uint8_t kind_k = (k == 0 && is_sync0) ? skind : ((k + 1 == len && is_end_frame) ? 12u : 0u);
        uint8_t sync_buf[BD_SYNC_CBS];
        const uint8_t *sync_opt = NULL;
        if (k == 0 && is_sync0) {
            sync_bits_for_order((int)(skind - 1), 0, sync_buf);
            sync_opt = sync_buf;
        }
        int has_el = (k + 1 == len && is_end_frame);
        int el = -sig_k;
        int nbits_k = (k == 0 && is_sync0) ? 26 : 46;

        merge_begin(&pl->sup_merge);
        int next_n = 0;
        float best = BD_NEG_INF;
        for (int si = 0; si < cur_n; si++) {
            trans_list_t tl;
            get_memo_trans(pl, lp, dbin, dq, phi_k, kind_k, sig_k, sync_opt, free46, nbits_k,
                           has_el, el, cur_s[si].end, &tl);
            for (int ti = 0; ti < tl.count; ti++) {
                const trans_t *tr = &tl.items[ti];
                float sc = cur_s[si].score + tr->score;
                int is_new = 0;
                int mi = merge_slot(&pl->sup_merge, bstate_pack(tr->end), next_n, &is_new);
                if (is_new) {
                    if (next_n >= 64) continue;
                    next_s[next_n] = cur_s[si];
                    next_s[next_n].end = tr->end;
                    next_s[next_n].score = sc;
                    next_s[next_n].bits[k] = tr->bits;
                    next_s[next_n].fail[k] = tr->fail;
                    next_n++;
                } else if (sc > next_s[mi].score) {
                    next_s[mi] = cur_s[si];
                    next_s[mi].end = tr->end;
                    next_s[mi].score = sc;
                    next_s[mi].bits[k] = tr->bits;
                    next_s[mi].fail[k] = tr->fail;
                }
                if (sc > best) best = sc;
            }
        }
        if (next_n == 0) { out->count = 0; return; }
        int kept = 0;
        for (int i = 0; i < next_n; i++) {
            if (next_s[i].score >= best - lp->beam) next_s[kept++] = next_s[i];
        }
        int lim = (k + 1 < len) ? lp->keep : lp->tkeep;
        if (kept > lim) {
            qsort(next_s, (size_t)kept, sizeof(super_trans_t), cmp_super_desc);
            kept = lim;
        }
        memcpy(cur_s, next_s, (size_t)kept * sizeof(super_trans_t));
        cur_n = kept;
    }

    if (cur_n > BD_MAX_TKEEP) cur_n = BD_MAX_TKEEP;
    out->count = (uint8_t)cur_n;
    for (int i = 0; i < cur_n; i++) out->items[i] = cur_s[i];
}

static void get_super_trans(bd_planner_t *pl,
                            const bd_lock_params_t *lp,
                            int32_t dbin,
                            double dq,
                            uint16_t phi0,
                            uint8_t skind,
                            int len,
                            int sig0,
                            bd_bstate_t start,
                            super_list_t *out) {
    uint32_t spack = bstate_pack(start);
    uint64_t k0 = ((uint64_t)(uint32_t)dbin << 32) | (uint64_t)spack;
    uint64_t k1 = ((uint64_t)pl->lp_sig << 32)
                | ((uint64_t)(uint8_t)sig0 << 24)
                | ((uint64_t)len << 20)
                | ((uint64_t)skind << 16)
                | (uint64_t)phi0;

    uint32_t l1_idx = (uint32_t)mix64(k0 ^ (k1 * 0x9E3779B97F4A7C15ULL)) & (L1_SUPER_CAP - 1);
    if (pl->l1_super[l1_idx].used && pl->l1_super[l1_idx].k0 == k0 && pl->l1_super[l1_idx].k1 == k1) {
        pl->memo_hits++;
        *out = pl->l1_super[l1_idx].val;
        return;
    }
    uint32_t sh_idx = (uint32_t)mix64(((uint64_t)(uint32_t)dbin << 32) | ((uint64_t)phi0 << 16)
                                      | ((uint64_t)(40 + skind) << 8) | (uint8_t)sig0) & (BD_SHARDS - 1);
    if (pl->shared && super_shard_get(&g_super_shards[sh_idx], k0, k1, out)) {
        pl->memo_hits++;
        pl->l1_super[l1_idx].k0 = k0;
        pl->l1_super[l1_idx].k1 = k1;
        pl->l1_super[l1_idx].used = 1;
        pl->l1_super[l1_idx].val = *out;
        return;
    }

    pl->memo_misses++;
    build_super_trans(pl, lp, dbin, dq, phi0, skind, len, sig0, start, out);
    if (pl->shared) super_shard_put(&g_super_shards[sh_idx], k0, k1, out);
    pl->l1_super[l1_idx].k0 = k0;
    pl->l1_super[l1_idx].k1 = k1;
    pl->l1_super[l1_idx].used = 1;
    pl->l1_super[l1_idx].val = *out;
}

/* =========================================================================
 * Inter-Block DP (Range Planner + Bridge Solver + Direct LDC Packer)
 * ========================================================================= */

static void ensure_arena(bd_planner_t *pl, size_t need_arena, size_t need_super, size_t need_steps) {
    if (need_arena > pl->arena_cap) {
        size_t next_cap = pl->arena_cap;
        while (next_cap < need_arena) next_cap *= 2;
        dp_node_t *next = (dp_node_t *)realloc(pl->arena, next_cap * sizeof(dp_node_t));
        if (!next) abort();
        pl->arena = next;
        pl->arena_cap = next_cap;
    }
    if (need_super > pl->super_cap) {
        size_t next_cap = pl->super_cap;
        while (next_cap < need_super) next_cap *= 2;
        super_step_t *next = (super_step_t *)realloc(pl->super_arena, next_cap * sizeof(super_step_t));
        if (!next) abort();
        pl->super_arena = next;
        pl->super_cap = next_cap;
    }
    if (need_steps > pl->step_cap) {
        size_t next_cap = pl->step_cap;
        while (next_cap < need_steps) next_cap *= 2;
        int *next_b = (int *)realloc(pl->step_b, next_cap * sizeof(int));
        uint32_t *next_off = (uint32_t *)realloc(pl->step_off, next_cap * sizeof(uint32_t));
        if (!next_b || !next_off) abort();
        pl->step_b = next_b;
        pl->step_off = next_off;
        pl->step_cap = next_cap;
    }
}

static int plan_range_dp(bd_planner_t *pl,
                         const bd_frame_job_t *jobs,
                         bd_bstate_t start,
                         int has_end_req,
                         bd_bstate_t end_req,
                         int direct_first,
                         int free_first_sign,
                         int bfirst,
                         int bend,
                         uint32_t *out_cur_start,
                         int *out_cur_len,
                         int *out_nsteps) {
    size_t arena_len = 0;
    size_t super_len = 0;
    int nsteps = 0;

    pl->arena[0].st = start;
    pl->arena[0].score = 0.0f;
    pl->arena[0].from = 0;
    pl->arena[0].bits = 0;
    pl->arena[0].fail = 0;
    pl->arena[0].step_len = 1;
    pl->arena[0].sup_idx = 0;
    arena_len = 1;

    uint32_t cur_start = 0;
    int cur_len = 1;

    dp_node_t *next_buf = pl->next_buf;
    dp_node_t *cand_buf = pl->cand_buf;
    float cbuf[BD_BLOCK_CBS];

    int b = bfirst;
    while (b < bend) {
        int f = b / BD_DC_PER_FRAME;
        int j = b % BD_DC_PER_FRAME;
        const bd_lock_params_t *lp = (b - bfirst < direct_first) ? &pl->lp_wide : &pl->lp;
        const bd_frame_job_t *job = &jobs[f];
        const bd_block_target_t *bt = &job->blocks[j];
        int sig = ((j & 1) == 0) ? lp->sigma0 : -lp->sigma0;

        int next_len = 0;
        float best = BD_NEG_INF;
        int step_len = 1;
        int used_super = 0;

        /* 2..4-block Super-Block Memoization on BIS-free spans */
        if (lp->super_block
            && (b - bfirst >= direct_first)
            && !(free_first_sign && (b - bfirst <= 1))
            && j != 7 && j != 14 && j != 21) {
            int max_len = 4;
            if (bend - b < max_len) max_len = bend - b;
            if (BD_DC_PER_FRAME - j < max_len) max_len = BD_DC_PER_FRAME - j;
            int len = 1;
            while (len < max_len) {
                int jk = j + len;
                if (jk == 7 || jk == 14 || jk == 21) break;
                const bd_block_target_t *bk = &job->blocks[jk];
                double exp_pb = bt->phase_b + bt->dphase * (double)(len * BD_BLOCK_CBS);
                if (bk->dbin != bt->dbin || fabs(bk->phase_b - exp_pb) >= 1e-4) break;
                len++;
            }
            if (len >= 2 && (b + len < bend || !has_end_req)) {
                used_super = 1;
                step_len = len;
                uint16_t phi0 = quantize_phi(bt->phase_b, lp->phi_bins);
                uint8_t skind = (j == 0) ? (uint8_t)(1 + SYNC_ORDER[job->frame_no % BD_FRAMES_PER_AU])
                              : ((j + len == BD_DC_PER_FRAME) ? 8u : 0u);

                merge_begin(&pl->merge);
                for (int idx = 0; idx < cur_len; idx++) {
                    dp_node_t n = pl->arena[cur_start + (uint32_t)idx];
                    super_list_t sl;
                    get_super_trans(pl, lp, bt->dbin, bt->dq, phi0, skind, len, sig, n.st, &sl);
                    for (int ti = 0; ti < sl.count; ti++) {
                        const super_trans_t *x = &sl.items[ti];
                        float sc = n.score + x->score;
                        int is_new = 0;
                        int mi = merge_slot(&pl->merge, bstate_pack(x->end), next_len, &is_new);
                        if (is_new || sc > next_buf[mi].score) {
                            if (is_new && next_len >= 256) continue;
                            ensure_arena(pl, arena_len + 256, super_len + 16, (size_t)nsteps + 4);
                            uint32_t sidx = (uint32_t)super_len++;
                            memcpy(pl->super_arena[sidx].bits, x->bits, sizeof(x->bits));
                            memcpy(pl->super_arena[sidx].fail, x->fail, sizeof(x->fail));
                            dp_node_t node;
                            node.st = x->end;
                            node.score = sc;
                            node.from = (uint32_t)idx;
                            node.bits = 0;
                            node.fail = 0;
                            node.step_len = (uint8_t)len;
                            node.sup_idx = sidx;
                            if (is_new) next_buf[next_len++] = node;
                            else next_buf[mi] = node;
                            if (sc > best) best = sc;
                        }
                    }
                }
            }
        }

        if (!used_super) {
            int b0, b1, cb0;
            block_range(j, &b0, &b1, &cb0);
            int nbits = b1 - b0;
            int last = (b == bend - 1);
            int has_el = (j == BD_DC_PER_FRAME - 1);
            int el = -sig;

            uint8_t fixed[46];
            memset(fixed, 2, (size_t)nbits);
            int bis_nonzero = 0, bis_here = 0;
            for (int e = 0; e < 3; e++) {
                int bp = BD_BIS_BYTE_POS[e];
                for (int k = 0; k < 8; k++) {
                    int s = bd_stream_of_data(bp * 8 + k);
                    if (s >= b0 && s < b1) {
                        fixed[s - b0] = (uint8_t)((job->bis[e] >> (7 - k)) & 1u);
                        bis_here = 1;
                        if (job->bis[e] != 0) bis_nonzero = 1;
                    }
                }
            }

            uint8_t sync_buf[BD_SYNC_CBS];
            const uint8_t *sync_opt = NULL;
            if (j == 0) {
                bd_sync_bits(job->frame_no, 0, sync_buf);
                sync_opt = sync_buf;
            }

            int memoizable = (b - bfirst >= direct_first)
                          && !bis_nonzero
                          && !(last && has_end_req)
                          && !(free_first_sign && (b - bfirst == 1));
            int bis_memoizable = !memoizable
                              && (lp->bis_phi_bins > 0)
                              && bis_nonzero
                              && (j == 7 || j == 14 || j == 21)
                              && !(last && has_end_req)
                              && (b - bfirst >= direct_first)
                              && !(free_first_sign && (b - bfirst == 1));

            merge_begin(&pl->merge);
            if (bis_memoizable) {
                uint8_t sk = (uint8_t)(j / 7 - 1);
                uint8_t bis_byte = job->bis[sk];
                uint16_t phi_b = quantize_phi(bt->phase_b, lp->bis_phi_bins);
                for (int idx = 0; idx < cur_len; idx++) {
                    dp_node_t n = pl->arena[cur_start + (uint32_t)idx];
                    trans_list_t tl;
                    get_bis_memo_trans(pl, lp, bt->dbin, bt->dq, phi_b, sk, bis_byte, sig,
                                       fixed, nbits, n.st, &tl);
                    for (int ti = 0; ti < tl.count; ti++) {
                        const trans_t *x = &tl.items[ti];
                        float sc = n.score + x->score;
                        int is_new = 0;
                        int mi = merge_slot(&pl->merge, bstate_pack(x->end), next_len, &is_new);
                        if (is_new || sc > next_buf[mi].score) {
                            if (is_new && next_len >= 256) continue;
                            dp_node_t node = {x->end, sc, (uint32_t)idx, x->bits, x->fail, 1, 0};
                            if (is_new) next_buf[next_len++] = node;
                            else next_buf[mi] = node;
                            if (sc > best) best = sc;
                        }
                    }
                }
            } else if (memoizable) {
                uint16_t phi = quantize_phi(bt->phase_b, lp->phi_bins);
                uint8_t kind = (j == 0) ? (uint8_t)(1 + SYNC_ORDER[job->frame_no % BD_FRAMES_PER_AU])
                             : (bis_here ? (uint8_t)(8 + j / 7) : ((j == BD_DC_PER_FRAME - 1) ? 12u : 0u));
                for (int idx = 0; idx < cur_len; idx++) {
                    dp_node_t n = pl->arena[cur_start + (uint32_t)idx];
                    trans_list_t tl;
                    get_memo_trans(pl, lp, bt->dbin, bt->dq, phi, kind, sig, sync_opt,
                                   fixed, nbits, has_el, el, n.st, &tl);
                    for (int ti = 0; ti < tl.count; ti++) {
                        const trans_t *x = &tl.items[ti];
                        float sc = n.score + x->score;
                        int is_new = 0;
                        int mi = merge_slot(&pl->merge, bstate_pack(x->end), next_len, &is_new);
                        if (is_new || sc > next_buf[mi].score) {
                            if (is_new && next_len >= 256) continue;
                            dp_node_t node = {x->end, sc, (uint32_t)idx, x->bits, x->fail, 1, 0};
                            if (is_new) next_buf[next_len++] = node;
                            else next_buf[mi] = node;
                            if (sc > best) best = sc;
                        }
                    }
                }
            } else {
                /* Direct solve (bridge blocks or forced end_req) */
                fill_cbuf(cbuf, bt->phase_b, bt->dphase);
                int cand_len = 0;
                if (free_first_sign && (b - bfirst <= 1)) {
                    if (b == bfirst) {
                        bd_bstate_t starts[64];
                        float start_sc[64];
                        int ns = cur_len < 64 ? cur_len : 64;
                        for (int idx = 0; idx < ns; idx++) {
                            starts[idx] = pl->arena[cur_start + (uint32_t)idx].st;
                            start_sc[idx] = pl->arena[cur_start + (uint32_t)idx].score;
                        }
                        int signs[2] = {sig, -sig};
                        for (int si = 0; si < 2; si++) {
                            block_spec_t sp;
                            memset(&sp, 0, sizeof(sp));
                            sp.c = cbuf; sp.c_len = BD_BLOCK_CBS;
                            if (sync_opt) { sp.has_sync = 1; memcpy(sp.sync, sync_opt, BD_SYNC_CBS); }
                            sp.fixed = fixed; sp.nbits = nbits;
                            sp.sig = signs[si]; sp.gm = lp->g_m; sp.gs = lp->g_s;
                            sp.rds_max = lp->rds_max; sp.emargin = lp->emargin;
                            sp.has_end_req = (last && has_end_req); sp.end_req = end_req;
                            sp.has_end_level = has_el; sp.end_level = el;
                            sp.beam = lp->beam_in;
                            block_solver_solve(&pl->solver, &sp, starts, start_sc, ns);
                            for (int k = 0; k < pl->solver.ends_len && cand_len < 512; k++) {
                                block_solver_path_into(&pl->solver, k, &pl->pathbuf);
                                cand_buf[cand_len++] = (dp_node_t){
                                    pl->solver.ends[k].st, pl->solver.ends[k].score,
                                    (uint32_t)pl->pathbuf.start, pl->pathbuf.bits, 0, 1, 0
                                };
                            }
                        }
                    } else {
                        for (int idx = 0; idx < cur_len; idx++) {
                            dp_node_t n = pl->arena[cur_start + (uint32_t)idx];
                            trans_list_t tl;
                            compute_transfer(pl, lp, cbuf, BD_BLOCK_CBS, sync_opt, fixed, nbits, sig,
                                             n.st, (last && has_end_req), end_req, has_el, el, &tl);
                            for (int ti = 0; ti < tl.count && cand_len < 512; ti++) {
                                cand_buf[cand_len++] = (dp_node_t){
                                    tl.items[ti].end, n.score + tl.items[ti].score,
                                    (uint32_t)idx, tl.items[ti].bits, tl.items[ti].fail, 1, 0
                                };
                            }
                        }
                    }
                } else {
                    bd_bstate_t starts[64];
                    float start_sc[64];
                    int ns = cur_len < 64 ? cur_len : 64;
                    for (int idx = 0; idx < ns; idx++) {
                        starts[idx] = pl->arena[cur_start + (uint32_t)idx].st;
                        start_sc[idx] = pl->arena[cur_start + (uint32_t)idx].score;
                    }
                    block_spec_t sp;
                    memset(&sp, 0, sizeof(sp));
                    sp.c = cbuf; sp.c_len = BD_BLOCK_CBS;
                    if (sync_opt) { sp.has_sync = 1; memcpy(sp.sync, sync_opt, BD_SYNC_CBS); }
                    sp.fixed = fixed; sp.nbits = nbits;
                    sp.sig = sig; sp.gm = lp->g_m; sp.gs = lp->g_s;
                    sp.rds_max = lp->rds_max; sp.emargin = lp->emargin;
                    sp.has_end_req = (last && has_end_req); sp.end_req = end_req;
                    sp.has_end_level = has_el; sp.end_level = el;
                    sp.beam = lp->beam_in;
                    block_solver_solve(&pl->solver, &sp, starts, start_sc, ns);
                    int nends = pl->solver.ends_len;
                    if (nends > 1) qsort(pl->solver.ends, (size_t)nends, sizeof(end_info_t), cmp_end_desc);
                    float best_e = (nends > 0) ? pl->solver.ends[0].score : BD_NEG_INF;
                    float b_clean = BD_NEG_INF;
                    int rep_idx[256];
                    bd_bstate_t rep_st[256];
                    int nrep = 0;
                    for (int k = 0; k < nends && cand_len < 512; k++) {
                        end_info_t e = pl->solver.ends[k];
                        if (e.score < best_e - lp->beam - lp->penalty || e.score < b_clean - lp->beam) break;
                        block_solver_path_into(&pl->solver, k, &pl->pathbuf);
                        bd_bstate_t sst = pl->arena[cur_start + (uint32_t)pl->pathbuf.start].st;
                        uint8_t fail = (sst.m2 == BD_NO_M2) ? 0u : compute_fail_mask(sst.m2, &pl->pathbuf);
                        if (fail == 0u) {
                            if (e.score > b_clean) b_clean = e.score;
                        } else if (lp->repair && nrep < 256) {
                            rep_idx[nrep] = cand_len;
                            rep_st[nrep] = e.st;
                            nrep++;
                        }
                        cand_buf[cand_len++] = (dp_node_t){
                            e.st, e.score, (uint32_t)pl->pathbuf.start, pl->pathbuf.bits, fail, 1, 0
                        };
                    }
                    for (int ri = 0; ri < nrep; ri++) {
                        int ci = rep_idx[ri];
                        if (cand_buf[ci].score < b_clean - lp->beam) {
                            cand_buf[ci].score -= lp->penalty;
                            continue;
                        }
                        dp_node_t n0 = pl->arena[cur_start + cand_buf[ci].from];
                        int m2 = n0.st.m2;
                        int side = (m2 > 0) ? 1 : -1;
                        for (int extra = 1; extra >= 0; extra--) {
                            block_spec_t rsp = sp;
                            rsp.has_cap = 1; rsp.cap_side = side; rsp.cap_bound = abs(m2) / 2 + extra;
                            rsp.has_m2_in = 1; rsp.m2_in = m2;
                            rsp.has_end_req = 1; rsp.end_req = rep_st[ri];
                            rsp.beam = 0.0f;
                            block_solver_solve(&pl->solver, &rsp, &n0.st, &n0.score, 1);
                            if (pl->solver.ends_len == 0) continue;
                            block_solver_path_into(&pl->solver, 0, &pl->pathbuf);
                            if (compute_fail_mask(m2, &pl->pathbuf) == 0u) {
                                float sc = pl->solver.ends[0].score;
                                if (sc > b_clean) b_clean = sc;
                                cand_buf[ci].st = rep_st[ri];
                                cand_buf[ci].score = sc;
                                cand_buf[ci].bits = pl->pathbuf.bits;
                                cand_buf[ci].fail = 0;
                                break;
                            }
                        }
                        if (cand_buf[ci].fail != 0u) cand_buf[ci].score -= lp->penalty;
                    }
                }
                for (int ci = 0; ci < cand_len; ci++) {
                    if (last && has_end_req && !bstate_eq(cand_buf[ci].st, end_req)) continue;
                    int is_new = 0;
                    int mi = merge_slot(&pl->merge, bstate_pack(cand_buf[ci].st), next_len, &is_new);
                    if (is_new) {
                        if (next_len >= 256) continue;
                        next_buf[next_len++] = cand_buf[ci];
                    } else if (cand_buf[ci].score > next_buf[mi].score) {
                        next_buf[mi] = cand_buf[ci];
                    }
                    if (cand_buf[ci].score > best) best = cand_buf[ci].score;
                }
            }
        }

        if (next_len == 0) return 0;

        int kept = 0;
        for (int i = 0; i < next_len; i++) {
            if (next_buf[i].score >= best - lp->beam) next_buf[kept++] = next_buf[i];
        }
        if (kept > lp->keep) {
            qsort(next_buf, (size_t)kept, sizeof(dp_node_t), cmp_node_desc);
            kept = lp->keep;
        }
        ensure_arena(pl, arena_len + (size_t)kept + 4, super_len + 4, (size_t)nsteps + 4);
        cur_start = (uint32_t)arena_len;
        cur_len = kept;
        pl->step_b[nsteps] = b;
        pl->step_off[nsteps] = cur_start;
        nsteps++;
        memcpy(pl->arena + arena_len, next_buf, (size_t)kept * sizeof(dp_node_t));
        arena_len += (size_t)kept;
        b += step_len;
    }

    *out_cur_start = cur_start;
    *out_cur_len = cur_len;
    *out_nsteps = nsteps;
    return 1;
}

static inline void write_block_words(uint64_t words[20], int j, uint64_t bits) {
    int data_nb = (j == 0) ? 25 : 45;
    uint64_t data = (bits >> 1) & ((1ULL << data_nb) - 1ULL);
    int d0 = (j == 0) ? 0 : (25 + 45 * (j - 1));
    int w = d0 >> 6;
    int off = d0 & 63;
    if (off + data_nb <= 64) {
        words[w] |= data << (64 - off - data_nb);
    } else {
        int spill = off + data_nb - 64;
        words[w] |= data >> spill;
        words[w + 1] |= data << (64 - spill);
    }
}

static inline void flush_frame_ldc(const uint64_t words[20], uint8_t ldc_row[BD_LDC_COLS]) {
    uint8_t row[160];
    for (int w = 0; w < 20; w++) {
        uint64_t v = words[w];
        row[w * 8 + 0] = (uint8_t)(v >> 56);
        row[w * 8 + 1] = (uint8_t)(v >> 48);
        row[w * 8 + 2] = (uint8_t)(v >> 40);
        row[w * 8 + 3] = (uint8_t)(v >> 32);
        row[w * 8 + 4] = (uint8_t)(v >> 24);
        row[w * 8 + 5] = (uint8_t)(v >> 16);
        row[w * 8 + 6] = (uint8_t)(v >>  8);
        row[w * 8 + 7] = (uint8_t)(v);
    }
    memcpy(ldc_row +   0, row +   0, 38);
    memcpy(ldc_row +  38, row +  39, 38);
    memcpy(ldc_row +  76, row +  78, 38);
    memcpy(ldc_row + 114, row + 117, 38);
}

static int solve_bridge_b20(bd_planner_t *pl,
                            const bd_frame_job_t *job0,
                            bd_bstate_t start,
                            bd_bstate_t canon,
                            uint8_t out_b20[20],
                            float *out_score,
                            uint32_t *out_nonrobust) {
    /* 16-bin phase-aware shared cache when blocks 0..3 share one dbin + linear phase */
    int uniform = 1;
    const bd_block_target_t *b0 = &job0->blocks[0];
    for (int j = 1; j < BD_BRIDGE_BLOCKS; j++) {
        const bd_block_target_t *bj = &job0->blocks[j];
        double exp_pb = b0->phase_b + b0->dphase * (double)(j * BD_BLOCK_CBS);
        if (bj->dbin != b0->dbin || fabs(bj->phase_b - exp_pb) >= 1e-4) {
            uniform = 0;
            break;
        }
    }
    uint64_t k0 = 0, k1 = 0;
    uint16_t phi16 = 0;
    if (uniform && pl->shared) {
        phi16 = quantize_phi(b0->phase_b, 16);
        k0 = ((uint64_t)(uint32_t)b0->dbin << 32) | (uint64_t)bstate_pack(start);
        k1 = ((uint64_t)bstate_pack(canon) << 32) | ((uint64_t)pl->lp_sig << 8) | (uint64_t)phi16;
        uint32_t slot = (uint32_t)mix64(k0 ^ (k1 * 0x9E3779B97F4A7C15ULL)) & (BRIDGE_CAP - 1);
        hd_rwlock_rdlock(&g_bridge_lock);
        for (int p = 0; p < 16; p++) {
            const bridge_slot_t *sl = &g_bridge_cache[(slot + (uint32_t)p) & (BRIDGE_CAP - 1)];
            if (!sl->used) break;
            if (sl->k0 == k0 && sl->k1 == k1) {
                int ok = sl->ok;
                if (ok) {
                    memcpy(out_b20, sl->b20, 20);
                    *out_score = sl->score;
                    *out_nonrobust = sl->nonrobust;
                }
                hd_rwlock_rdunlock(&g_bridge_lock);
                return ok;
            }
        }
        hd_rwlock_rdunlock(&g_bridge_lock);
    }

    bd_frame_job_t bridge_job = *job0;
    if (uniform && pl->shared) {
        double ph0 = (double)phi16 / 16.0;
        for (int j = 0; j < BD_BRIDGE_BLOCKS; j++) {
            int r0, r1, cb0;
            block_range(j, &r0, &r1, &cb0);
            bridge_job.blocks[j].phase_b = ph0 + b0->dq * (double)cb0;
            bridge_job.blocks[j].dphase = b0->dq;
            bridge_job.blocks[j].dbin = b0->dbin;
            bridge_job.blocks[j].dq = b0->dq;
        }
    }

    int ok = 0;
    float score = 0.0f;
    uint32_t nonrobust = 0;
    for (int free_sign = 0; free_sign <= 1 && !ok; free_sign++) {
        uint32_t cs = 0;
        int cl = 0, ns = 0;
        if (plan_range_dp(pl, &bridge_job, start, 1, canon, 1000, free_sign,
                          0, BD_BRIDGE_BLOCKS, &cs, &cl, &ns)) {
            int best_i = 0;
            for (int i = 1; i < cl; i++) {
                if (pl->arena[cs + (uint32_t)i].score > pl->arena[cs + (uint32_t)best_i].score) best_i = i;
            }
            score = pl->arena[cs + (uint32_t)best_i].score;
            uint64_t words[20];
            memset(words, 0, sizeof(words));
            uint32_t idx = (uint32_t)best_i;
            for (int si = ns - 1; si >= 0; si--) {
                dp_node_t n = pl->arena[pl->step_off[si] + idx];
                int sb = pl->step_b[si];
                write_block_words(words, sb, n.bits);
                if (n.fail != 0u) nonrobust++;
                idx = n.from;
            }
            uint8_t row0[BD_LDC_COLS];
            flush_frame_ldc(words, row0);
            memcpy(out_b20, row0, 20);
            ok = 1;
        }
    }

    if (uniform && pl->shared) {
        uint32_t slot = (uint32_t)mix64(k0 ^ (k1 * 0x9E3779B97F4A7C15ULL)) & (BRIDGE_CAP - 1);
        hd_rwlock_wrlock(&g_bridge_lock);
        for (int p = 0; p < 16; p++) {
            bridge_slot_t *sl = &g_bridge_cache[(slot + (uint32_t)p) & (BRIDGE_CAP - 1)];
            if (!sl->used || (sl->k0 == k0 && sl->k1 == k1)) {
                sl->k0 = k0; sl->k1 = k1; sl->used = 1; sl->ok = (uint8_t)ok;
                if (ok) memcpy(sl->b20, out_b20, 20);
                sl->score = score; sl->nonrobust = nonrobust;
                break;
            }
        }
        hd_rwlock_wrunlock(&g_bridge_lock);
    }

    if (ok) { *out_score = score; *out_nonrobust = nonrobust; }
    return ok;
}

bd_plan_stats_t bd_plan_cluster_user(bd_planner_t *pl,
                                     const bd_frame_job_t jobs_431[BD_DESIGN_FRAMES],
                                     uint32_t psn,
                                     uint8_t *out_user_65536) {
    bd_plan_stats_t stats;
    memset(&stats, 0, sizeof(stats));
    uint64_t hits0 = pl->memo_hits, miss0 = pl->memo_misses;

    bd_bstate_t canon = bd_canon_state(pl->lp.g_m);
    bd_chan_state_t init_ch = bd_initial_state();
    bd_bstate_t start_bridge = {init_ch.prev, init_ch.level, 0, 0, (int16_t)init_ch.rds, BD_NO_M2};

    uint8_t b20[20];
    memset(b20, 0, sizeof(b20));
    float b_score = 0.0f;
    uint32_t b_nonrob = 0;
    int bridge_ok = solve_bridge_b20(pl, &jobs_431[0], start_bridge, canon, b20, &b_score, &b_nonrob);

    uint32_t cs = 0;
    int cl = 0, ns = 0;
    int main_ok = plan_range_dp(pl, jobs_431, canon, 0, canon, 0, 0,
                                BD_BRIDGE_BLOCKS, BD_DESIGN_FRAMES * BD_DC_PER_FRAME,
                                &cs, &cl, &ns);
    if (!main_ok) {
        stats.ok = 0;
        return stats;
    }

    int best_i = 0;
    for (int i = 1; i < cl; i++) {
        if (pl->arena[cs + (uint32_t)i].score > pl->arena[cs + (uint32_t)best_i].score) best_i = i;
    }

    uint8_t *ldc = pl->ldc_buf;
    memset(ldc, 0, sizeof(pl->ldc_buf));

    uint64_t words[20];
    memset(words, 0, sizeof(words));
    int cur_f = -1;
    uint32_t idx = (uint32_t)best_i;
    uint32_t nonrobust = b_nonrob;
    uint8_t fail_or = 0;

    for (int si = ns - 1; si >= 0; si--) {
        dp_node_t n = pl->arena[pl->step_off[si] + idx];
        int sb = pl->step_b[si];
        int f = sb / BD_DC_PER_FRAME;
        if (f != cur_f) {
            if (cur_f >= 0) flush_frame_ldc(words, ldc + (size_t)cur_f * BD_LDC_COLS);
            memset(words, 0, sizeof(words));
            cur_f = f;
        }
        if (n.step_len == 1) {
            int j = sb % BD_DC_PER_FRAME;
            write_block_words(words, j, n.bits);
            if (n.fail != 0u) { nonrobust++; fail_or |= n.fail; }
        } else {
            const super_step_t *sup = &pl->super_arena[n.sup_idx];
            int j0 = sb % BD_DC_PER_FRAME;
            for (int s = 0; s < n.step_len; s++) {
                write_block_words(words, j0 + s, sup->bits[s]);
                if (sup->fail[s] != 0u) { nonrobust++; fail_or |= sup->fail[s]; }
            }
        }
        idx = n.from;
    }
    if (cur_f >= 0) flush_frame_ldc(words, ldc + (size_t)cur_f * BD_LDC_COLS);

    if (bridge_ok) {
        memcpy(ldc, b20, 20);
    }

    bd_solve_user(ldc, psn, out_user_65536);

    stats.ok = 1;
    stats.score = b_score + pl->arena[cs + (uint32_t)best_i].score;
    stats.nonrobust = nonrobust;
    stats.fail_or = fail_or;
    stats.memo_hits = pl->memo_hits - hits0;
    stats.memo_misses = pl->memo_misses - miss0;
    return stats;
}

static inline uint32_t phase_hash32(uint32_t a, uint32_t b, uint32_t c) {
    uint64_t x = ((uint64_t)a << 32) ^ ((uint64_t)b << 16) ^ (uint64_t)c;
    return (uint32_t)mix64(x ^ 0x9E3779B97F4A7C15ULL);
}

bd_plan_stats_t bd_synthesize_uniform_cluster(bd_planner_t *pl,
                                              uint32_t psn,
                                              uint8_t bis_flags,
                                              double period_um,
                                              int phase_diverse,
                                              int block_group,
                                              uint8_t *out_user_65536) {
    uint8_t bis[BD_FRAMES * 3];
    bd_bis_cluster(psn, bis_flags, bis);

    double dphase = 0.0745 / period_um;
    int32_t dbin = 0;
    double dq = 0.0;
    bd_phase_bin(dphase, &dbin, &dq);
    int bg = (block_group > 0) ? block_group : 4;

    bd_frame_job_t *jobs = pl->jobs_buf;
    for (int f = 0; f < BD_DESIGN_FRAMES; f++) {
        jobs[f].frame_no = f;
        jobs[f].bis[0] = bis[f * 3 + 0];
        jobs[f].bis[1] = bis[f * 3 + 1];
        jobs[f].bis[2] = bis[f * 3 + 2];
        double base_phase = fmod((double)f * (double)BD_FRAME_CBS * dphase, 1.0);
        for (int j = 0; j < BD_DC_PER_FRAME; j++) {
            double ph;
            if (phase_diverse) {
                int g = j / bg;
                int offset_in_g = j - g * bg;
                double g_phi = (double)(phase_hash32(psn, (uint32_t)f, (uint32_t)g) & 127u) / 128.0;
                ph = g_phi + (double)(offset_in_g * BD_BLOCK_CBS) * dphase;
            } else {
                int r0, r1, cb0;
                block_range(j, &r0, &r1, &cb0);
                ph = base_phase + (double)cb0 * dphase;
            }
            jobs[f].blocks[j].phase_b = ph;
            jobs[f].blocks[j].dphase = dphase;
            jobs[f].blocks[j].dbin = dbin;
            jobs[f].blocks[j].dq = dq;
        }
    }
    return bd_plan_cluster_user(pl, jobs, psn, out_user_65536);
}
