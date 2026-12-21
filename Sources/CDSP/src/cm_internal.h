/* Internal definitions for the ClearMic DSP engine. Not part of the public API. */
#ifndef CM_INTERNAL_H
#define CM_INTERNAL_H

#include "clearmic_dsp.h"

#include <math.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "rnnoise.h"

#ifndef CM_PI
#define CM_PI 3.14159265358979323846
#endif

/* ---------------- small helpers ---------------- */
static inline float cm_clampf(float v, float lo, float hi) {
    return v < lo ? lo : (v > hi ? hi : v);
}
static inline float cm_db_to_lin(float db) { return powf(10.0f, db * 0.05f); }
static inline float cm_lin_to_db(float lin) {
    return 20.0f * log10f(lin > 1e-9f ? lin : 1e-9f);
}
static inline double cm_clampd(double v, double lo, double hi) {
    return v < lo ? lo : (v > hi ? hi : v);
}

/* Fixed-point atomic helpers for float metrics (lock-free 32-bit atomics). */
static inline int32_t cm_q100_from_db(float db) {
    if (!isfinite(db)) db = -120.0f;
    float v = db * 100.0f;
    if (v < -12000.0f) v = -12000.0f;
    if (v > 2400.0f) v = 2400.0f;
    return (int32_t)lrintf(v);
}
static inline void cm_store_db(_Atomic int32_t *a, float db) {
    atomic_store_explicit(a, cm_q100_from_db(db), memory_order_relaxed);
}
static inline float cm_load_db(const _Atomic int32_t *a) {
    return (float)atomic_load_explicit(a, memory_order_relaxed) / 100.0f;
}
static inline void cm_store_q15(_Atomic int32_t *a, float v01) {
    if (!isfinite(v01)) v01 = 0.0f;
    v01 = cm_clampf(v01, 0.0f, 1.0f);
    atomic_store_explicit(a, (int32_t)lrintf(v01 * 32767.0f), memory_order_relaxed);
}
static inline float cm_load_q15(const _Atomic int32_t *a) {
    return (float)atomic_load_explicit(a, memory_order_relaxed) / 32767.0f;
}

/* ---------------- biquad ---------------- */
typedef struct {
    float b0, b1, b2, a1, a2; /* normalized by a0 */
    float z1, z2;             /* transposed direct form II state */
    int bypass;
} cm_biquad;

void cm_biquad_reset(cm_biquad *bq);
void cm_biquad_design_hpf(cm_biquad *bq, double fs, double fc, double q);
void cm_biquad_design_lpf(cm_biquad *bq, double fs, double fc, double q);
/* Bilinear transform with prewarped cutoff; type 0=LP, 1=HP, 2=peak (unused). Keeps z1/z2. */
void cm_biquad_design(cm_biquad *bq, double fs, double fc, double q, int is_hp);

static inline float cm_biquad_tick(cm_biquad *bq, float x) {
    if (bq->bypass) return x;
    float y = bq->b0 * x + bq->z1;
    bq->z1 = bq->b1 * x - bq->a1 * y + bq->z2;
    bq->z2 = bq->b2 * x - bq->a2 * y;
    return y;
}

/* ---------------- speech gate ---------------- */
typedef struct {
    float prob_s;         /* smoothed VAD probability */
    float gain;           /* current linear gain */
    int open;             /* 1 if open */
    float hold_left_ms;   /* remaining speech hold */
    float gain_db_applied;/* last reported attenuation in dB (0 = open) */
} cm_gate_state;

typedef struct {
    float open_threshold;  /* VAD probability that opens the gate */
    float close_threshold; /* VAD probability below which the hold timer runs (hysteresis) */
    float floor_db;        /* attenuation when closed (<= 0) */
    float hold_ms;         /* speech hold before closing */
    float attack_ms;       /* gain rise time constant when opening */
    float release_ms;      /* gain fall time constant when closing */
} cm_gate_params;

void cm_gate_reset(cm_gate_state *s, float start_open);
/* Processes one 480-sample frame's VAD probability. Writes a per-sample linear gain
 * curve (gate_curve[480]) and returns the final gain of the frame. */
float cm_gate_process(cm_gate_state *s, const cm_gate_params *p, float prob,
                      float *gate_curve, int n, double fs);

/* ---------------- keyboard / transient suppressor ---------------- */
#define CM_TR_CTL_BLOCK 8  /* 0.167 ms detector update rate at 48 kHz */
#define CM_TR_LOOKAHEAD 24 /* 0.5 ms look-ahead delay on the three bands */

typedef struct {
    cm_biquad lp_low;  /* splits low band  (< 500 Hz) */
    cm_biquad lp_rest; /* splits mid band  (500 Hz .. 2 kHz) from high band (> 2 kHz) */
    float env_fast;    /* fast envelope of the high band (attack instant, release ~0.6 ms) */
    float env_slow;    /* slow envelope of the high band (~40 ms) */
    float g_hi;        /* smoothed high-band gain */
    float g_mid;       /* smoothed mid-band gain */
    float t_hi, t_mid; /* control-rate targets */
    int ctl_count;
    float activity;    /* 0..1 smoothed transient activity for metrics */
    float hi_gain_db;  /* last reported high-band attenuation */
    uint32_t triggers; /* control blocks with activity > 0.5 since reset */
    uint64_t total_triggers;
    /* 0.5 ms look-ahead delay lines for the three bands */
    float delay_low[CM_TR_LOOKAHEAD];
    float delay_mid[CM_TR_LOOKAHEAD];
    float delay_high[CM_TR_LOOKAHEAD];
    int delay_pos;
} cm_transient_state;

void cm_transient_reset(cm_transient_state *s, double fs, uint32_t seed);
/* In-place multi-band transient attenuation on a 480-sample frame.
 * depth_db: max high-band attenuation (0 disables). speech_prob: 0..1 current VAD.
 * enabled <= 0: gains decay smoothly back to unity (no attenuation). */
void cm_transient_process(cm_transient_state *s, float *frame, int n, double fs,
                          float depth_db, float speech_prob, int enabled);

/* ---------------- voice leveler (conservative AGC) ---------------- */
typedef struct {
    float env_db;      /* smoothed speech level (dBFS RMS) */
    float gain_db;     /* current applied gain */
    int initialized;
} cm_leveler_state;

void cm_leveler_reset(cm_leveler_state *s);
/* Update the leveler once per 10 ms frame. frame_rms_db: RMS of the (post-denoise,
 * pre-gate) frame. speech_active: whether the frame is speech. Returns the new gain in dB
 * and stores the previous gain in *prev_gain_db for per-sample interpolation. */
float cm_leveler_update(cm_leveler_state *s, float frame_rms_db, int speech_active,
                        float target_db, float max_boost_db, float max_cut_db, int enabled,
                        float *prev_gain_db);

/* Soft-knee limiter; ceiling 0.97, knee 0.80. Counts samples above full scale. */
static inline float cm_soft_limit(float x, int *clipped) {
    const float knee = 0.80f, ceil_ = 0.97f;
    float a = fabsf(x);
    if (a > 1.0f) (*clipped)++;
    if (a <= knee) return x;
    float over = a - knee;
    float range = ceil_ - knee;
    float y = knee + range * tanhf(over / range);
    return x < 0 ? -y : y;
}

/* ---------------- engine layout constants ---------------- */
#define CM_CMD_QUEUE_CAP 128 /* power of two */
#define CM_CAPTURE_IN_CHUNK 1024
#define CM_TMP48_CAP 8192
#define CM_RECORD_RATE 48000

typedef struct {
    int32_t param;
    float value;
} cm_cmd;

typedef struct cm_engine {
    /* --- configuration --- */
    cm_config requested; /* control-thread shadow (written only by cm_engine_set_*) */
    cm_config live;      /* applied by the capture thread */
    _Atomic uint32_t cmd_write;
    _Atomic uint32_t cmd_read;
    cm_cmd cmd_queue[CM_CMD_QUEUE_CAP];

    /* --- shared --- */
    double capture_rate;
    double output_rate;
    uint32_t ring_target;
    cm_ring *ring;
    cm_resampler *rs_in;  /* capture rate -> 48 kHz (capture thread) */
    cm_resampler *rs_out; /* 48 kHz -> output rate (render thread) */
    int lock_free_ok;

    /* --- capture thread state --- */
    _Atomic uint32_t capture_running;
    _Atomic uint32_t capture_generation;
    uint32_t stage_count;
    float *stage;     /* 480-sample accumulation buffer (48 kHz) */
    float *tmp_in;    /* CM_CAPTURE_IN_CHUNK mono device-rate samples */
    float *tmp48;     /* CM_TMP48_CAP 48 kHz mono samples */
    float *work;      /* 480-sample working frame */
    float *out_frame; /* 480-sample processed frame (what is sent to the virtual mic) */
    float *rec_stage; /* 480-sample enhanced frame before mute (A/B recording tap) */
    float *gate_curve;
    float *rn_in;  /* RNNoise input (16-bit amplitude scale) */
    float *rn_out; /* RNNoise output (16-bit amplitude scale) */
    DenoiseState *rn;
    int rn_valid;
    float *dry_line; /* CM_RNNOISE_DELAY_SAMPLES delay line for dry/wet alignment */
    uint32_t dry_pos;
    cm_biquad hpf;
    float hpf_hz; /* designed cutoff */
    cm_gate_state gate;
    cm_transient_state trans;
    cm_leveler_state lev;
    float prob_raw;
    float prob_s;
    float mute_gain;
    float lev_prev_gain_db;
    float wet_mix_active;

    /* --- render thread state --- */
    uint32_t render_generation;
    int drift_enabled; /* drift control on/off (off for offline processing and deterministic tests) */
    int priming;      /* 1 until the output ring has filled to the target after a start */
    int in_underrun;
    uint32_t fade_in_total;
    uint32_t fade_in_remaining;
    double occ_smooth;
    double drift_ppm;
    float *render_tmp;  /* 2048-float scratch owned by the render thread */
    float *render_mono; /* 2048-float mono segment owned by the render thread */
    uint64_t trans_reported;

    /* --- scope + recording --- */
    float *scope_in;
    float *scope_out;
    _Atomic uint32_t scope_write;
    float *rec_orig;
    float *rec_proc;
    _Atomic uint32_t rec_frames;
    _Atomic uint32_t rec_active;

    /* --- metrics --- */
    _Atomic int32_t m_in_rms_db, m_out_rms_db, m_in_peak_db, m_out_peak_db;
    _Atomic int32_t m_prob_q15, m_gate_db, m_trans_db, m_lev_db, m_wet_q15, m_gate_open;
    _Atomic int32_t m_muted, m_bypass;
    _Atomic uint32_t m_ring_fill;
    _Atomic int32_t m_drift_ppm_x10;
    _Atomic uint32_t m_last_capture_block, m_last_render_block;
    _Atomic uint32_t m_proc_avg_us_x100, m_proc_max_us_x100;
    _Atomic uint64_t m_frames, m_underrun_events, m_underrun_frames, m_overrun_events,
        m_overrun_frames, m_dropped, m_nonfinite, m_clipped, m_skips, m_trans_triggers;
    double proc_ema_us;
    double proc_max_us;
    uint64_t frame_counter;
} cm_engine;

#define CM_RENDER_SEG 2048
#define CM_UNDERRUN_FADE_OUT 96  /* 2 ms at 48 kHz (output-rate samples, scaled for other rates) */
#define CM_UNDERRUN_FADE_IN 144  /* 3 ms at 48 kHz */

/* Command queue (engine.c). */
void cm_apply_param(cm_config *cfg, int32_t param, float value, cm_engine *e);
void cm_drain_commands(cm_engine *e);

/* High-resolution monotonic time in nanoseconds (mach / clock_gettime). */
uint64_t cm_now_ns(void);

#endif /* CM_INTERNAL_H */
