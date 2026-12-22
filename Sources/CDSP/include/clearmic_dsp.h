/*
 * ClearMic real-time audio DSP engine — public C API.
 * MIT License (ClearMic), BSD-3-Clause (vendored RNNoise v0.2). See docs/THIRD_PARTY_NOTICES.md.
 *
 * Threading model
 * ---------------
 *  - cm_engine_capture()  : called from the capture (Core Audio input) callback. Real-time.
 *  - cm_engine_render()   : called from the playback (Core Audio output) callback. Real-time.
 *  - everything else      : control thread (never from a real-time callback), unless stated.
 *
 *  The capture and render callbacks may run concurrently on independent clocks.
 *  Parameter changes are sent from the control thread through a lock-free SPSC command
 *  queue and are applied by the capture callback at the next frame boundary.
 *  No allocation, locking, I/O or logging happens in cm_engine_capture()/cm_engine_render().
 */
#ifndef CLEARMIC_DSP_H
#define CLEARMIC_DSP_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define CM_VERSION_STRING "0.4.0-beta.1"
#define CM_INTERNAL_RATE 48000
#define CM_FRAME_SIZE 480
/* RNNoise v0.2 (model 0b50c45) WOLA delay: output frame k is built from input frame k-2. */
#define CM_RNNOISE_DELAY_SAMPLES 960
#define CM_SCOPE_CAPACITY 4096
#define CM_RECORD_MAX_FRAMES (48000u * 20u)
#define CM_RING_DEFAULT_CAPACITY 16384u
#define CM_DEFAULT_RING_TARGET_FRAMES 1200u /* 25 ms at 48 kHz: output ring fill target (mean occupancy) */

typedef enum {
    CM_OK = 0,
    CM_ERR_INVALID_ARGUMENT = -1,
    CM_ERR_NO_MEMORY = -2,
    CM_ERR_MODEL_INIT = -3,
    CM_ERR_STATE = -4,
    CM_ERR_DEVICE = -5,
} cm_status;

const char *cm_status_description(cm_status status);
const char *cm_version_string(void);
/* Returns CM_RNNOISE_DELAY_SAMPLES (compile-time constant exported for verification). */
int cm_delay_compensation_samples(void);
void cm_free(void *ptr);

/* =========================================================================
 * Lock-free single-producer / single-consumer float ring buffer.
 * Indices are free-running uint32_t counters (wrap-safe: occupancy is always
 * computed as unsigned difference and capacity <= 2^31).
 * ========================================================================= */
typedef struct cm_ring cm_ring;

cm_status cm_ring_init(cm_ring **out, uint32_t capacity); /* rounded up to power of two, min 1024 */
void cm_ring_destroy(cm_ring *rb);
/* Only call when neither producer nor consumer is active. */
void cm_ring_reset(cm_ring *rb);
uint32_t cm_ring_capacity(const cm_ring *rb);
/* Producer. Returns number of samples written (may be < count when full). */
uint32_t cm_ring_write(cm_ring *rb, const float *src, uint32_t count);
/* Consumer. Returns number of samples read (may be < count when empty). */
uint32_t cm_ring_read(cm_ring *rb, float *dst, uint32_t count);
uint32_t cm_ring_available_read(const cm_ring *rb);
uint32_t cm_ring_available_write(const cm_ring *rb);
/* Cumulative counters since init/reset. */
uint32_t cm_ring_dropped_samples(const cm_ring *rb); /* samples the producer could not write */
uint32_t cm_ring_empty_samples(const cm_ring *rb);   /* samples the consumer requested but were missing */
/* Test-only: move both counters (e.g. to 0xFFFFFF00) to exercise the 2^32 rollover. */
void cm_ring_force_positions_for_test(cm_ring *rb, uint32_t write_pos, uint32_t read_pos);
uint64_t cm_ring_total_written(const cm_ring *rb);
uint64_t cm_ring_total_read(const cm_ring *rb);

/* =========================================================================
 * High-quality band-limited resampler (32-tap Blackman-Harris windowed sinc,
 * 512-phase polyphase table, linear interpolation between phases, double
 * precision position accumulator). Arbitrary rational ratios, fractional
 * drift via cm_resampler_set_drift_ppm().
 * ========================================================================= */
typedef struct cm_resampler cm_resampler;

cm_status cm_resampler_create(cm_resampler **out, double rate_in, double rate_out);
void cm_resampler_destroy(cm_resampler *rs);
void cm_resampler_reset(cm_resampler *rs);
/* Adjust the resampling ratio by ppm (parts per million). Used for clock-drift compensation. */
void cm_resampler_set_drift_ppm(cm_resampler *rs, double ppm);
double cm_resampler_drift_ppm(const cm_resampler *rs);
double cm_resampler_step(const cm_resampler *rs);
int cm_resampler_taps(void);
/* Push input samples. Returns number consumed (less than `frames` if the FIFO is full). */
size_t cm_resampler_push(cm_resampler *rs, const float *in, size_t frames);
/* Produce output samples. Returns number written (<= max_frames). */
size_t cm_resampler_pull(cm_resampler *rs, float *out, size_t max_frames);
size_t cm_resampler_fifo_space(const cm_resampler *rs);
size_t cm_resampler_fifo_available(const cm_resampler *rs);
/* Total samples produced since reset (for tests). */
uint64_t cm_resampler_output_count(const cm_resampler *rs);

/* =========================================================================
 * Configuration
 * ========================================================================= */
typedef enum {
    CM_PROFILE_NATURAL = 0,
    CM_PROFILE_BALANCED = 1,
    CM_PROFILE_MAXIMUM = 2,
    CM_PROFILE_TEACHING = 3,
    CM_PROFILE_LOW_POWER = 4,
    CM_PROFILE_COUNT = 5,
} cm_profile;

const char *cm_profile_name(cm_profile profile);
const char *cm_profile_identifier(cm_profile profile);

typedef enum {
    CM_PARAM_ISOLATION_STRENGTH = 1,  /* 0..1   dry/wet of RNNoise (delay-aligned) */
    CM_PARAM_TRANSIENT_DEPTH_DB = 2,  /* 0..24  max HF attenuation for keyboard transients */
    CM_PARAM_TRANSIENT_ENABLED = 3,   /* 0/1 */
    CM_PARAM_GATE_FLOOR_DB = 4,       /* -60..0 attenuation applied when the gate is closed */
    CM_PARAM_GATE_THRESHOLD = 5,      /* 0.05..0.95 VAD probability that opens the gate */
    CM_PARAM_GATE_HOLD_MS = 6,        /* 0..1000 */
    CM_PARAM_HPF_HZ = 7,              /* 0 (off) or 20..300 */
    CM_PARAM_LEVELER_ENABLED = 8,     /* 0/1 */
    CM_PARAM_LEVELER_TARGET_DB = 9,   /* -36..-8 RMS dBFS */
    CM_PARAM_LEVELER_MAX_BOOST_DB = 10, /* 0..24 */
    CM_PARAM_LIMITER_ENABLED = 11,    /* 0/1 */
    CM_PARAM_LOW_POWER = 12,          /* 0/1 */
    CM_PARAM_OUTPUT_GAIN_DB = 13,     /* -24..+24 */
    CM_PARAM_BYPASS = 14,             /* 0/1  Voice Isolation off: raw sanitized input */
    CM_PARAM_MUTED = 15,              /* 0/1 */
} cm_param;

/* Effective processing configuration. All fields are plain scalars. */
typedef struct {
    float isolation_strength;   /* 0..1 dry/wet of RNNoise. 1 = fully denoised, 0 = original (HPF only). */
    float transient_depth_db;   /* 0..24 dB max attenuation of the high band during a detected transient */
    int32_t transient_enabled;
    float gate_floor_db;        /* -60..0 dB */
    float gate_threshold;       /* VAD probability that opens the gate */
    float gate_hold_ms;
    float hpf_hz;               /* 0 disables the high-pass filter */
    int32_t leveler_enabled;
    float leveler_target_db;
    float leveler_max_boost_db;
    int32_t limiter_enabled;
    int32_t low_power;
    float output_gain_db;       /* -24..+24 */
    int32_t bypass;
    int32_t muted;
} cm_config;

/* Defaults + the five built-in profiles. `isolation_strength_override` < 0 keeps the
 * profile default, otherwise the slider value is stored in cm_config.isolation_strength. */
cm_config cm_config_default(void);
cm_config cm_config_preset(cm_profile profile, float isolation_strength_override);

/* Clamp a config into the valid ranges. Returns CM_OK or CM_ERR_INVALID_ARGUMENT (out == NULL). */
cm_status cm_config_clamp(cm_config *config);

/* =========================================================================
 * Engine
 * ========================================================================= */
typedef struct cm_engine cm_engine;

typedef struct {
    double capture_rate;    /* nominal rate of the capture device (8000..192000) */
    double output_rate;     /* nominal rate of the output device (8000..192000) */
    cm_config config;
    uint32_t ring_target_frames;  /* 0 = CM_DEFAULT_RING_TARGET_FRAMES */
} cm_engine_init;

/* Allocates everything up front: RNNoise state, resamplers, ring buffer, staging buffers.
 * RTMP: the engine must outlive every callback. See cm_engine_destroy(). */
cm_status cm_engine_create(cm_engine **out, const cm_engine_init *init);
/* Only call when capture and render callbacks are guaranteed to be stopped. */
void cm_engine_destroy(cm_engine *engine);

/* Control thread: post configuration changes (lock-free SPSC queue; applied at the next
 * frame boundary). Returns CM_ERR_STATE if the command queue is full. */
cm_status cm_engine_set_config(cm_engine *engine, const cm_config *config);
cm_status cm_engine_set_param(cm_engine *engine, cm_param param, float value);
/* Returns the most recently requested config (control-thread view). */
void cm_engine_get_requested_config(const cm_engine *engine, cm_config *out);
/* Returns the config currently in effect in the audio thread (read via atomics snapshot). */
void cm_engine_get_active_config(const cm_engine *engine, cm_config *out);

/* Full reset of all DSP state (filters, delay lines, resamplers, ring, RNNoise state,
 * counters). Must not be called while callbacks are running. */
void cm_engine_reset(cm_engine *engine);

/* RT capture thread. `in` is interleaved float at the configured capture_rate; channels>1
 * are averaged to mono. Non-finite samples are replaced by 0 and counted. Returns frames consumed. */
size_t cm_engine_capture(cm_engine *engine, const float *in, size_t frames, int32_t channels);
/* RT playback thread. Always writes `frames` interleaved mono-duplicated frames at
 * output_rate (silence with short fades when no processed audio is available). Returns
 * the number of frames that carried processed pipeline audio (== frames in normal
 * operation; 0 while priming right after a start, less on underrun). */
size_t cm_engine_render(cm_engine *engine, float *out, size_t frames, int32_t channels);

/* Capture lifecycle signals. The capture IO layer calls these around AudioOutputUnitStart/Stop.
 * cm_engine_capture_started(): resets input staging + producer side and opens a new generation.
 * cm_engine_capture_stopped(): render outputs silence from the next callback onwards. */
void cm_engine_capture_started(cm_engine *engine);
void cm_engine_capture_stopped(cm_engine *engine);

/* True between capture_started() and capture_stopped(). */
bool cm_engine_capture_is_running(const cm_engine *engine);

/* Diagnostics snapshot. Safe to call from any thread at any time. */
typedef struct {
    double input_rms_db;          /* last processed frame, pre-DSP (dBFS) */
    double output_rms_db;         /* last processed frame, post-everything (dBFS) */
    double input_peak_db;
    double output_peak_db;
    double speech_probability;    /* smoothed RNNoise VAD probability 0..1 */
    double gate_gain_db;          /* current gate attenuation (<= 0) */
    double transient_gain_db;     /* current high-band transient attenuation (<= 0) */
    double leveler_gain_db;
    double wet_mix;               /* active RNNoise dry/wet factor */
    int32_t gate_open;
    int32_t muted;
    int32_t bypass;
    int32_t capture_running;
    uint64_t frames_processed;
    uint64_t underrun_events;     /* render found no audio while capture was running */
    uint64_t underrun_frames;
    uint64_t overrun_events;      /* ring was full when the capture thread wrote */
    uint64_t overrun_frames;
    uint64_t dropped_output_frames; /* frames discarded to recover from an overrun */
    uint64_t nonfinite_samples;
    uint64_t clipped_samples;     /* samples exceeding full scale before limiting */
    uint64_t low_power_skips;     /* frames where neural inference was skipped */
    uint64_t transient_triggers;
    uint32_t ring_fill_frames;    /* 48 kHz frames currently buffered (ring) */
    uint32_t ring_target_frames;
    double ring_fill_ms;
    double drift_ppm;             /* current output resampling correction */
    double capture_rate;
    double output_rate;
    double process_time_avg_us;   /* average time spent per 480-sample frame */
    double process_time_max_us;
    uint32_t last_input_block_frames;  /* last capture callback size (frames, device rate) */
    uint32_t last_render_block_frames; /* last render callback size */
    bool lock_free_atomics;       /* false if any required atomic op was not lock-free */
} cm_metrics;

void cm_engine_get_metrics(cm_engine *engine, cm_metrics *out);

/* Visualization taps: copy the most recent 48 kHz pre-DSP (capture side) or post-DSP
 * (processed side) samples, oldest first. Returns number of samples copied (<= max). */
size_t cm_engine_copy_scope_input(cm_engine *engine, float *out, size_t max_frames);
size_t cm_engine_copy_scope_output(cm_engine *engine, float *out, size_t max_frames);

/* In-memory A/B test recording (no disk I/O). Buffers are preallocated at cm_engine_create.
 * Recording captures 48 kHz "original" (pre-DSP input, after sample-rate conversion) and
 * 48 kHz "processed" (the enhanced output after gain and limiter, before the mute ramp, so
 * muting ClearMic while a test is recorded does not turn the enhanced take into silence). */
void cm_engine_recording_start(cm_engine *engine);
void cm_engine_recording_stop(cm_engine *engine);
void cm_engine_recording_clear(cm_engine *engine);
uint32_t cm_engine_recording_frames(const cm_engine *engine);
uint32_t cm_engine_recording_capacity(void);
/* Copy up to max_frames from the recording (starting at frame 0). Each destination may be NULL.
 * Returns frames copied. */
uint32_t cm_engine_recording_copy(cm_engine *engine, float *original, float *processed, uint32_t max_frames);

/* Offline helper (tests, CLI, calibration): process a mono buffer at in_rate end-to-end and
 * return a malloc'ed mono 48 kHz result. Output is delayed by the engine's processing
 * latency (see cm_delay_compensation_samples()); callers comparing with the input must
 * account for it. Free *out with cm_free(). */
cm_status cm_engine_process_offline(const float *input, size_t in_frames, double in_rate,
                                    const cm_config *config, float **out, size_t *out_frames);

/* =========================================================================
 * Core Audio HAL IO (AUHAL capture + playback). macOS only.
 * ========================================================================= */
typedef struct cm_capture_io cm_capture_io;
typedef struct cm_playback_io cm_playback_io;

/* Engine may be NULL at create time and attached later (before start). */
cm_status cm_capture_create(cm_capture_io **out, uint32_t device_id);
void cm_capture_attach_engine(cm_capture_io *io, cm_engine *engine);
/* Stops (if running) and destroys the audio unit. Does NOT destroy the engine. */
void cm_capture_destroy(cm_capture_io *io);
/* cm_capture_start: engine must be attached and reset. Calls cm_engine_capture_started(). */
cm_status cm_capture_start(cm_capture_io *io);
cm_status cm_capture_stop(cm_capture_io *io);
double cm_capture_sample_rate(const cm_capture_io *io);
uint32_t cm_capture_channels(const cm_capture_io *io);
uint64_t cm_capture_callbacks(const cm_capture_io *io);
uint64_t cm_capture_render_errors(const cm_capture_io *io);
uint32_t cm_capture_last_frames(const cm_capture_io *io);

cm_status cm_playback_create(cm_playback_io **out, uint32_t device_id);
void cm_playback_attach_engine(cm_playback_io *io, cm_engine *engine);
void cm_playback_destroy(cm_playback_io *io);
cm_status cm_playback_start(cm_playback_io *io);
cm_status cm_playback_stop(cm_playback_io *io);
double cm_playback_sample_rate(const cm_playback_io *io);
uint32_t cm_playback_channels(const cm_playback_io *io);
uint64_t cm_playback_callbacks(const cm_playback_io *io);
uint32_t cm_playback_last_frames(const cm_playback_io *io);

#ifdef __cplusplus
}
#endif

#endif /* CLEARMIC_DSP_H */
