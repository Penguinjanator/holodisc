/*
 * trellis_17pp.h — ISO/IEC 30190 17PP modulator (16 greedy-DC drive variants),
 * compact 234-state 1-DC-block Viterbi trellis with active DC lock (g_m = 3),
 * BIS-bridged inter-block DP, and sharded memoization.
 *
 * Ported from RayInk (https://github.com/r-value/RayInk)
 * Copyright (c) 2026 RayInk Contributors
 * Licensed under the MIT License.
 */

#ifndef HOLODISC_TRELLIS_17PP_H
#define HOLODISC_TRELLIS_17PP_H

#include "bd_ecc.h"

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Channel modulator state (level is +1 or -1).
typedef struct {
    int8_t  level;
    int32_t rds;
    uint8_t prev;
    uint8_t term;
} bd_chan_state_t;

/// Boundary state at the end of a DC block.
/// `m2` = twice the mirror point of the DC decision taken at that word (BD_NO_M2 if none).
#define BD_NO_M2 ((int16_t)-32768)

typedef struct {
    uint8_t prev;
    int8_t  level;
    uint8_t a;
    uint8_t fl;
    int16_t rds;
    int16_t m2;
} bd_bstate_t;

/// Target grating phase and frequency of one 69-cb DC block.
typedef struct {
    double  phase_b; /* cycles at center of block's first channel bit */
    double  dphase;  /* cycles per channel bit (= 0.0745 / period_um) */
    int32_t dbin;    /* log-quantized dphase bin for memoization */
    double  dq;      /* reconstructed dphase from dbin */
} bd_block_target_t;

/// Per-frame target passed to the trellis planner.
typedef struct {
    int               frame_no;
    uint8_t           bis[3];
    bd_block_target_t blocks[BD_DC_PER_FRAME];
} bd_frame_job_t;

/// Lock & beam parameters for the inter-block DP.
typedef struct {
    int32_t g_m;          /* minimum sigma * m at every DC point (default 3) */
    int32_t g_s;          /* minimum sigma * RDS at eval points (default 0) */
    int32_t rds_max;      /* |RDS| bound (default 12) */
    int32_t emargin;      /* planned branch win margin over mirror (default 2) */
    int32_t keep;         /* boundary states kept per block (default 4) */
    int32_t tkeep;        /* transitions stored per memo entry (default 4) */
    float   beam;         /* inter-block beam in score units (default 3.0f) */
    float   beam_in;      /* in-block beam (0.0f = exact) */
    float   penalty;      /* score penalty for non-robust transition (default 30.0f) */
    int32_t repair;       /* 1 = repair Peak/SumSq non-robust transitions */
    int32_t sigma0;       /* sign of mirror point at DC 0 (default +1) */
    int32_t phi_bins;     /* phase bins per cycle (default 32) */
    int32_t bis_phi_bins; /* phase bins for non-zero BIS memo (default 32) */
    int32_t super_block;  /* 1 = enable 2..4-block super-block memoization */
} bd_lock_params_t;

/// Output statistics from planning a cluster.
typedef struct {
    int32_t  ok;
    float    score;
    uint32_t nonrobust;
    uint8_t  fail_or;
    uint64_t memo_hits;
    uint64_t memo_misses;
} bd_plan_stats_t;

/// Opaque reusable per-worker planner instance (owns DP scratch + thread-local L1 memo cache).
typedef struct bd_planner bd_planner_t;

/// Return default RayInk fast-locked parameters (g_m=3, rds_max=12, emargin=2, keep=4, tkeep=4, phi_bins=32).
bd_lock_params_t bd_lock_params_default(void);

/// Canonical boundary state after frame-0 bridge blocks (g_m=3 -> prev=1, level=1, a=1, fl=0, rds=-4, m2=-6).
bd_bstate_t bd_canon_state(int32_t g_m);

/// Log-quantize `dphase` into `(dbin, dq)` matching RayInk `phase_bin` (DELTA_BIN = 4e-3).
void bd_phase_bin(double dphase, int32_t *out_dbin, double *out_dq);

/// Sync channel bits [30] for frame `frame_no` (0..495).
void bd_sync_bits(int frame_no, int terminated, uint8_t out_30[BD_SYNC_CBS]);

/// Run-Out (1104 cbs) + Run-In (2760 cbs) linking sequence (3864 channel bits).
void bd_linking_bits(uint8_t out_3864[BD_LINK_CBS]);

/// Channel state at frame 0 after a Run-In starting from (level=+1, RDS=0).
bd_chan_state_t bd_initial_state(void);

/// Drive-side 17PP modulator with greedy DC control for `nframes` ECC rows (`rows[nframes * 155]`).
/// `strategy_code = crit (0:End, 1:Pre, 2:Peak, 3:SumSq) | (placeholder << 2) | (tie << 3)` (0..15).
/// `link_raw` / `link_len` is appended as raw lookahead + emitted channel bits (may be NULL / 0).
/// Returns total channel bits written to `out_cbs`. `out_dc_opt` may be NULL (`nframes * 28` if non-NULL).
size_t bd_modulate_frames(const uint8_t *rows,
                          int nframes,
                          int frame0,
                          bd_chan_state_t *st,
                          uint32_t strategy_code,
                          const uint8_t *link_raw,
                          int link_len,
                          uint8_t *out_cbs,
                          uint8_t *out_dc_opt);

/// Convenience wrapper: modulate a full 496-frame cluster + Run-Out/Run-In linking area.
/// `out_cbs` must hold at least `BD_RUB_CBS` (962136) bytes; `out_dc_opt` may be NULL.
size_t bd_modulate_cluster(const uint8_t *rows_496x155,
                           bd_chan_state_t *st,
                           uint32_t strategy_code,
                           uint8_t *out_cbs,
                           uint8_t *out_dc_opt);

/// Create / destroy a reusable per-worker trellis planner (shares process-wide 256-shard memo).
bd_planner_t *bd_planner_create(const bd_lock_params_t *lp, int use_shared_memo);
void bd_planner_destroy(bd_planner_t *pl);

/// Reusable heap-backed job array [BD_DESIGN_FRAMES] owned by `pl` (avoids large stack frames on worker threads).
bd_frame_job_t *bd_planner_jobs_buf(bd_planner_t *pl);

/// Plan all 431 design frames of one cluster and solve 65,536 valid user bytes via GF(2) EDC bridge.
bd_plan_stats_t bd_plan_cluster_user(bd_planner_t *pl,
                                     const bd_frame_job_t jobs_431[BD_DESIGN_FRAMES],
                                     uint32_t psn,
                                     uint8_t *out_user_65536);

/// Convenience helper: synthesize a uniform single-period cluster (optional tangential phase diversity
/// every `block_group` DC blocks when `phase_diverse != 0`, and optional cosine pre-warp).
bd_plan_stats_t bd_synthesize_uniform_cluster(bd_planner_t *pl,
                                              uint32_t psn,
                                              uint8_t bis_flags,
                                              double period_um,
                                              int phase_diverse,
                                              int block_group,
                                              uint8_t *out_user_65536);

#ifdef __cplusplus
}
#endif

#endif /* HOLODISC_TRELLIS_17PP_H */
