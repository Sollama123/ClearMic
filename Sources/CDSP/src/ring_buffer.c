/* Lock-free single-producer / single-consumer float ring buffer.
 *
 * Design notes
 *  - Two free-running uint32 counters (write_pos, read_pos) never wrap modulo the
 *    capacity; the storage index is `counter & mask`. Occupancy is always the unsigned
 *    difference (write - read), which stays correct across the 2^32 counter rollover
 *    (one rollover = 2^32 samples = 24.8 hours at 48 kHz). Verified by tests that
 *    start the counters at 0xFFFFFF00 and cross the rollover.
 *  - Producer only stores write_pos with release ordering after writing samples;
 *    consumer loads write_pos with acquire before reading. Symmetric for read_pos.
 *  - Cost per callback: 2 atomic loads + 1 atomic store per side (not per sample).
 */
#include "cm_internal.h"

struct cm_ring {
    float *buf;
    uint32_t capacity;
    uint32_t mask;
    _Atomic uint32_t write_pos;
    _Atomic uint32_t read_pos;
    _Atomic uint32_t dropped; /* producer could not write (cumulative, wraps) */
    _Atomic uint32_t empty;   /* consumer requested missing samples (cumulative, wraps) */
    _Atomic uint64_t total_written;
    _Atomic uint64_t total_read;
};

static uint32_t cm_round_up_pow2(uint32_t v) {
    if (v < 1024u) v = 1024u;
    v--;
    v |= v >> 1;
    v |= v >> 2;
    v |= v >> 4;
    v |= v >> 8;
    v |= v >> 16;
    return v + 1u;
}

/* Test-only: place both counters near the 2^32 rollover to exercise wraparound without
 * pushing 4 billion samples. Clears the buffer contents but not the cumulative totals. */
void cm_ring_force_positions_for_test(cm_ring *rb, uint32_t write_pos, uint32_t read_pos) {
    if (!rb) return;
    atomic_store_explicit(&rb->write_pos, write_pos, memory_order_relaxed);
    atomic_store_explicit(&rb->read_pos, read_pos, memory_order_relaxed);
    atomic_store_explicit(&rb->dropped, 0, memory_order_relaxed);
    atomic_store_explicit(&rb->empty, 0, memory_order_relaxed);
}

cm_status cm_ring_init(cm_ring **out, uint32_t capacity) {
    if (!out) return CM_ERR_INVALID_ARGUMENT;
    *out = NULL;
    if (capacity > (1u << 30)) return CM_ERR_INVALID_ARGUMENT;
    cm_ring *rb = (cm_ring *)calloc(1, sizeof(cm_ring));
    if (!rb) return CM_ERR_NO_MEMORY;
    rb->capacity = cm_round_up_pow2(capacity);
    rb->mask = rb->capacity - 1u;
    rb->buf = (float *)calloc(rb->capacity, sizeof(float));
    if (!rb->buf) {
        free(rb);
        return CM_ERR_NO_MEMORY;
    }
    atomic_store_explicit(&rb->write_pos, 0, memory_order_relaxed);
    atomic_store_explicit(&rb->read_pos, 0, memory_order_relaxed);
    atomic_store_explicit(&rb->dropped, 0, memory_order_relaxed);
    atomic_store_explicit(&rb->empty, 0, memory_order_relaxed);
    atomic_store_explicit(&rb->total_written, 0, memory_order_relaxed);
    atomic_store_explicit(&rb->total_read, 0, memory_order_relaxed);
    *out = rb;
    return CM_OK;
}

void cm_ring_destroy(cm_ring *rb) {
    if (!rb) return;
    free(rb->buf);
    free(rb);
}

void cm_ring_reset(cm_ring *rb) {
    if (!rb) return;
    atomic_store_explicit(&rb->write_pos, 0, memory_order_relaxed);
    atomic_store_explicit(&rb->read_pos, 0, memory_order_relaxed);
    atomic_store_explicit(&rb->dropped, 0, memory_order_relaxed);
    atomic_store_explicit(&rb->empty, 0, memory_order_relaxed);
    atomic_store_explicit(&rb->total_written, 0, memory_order_relaxed);
    atomic_store_explicit(&rb->total_read, 0, memory_order_relaxed);
}

uint32_t cm_ring_capacity(const cm_ring *rb) { return rb ? rb->capacity : 0; }

uint32_t cm_ring_available_read(const cm_ring *rb) {
    if (!rb) return 0;
    uint32_t w = atomic_load_explicit(&rb->write_pos, memory_order_acquire);
    uint32_t r = atomic_load_explicit(&rb->read_pos, memory_order_relaxed);
    uint32_t used = w - r;
    return used > rb->capacity ? rb->capacity : used;
}

uint32_t cm_ring_available_write(const cm_ring *rb) {
    return cm_ring_capacity(rb) - cm_ring_available_read(rb);
}

uint32_t cm_ring_write(cm_ring *rb, const float *src, uint32_t count) {
    if (!rb || !src || count == 0) return 0;
    uint32_t w = atomic_load_explicit(&rb->write_pos, memory_order_relaxed);
    uint32_t r = atomic_load_explicit(&rb->read_pos, memory_order_acquire);
    uint32_t used = w - r;
    if (used > rb->capacity) used = rb->capacity; /* defensive */
    uint32_t free_space = rb->capacity - used;
    uint32_t n = count < free_space ? count : free_space;
    if (n > 0) {
        uint32_t idx = w & rb->mask;
        uint32_t first = rb->capacity - idx;
        if (first > n) first = n;
        memcpy(rb->buf + idx, src, (size_t)first * sizeof(float));
        if (n > first) memcpy(rb->buf, src + first, (size_t)(n - first) * sizeof(float));
    }
    atomic_store_explicit(&rb->write_pos, w + n, memory_order_release);
    if (n < count) atomic_fetch_add_explicit(&rb->dropped, count - n, memory_order_relaxed);
    atomic_fetch_add_explicit(&rb->total_written, (uint64_t)n, memory_order_relaxed);
    return n;
}

uint32_t cm_ring_read(cm_ring *rb, float *dst, uint32_t count) {
    if (!rb || !dst || count == 0) return 0;
    uint32_t r = atomic_load_explicit(&rb->read_pos, memory_order_relaxed);
    uint32_t w = atomic_load_explicit(&rb->write_pos, memory_order_acquire);
    uint32_t avail = w - r;
    if (avail > rb->capacity) avail = rb->capacity; /* defensive */
    uint32_t n = count < avail ? count : avail;
    if (n > 0) {
        uint32_t idx = r & rb->mask;
        uint32_t first = rb->capacity - idx;
        if (first > n) first = n;
        memcpy(dst, rb->buf + idx, (size_t)first * sizeof(float));
        if (n > first) memcpy(dst + first, rb->buf, (size_t)(n - first) * sizeof(float));
    }
    atomic_store_explicit(&rb->read_pos, r + n, memory_order_release);
    if (n < count) atomic_fetch_add_explicit(&rb->empty, count - n, memory_order_relaxed);
    atomic_fetch_add_explicit(&rb->total_read, (uint64_t)n, memory_order_relaxed);
    return n;
}

uint32_t cm_ring_dropped_samples(const cm_ring *rb) {
    return rb ? atomic_load_explicit(&rb->dropped, memory_order_relaxed) : 0;
}
uint32_t cm_ring_empty_samples(const cm_ring *rb) {
    return rb ? atomic_load_explicit(&rb->empty, memory_order_relaxed) : 0;
}
uint64_t cm_ring_total_written(const cm_ring *rb) {
    return rb ? atomic_load_explicit(&rb->total_written, memory_order_relaxed) : 0;
}
uint64_t cm_ring_total_read(const cm_ring *rb) {
    return rb ? atomic_load_explicit(&rb->total_read, memory_order_relaxed) : 0;
}
