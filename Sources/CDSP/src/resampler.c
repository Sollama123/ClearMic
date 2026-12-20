/* Band-limited sinc resampler for arbitrary rate conversion and clock-drift
 * compensation.
 *
 *  - 32-tap Kaiser-free Blackman-Harris windowed sinc, cutoff = 0.90 * min(1, out/in)
 *    of the input Nyquist frequency (anti-imaging on upsampling, anti-aliasing on
 *    downsampling).
 *  - 512-phase polyphase coefficient table; phases are linearly interpolated, which
 *    keeps the table at 64 KB per resampler and still gives > 90 dB interpolation
 *    accuracy for the fractional delay.
 *  - The input position is a double-precision accumulator; drift is applied by
 *    scaling the step (parts per million), which changes pitch only by that fraction
 *    (500 ppm = 0.86 cents, inaudible), and the drift controller moves it slowly
 *    (seconds), so there is no audible pitch modulation.
 *  - A small power-of-two FIFO (4096 samples) decouples push() and pull(). All
 *    storage is allocated in cm_resampler_create(); push()/pull() do not allocate.
 *  - Zero net delay: the first output sample is centred on input sample 0 (history
 *    before the stream start is treated as silence). The causal sinc therefore
 *    consumes 16 samples of look-ahead, which is why pull() can lag push() by 16.
 */
#include "cm_internal.h"

#define CM_RS_TAPS 32
#define CM_RS_HALF 16
#define CM_RS_PHASES 512
#define CM_RS_FIFO_CAP 4096u
#define CM_RS_FIFO_MASK (CM_RS_FIFO_CAP - 1u)
#define CM_RS_CUTOFF 0.90
#define CM_RS_MAX_PPM 20000.0

struct cm_resampler {
    float *coeffs; /* (CM_RS_PHASES + 1) * CM_RS_TAPS */
    float *fifo;
    double rate_in;
    double rate_out;
    double base_step;
    double step;
    double drift_ppm;
    double pos;      /* absolute input position of the next output sample */
    int64_t origin;  /* absolute index of the oldest sample still in the FIFO */
    int64_t pushed;  /* absolute count of samples pushed since reset */
    uint64_t produced;
};

static double cm_sinc(double x) {
    if (fabs(x) < 1e-12) return 1.0;
    double px = CM_PI * x;
    return sin(px) / px;
}

static double cm_bh_window(double u) {
    /* 4-term Blackman-Harris, u in [0, 1] */
    double a0 = 0.35875, a1 = 0.48829, a2 = 0.14128, a3 = 0.01168;
    double w = 2.0 * CM_PI * u;
    return a0 - a1 * cos(w) + a2 * cos(2.0 * w) - a3 * cos(3.0 * w);
}

static void cm_rs_build_table(cm_resampler *rs) {
    double cutoff = CM_RS_CUTOFF;
    if (rs->rate_out < rs->rate_in) cutoff = CM_RS_CUTOFF * (rs->rate_out / rs->rate_in);
    if (cutoff > 1.0) cutoff = 1.0;
    for (int p = 0; p <= CM_RS_PHASES; p++) {
        double frac = (double)p / (double)CM_RS_PHASES;
        float *row = rs->coeffs + (size_t)p * CM_RS_TAPS;
        double sum = 0.0;
        for (int k = 0; k < CM_RS_TAPS; k++) {
            double t = (double)k - (double)(CM_RS_HALF - 1) - frac;
            double u = (t + (double)CM_RS_HALF) / (double)CM_RS_TAPS;
            double h = cutoff * cm_sinc(cutoff * t) * cm_bh_window(u);
            row[k] = (float)h;
            sum += h;
        }
        if (fabs(sum) > 1e-9) {
            float inv = (float)(1.0 / sum);
            for (int k = 0; k < CM_RS_TAPS; k++) row[k] *= inv;
        }
    }
}

cm_status cm_resampler_create(cm_resampler **out, double rate_in, double rate_out) {
    if (!out) return CM_ERR_INVALID_ARGUMENT;
    *out = NULL;
    if (!(rate_in >= 4000.0 && rate_in <= 384000.0) || !(rate_out >= 4000.0 && rate_out <= 384000.0))
        return CM_ERR_INVALID_ARGUMENT;
    cm_resampler *rs = (cm_resampler *)calloc(1, sizeof(cm_resampler));
    if (!rs) return CM_ERR_NO_MEMORY;
    rs->coeffs = (float *)calloc((size_t)(CM_RS_PHASES + 1) * CM_RS_TAPS, sizeof(float));
    rs->fifo = (float *)calloc(CM_RS_FIFO_CAP, sizeof(float));
    if (!rs->coeffs || !rs->fifo) {
        free(rs->coeffs);
        free(rs->fifo);
        free(rs);
        return CM_ERR_NO_MEMORY;
    }
    rs->rate_in = rate_in;
    rs->rate_out = rate_out;
    rs->base_step = rate_in / rate_out;
    rs->step = rs->base_step;
    rs->drift_ppm = 0.0;
    rs->pos = 0.0; /* first output sample is centred on input sample 0 (zero net delay) */
    rs->origin = 0;
    rs->pushed = 0;
    rs->produced = 0;
    cm_rs_build_table(rs);
    *out = rs;
    return CM_OK;
}

void cm_resampler_destroy(cm_resampler *rs) {
    if (!rs) return;
    free(rs->coeffs);
    free(rs->fifo);
    free(rs);
}

void cm_resampler_reset(cm_resampler *rs) {
    if (!rs) return;
    rs->step = rs->base_step;
    rs->drift_ppm = 0.0;
    rs->pos = 0.0;
    rs->origin = 0;
    rs->pushed = 0;
    rs->produced = 0;
    memset(rs->fifo, 0, CM_RS_FIFO_CAP * sizeof(float));
}

void cm_resampler_set_drift_ppm(cm_resampler *rs, double ppm) {
    if (!rs) return;
    if (!isfinite(ppm)) ppm = 0.0;
    ppm = cm_clampd(ppm, -CM_RS_MAX_PPM, CM_RS_MAX_PPM);
    rs->drift_ppm = ppm;
    rs->step = rs->base_step * (1.0 + ppm * 1e-6);
}

double cm_resampler_drift_ppm(const cm_resampler *rs) { return rs ? rs->drift_ppm : 0.0; }
double cm_resampler_step(const cm_resampler *rs) { return rs ? rs->step : 1.0; }
int cm_resampler_taps(void) { return CM_RS_TAPS; }
uint64_t cm_resampler_output_count(const cm_resampler *rs) { return rs ? rs->produced : 0; }

size_t cm_resampler_fifo_space(const cm_resampler *rs) {
    if (!rs) return 0;
    int64_t used = rs->pushed - rs->origin;
    if (used < 0) used = 0;
    if (used >= (int64_t)CM_RS_FIFO_CAP) return 0;
    return (size_t)((int64_t)CM_RS_FIFO_CAP - used);
}

size_t cm_resampler_fifo_available(const cm_resampler *rs) {
    if (!rs) return 0;
    int64_t used = rs->pushed - rs->origin;
    return used > 0 ? (size_t)used : 0;
}

size_t cm_resampler_push(cm_resampler *rs, const float *in, size_t frames) {
    if (!rs || !in || frames == 0) return 0;
    size_t space = cm_resampler_fifo_space(rs);
    size_t n = frames < space ? frames : space;
    for (size_t i = 0; i < n; i++) {
        rs->fifo[(uint64_t)(rs->pushed + (int64_t)i) & CM_RS_FIFO_MASK] = in[i];
    }
    rs->pushed += (int64_t)n;
    return n;
}

size_t cm_resampler_pull(cm_resampler *rs, float *out, size_t max_frames) {
    if (!rs || !out || max_frames == 0) return 0;
    size_t produced_now = 0;
    while (produced_now < max_frames) {
        int64_t n = (int64_t)floor(rs->pos);
        int64_t base = n - (CM_RS_HALF - 1);
        if (n + CM_RS_HALF >= rs->pushed) break; /* look-ahead sample not yet available */
        double frac = rs->pos - (double)n;
        if (!(frac >= 0.0 && frac < 1.0)) frac = 0.0;
        double pf = frac * (double)CM_RS_PHASES;
        int p0 = (int)pf;
        if (p0 < 0) p0 = 0;
        if (p0 >= CM_RS_PHASES) p0 = CM_RS_PHASES - 1;
        float w = (float)(pf - (double)p0);
        const float *c0 = rs->coeffs + (size_t)p0 * CM_RS_TAPS;
        const float *c1 = c0 + CM_RS_TAPS;
        float acc = 0.0f;
        /* two accumulators to give the compiler independent chains */
        float acc0 = 0.0f, acc1 = 0.0f;
        for (int k = 0; k < CM_RS_TAPS; k += 2) {
            int64_t idx0 = base + k;
            int64_t idx1 = idx0 + 1;
            float x0 = idx0 < 0 ? 0.0f : rs->fifo[(uint64_t)idx0 & CM_RS_FIFO_MASK];
            float x1 = idx1 < 0 ? 0.0f : rs->fifo[(uint64_t)idx1 & CM_RS_FIFO_MASK];
            float g0 = c0[k] + w * (c1[k] - c0[k]);
            float g1 = c0[k + 1] + w * (c1[k + 1] - c0[k + 1]);
            acc0 += x0 * g0;
            acc1 += x1 * g1;
        }
        acc = acc0 + acc1;
        if (!isfinite(acc)) acc = 0.0f;
        out[produced_now++] = acc;
        rs->pos += rs->step;
    }
    /* Discard input samples that can no longer be reached by a tap. */
    int64_t keep_from = (int64_t)floor(rs->pos) - (CM_RS_HALF - 1);
    if (keep_from > rs->origin) rs->origin = keep_from;
    rs->produced += (uint64_t)produced_now;
    return produced_now;
}
