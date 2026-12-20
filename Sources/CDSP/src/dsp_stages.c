/* Time-domain DSP stages: biquads, adaptive speech gate, keyboard/transient
 * suppressor, voice leveler. All functions are real-time safe: no allocation,
 * no locks, no I/O, no logging. */
#include "cm_internal.h"

/* =========================================================================
 * Biquads (RBJ cookbook, bilinear transform, prewarped)
 * ========================================================================= */
static void cm_biquad_set_bypass(cm_biquad *bq) {
    bq->b0 = 1.0f;
    bq->b1 = 0.0f;
    bq->b2 = 0.0f;
    bq->a1 = 0.0f;
    bq->a2 = 0.0f;
    bq->bypass = 1;
    bq->z1 = 0.0f;
    bq->z2 = 0.0f;
}

void cm_biquad_reset(cm_biquad *bq) {
    bq->z1 = 0.0f;
    bq->z2 = 0.0f;
}

void cm_biquad_design(cm_biquad *bq, double fs, double fc, double q, int is_hp) {
    if (!(fc > 1.0 && fc < fs * 0.45) || !(q > 0.0)) {
        cm_biquad_set_bypass(bq);
        return;
    }
    double w0 = 2.0 * CM_PI * fc / fs;
    double cs = cos(w0);
    double sn = sin(w0);
    double alpha = sn / (2.0 * q);
    double a0 = 1.0 + alpha;
    double b0, b1, b2;
    if (is_hp) {
        b0 = (1.0 + cs) * 0.5;
        b1 = -(1.0 + cs);
        b2 = (1.0 + cs) * 0.5;
    } else {
        b0 = (1.0 - cs) * 0.5;
        b1 = 1.0 - cs;
        b2 = (1.0 - cs) * 0.5;
    }
    float z1 = bq->z1, z2 = bq->z2; /* preserve state across redesign */
    bq->b0 = (float)(b0 / a0);
    bq->b1 = (float)(b1 / a0);
    bq->b2 = (float)(b2 / a0);
    bq->a1 = (float)(-2.0 * cs / a0);
    bq->a2 = (float)((1.0 - alpha) / a0);
    bq->bypass = 0;
    bq->z1 = z1;
    bq->z2 = z2;
}

void cm_biquad_design_hpf(cm_biquad *bq, double fs, double fc, double q) {
    cm_biquad_design(bq, fs, fc, q, 1);
}
void cm_biquad_design_lpf(cm_biquad *bq, double fs, double fc, double q) {
    cm_biquad_design(bq, fs, fc, q, 0);
}

/* =========================================================================
 * Adaptive speech gate
 *
 *  - Driven by RNNoise's VAD probability (0..1), smoothed with a 25 ms one-pole.
 *  - Hysteresis: opens at open_threshold, closes below close_threshold.
 *  - Speech hold: after the probability falls below close_threshold the gate stays
 *    open for hold_ms before closing (prevents chopping between syllables).
 *  - Fast opening (attack_ms time constant, default 4 ms) and gradual closing
 *    (release_ms time constant, default 100 ms) so closed words are not chopped.
 *  - Starts OPEN at unity gain so the very first syllable is never attenuated.
 *  - The VAD probability describes frame k while RNNoise's output is frame k-1
 *    (20 ms later in stream time), so gate transitions lead the gated audio by one
 *    frame - word onsets are opened slightly early rather than late.
 * ========================================================================= */
void cm_gate_reset(cm_gate_state *s, float start_open) {
    memset(s, 0, sizeof(*s));
    s->gain = 1.0f;
    s->open = start_open > 0.5f ? 1 : 0;
    if (!s->open) s->gain = 0.0f;
    s->hold_left_ms = 0.0f;
}

float cm_gate_process(cm_gate_state *s, const cm_gate_params *p, float prob,
                      float *gate_curve, int n, double fs) {
    if (!isfinite(prob)) prob = 0.0f;
    prob = cm_clampf(prob, 0.0f, 1.0f);
    if (!(fs > 0.0) || n <= 0) return s->gain;

    float kp = (float)(1.0 - exp(-(double)n / (0.025 * fs)));
    s->prob_s += (prob - s->prob_s) * kp;
    if (!isfinite(s->prob_s)) s->prob_s = 0.0f;

    float open_thr = cm_clampf(p->open_threshold, 0.02f, 0.98f);
    float close_thr = cm_clampf(p->close_threshold, 0.01f, open_thr);
    float hold_total = cm_clampf(p->hold_ms, 0.0f, 2000.0f);
    float dt_ms = (float)((double)n * 1000.0 / fs);

    if (!s->open) {
        if (s->prob_s >= open_thr) {
            s->open = 1;
            s->hold_left_ms = hold_total;
        }
    } else {
        if (s->prob_s >= close_thr) {
            s->hold_left_ms = hold_total;
        } else {
            s->hold_left_ms -= dt_ms;
            if (s->hold_left_ms <= 0.0f) {
                s->open = 0;
                s->hold_left_ms = 0.0f;
            }
        }
    }

    float floor_lin = cm_db_to_lin(cm_clampf(p->floor_db, -60.0f, 0.0f));
    float target = s->open ? 1.0f : floor_lin;
    double tau_ms = s->open ? (double)cm_clampf(p->attack_ms, 0.25f, 500.0f)
                            : (double)cm_clampf(p->release_ms, 5.0f, 5000.0f);
    float k = (float)(1.0 - exp(-(double)dt_ms / tau_ms));
    float g0 = s->gain;
    float g1 = g0 + (target - g0) * k;
    if (g1 < floor_lin) g1 = floor_lin;
    if (g1 > 1.0f) g1 = 1.0f;
    if (!isfinite(g1)) g1 = floor_lin;

    if (gate_curve) {
        float inv_n = 1.0f / (float)n;
        for (int i = 0; i < n; i++) gate_curve[i] = g0 + (g1 - g0) * ((float)(i + 1) * inv_n);
    }
    s->gain = g1;
    s->gain_db_applied = (g1 >= 0.9995f) ? 0.0f : cm_lin_to_db(g1);
    return g1;
}

/* =========================================================================
 * Keyboard / transient suppressor
 *
 *  Keyboard clicks, mouse/trackpad clicks and desk taps are impulsive broadband
 *  transients: their high-band (above 2 kHz) energy rises 6-20 dB above its own
 *  recent average in under 1-2 ms and decays within a few milliseconds. Speech
 *  consonants (s, f, t, k) live in the same band but evolve over tens of
 *  milliseconds, so their fast/slow envelope ratio stays close to 1.
 *
 *  Detector: per sample, the frame is split into three phase-aligned bands by a
 *  complementary crossover (low = LP500(x), rest = x - low, mid = LP2000(rest),
 *  high = rest - mid; bands sum exactly to x). A fast envelope (instant attack,
 *  ~0.6 ms release) and a 40 ms slow envelope of the high band are tracked; every
 *  ~0.17 ms control block the ratio fast/slow gives the transient activity.
 *
 *  Action: gain targets for the high and mid bands come from the activity and the
 *  configured depth. The three bands are delayed by 24 samples (0.5 ms), so the
 *  detector sees a click before its leading edge reaches the output. Targets update
 *  every 8 samples and gains attack in 0.12 ms (release 20 ms), so the attenuation
 *  is essentially fully applied to the first millisecond of the click (where most
 *  of a click's energy is). Low band (< 500 Hz, voice fundamentals) is never
 *  touched. When RNNoise's speech probability is high the depth is scaled by
 *  (1 - 0.25 * p) to protect voiced speech; the mid band (0.5–2 kHz) gets 55 % of
 *  the high-band attenuation because click energy leaks down across the crossover.
 * ========================================================================= */

void cm_transient_reset(cm_transient_state *s, double fs, uint32_t seed) {
    (void)seed;
    memset(s, 0, sizeof(*s));
    cm_biquad_design_lpf(&s->lp_low, fs, 500.0, 0.7071);
    cm_biquad_design_lpf(&s->lp_rest, fs, 2000.0, 0.7071);
    s->g_hi = 1.0f;
    s->g_mid = 1.0f;
    s->t_hi = 1.0f;
    s->t_mid = 1.0f;
    s->env_fast = 0.0f;
    s->env_slow = 0.0f;
    s->ctl_count = 0;
    s->activity = 0.0f;
    s->hi_gain_db = 0.0f;
}

void cm_transient_process(cm_transient_state *s, float *frame, int n, double fs,
                          float depth_db, float speech_prob, int enabled) {
    if (!s || !frame || n <= 0 || !(fs > 0.0)) return;

    const float fast_rel = (float)exp(-1.0 / (0.0006 * fs));
    /* 40 ms slow reference: long enough that a ~10 ms click cannot lift it, short enough
     * that it tracks the speech high-band level between syllables. */
    const float slow_k = (float)(1.0 - exp(-1.0 / (0.040 * fs)));
    const float att_k = (float)(1.0 - exp(-1.0 / (0.00012 * fs)));
    const float rel_k = (float)(1.0 - exp(-1.0 / (0.020 * fs)));

    float depth = cm_clampf(depth_db, 0.0f, 30.0f);
    if (!isfinite(depth)) depth = 0.0f;
    float sp = cm_clampf(isfinite(speech_prob) ? speech_prob : 0.0f, 0.0f, 1.0f);
    float eff_depth = depth * (1.0f - 0.25f * sp);
    if (!enabled || depth < 0.05f) eff_depth = 0.0f;

    for (int i = 0; i < n; i++) {
        float x = frame[i];
        if (!isfinite(x)) x = 0.0f;
        float low = cm_biquad_tick(&s->lp_low, x);
        float rest = x - low;
        float mid = cm_biquad_tick(&s->lp_rest, rest);
        float high = rest - mid;

        /* envelopes of the undelayed high band */
        float a = fabsf(high);
        s->env_fast = a > s->env_fast ? a : s->env_fast * fast_rel;
        s->env_slow += (s->env_fast - s->env_slow) * slow_k;

        /* control block boundary: update gain targets from the fast/slow ratio */
        s->ctl_count++;
        if (s->ctl_count >= CM_TR_CTL_BLOCK) {
            s->ctl_count = 0;
            float ratio = s->env_fast / (s->env_slow + 1e-6f);
            float act = (ratio - 2.2f) / (4.2f - 2.2f);
            act = cm_clampf(act, 0.0f, 1.0f);
            float level_db = cm_lin_to_db(s->env_fast);
            if (level_db < -62.0f) act = 0.0f; /* digital silence: nothing to suppress */
            float d = act * eff_depth;
            s->t_hi = cm_db_to_lin(-d);
            s->t_mid = cm_db_to_lin(-0.55f * d);
            s->activity += (act - s->activity) * 0.25f;
            if (act > 0.5f) {
                s->triggers++;
                s->total_triggers++;
            }
        }

        /* per-sample smoothed gains */
        s->g_hi += (s->t_hi - s->g_hi) * (s->t_hi < s->g_hi ? att_k : rel_k);
        s->g_mid += (s->t_mid - s->g_mid) * (s->t_mid < s->g_mid ? att_k : rel_k);
        if (s->g_hi > 1.0f) s->g_hi = 1.0f;
        if (s->g_mid > 1.0f) s->g_mid = 1.0f;

        /* 0.5 ms look-ahead delay line for the three bands */
        float dlow = s->delay_low[s->delay_pos];
        float dmid = s->delay_mid[s->delay_pos];
        float dhigh = s->delay_high[s->delay_pos];
        s->delay_low[s->delay_pos] = low;
        s->delay_mid[s->delay_pos] = mid;
        s->delay_high[s->delay_pos] = high;
        s->delay_pos++;
        if (s->delay_pos >= CM_TR_LOOKAHEAD) s->delay_pos = 0;

        float y = dlow + dmid * s->g_mid + dhigh * s->g_hi;
        frame[i] = isfinite(y) ? y : 0.0f;
    }
    s->hi_gain_db = s->g_hi >= 0.9995f ? 0.0f : cm_lin_to_db(s->g_hi);
}

/* =========================================================================
 * Voice leveler (conservative automatic gain control)
 *
 *  Measures the frame RMS only while speech is active, keeps a slow envelope
 *  (~30 ms), and moves a gain toward target_db - envelope at ~200 ms. Boost is
 *  capped at max_boost_db and cut at max_cut_db. While no speech is active the
 *  gain is frozen (with a very slow relax toward 0 dB), so background noise is
 *  never pumped up during silence.
 * ========================================================================= */
void cm_leveler_reset(cm_leveler_state *s) {
    memset(s, 0, sizeof(*s));
}

float cm_leveler_update(cm_leveler_state *s, float frame_rms_db, int speech_active,
                        float target_db, float max_boost_db, float max_cut_db, int enabled,
                        float *prev_gain_db) {
    if (prev_gain_db) *prev_gain_db = s->gain_db;
    if (!isfinite(frame_rms_db)) frame_rms_db = -120.0f;
    if (!s->initialized) {
        s->initialized = 1;
        s->env_db = frame_rms_db;
        s->gain_db = 0.0f;
        if (prev_gain_db) *prev_gain_db = 0.0f;
    }
    if (!enabled) {
        s->gain_db += (0.0f - s->gain_db) * 0.08f;
        if (fabsf(s->gain_db) < 0.01f) s->gain_db = 0.0f;
        return s->gain_db;
    }
    if (speech_active) {
        s->env_db += (frame_rms_db - s->env_db) * 0.283f; /* tau 30 ms at 10 ms frames */
        float boost = cm_clampf(fabsf(max_boost_db), 0.0f, 24.0f);
        float cut = cm_clampf(fabsf(max_cut_db), 0.0f, 24.0f);
        float want = cm_clampf(target_db - s->env_db, -cut, boost);
        s->gain_db += (want - s->gain_db) * 0.0488f; /* tau 200 ms */
    } else {
        s->gain_db += (0.0f - s->gain_db) * 0.005f;
    }
    if (!isfinite(s->gain_db)) s->gain_db = 0.0f;
    return s->gain_db;
}
