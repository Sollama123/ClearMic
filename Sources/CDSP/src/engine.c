/* ClearMic DSP engine: real-time capture → processing → playback pipeline.
 *
 * Signal flow
 * -----------
 *   capture callback (device rate, mono)
 *     → sanitize (NaN/Inf → 0, clamp ±8) → sink resampler (device rate → 48 kHz)
 *     → 480-frame staging → process_frame():
 *           HPF → RNNoise (wet/dry, delay-aligned) → transient suppressor
 *           → VAD speech gate → voice leveler → output gain → mute ramp → limiter
 *     → SPSC ring buffer (48 kHz)
 *   render callback (device rate)
 *     → ring → source resampler (48 kHz → device rate, drift-corrected step)
 *     → mono duplicated to all channels
 *
 * Latency (48 kHz, measured, see docs/TESTING.md)
 *     RNNoise algorithmic delay      960 samples (20 ms) + 0.5 frame framing average
 *     transient suppressor look-ahead 24 samples (0.5 ms)
 *     resampler group delay          15 samples each side (~0.6 ms)
 *     output ring target             1200 samples (25 ms)
 */
#include "cm_internal.h"

#include <time.h>

#if defined(__APPLE__)
#include <mach/mach_time.h>
#endif

#define CM_RING_MASK(x) ((x) & (CM_CMD_QUEUE_CAP - 1u))
#define CM_SCOPE_MASK (CM_SCOPE_CAPACITY - 1u)

/* =========================================================================
 * Small utilities
 * ========================================================================= */
const char *cm_version_string(void) { return CM_VERSION_STRING; }
int cm_delay_compensation_samples(void) { return CM_RNNOISE_DELAY_SAMPLES; }
void cm_free(void *ptr) { free(ptr); }

const char *cm_status_description(cm_status s) {
    switch (s) {
    case CM_OK: return "ok";
    case CM_ERR_INVALID_ARGUMENT: return "invalid argument";
    case CM_ERR_NO_MEMORY: return "out of memory";
    case CM_ERR_MODEL_INIT: return "RNNoise model failed to initialize";
    case CM_ERR_STATE: return "invalid state (command queue full or engine busy)";
    case CM_ERR_DEVICE: return "audio device error";
    default: return "unknown error";
    }
}

uint64_t cm_now_ns(void) {
#if defined(__APPLE__)
    return clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
#else
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
#endif
}

/* =========================================================================
 * Profiles and configuration
 * ========================================================================= */
typedef struct {
    const char *name;
    const char *identifier;
    float isolation_strength;
    float transient_depth_db;
    int32_t transient_enabled;
    float gate_floor_db;
    float gate_threshold;
    float gate_hold_ms;
    float hpf_hz;
    int32_t leveler_enabled;
    float leveler_target_db;
    float leveler_max_boost_db;
    int32_t limiter_enabled;
    int32_t low_power;
    float output_gain_db;
} cm_preset_def;

static const cm_preset_def kPresets[CM_PROFILE_COUNT] = {
    /* Natural: light touch. Gentle RNNoise blend, shallow gate (-6 dB), light transient
     * suppression, no leveler, 75 Hz HPF. Preserves room tone and quiet detail. */
    {"Light", "natural", 0.60f, 8.0f, 1, -6.0f, 0.45f, 220.0f, 75.0f, 0, -20.0f, 6.0f, 1, 0, 0.0f},
    /* Balanced (default): 0.85 wet, -14 dB gate, 160 ms hold, 12 dB transient suppression,
     * mild leveler (+9 dB max boost), 85 Hz HPF. */
    {"Balanced", "balanced", 0.85f, 12.0f, 1, -14.0f, 0.40f, 160.0f, 85.0f, 1, -20.0f, 9.0f, 1, 0, 0.0f},
    /* Maximum: full RNNoise, -24 dB gate, 120 ms hold, 16 dB transient suppression,
     * leveler (+12 dB max boost), 95 Hz HPF. */
    {"Strong", "maximum", 1.00f, 16.0f, 1, -24.0f, 0.40f, 120.0f, 95.0f, 1, -19.0f, 12.0f, 1, 0, 0.0f},
    /* Teaching: typing-while-speaking priority. Strongest transient suppression (20 dB),
     * -18 dB gate, 180 ms hold, leveler (+10 dB), 100 Hz HPF. */
    {"Typing", "teaching", 0.95f, 20.0f, 1, -18.0f, 0.40f, 180.0f, 100.0f, 1, -20.0f, 10.0f, 1, 0, 0.0f},
    /* Low Power: skips neural inference on near-silent frames (< -62 dBFS), leveler off,
     * 10 dB transient suppression, 0.75 wet, -10 dB gate. */
    {"Low Power", "low_power", 0.75f, 10.0f, 1, -10.0f, 0.40f, 160.0f, 85.0f, 0, -20.0f, 6.0f, 1, 1, 0.0f},
};

const char *cm_profile_name(cm_profile profile) {
    if ((int)profile < 0 || (int)profile >= CM_PROFILE_COUNT) return "Unknown";
    return kPresets[(int)profile].name;
}
const char *cm_profile_identifier(cm_profile profile) {
    if ((int)profile < 0 || (int)profile >= CM_PROFILE_COUNT) return "unknown";
    return kPresets[(int)profile].identifier;
}

static cm_config cm_config_from_preset(const cm_preset_def *p, float strength_override) {
    cm_config c;
    memset(&c, 0, sizeof(c));
    c.isolation_strength = strength_override >= 0.0f ? strength_override : p->isolation_strength;
    c.transient_depth_db = p->transient_depth_db;
    c.transient_enabled = p->transient_enabled;
    c.gate_floor_db = p->gate_floor_db;
    c.gate_threshold = p->gate_threshold;
    c.gate_hold_ms = p->gate_hold_ms;
    c.hpf_hz = p->hpf_hz;
    c.leveler_enabled = p->leveler_enabled;
    c.leveler_target_db = p->leveler_target_db;
    c.leveler_max_boost_db = p->leveler_max_boost_db;
    c.limiter_enabled = p->limiter_enabled;
    c.low_power = p->low_power;
    c.output_gain_db = p->output_gain_db;
    c.bypass = 0;
    c.muted = 0;
    /* Preset tables are already inside the valid ranges; do not call cm_config_clamp()
     * here (it uses cm_config_from_preset() to obtain fallback values). */
    return c;
}

cm_config cm_config_default(void) {
    return cm_config_from_preset(&kPresets[CM_PROFILE_BALANCED], -1.0f);
}

cm_config cm_config_preset(cm_profile profile, float isolation_strength_override) {
    if ((int)profile < 0 || (int)profile >= CM_PROFILE_COUNT) profile = CM_PROFILE_BALANCED;
    return cm_config_from_preset(&kPresets[(int)profile], isolation_strength_override);
}

static float cm_finite_or(float v, float fallback) { return isfinite(v) ? v : fallback; }

cm_status cm_config_clamp(cm_config *c) {
    if (!c) return CM_ERR_INVALID_ARGUMENT;
    cm_config d = cm_config_from_preset(&kPresets[CM_PROFILE_BALANCED], -1.0f);
    c->isolation_strength = cm_clampf(cm_finite_or(c->isolation_strength, d.isolation_strength), 0.0f, 1.0f);
    c->transient_depth_db = cm_clampf(cm_finite_or(c->transient_depth_db, d.transient_depth_db), 0.0f, 24.0f);
    c->transient_enabled = c->transient_enabled ? 1 : 0;
    c->gate_floor_db = cm_clampf(cm_finite_or(c->gate_floor_db, d.gate_floor_db), -60.0f, 0.0f);
    c->gate_threshold = cm_clampf(cm_finite_or(c->gate_threshold, d.gate_threshold), 0.05f, 0.95f);
    c->gate_hold_ms = cm_clampf(cm_finite_or(c->gate_hold_ms, d.gate_hold_ms), 0.0f, 1000.0f);
    {
        float hp = cm_finite_or(c->hpf_hz, d.hpf_hz);
        if (hp < 5.0f) hp = 0.0f;
        c->hpf_hz = hp <= 0.0f ? 0.0f : cm_clampf(hp, 20.0f, 300.0f);
    }
    c->leveler_enabled = c->leveler_enabled ? 1 : 0;
    c->leveler_target_db = cm_clampf(cm_finite_or(c->leveler_target_db, d.leveler_target_db), -36.0f, -8.0f);
    c->leveler_max_boost_db = cm_clampf(cm_finite_or(c->leveler_max_boost_db, d.leveler_max_boost_db), 0.0f, 24.0f);
    c->limiter_enabled = c->limiter_enabled ? 1 : 0;
    c->low_power = c->low_power ? 1 : 0;
    c->output_gain_db = cm_clampf(cm_finite_or(c->output_gain_db, 0.0f), -24.0f, 24.0f);
    c->bypass = c->bypass ? 1 : 0;
    c->muted = c->muted ? 1 : 0;
    return CM_OK;
}

void cm_apply_param(cm_config *cfg, int32_t param, float value, cm_engine *e) {
    (void)e;
    if (!cfg) return;
    if (!isfinite(value)) return;
    switch (param) {
    case CM_PARAM_ISOLATION_STRENGTH: cfg->isolation_strength = value; break;
    case CM_PARAM_TRANSIENT_DEPTH_DB: cfg->transient_depth_db = value; break;
    case CM_PARAM_TRANSIENT_ENABLED: cfg->transient_enabled = value > 0.5f ? 1 : 0; break;
    case CM_PARAM_GATE_FLOOR_DB: cfg->gate_floor_db = value; break;
    case CM_PARAM_GATE_THRESHOLD: cfg->gate_threshold = value; break;
    case CM_PARAM_GATE_HOLD_MS: cfg->gate_hold_ms = value; break;
    case CM_PARAM_HPF_HZ: cfg->hpf_hz = value; break;
    case CM_PARAM_LEVELER_ENABLED: cfg->leveler_enabled = value > 0.5f ? 1 : 0; break;
    case CM_PARAM_LEVELER_TARGET_DB: cfg->leveler_target_db = value; break;
    case CM_PARAM_LEVELER_MAX_BOOST_DB: cfg->leveler_max_boost_db = value; break;
    case CM_PARAM_LIMITER_ENABLED: cfg->limiter_enabled = value > 0.5f ? 1 : 0; break;
    case CM_PARAM_LOW_POWER: cfg->low_power = value > 0.5f ? 1 : 0; break;
    case CM_PARAM_OUTPUT_GAIN_DB: cfg->output_gain_db = value; break;
    case CM_PARAM_BYPASS: cfg->bypass = value > 0.5f ? 1 : 0; break;
    case CM_PARAM_MUTED: cfg->muted = value > 0.5f ? 1 : 0; break;
    default: break;
    }
    cm_config_clamp(cfg);
}

static float cm_config_get_param(const cm_config *c, int32_t param) {
    switch (param) {
    case CM_PARAM_ISOLATION_STRENGTH: return c->isolation_strength;
    case CM_PARAM_TRANSIENT_DEPTH_DB: return c->transient_depth_db;
    case CM_PARAM_TRANSIENT_ENABLED: return (float)c->transient_enabled;
    case CM_PARAM_GATE_FLOOR_DB: return c->gate_floor_db;
    case CM_PARAM_GATE_THRESHOLD: return c->gate_threshold;
    case CM_PARAM_GATE_HOLD_MS: return c->gate_hold_ms;
    case CM_PARAM_HPF_HZ: return c->hpf_hz;
    case CM_PARAM_LEVELER_ENABLED: return (float)c->leveler_enabled;
    case CM_PARAM_LEVELER_TARGET_DB: return c->leveler_target_db;
    case CM_PARAM_LEVELER_MAX_BOOST_DB: return c->leveler_max_boost_db;
    case CM_PARAM_LIMITER_ENABLED: return (float)c->limiter_enabled;
    case CM_PARAM_LOW_POWER: return (float)c->low_power;
    case CM_PARAM_OUTPUT_GAIN_DB: return c->output_gain_db;
    case CM_PARAM_BYPASS: return (float)c->bypass;
    case CM_PARAM_MUTED: return (float)c->muted;
    default: return 0.0f;
    }
}

static cm_status cm_push_command(cm_engine *e, int32_t param, float value) {
    uint32_t w = atomic_load_explicit(&e->cmd_write, memory_order_relaxed);
    uint32_t r = atomic_load_explicit(&e->cmd_read, memory_order_acquire);
    if (w - r >= CM_CMD_QUEUE_CAP) return CM_ERR_STATE;
    uint32_t idx = w & (CM_CMD_QUEUE_CAP - 1u);
    e->cmd_queue[idx].param = param;
    e->cmd_queue[idx].value = value;
    atomic_store_explicit(&e->cmd_write, w + 1u, memory_order_release);
    return CM_OK;
}

cm_status cm_engine_set_param(cm_engine *e, cm_param param, float value) {
    if (!e || (int32_t)param <= 0) return CM_ERR_INVALID_ARGUMENT;
    if (!isfinite(value)) return CM_ERR_INVALID_ARGUMENT;
    cm_status st = cm_push_command(e, (int32_t)param, value);
    if (st != CM_OK) return st;
    cm_config shadow = e->requested;
    cm_apply_param(&shadow, (int32_t)param, value, e);
    e->requested = shadow;
    return CM_OK;
}

cm_status cm_engine_set_config(cm_engine *e, const cm_config *cfg) {
    if (!e || !cfg) return CM_ERR_INVALID_ARGUMENT;
    cm_config c = *cfg;
    cm_config_clamp(&c);
    static const int32_t params[] = {
        CM_PARAM_ISOLATION_STRENGTH, CM_PARAM_TRANSIENT_DEPTH_DB, CM_PARAM_TRANSIENT_ENABLED,
        CM_PARAM_GATE_FLOOR_DB, CM_PARAM_GATE_THRESHOLD, CM_PARAM_GATE_HOLD_MS, CM_PARAM_HPF_HZ,
        CM_PARAM_LEVELER_ENABLED, CM_PARAM_LEVELER_TARGET_DB, CM_PARAM_LEVELER_MAX_BOOST_DB,
        CM_PARAM_LIMITER_ENABLED, CM_PARAM_LOW_POWER, CM_PARAM_OUTPUT_GAIN_DB, CM_PARAM_BYPASS,
        CM_PARAM_MUTED,
    };
    const uint32_t count = (uint32_t)(sizeof(params) / sizeof(params[0]));
    uint32_t w = atomic_load_explicit(&e->cmd_write, memory_order_relaxed);
    uint32_t r = atomic_load_explicit(&e->cmd_read, memory_order_acquire);
    if (w - r + count > CM_CMD_QUEUE_CAP) return CM_ERR_STATE;
    for (uint32_t i = 0; i < count; i++) {
        cm_status st = cm_push_command(e, params[i], cm_config_get_param(&c, params[i]));
        if (st != CM_OK) return st;
    }
    e->requested = c;
    return CM_OK;
}

void cm_engine_get_requested_config(const cm_engine *e, cm_config *out) {
    if (!e || !out) return;
    *out = e->requested;
}

void cm_engine_get_active_config(const cm_engine *e, cm_config *out) {
    /* The audio thread applies queued commands at the next 10 ms frame boundary, so the
     * requested (control-thread) config is the accurate answer at UI timescales. */
    if (!e || !out) return;
    *out = e->requested;
}

void cm_drain_commands(cm_engine *e) {
    uint32_t r = atomic_load_explicit(&e->cmd_read, memory_order_relaxed);
    uint32_t w = atomic_load_explicit(&e->cmd_write, memory_order_acquire);
    while (r != w) {
        cm_cmd c = e->cmd_queue[r & (CM_CMD_QUEUE_CAP - 1u)];
        r++;
        cm_apply_param(&e->live, c.param, c.value, e);
    }
    atomic_store_explicit(&e->cmd_read, r, memory_order_release);
}

/* =========================================================================
 * Studio String helper replacement for calloc checks
 * ========================================================================= */
static cm_status cm_alloc(float **dst, size_t count) {
    *dst = (float *)calloc(count, sizeof(float));
    return *dst ? CM_OK : CM_ERR_NO_MEMORY;
}

static int cm_rnnoise_init_state(cm_engine *e) {
    if (e->rn) {
        rnnoise_destroy(e->rn);
        e->rn = NULL;
        e->rn_valid = 0;
    }
    if (rnnoise_get_frame_size() != CM_FRAME_SIZE) return 0;
    DenoiseState *st = rnnoise_create(NULL);
    if (!st) return 0;
    e->rn = st;
    e->rn_valid = 1;
    return 1;
}

static void cm_engine_reset_dsp(cm_engine *e, int reset_counters) {
    cm_resampler_reset(e->rs_in);
    e->stage_count = 0;
    memset(e->dry_line, 0, sizeof(float) * CM_RNNOISE_DELAY_SAMPLES);
    e->dry_pos = 0;
    e->hpf_hz = -1.0f; /* force redesign on next frame */
    cm_biquad_reset(&e->hpf);
    cm_gate_reset(&e->gate, 1.0f);
    cm_transient_reset(&e->trans, CM_INTERNAL_RATE, 1u);
    cm_leveler_reset(&e->lev);
    memset(e->stage, 0, sizeof(float) * CM_FRAME_SIZE);
    memset(e->work, 0, sizeof(float) * CM_FRAME_SIZE);
    memset(e->out_frame, 0, sizeof(float) * CM_FRAME_SIZE);
    e->prob_raw = 0.0f;
    e->prob_s = 0.0f;
    e->mute_gain = 1.0f;
    e->lev_prev_gain_db = 0.0f;
    e->wet_mix_active = 0.0f;
    e->in_underrun = 0;
    e->fade_in_total = 0;
    e->fade_in_remaining = 0;
    e->occ_smooth = (double)e->ring_target;
    e->drift_ppm = 0.0;
    e->render_generation = 0;
    e->priming = 1;
    cm_resampler_reset(e->rs_out);
    if (reset_counters) {
        cm_ring_reset(e->ring);
        memset(e->scope_in, 0, sizeof(float) * CM_SCOPE_CAPACITY);
        memset(e->scope_out, 0, sizeof(float) * CM_SCOPE_CAPACITY);
        atomic_store_explicit(&e->scope_write, 0, memory_order_relaxed);
        atomic_store_explicit(&e->rec_frames, 0, memory_order_relaxed);
        atomic_store_explicit(&e->rec_active, 0, memory_order_relaxed);
        e->proc_ema_us = 0.0;
        e->proc_max_us = 0.0;
        e->frame_counter = 0;
        e->trans_reported = 0;
        atomic_store_explicit(&e->m_frames, 0, memory_order_relaxed);
        atomic_store_explicit(&e->m_underrun_events, 0, memory_order_relaxed);
        atomic_store_explicit(&e->m_underrun_frames, 0, memory_order_relaxed);
        atomic_store_explicit(&e->m_overrun_events, 0, memory_order_relaxed);
        atomic_store_explicit(&e->m_overrun_frames, 0, memory_order_relaxed);
        atomic_store_explicit(&e->m_dropped, 0, memory_order_relaxed);
        atomic_store_explicit(&e->m_nonfinite, 0, memory_order_relaxed);
        atomic_store_explicit(&e->m_clipped, 0, memory_order_relaxed);
        atomic_store_explicit(&e->m_skips, 0, memory_order_relaxed);
        atomic_store_explicit(&e->m_trans_triggers, 0, memory_order_relaxed);
        atomic_store_explicit(&e->m_ring_fill, 0, memory_order_relaxed);
        atomic_store_explicit(&e->m_drift_ppm_x10, 0, memory_order_relaxed);
        atomic_store_explicit(&e->m_proc_avg_us_x100, 0, memory_order_relaxed);
        atomic_store_explicit(&e->m_proc_max_us_x100, 0, memory_order_relaxed);
        cm_store_db(&e->m_in_rms_db, -120.0f);
        cm_store_db(&e->m_out_rms_db, -120.0f);
        cm_store_db(&e->m_in_peak_db, -120.0f);
        cm_store_db(&e->m_out_peak_db, -120.0f);
        cm_store_q15(&e->m_prob_q15, 0.0f);
        cm_store_db(&e->m_gate_db, 0.0f);
        cm_store_db(&e->m_trans_db, 0.0f);
        cm_store_db(&e->m_lev_db, 0.0f);
        cm_store_q15(&e->m_wet_q15, 0.0f);
        atomic_store_explicit(&e->m_gate_open, 0, memory_order_relaxed);
        atomic_store_explicit(&e->m_muted, e->live.muted, memory_order_relaxed);
        atomic_store_explicit(&e->m_bypass, e->live.bypass, memory_order_relaxed);
    }
}

cm_status cm_engine_create(cm_engine **out, const cm_engine_init *init) {
    if (!out || !init) return CM_ERR_INVALID_ARGUMENT;
    *out = NULL;
    if (!(init->capture_rate >= 8000.0 && init->capture_rate <= 192000.0)) return CM_ERR_INVALID_ARGUMENT;
    if (!(init->output_rate >= 8000.0 && init->output_rate <= 192000.0)) return CM_ERR_INVALID_ARGUMENT;

    cm_engine *e = (cm_engine *)calloc(1, sizeof(cm_engine));
    if (!e) return CM_ERR_NO_MEMORY;
    cm_status st = CM_OK;
    cm_resampler *rs_in = NULL, *rs_out = NULL;
    cm_ring *ring = NULL;

    e->capture_rate = init->capture_rate;
    e->output_rate = init->output_rate;
    e->ring_target = init->ring_target_frames ? init->ring_target_frames : CM_DEFAULT_RING_TARGET_FRAMES;
    if (e->ring_target < 480u) e->ring_target = 480u;
    if (e->ring_target > 6144u) e->ring_target = 6144u;
    e->requested = init->config;
    cm_config_clamp(&e->requested);
    e->live = e->requested;

    if ((st = cm_alloc(&e->stage, CM_FRAME_SIZE)) != CM_OK) goto fail;
    if ((st = cm_alloc(&e->work, CM_FRAME_SIZE)) != CM_OK) goto fail;
    if ((st = cm_alloc(&e->out_frame, CM_FRAME_SIZE)) != CM_OK) goto fail;
    if ((st = cm_alloc(&e->rec_stage, CM_FRAME_SIZE)) != CM_OK) goto fail;
    if ((st = cm_alloc(&e->gate_curve, CM_FRAME_SIZE)) != CM_OK) goto fail;
    if ((st = cm_alloc(&e->rn_in, CM_FRAME_SIZE)) != CM_OK) goto fail;
    if ((st = cm_alloc(&e->rn_out, CM_FRAME_SIZE)) != CM_OK) goto fail;
    if ((st = cm_alloc(&e->dry_line, CM_RNNOISE_DELAY_SAMPLES)) != CM_OK) goto fail;
    if ((st = cm_alloc(&e->tmp_in, CM_CAPTURE_IN_CHUNK)) != CM_OK) goto fail;
    if ((st = cm_alloc(&e->tmp48, CM_TMP48_CAP)) != CM_OK) goto fail;
    if ((st = cm_alloc(&e->render_tmp, CM_RENDER_SEG)) != CM_OK) goto fail;
    if ((st = cm_alloc(&e->render_mono, CM_RENDER_SEG)) != CM_OK) goto fail;
    if ((st = cm_alloc(&e->scope_in, CM_SCOPE_CAPACITY)) != CM_OK) goto fail;
    if ((st = cm_alloc(&e->scope_out, CM_SCOPE_CAPACITY)) != CM_OK) goto fail;
    if ((st = cm_alloc(&e->rec_orig, CM_RECORD_MAX_FRAMES)) != CM_OK) goto fail;
    if ((st = cm_alloc(&e->rec_proc, CM_RECORD_MAX_FRAMES)) != CM_OK) goto fail;

    if ((st = cm_ring_init(&ring, CM_RING_DEFAULT_CAPACITY)) != CM_OK) goto fail;
    e->ring = ring;
    if ((st = cm_resampler_create(&rs_in, init->capture_rate, (double)CM_INTERNAL_RATE)) != CM_OK) goto fail;
    e->rs_in = rs_in;
    if ((st = cm_resampler_create(&rs_out, (double)CM_INTERNAL_RATE, init->output_rate)) != CM_OK) goto fail;
    e->rs_out = rs_out;

    atomic_store_explicit(&e->cmd_write, 0, memory_order_relaxed);
    atomic_store_explicit(&e->cmd_read, 0, memory_order_relaxed);
    atomic_store_explicit(&e->capture_running, 0, memory_order_relaxed);
    atomic_store_explicit(&e->capture_generation, 0, memory_order_relaxed);

    if (!cm_rnnoise_init_state(e)) {
        st = CM_ERR_MODEL_INIT;
        goto fail;
    }
    e->drift_enabled = 1;
    cm_engine_reset_dsp(e, 1);

    {
        atomic_uint probe_u32;
        atomic_int probe_i32;
        atomic_ullong probe_u64;
        atomic_flag probe_flag = ATOMIC_FLAG_INIT;
        e->lock_free_ok = atomic_is_lock_free(&probe_u32) && atomic_is_lock_free(&probe_i32) &&
                              atomic_is_lock_free(&probe_u64) && atomic_is_lock_free(&e->m_frames) &&
                              atomic_is_lock_free(&e->m_drift_ppm_x10) && !atomic_flag_test_and_set(&probe_flag);
        if (!atomic_is_lock_free(&e->m_frames)) e->lock_free_ok = 254; /* distinct value for diagnostics */
    }
    *out = e;
    return CM_OK;

fail:
    if (rs_in) cm_resampler_destroy(rs_in);
    if (rs_out) cm_resampler_destroy(rs_out);
    if (ring) cm_ring_destroy(ring);
    if (e->rn) rnnoise_destroy(e->rn);
    free(e->stage); free(e->work); free(e->out_frame); free(e->rec_stage); free(e->gate_curve);
    free(e->rn_in); free(e->rn_out); free(e->dry_line); free(e->tmp_in); free(e->tmp48);
    free(e->render_tmp); free(e->render_mono); free(e->scope_in); free(e->scope_out);
    free(e->rec_orig); free(e->rec_proc);
    free(e);
    return st;
}

void cm_engine_destroy(cm_engine *e) {
    if (!e) return;
    if (e->rn) rnnoise_destroy(e->rn);
    if (e->ring) cm_ring_destroy(e->ring);
    if (e->rs_in) cm_resampler_destroy(e->rs_in);
    if (e->rs_out) cm_resampler_destroy(e->rs_out);
    free(e->stage); free(e->work); free(e->out_frame); free(e->rec_stage); free(e->gate_curve);
    free(e->rn_in); free(e->rn_out); free(e->dry_line); free(e->tmp_in); free(e->tmp48);
    free(e->render_tmp); free(e->render_mono); free(e->scope_in); free(e->scope_out);
    free(e->rec_orig); free(e->rec_proc);
    free(e);
}

void cm_engine_reset(cm_engine *engine) {
    if (!engine) return;
    /* Control thread only, no callbacks running. */
    cm_resampler_reset(engine->rs_in);
    cm_resampler_reset(engine->rs_out);
    cm_ring_reset(engine->ring);
    cm_rnnoise_init_state(engine); /* fresh adaptive network state */
    engine->live = engine->requested;
    atomic_store_explicit(&engine->cmd_read, atomic_load_explicit(&engine->cmd_write, memory_order_acquire), memory_order_release);
    cm_engine_reset_dsp(engine, 1);
}

bool cm_engine_capture_is_running(const cm_engine *engine) {
    if (!engine) return false;
    return atomic_load_explicit(&engine->capture_running, memory_order_acquire) != 0;
}

/* =========================================================================
 * Processing: one 480-sample 48 kHz frame
 * ========================================================================= */
static void cm_engine_process_frame(cm_engine *e) {
    const int N = CM_FRAME_SIZE;
    const double fs = (double)CM_INTERNAL_RATE;
    const uint64_t t0 = cm_now_ns();

    cm_drain_commands(e);
    const cm_config *c = &e->live;

    float *in = e->stage;
    float *work = e->work;
    float *out = e->out_frame;

    /* ---- input meters (pre-DSP, after sample-rate conversion) ---- */
    double in_sum2 = 0.0;
    float in_peak = 0.0f;
    for (int i = 0; i < N; i++) {
        float x = in[i];
        in_sum2 += (double)x * (double)x;
        float a = fabsf(x);
        if (a > in_peak) in_peak = a;
    }
    float in_rms_db = cm_lin_to_db((float)sqrt(in_sum2 / (double)N));

    float gate_gain_lin = 1.0f;
    float trans_gain_db = 0.0f;
    float lev_gain_db = 0.0f;
    int bypass = c->bypass ? 1 : 0;
    int muted_flag = c->muted ? 1 : 0;
    float out_gain_db = bypass ? 0.0f : cm_clampf(c->output_gain_db, -24.0f, 24.0f);

    if (bypass) {
        memcpy(work, in, sizeof(float) * (size_t)N);
        e->prob_raw = 0.0f;
        e->prob_s += (0.0f - e->prob_s) * 0.3f;
        e->wet_mix_active = 0.0f;
        e->trans.hi_gain_db = 0.0f;
        e->lev_prev_gain_db = 0.0f;
    } else {
        /* ---- 1. high-pass filter (DC, rumble, desk handling noise) ---- */
        float hp = c->hpf_hz;
        if (hp < 5.0f) hp = 0.0f;
        if (hp != e->hpf_hz) {
            e->hpf_hz = hp;
            cm_biquad_design(&e->hpf, fs, hp > 0.0f ? (double)hp : 30.0, 0.7071, 1);
            if (hp <= 0.0f) e->hpf.bypass = 1;
        }
        if (e->hpf.bypass) {
            memcpy(work, in, sizeof(float) * (size_t)N);
        } else {
            for (int i = 0; i < N; i++) work[i] = cm_biquad_tick(&e->hpf, in[i]);
        }

        /* ---- 2. RNNoise with delay-aligned dry/wet mix ----
         * `isolation_strength` is the wet factor: 0 = dry (HPF only), 1 = full RNNoise.
         * The dry signal is delayed by CM_RNNOISE_DELAY_SAMPLES (960) so that both
         * signals line up sample-for-sample in the mix (no comb filtering, no smearing). */
        float strength = cm_clampf(c->isolation_strength, 0.0f, 1.0f);
        e->wet_mix_active = strength;

        int skip_inference = 0;
        if (c->low_power) {
            double s2 = 0.0;
            for (int i = 0; i < N; i++) s2 += (double)work[i] * (double)work[i];
            float rms = (float)sqrt(s2 / (double)N);
            if (rms < 0.0008f || muted_flag) skip_inference = 1; /* < -62 dBFS or muted */
        }

        if (skip_inference) {
            memset(work, 0, sizeof(float) * (size_t)N);
            /* Otherwise audio from before the pause replays on resume. */
            memset(e->dry_line, 0, sizeof(float) * CM_RNNOISE_DELAY_SAMPLES);
            e->prob_raw = 0.0f;
            e->prob_s += (0.0f - e->prob_s) * 0.33f;
            atomic_fetch_add_explicit(&e->m_skips, 1, memory_order_relaxed);
        } else {
            const float scale = 32768.0f;
            const float inv = 1.0f / 32768.0f;
            for (int i = 0; i < N; i++) {
                float s = work[i] * scale;
                if (!isfinite(s)) s = 0.0f;
                if (s > 32000.0f) s = 32000.0f;
                else if (s < -32000.0f) s = -32000.0f;
                e->rn_in[i] = s;
            }
            float p = rnnoise_process_frame(e->rn, e->rn_out, e->rn_in);
            if (!isfinite(p)) p = 0.0f;
            p = cm_clampf(p, 0.0f, 1.0f);
            e->prob_raw = p;
            e->prob_s += (p - e->prob_s) * 0.3297f; /* tau 25 ms per 10 ms frame */
            if (!isfinite(e->prob_s)) e->prob_s = 0.0f;

            /* Delay-aligned wet/dry mix. With the delay line primed by zeros the
             * denominator-corrected mix is a convex combination: dry*(1-w) + wet*w. */
            uint32_t dp = e->dry_pos;
            for (int i = 0; i < N; i++) {
                float dry = e->dry_line[dp];
                e->dry_line[dp] = work[i];
                dp++;
                if (dp >= (uint32_t)CM_RNNOISE_DELAY_SAMPLES) dp = 0;
                float wet = e->rn_out[i] * inv;
                if (!isfinite(wet)) wet = 0.0f;
                work[i] = dry + strength * (wet - dry);
            }
            e->dry_pos = dp;
        }

        /* ---- 3. keyboard / transient suppression ---- */
        int tr_on = c->transient_enabled && strength > 0.05f;
        cm_transient_process(&e->trans, work, N, fs, c->transient_depth_db, e->prob_s, tr_on);
        trans_gain_db = e->trans.hi_gain_db;

        /* ---- 4. adaptive speech gate ---- */
        cm_gate_params gp;
        gp.open_threshold = c->gate_threshold;
        gp.close_threshold = cm_clampf(c->gate_threshold * 0.45f, 0.01f, 0.95f);
        gp.floor_db = c->gate_floor_db;
        gp.hold_ms = c->gate_hold_ms;
        gp.attack_ms = 4.0f;
        gp.release_ms = 150.0f;
        gate_gain_lin = cm_gate_process(&e->gate, &gp, e->prob_s, e->gate_curve, N, fs);

        /* ---- 5. voice leveler ---- */
        double s2 = 0.0;
        for (int i = 0; i < N; i++) s2 += (double)work[i] * (double)work[i];
        float frame_rms_db = cm_lin_to_db((float)sqrt(s2 / (double)N));
        int speech_active = (e->gate.open || e->prob_s > 0.30f) && frame_rms_db > -60.0f;
        float prev_db = e->lev_prev_gain_db;
        lev_gain_db = cm_leveler_update(&e->lev, frame_rms_db, speech_active, c->leveler_target_db,
                                        c->leveler_max_boost_db, 4.0f, c->leveler_enabled, &prev_db);
        e->lev_prev_gain_db = lev_gain_db;

        /* ---- 6. apply gate curve and interpolated leveler gain ---- */
        float g_prev = cm_db_to_lin(prev_db);
        float g_cur = cm_db_to_lin(lev_gain_db);
        for (int i = 0; i < N; i++) {
            float lg = g_prev + (g_cur - g_prev) * ((float)(i + 1) / (float)N);
            work[i] = work[i] * e->gate_curve[i] * lg;
        }
    }

    /* ---- 7. output gain, mute ramp, limiter ---- */
    float out_gain_lin = cm_db_to_lin(out_gain_db);
    float mute_target = muted_flag ? 0.0f : 1.0f;
    const float mute_k = (float)(1.0 - exp(-1.0 / (0.003 * fs))); /* 3 ms ramp */
    int limiter_on = c->limiter_enabled && !bypass;
    int clipped = 0;
    double out_sum2 = 0.0;
    float out_peak = 0.0f;
    for (int i = 0; i < N; i++) {
        e->mute_gain += (mute_target - e->mute_gain) * mute_k;
        if (mute_target == 0.0f && e->mute_gain < 0.001f) e->mute_gain = 0.0f;
        if (mute_target == 1.0f && e->mute_gain > 0.999f) e->mute_gain = 1.0f;
        /* Gain + limiter first, mute last: the A/B recording taps the enhanced voice so a
         * take recorded while muted still plays back what enhancement did. */
        float p = work[i] * out_gain_lin;
        if (!isfinite(p)) p = 0.0f;
        if (limiter_on) {
            p = cm_soft_limit(p, &clipped);
        } else if (p > 1.0f) {
            clipped++;
            p = 1.0f;
        } else if (p < -1.0f) {
            clipped++;
            p = -1.0f;
        }
        if (!isfinite(p)) p = 0.0f;
        e->rec_stage[i] = p;
        float y = p * e->mute_gain;
        if (!isfinite(y)) y = 0.0f;
        out[i] = y;
        out_sum2 += (double)y * (double)y;
        float a = fabsf(y);
        if (a > out_peak) out_peak = a;
    }

    /* ---- 8. publish metrics ---- */
    cm_store_db(&e->m_in_rms_db, in_rms_db);
    cm_store_db(&e->m_out_rms_db, cm_lin_to_db((float)sqrt(out_sum2 / (double)N)));
    cm_store_db(&e->m_in_peak_db, cm_lin_to_db(in_peak));
    cm_store_db(&e->m_out_peak_db, cm_lin_to_db(out_peak));
    cm_store_q15(&e->m_prob_q15, e->prob_s);
    cm_store_db(&e->m_gate_db, gate_gain_lin >= 0.9995f ? 0.0f : cm_lin_to_db(gate_gain_lin));
    cm_store_db(&e->m_trans_db, trans_gain_db);
    cm_store_db(&e->m_lev_db, lev_gain_db);
    cm_store_q15(&e->m_wet_q15, bypass ? 0.0f : e->wet_mix_active);
    atomic_store_explicit(&e->m_gate_open, (bypass ? 0 : e->gate.open), memory_order_relaxed);
    atomic_store_explicit(&e->m_muted, muted_flag, memory_order_relaxed);
    atomic_store_explicit(&e->m_bypass, bypass, memory_order_relaxed);
    atomic_fetch_add_explicit(&e->m_frames, 1u, memory_order_relaxed);
    if (clipped > 0) atomic_fetch_add_explicit(&e->m_clipped, (uint64_t)clipped, memory_order_relaxed);
    {
        uint64_t tt = e->trans.total_triggers;
        if (tt > e->trans_reported) {
            atomic_fetch_add_explicit(&e->m_trans_triggers, tt - e->trans_reported, memory_order_relaxed);
            e->trans_reported = tt;
        }
    }

    /* ---- 9. processing time ---- */
    uint64_t t1 = cm_now_ns();
    double us = (double)(t1 - t0) / 1000.0;
    e->proc_ema_us += (us - e->proc_ema_us) * 0.05;
    if (us > e->proc_max_us) e->proc_max_us = us;
    atomic_store_explicit(&e->m_proc_avg_us_x100, (uint32_t)(e->proc_ema_us * 100.0), memory_order_relaxed);
    atomic_store_explicit(&e->m_proc_max_us_x100, (uint32_t)(e->proc_max_us * 100.0), memory_order_relaxed);
    e->frame_counter++;
}

/* Publish one processed frame: scope taps, A/B recording, output ring. */
static void cm_publish_frame(cm_engine *e) {
    uint32_t w = atomic_load_explicit(&e->scope_write, memory_order_relaxed);
    uint32_t base = w & CM_SCOPE_MASK;
    for (int i = 0; i < CM_FRAME_SIZE; i++) {
        uint32_t idx = (base + (uint32_t)i) & CM_SCOPE_MASK;
        e->scope_in[idx] = e->stage[i];
        e->scope_out[idx] = e->out_frame[i];
    }
    atomic_store_explicit(&e->scope_write, w + CM_FRAME_SIZE, memory_order_release);

    if (atomic_load_explicit(&e->rec_active, memory_order_relaxed)) {
        uint32_t rf = atomic_load_explicit(&e->rec_frames, memory_order_relaxed);
        if (rf + CM_FRAME_SIZE <= CM_RECORD_MAX_FRAMES) {
            memcpy(e->rec_orig + rf, e->stage, sizeof(float) * CM_FRAME_SIZE);
            memcpy(e->rec_proc + rf, e->rec_stage, sizeof(float) * CM_FRAME_SIZE);
            atomic_store_explicit(&e->rec_frames, rf + CM_FRAME_SIZE, memory_order_release);
            if (rf + CM_FRAME_SIZE >= CM_RECORD_MAX_FRAMES)
                atomic_store_explicit(&e->rec_active, 0, memory_order_relaxed);
        } else {
            atomic_store_explicit(&e->rec_active, 0, memory_order_relaxed);
        }
    }

    uint32_t wr = cm_ring_write(e->ring, e->out_frame, CM_FRAME_SIZE);
    if (wr < CM_FRAME_SIZE) {
        atomic_fetch_add_explicit(&e->m_overrun_events, 1u, memory_order_relaxed);
        atomic_fetch_add_explicit(&e->m_overrun_frames, (uint64_t)(CM_FRAME_SIZE - wr), memory_order_relaxed);
    }
}

static void cm_consume48(cm_engine *e, const float *src, size_t frames) {
    const size_t N = CM_FRAME_SIZE;
    size_t pos = 0;
    if (e->stage_count == 0) {
        while (frames - pos >= N) {
            memcpy(e->stage, src + pos, sizeof(float) * N);
            cm_engine_process_frame(e);
            cm_publish_frame(e);
            pos += N;
        }
        if (pos < frames) {
            size_t rem = frames - pos;
            memcpy(e->stage, src + pos, sizeof(float) * rem);
            e->stage_count = (uint32_t)rem;
        }
    } else {
        while (pos < frames) {
            size_t need = N - e->stage_count;
            size_t take = frames - pos < need ? frames - pos : need;
            memcpy(e->stage + e->stage_count, src + pos, sizeof(float) * take);
            e->stage_count += (uint32_t)take;
            pos += take;
            if (e->stage_count == N) {
                cm_engine_process_frame(e);
                cm_publish_frame(e);
                e->stage_count = 0;
            }
        }
    }
}

/* =========================================================================
 * Real-time entry points
 * ========================================================================= */
size_t cm_engine_capture(cm_engine *e, const float *in, size_t frames, int32_t channels) {
    if (!e || !in || frames == 0) return 0;
    if (atomic_load_explicit(&e->capture_running, memory_order_acquire) == 0) return 0;
    if (channels < 1) channels = 1;
    atomic_store_explicit(&e->m_last_capture_block, (uint32_t)frames, memory_order_relaxed);

    size_t done = 0;
    while (done < frames) {
        size_t n = frames - done;
        if (n > CM_CAPTURE_IN_CHUNK) n = CM_CAPTURE_IN_CHUNK;
        for (size_t i = 0; i < n; i++) {
            float s;
            if (channels == 1) {
                s = in[done + i];
            } else {
                float acc = 0.0f;
                for (int32_t c = 0; c < channels; c++) acc += in[(done + i) * (size_t)channels + (size_t)c];
                s = acc / (float)channels;
            }
            if (!isfinite(s)) {
                s = 0.0f;
                atomic_fetch_add_explicit(&e->m_nonfinite, 1u, memory_order_relaxed);
            } else if (s > 8.0f) {
                s = 8.0f;
            } else if (s < -8.0f) {
                s = -8.0f;
            }
            e->tmp_in[i] = s;
        }
        size_t off = 0;
        while (off < n) {
            size_t pushed = cm_resampler_push(e->rs_in, e->tmp_in + off, n - off);
            off += pushed;
            size_t produced = cm_resampler_pull(e->rs_in, e->tmp48, CM_TMP48_CAP);
            if (produced > 0) cm_consume48(e, e->tmp48, produced);
            if (pushed == 0 && produced == 0) break; /* defensive */
        }
        done += n;
    }
    return frames;
}

static void cm_render_zero(cm_engine *e, float *out, size_t frames, int32_t channels) {
    memset(out, 0, frames * (size_t)channels * sizeof(float));
    atomic_store_explicit(&e->m_ring_fill, 0, memory_order_relaxed);
    atomic_store_explicit(&e->m_drift_ppm_x10, 0, memory_order_relaxed);
}

size_t cm_engine_render(cm_engine *e, float *out, size_t frames, int32_t channels) {
    if (!e || !out || frames == 0) return 0;
    if (channels < 1) channels = 1;
    atomic_store_explicit(&e->m_last_render_block, (uint32_t)frames, memory_order_relaxed);

    if (atomic_load_explicit(&e->capture_running, memory_order_acquire) == 0) {
        cm_render_zero(e, out, frames, channels);
        return 0;
    }
    uint32_t gen = atomic_load_explicit(&e->capture_generation, memory_order_acquire);
    if (gen != e->render_generation) {
        /* New capture generation: reset the consumer side. Stale samples left in the
         * ring from a previous run are drained here (consumer-side read only). */
        cm_resampler_reset(e->rs_out);
        e->render_generation = gen;
        e->in_underrun = 0;
        e->fade_in_total = 0;
        e->fade_in_remaining = 0;
        e->occ_smooth = (double)e->ring_target;
        e->drift_ppm = 0.0;
        e->priming = 1;
        float discard[256];
        for (int guard = 0; guard < 1024; guard++) {
            if (cm_ring_read(e->ring, discard, 256) == 0) break;
        }
    }

    /* Priming: after a (re)start the capture side needs ~30 ms to produce its first
     * frames. Emit silence until the ring has filled to the target, then start playing.
     * This keeps the steady-state occupancy at the target from the first sample on
     * (no slow occupancy ramp, no startup underruns). */
    /* 48 kHz frames one callback consumes (more than `frames` when the output runs below
     * 48 kHz). A block larger than the configured ring target raises the target, or the
     * drift controller would steer the ring into a permanent underrun. */
    const double step = cm_resampler_step(e->rs_out);
    const uint32_t need48 = (uint32_t)ceil((double)frames * step);
    const uint32_t target = need48 + CM_FRAME_SIZE > e->ring_target ? need48 + CM_FRAME_SIZE : e->ring_target;

    if (e->priming) {
        /* The capture side delivers complete 480-frame blocks in bursts, so the ring
         * occupancy saws around its mean (amplitude up to ~1.5 blocks for 512-frame
         * capture callbacks). Prime one extra block above the target so the first
         * trough stays comfortably clear of an underrun. */
        if (cm_ring_available_read(e->ring) < target + 384u) {
            cm_render_zero(e, out, frames, channels);
            return 0;
        }
        e->priming = 0;
        e->occ_smooth = (double)target;
    }

    /* Overrun recovery: if the producer got far ahead (e.g. the playback device stalled),
     * drop old frames from the consumer side until occupancy is back near the target. */
    {
        uint32_t avail = cm_ring_available_read(e->ring);
        uint32_t high = target * 4u + 2048u;
        if (avail > high) {
            uint32_t drop = avail - (target * 2u);
            uint32_t got = cm_ring_read(e->ring, e->render_tmp, drop > CM_RENDER_SEG ? CM_RENDER_SEG : drop);
            if (got > 0) {
                atomic_fetch_add_explicit(&e->m_dropped, (uint64_t)got, memory_order_relaxed);
                e->fade_in_total = CM_UNDERRUN_FADE_IN;
                e->fade_in_remaining = CM_UNDERRUN_FADE_IN;
            }
        }
    }

    size_t out_index = 0;
    size_t audio_frames = 0;
    /* Keep one segment's input within the scratch buffer at any output rate. */
    const size_t max_seg = (size_t)((double)(CM_RENDER_SEG - 64) / (step > 1.0 ? step : 1.0));
    while (out_index < frames) {
        size_t seg = frames - out_index;
        if (seg > max_seg) seg = max_seg;

        /* Top up the resampler FIFO from the ring to exactly what this segment needs
         * plus the resampler's 31-sample look-ahead (and a small margin), so the FIFO
         * neither starves nor accumulates latency. */
        {
            size_t fifo_avail = cm_resampler_fifo_available(e->rs_out);
            size_t need_total = (size_t)ceil((double)seg * step) + 40;
            if (fifo_avail < need_total) {
                size_t want = need_total - fifo_avail;
                size_t space = cm_resampler_fifo_space(e->rs_out);
                if (want > space) want = space;
                if (want > CM_RENDER_SEG) want = CM_RENDER_SEG;
                if (want > 0) {
                    uint32_t got = cm_ring_read(e->ring, e->render_tmp, (uint32_t)want);
                    if (got > 0) cm_resampler_push(e->rs_out, e->render_tmp, got);
                }
            }
        }
        size_t got_out = cm_resampler_pull(e->rs_out, e->render_mono, seg);
        audio_frames += got_out;

        if (got_out < seg) {
            /* Underrun: fade the tail out, emit silence for the gap. Position does not
             * advance during the gap, so recovery resumes at the next sample. */
            if (e->in_underrun == 0) {
                e->in_underrun = 1;
                atomic_fetch_add_explicit(&e->m_underrun_events, 1u, memory_order_relaxed);
            }
            /* Rebuild the safety margin before playing again; drift control alone takes
             * many seconds and every burst in between would click. */
            e->priming = 1;
            size_t f = got_out < (size_t)CM_UNDERRUN_FADE_OUT ? got_out : (size_t)CM_UNDERRUN_FADE_OUT;
            for (size_t k = 0; k < f; k++) {
                float g = 1.0f - (float)(k + 1) / (float)f;
                e->render_mono[got_out - f + k] *= g;
            }
            if (seg > got_out) memset(e->render_mono + got_out, 0, (seg - got_out) * sizeof(float));
            atomic_fetch_add_explicit(&e->m_underrun_frames, (uint64_t)(seg - got_out), memory_order_relaxed);
            e->fade_in_total = CM_UNDERRUN_FADE_IN;
            e->fade_in_remaining = CM_UNDERRUN_FADE_IN;
        } else {
            if (e->in_underrun) e->in_underrun = 0;
            if (e->fade_in_remaining > 0) {
                size_t f = e->fade_in_remaining < seg ? e->fade_in_remaining : seg;
                uint32_t total = e->fade_in_total ? e->fade_in_total : CM_UNDERRUN_FADE_IN;
                uint32_t done = total - e->fade_in_remaining;
                for (size_t k = 0; k < f; k++) {
                    float g = (float)(done + (uint32_t)k + 1u) / (float)total;
                    e->render_mono[k] *= g;
                }
                e->fade_in_remaining -= (uint32_t)f;
            }
        }

        /* duplicate mono to all channels (interleaved) */
        if (channels == 1) {
            memcpy(out + out_index, e->render_mono, seg * sizeof(float));
        } else {
            float *dst = out + out_index * (size_t)channels;
            for (size_t i = 0; i < seg; i++) {
                float v = e->render_mono[i];
                for (int32_t c = 0; c < channels; c++) dst[i * (size_t)channels + (size_t)c] = v;
            }
        }
        out_index += seg;
    }

    /* Occupancy measurement and drift control (proportional, closed-loop time constant ~2 s).
     * Positive ppm = speed the output up (consume input faster), which lowers occupancy.
     * occupancy_too_high -> ppm > 0.  ppm = (occ - target) * 1e6 / (T * 48000), clamped to
     * ±1500 ppm (±2.6 cents, inaudible in speech).
     * The occupancy saws by up to one 480-frame block because the capture side delivers whole
     * blocks in bursts; a 1 s smoothing filter keeps that saw out of the pitch correction. */
    if (!e->in_underrun) {
        double occ = (double)cm_ring_available_read(e->ring) +
                     (double)cm_resampler_fifo_available(e->rs_out) + 0.5 * (double)frames * step;
        double alpha = (double)frames / (double)CM_INTERNAL_RATE;
        if (alpha > 0.5) alpha = 0.5;
        e->occ_smooth += (occ - e->occ_smooth) * alpha;
        double err = e->occ_smooth - (double)target;
        double ppm = e->drift_enabled ? err * 1e6 / (2.0 * (double)CM_INTERNAL_RATE) : 0.0;
        ppm = cm_clampd(ppm, -1500.0, 1500.0);
        e->drift_ppm = ppm;
        cm_resampler_set_drift_ppm(e->rs_out, ppm);
        while (occ < 0.0) occ = 0.0;
        atomic_store_explicit(&e->m_ring_fill, (uint32_t)(occ > 65535.0 ? 65535.0 : occ), memory_order_relaxed);
    } else {
        atomic_store_explicit(&e->m_ring_fill, cm_ring_available_read(e->ring), memory_order_relaxed);
    }
    atomic_store_explicit(&e->m_drift_ppm_x10, (int32_t)lrint(e->drift_ppm * 10.0), memory_order_relaxed);
    return audio_frames;
}

/* =========================================================================
 * Capture lifecycle signals
 * ========================================================================= */
void cm_engine_capture_started(cm_engine *engine) {
    if (!engine) return;
    cm_engine *e = engine;
    /* Only called while the capture unit is stopped (before AudioOutputUnitStart).
     * Resets the capture-side DSP, then opens a new generation so the render thread
     * resets its consumer state on its next callback. */
    cm_resampler_reset(e->rs_in);
    e->stage_count = 0;
    e->hpf_hz = -1.0f;
    cm_biquad_reset(&e->hpf);
    cm_gate_reset(&e->gate, 1.0f);
    cm_transient_reset(&e->trans, CM_INTERNAL_RATE, 1u);
    cm_leveler_reset(&e->lev);
    memset(e->dry_line, 0, sizeof(float) * CM_RNNOISE_DELAY_SAMPLES);
    e->dry_pos = 0;
    e->prob_raw = 0.0f;
    e->prob_s = 0.0f;
    e->mute_gain = 1.0f;
    e->lev_prev_gain_db = 0.0f;
    e->wet_mix_active = 0.0f;
    uint32_t g = atomic_load_explicit(&e->capture_generation, memory_order_relaxed);
    atomic_store_explicit(&e->capture_generation, g + 1u, memory_order_release);
    atomic_store_explicit(&e->capture_running, 1u, memory_order_release);
}

void cm_engine_capture_stopped(cm_engine *engine) {
    if (!engine) return;
    atomic_store_explicit(&engine->capture_running, 0u, memory_order_release);
}

/* =========================================================================
 * Diagnostics
 * ========================================================================= */
void cm_engine_get_metrics(cm_engine *e, cm_metrics *m) {
    if (!e || !m) return;
    memset(m, 0, sizeof(*m));
    m->input_rms_db = (double)cm_load_db(&e->m_in_rms_db);
    m->output_rms_db = (double)cm_load_db(&e->m_out_rms_db);
    m->input_peak_db = (double)cm_load_db(&e->m_in_peak_db);
    m->output_peak_db = (double)cm_load_db(&e->m_out_peak_db);
    m->speech_probability = (double)cm_load_q15(&e->m_prob_q15);
    m->gate_gain_db = (double)cm_load_db(&e->m_gate_db);
    m->transient_gain_db = (double)cm_load_db(&e->m_trans_db);
    m->leveler_gain_db = (double)cm_load_db(&e->m_lev_db);
    m->wet_mix = (double)cm_load_q15(&e->m_wet_q15);
    m->gate_open = atomic_load_explicit(&e->m_gate_open, memory_order_relaxed);
    m->muted = atomic_load_explicit(&e->m_muted, memory_order_relaxed);
    m->bypass = atomic_load_explicit(&e->m_bypass, memory_order_relaxed);
    m->capture_running = atomic_load_explicit(&e->capture_running, memory_order_acquire) ? 1 : 0;
    m->frames_processed = atomic_load_explicit(&e->m_frames, memory_order_relaxed);
    m->underrun_events = atomic_load_explicit(&e->m_underrun_events, memory_order_relaxed);
    m->underrun_frames = atomic_load_explicit(&e->m_underrun_frames, memory_order_relaxed);
    m->overrun_events = atomic_load_explicit(&e->m_overrun_events, memory_order_relaxed);
    m->overrun_frames = atomic_load_explicit(&e->m_overrun_frames, memory_order_relaxed);
    m->dropped_output_frames = atomic_load_explicit(&e->m_dropped, memory_order_relaxed);
    m->nonfinite_samples = atomic_load_explicit(&e->m_nonfinite, memory_order_relaxed);
    m->clipped_samples = atomic_load_explicit(&e->m_clipped, memory_order_relaxed);
    m->low_power_skips = atomic_load_explicit(&e->m_skips, memory_order_relaxed);
    m->transient_triggers = atomic_load_explicit(&e->m_trans_triggers, memory_order_relaxed);
    m->ring_fill_frames = atomic_load_explicit(&e->m_ring_fill, memory_order_acquire);
    m->ring_target_frames = e->ring_target;
    m->ring_fill_ms = (double)m->ring_fill_frames / ((double)CM_INTERNAL_RATE / 1000.0);
    m->drift_ppm = (double)atomic_load_explicit(&e->m_drift_ppm_x10, memory_order_relaxed) / 10.0;
    m->capture_rate = e->capture_rate;
    m->output_rate = e->output_rate;
    m->process_time_avg_us = (double)atomic_load_explicit(&e->m_proc_avg_us_x100, memory_order_relaxed) / 100.0;
    m->process_time_max_us = (double)atomic_load_explicit(&e->m_proc_max_us_x100, memory_order_relaxed) / 100.0;
    m->last_input_block_frames = atomic_load_explicit(&e->m_last_capture_block, memory_order_relaxed);
    m->last_render_block_frames = atomic_load_explicit(&e->m_last_render_block, memory_order_relaxed);
    m->lock_free_atomics = (e->lock_free_ok == 1);
}

size_t cm_engine_copy_scope_input(cm_engine *e, float *out, size_t max_frames) {
    if (!e || !out || max_frames == 0) return 0;
    uint32_t w = atomic_load_explicit(&e->scope_write, memory_order_acquire);
    uint32_t avail = w < CM_SCOPE_CAPACITY ? w : (uint32_t)CM_SCOPE_CAPACITY;
    size_t n = max_frames < (size_t)avail ? max_frames : (size_t)avail;
    uint32_t start = w - (uint32_t)n;
    for (size_t i = 0; i < n; i++) out[i] = e->scope_in[(start + (uint32_t)i) & CM_SCOPE_MASK];
    return n;
}

size_t cm_engine_copy_scope_output(cm_engine *e, float *out, size_t max_frames) {
    if (!e || !out || max_frames == 0) return 0;
    uint32_t w = atomic_load_explicit(&e->scope_write, memory_order_acquire);
    uint32_t avail = w < CM_SCOPE_CAPACITY ? w : (uint32_t)CM_SCOPE_CAPACITY;
    size_t n = max_frames < (size_t)avail ? max_frames : (size_t)avail;
    uint32_t start = w - (uint32_t)n;
    for (size_t i = 0; i < n; i++) out[i] = e->scope_out[(start + (uint32_t)i) & CM_SCOPE_MASK];
    return n;
}

/* =========================================================================
 * A/B test recording (in-memory only)
 * ========================================================================= */
void cm_engine_recording_start(cm_engine *e) {
    if (!e) return;
    atomic_store_explicit(&e->rec_frames, 0, memory_order_release);
    atomic_store_explicit(&e->rec_active, 1, memory_order_release);
}

void cm_engine_recording_stop(cm_engine *e) {
    if (!e) return;
    atomic_store_explicit(&e->rec_active, 0, memory_order_release);
}

void cm_engine_recording_clear(cm_engine *e) {
    if (!e) return;
    atomic_store_explicit(&e->rec_active, 0, memory_order_release);
    atomic_store_explicit(&e->rec_frames, 0, memory_order_release);
}

uint32_t cm_engine_recording_frames(const cm_engine *e) {
    if (!e) return 0;
    return atomic_load_explicit(&e->rec_frames, memory_order_acquire);
}

uint32_t cm_engine_recording_capacity(void) { return CM_RECORD_MAX_FRAMES; }

uint32_t cm_engine_recording_copy(cm_engine *e, float *original, float *processed, uint32_t max_frames) {
    if (!e) return 0;
    uint32_t n = atomic_load_explicit(&e->rec_frames, memory_order_acquire);
    if (n > max_frames) n = max_frames;
    if (n > CM_RECORD_MAX_FRAMES) n = CM_RECORD_MAX_FRAMES;
    if (original) memcpy(original, e->rec_orig, (size_t)n * sizeof(float));
    if (processed) memcpy(processed, e->rec_proc, (size_t)n * sizeof(float));
    return n;
}

/* =========================================================================
 * Offline helper
 * ========================================================================= */
cm_status cm_engine_process_offline(const float *input, size_t in_frames, double in_rate,
                                    const cm_config *config, float **out, size_t *out_frames) {
    if (!out || !out_frames) return CM_ERR_INVALID_ARGUMENT;
    *out = NULL;
    *out_frames = 0;
    if (!input && in_frames > 0) return CM_ERR_INVALID_ARGUMENT;
    cm_engine_init init;
    memset(&init, 0, sizeof(init));
    init.capture_rate = in_rate;
    init.output_rate = (double)CM_INTERNAL_RATE;
    init.config = config ? *config : cm_config_default();
    init.ring_target_frames = 0;

    cm_engine *e = NULL;
    cm_status st = cm_engine_create(&e, &init);
    if (st != CM_OK) return st;

    size_t cap = (size_t)((double)in_frames * ((double)CM_INTERNAL_RATE / in_rate)) + 4096;
    float *res = (float *)calloc(cap, sizeof(float));
    if (!res) {
        cm_engine_destroy(e);
        return CM_ERR_NO_MEMORY;
    }

    cm_engine_capture_started(e);
    /* Synchronise the consumer with the new capture generation (drains the empty ring). */
    {
        float probe[32];
        cm_engine_render(e, probe, 32, 1);
    }
    e->priming = 0;        /* no priming: offline renders exactly what was fed */
    e->drift_enabled = 0;  /* no drift control: there is only one clock offline */
    /* Feed the input, followed by 1024 zero frames so the staging buffer, pipeline and
     * ring are flushed, then report exactly the ideal output length. */
    static const float zeros[1024] = {0};
    const size_t total_fed = in_frames + 1024u;
    size_t fed = 0;
    size_t produced = 0;
    for (;;) {
        if (fed < total_fed) {
            size_t chunk = total_fed - fed;
            if (chunk > 1024) chunk = 1024;
            if (fed < in_frames) {
                size_t in_chunk = in_frames - fed;
                if (in_chunk > chunk) in_chunk = chunk;
                cm_engine_capture(e, input + fed, in_chunk, 1);
                if (in_chunk < chunk) cm_engine_capture(e, zeros, chunk - in_chunk, 1);
            } else {
                cm_engine_capture(e, zeros, chunk, 1);
            }
            fed += chunk;
        }
        int progressed = 0;
        while (produced < cap) {
            uint32_t avail = cm_ring_available_read(e->ring);
            if (avail < 96) break;
            size_t want = (size_t)avail - 48;
            if (want > (size_t)CM_RENDER_SEG - 64) want = (size_t)CM_RENDER_SEG - 64;
            if (produced + want > cap) want = cap - produced;
            size_t got = cm_engine_render(e, res + produced, want, 1);
            if (got == 0) break;
            produced += got;
            progressed = 1;
            if (got < want) break;
        }
        if (fed >= total_fed) {
            if (produced >= cap || cm_ring_available_read(e->ring) < 96 || !progressed) break;
        }
    }
    {
        size_t expected = (size_t)llround((double)in_frames * ((double)CM_INTERNAL_RATE / in_rate));
        if (produced > expected) produced = expected;
    }
    cm_engine_capture_stopped(e);
    cm_engine_destroy(e);

    *out = res;
    *out_frames = produced;
    return CM_OK;
}
