/* Core Audio HAL (AUHAL) capture and playback wrappers.
 *
 * The audio callbacks live entirely in C: the render callbacks contain only the
 * AudioUnitRender / cm_engine_capture / cm_engine_render calls, a few relaxed
 * atomics and a bounded memcpy. No Swift, Objective-C, allocation, locks, logging
 * or Core Audio property queries run on the real-time threads.
 *
 * Capture: HALOutput audio unit configured as input (bus 1 enabled, bus 0 disabled),
 *          client format = interleaved float32 mono (fallback 2 ch / device channels)
 *          at the device's nominal sample rate.
 * Playback: HALOutput audio unit configured as output to the selected device
 *          (ClearMic Virtual Mic / BlackHole 2ch), client format = interleaved float32 stereo (fallback to
 *          the device's output channel count) at the device's nominal sample rate.
 *
 * Shutdown ordering (enforced by the Swift controller, documented in ARCHITECTURE.md):
 *   capture_stop -> playback_stop -> capture_destroy -> playback_destroy -> engine_destroy
 * AudioOutputUnitStop() blocks until in-flight callbacks have returned, so destroying
 * the engine after both units are stopped can never race with a callback.
 */
#include "cm_internal.h"

#if defined(__APPLE__)
#include <AudioToolbox/AudioToolbox.h>
#include <AudioUnit/AudioUnit.h>
#include <CoreAudio/CoreAudio.h>

#define CM_IO_SCRATCH_FRAMES 8192u
#define CM_IO_MAX_CAPTURE_CHANNELS 8u
#define CM_IO_MAX_PLAYBACK_CHANNELS 2u

/* ---------------- HAL property helpers ---------------- */
static double cm_hal_nominal_rate(AudioDeviceID dev) {
    Float64 rate = 0.0;
    UInt32 size = sizeof(rate);
    AudioObjectPropertyAddress addr = {kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal,
                                       kAudioObjectPropertyElementMain};
    if (AudioObjectGetPropertyData(dev, &addr, 0, NULL, &size, &rate) == noErr && rate > 0.0) return (double)rate;
    return 48000.0;
}

static UInt32 cm_hal_channels(AudioDeviceID dev, AudioObjectPropertyScope scope) {
    AudioObjectPropertyAddress addr = {kAudioDevicePropertyStreamConfiguration, scope, kAudioObjectPropertyElementMain};
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(dev, &addr, 0, NULL, &size) != noErr || size == 0) return 0;
    AudioBufferList *list = (AudioBufferList *)malloc(size);
    if (!list) return 0;
    UInt32 total = 0;
    if (AudioObjectGetPropertyData(dev, &addr, 0, NULL, &size, list) == noErr) {
        for (UInt32 i = 0; i < list->mNumberBuffers; i++) total += list->mBuffers[i].mNumberChannels;
    }
    free(list);
    return total;
}

static OSStatus cm_io_set_device(AudioUnit unit, AudioDeviceID dev) {
    return AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &dev,
                                sizeof(dev));
}

static AudioStreamBasicDescription cm_io_asbd(double rate, UInt32 channels) {
    AudioStreamBasicDescription f;
    memset(&f, 0, sizeof(f));
    f.mSampleRate = rate;
    f.mFormatID = kAudioFormatLinearPCM;
    f.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
    f.mFramesPerPacket = 1;
    f.mChannelsPerFrame = channels;
    f.mBitsPerChannel = 32;
    f.mBytesPerFrame = 4u * channels;
    f.mBytesPerPacket = 4u * channels;
    return f;
}

/* =========================================================================
 * Capture
 * ========================================================================= */
struct cm_capture_io {
    AudioUnit unit;
    AudioDeviceID device_id;
    cm_engine *engine;
    _Atomic int running;
    UInt32 channels;
    double sample_rate;
    float *scratch;
    size_t scratch_cap; /* capacity in floats */
    AudioBufferList *abl;
    _Atomic uint64_t callbacks;
    _Atomic uint64_t render_errors;
    _Atomic uint32_t last_frames;
};

static OSStatus cm_capture_au_callback(void *inRefCon, AudioUnitRenderActionFlags *ioActionFlags,
                                       const AudioTimeStamp *inTimeStamp, UInt32 inBusNumber, UInt32 inNumberFrames,
                                       AudioBufferList *ioData) {
    (void)inBusNumber;
    (void)ioData;
    cm_capture_io *io = (cm_capture_io *)inRefCon;
    atomic_store_explicit(&io->last_frames, inNumberFrames, memory_order_relaxed);
    atomic_fetch_add_explicit(&io->callbacks, 1u, memory_order_relaxed);
    cm_engine *e = io->engine;
    if (!e || atomic_load_explicit(&io->running, memory_order_relaxed) == 0) return noErr;
    UInt32 ch = io->channels;
    if (ch == 0 || ch > CM_IO_MAX_CAPTURE_CHANNELS) return noErr;
    UInt32 n = inNumberFrames;
    if (n == 0) return noErr;
    UInt32 max_frames = (UInt32)(io->scratch_cap / (size_t)ch);
    if (max_frames > CM_IO_SCRATCH_FRAMES) max_frames = CM_IO_SCRATCH_FRAMES;
    if (n > max_frames) n = max_frames;
    io->abl->mNumberBuffers = 1;
    io->abl->mBuffers[0].mNumberChannels = ch;
    io->abl->mBuffers[0].mDataByteSize = n * ch * (UInt32)sizeof(float);
    io->abl->mBuffers[0].mData = io->scratch;
    OSStatus st = AudioUnitRender(io->unit, ioActionFlags, inTimeStamp, 1, n, io->abl);
    if (st == noErr) {
        cm_engine_capture(e, io->scratch, (size_t)n, (int32_t)ch);
    } else {
        atomic_fetch_add_explicit(&io->render_errors, 1u, memory_order_relaxed);
    }
    return noErr;
}

cm_status cm_capture_create(cm_capture_io **out, uint32_t device_id) {
    if (!out) return CM_ERR_INVALID_ARGUMENT;
    *out = NULL;
    if (device_id == 0) return CM_ERR_INVALID_ARGUMENT;
    AudioComponentDescription desc;
    memset(&desc, 0, sizeof(desc));
    desc.componentType = kAudioUnitType_Output;
    desc.componentSubType = kAudioUnitSubType_HALOutput;
    desc.componentManufacturer = kAudioUnitManufacturer_Apple;
    AudioComponent comp = AudioComponentFindNext(NULL, &desc);
    if (!comp) return CM_ERR_DEVICE;

    cm_capture_io *io = (cm_capture_io *)calloc(1, sizeof(cm_capture_io));
    if (!io) return CM_ERR_NO_MEMORY;
    io->scratch_cap = (size_t)CM_IO_SCRATCH_FRAMES * (size_t)CM_IO_MAX_CAPTURE_CHANNELS;
    io->scratch = (float *)calloc(io->scratch_cap, sizeof(float));
    io->abl = (AudioBufferList *)calloc(1, sizeof(AudioBufferList));
    if (!io->scratch || !io->abl) {
        free(io->scratch);
        free(io->abl);
        free(io);
        return CM_ERR_NO_MEMORY;
    }
    io->device_id = (AudioDeviceID)device_id;

    OSStatus err = AudioComponentInstanceNew(comp, &io->unit);
    if (err != noErr) goto fail;

    UInt32 enable = 1, disable = 0;
    err = AudioUnitSetProperty(io->unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &enable,
                               sizeof(enable));
    if (err == noErr)
        err = AudioUnitSetProperty(io->unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &disable,
                                   sizeof(disable));
    if (err == noErr) err = cm_io_set_device(io->unit, (AudioDeviceID)device_id);
    if (err != noErr) goto fail;

    double rate = cm_hal_nominal_rate((AudioDeviceID)device_id);
    UInt32 dev_ch = cm_hal_channels((AudioDeviceID)device_id, kAudioObjectPropertyScopeInput);
    UInt32 negotiated_ch = 1;
    {
        UInt32 cand[3] = {1u, 2u, dev_ch};
        OSStatus last = kAudioUnitErr_FormatNotSupported;
        int ok = 0;
        for (int i = 0; i < 3; i++) {
            UInt32 ch = cand[i];
            if (ch == 0 || ch > CM_IO_MAX_CAPTURE_CHANNELS) continue;
            if ((i == 1 && ch == cand[0]) || (i == 2 && (ch == cand[0] || ch == cand[1]))) continue;
            AudioStreamBasicDescription fmt = cm_io_asbd(rate, ch);
            // Input bus 1: the device side is scope Input, the client (callback) side is scope Output.
            last = AudioUnitSetProperty(io->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &fmt,
                                        sizeof(fmt));
            if (last == noErr) {
                negotiated_ch = ch;
                ok = 1;
                break;
            }
        }
        if (!ok) {
            err = last;
            goto fail;
        }
    }

    AURenderCallbackStruct cb;
    cb.inputProc = cm_capture_au_callback;
    cb.inputProcRefCon = io;
    // Input-only AUHAL: the unit notifies us on the global input callback, and we pull the samples
    // with AudioUnitRender(bus 1) inside it. (SetRenderCallback on scope Input/bus 1 is for
    // full-duplex pull mode and is never invoked for an input-only unit.)
    err = AudioUnitSetProperty(io->unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, &cb,
                               sizeof(cb));
    if (err != noErr) goto fail;
    err = AudioUnitInitialize(io->unit);
    if (err != noErr) goto fail;

    io->channels = negotiated_ch;
    io->sample_rate = rate;
    {
        AudioStreamBasicDescription actual;
        UInt32 size = sizeof(actual);
        if (AudioUnitGetProperty(io->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &actual, &size) ==
                noErr &&
            actual.mChannelsPerFrame > 0) {
            if (actual.mChannelsPerFrame > CM_IO_MAX_CAPTURE_CHANNELS) goto fail;
            io->channels = actual.mChannelsPerFrame;
            if (actual.mSampleRate > 0.0) io->sample_rate = actual.mSampleRate;
        }
    }
    *out = io;
    return CM_OK;

fail:
    if (io->unit) AudioComponentInstanceDispose(io->unit);
    free(io->scratch);
    free(io->abl);
    free(io);
    return CM_ERR_DEVICE;
}

void cm_capture_attach_engine(cm_capture_io *io, cm_engine *engine) {
    if (!io) return;
    io->engine = engine;
}

void cm_capture_destroy(cm_capture_io *io) {
    if (!io) return;
    if (io->unit) {
        if (atomic_load_explicit(&io->running, memory_order_acquire)) {
            atomic_store_explicit(&io->running, 0, memory_order_release);
            AudioOutputUnitStop(io->unit);
            if (io->engine) cm_engine_capture_stopped(io->engine);
        }
        AudioUnitUninitialize(io->unit);
        AudioComponentInstanceDispose(io->unit);
    }
    free(io->scratch);
    free(io->abl);
    free(io);
}

cm_status cm_capture_start(cm_capture_io *io) {
    if (!io) return CM_ERR_INVALID_ARGUMENT;
    if (!io->engine) return CM_ERR_STATE;
    if (atomic_load_explicit(&io->running, memory_order_acquire)) return CM_OK;
    cm_engine_capture_started(io->engine);
    atomic_store_explicit(&io->running, 1, memory_order_release);
    OSStatus err = AudioOutputUnitStart(io->unit);
    if (err != noErr) {
        atomic_store_explicit(&io->running, 0, memory_order_release);
        cm_engine_capture_stopped(io->engine);
        return CM_ERR_DEVICE;
    }
    return CM_OK;
}

cm_status cm_capture_stop(cm_capture_io *io) {
    if (!io) return CM_ERR_INVALID_ARGUMENT;
    atomic_store_explicit(&io->running, 0, memory_order_release);
    if (io->unit) AudioOutputUnitStop(io->unit);
    if (io->engine) cm_engine_capture_stopped(io->engine);
    return CM_OK;
}

double cm_capture_sample_rate(const cm_capture_io *io) { return io ? io->sample_rate : 0.0; }
uint32_t cm_capture_channels(const cm_capture_io *io) { return io ? io->channels : 0; }
uint64_t cm_capture_callbacks(const cm_capture_io *io) {
    return io ? atomic_load_explicit(&io->callbacks, memory_order_relaxed) : 0;
}
uint64_t cm_capture_render_errors(const cm_capture_io *io) {
    return io ? atomic_load_explicit(&io->render_errors, memory_order_relaxed) : 0;
}
uint32_t cm_capture_last_frames(const cm_capture_io *io) {
    return io ? atomic_load_explicit(&io->last_frames, memory_order_relaxed) : 0;
}

/* =========================================================================
 * Playback
 * ========================================================================= */
struct cm_playback_io {
    AudioUnit unit;
    AudioDeviceID device_id;
    cm_engine *engine;
    _Atomic int running;
    UInt32 channels;
    double sample_rate;
    float *scratch;
    size_t scratch_cap; /* capacity in floats */
    _Atomic uint64_t callbacks;
    _Atomic uint32_t last_frames;
};

static OSStatus cm_playback_au_callback(void *inRefCon, AudioUnitRenderActionFlags *ioActionFlags,
                                        const AudioTimeStamp *inTimeStamp, UInt32 inBusNumber, UInt32 inNumberFrames,
                                        AudioBufferList *ioData) {
    (void)ioActionFlags;
    (void)inTimeStamp;
    (void)inBusNumber;
    cm_playback_io *io = (cm_playback_io *)inRefCon;
    atomic_store_explicit(&io->last_frames, inNumberFrames, memory_order_relaxed);
    atomic_fetch_add_explicit(&io->callbacks, 1u, memory_order_relaxed);
    if (!ioData || ioData->mNumberBuffers == 0) return noErr;

    UInt32 ch = io->channels;
    if (ch < 1 || ch > CM_IO_MAX_PLAYBACK_CHANNELS) return noErr;
    UInt32 n = inNumberFrames;
    UInt32 max_frames = (UInt32)(io->scratch_cap / (size_t)ch);
    if (max_frames > CM_IO_SCRATCH_FRAMES) max_frames = CM_IO_SCRATCH_FRAMES;
    if (n > max_frames) n = max_frames;
    UInt32 scratch_bytes = n * ch * (UInt32)sizeof(float);

    if (io->engine && atomic_load_explicit(&io->running, memory_order_relaxed)) {
        cm_engine_render(io->engine, io->scratch, (size_t)n, (int32_t)ch);
    } else {
        memset(io->scratch, 0, scratch_bytes);
    }

    if (ioData->mNumberBuffers == 1 && ioData->mBuffers[0].mData) {
        AudioBuffer *ab = &ioData->mBuffers[0];
        UInt32 copy = ab->mDataByteSize < scratch_bytes ? ab->mDataByteSize : scratch_bytes;
        memcpy(ab->mData, io->scratch, copy);
        if (ab->mDataByteSize > copy) memset((float *)ab->mData + copy / sizeof(float), 0, ab->mDataByteSize - copy);
    } else {
        for (UInt32 b = 0; b < ioData->mNumberBuffers; b++) {
            if (ioData->mBuffers[b].mData)
                memset(ioData->mBuffers[b].mData, 0, ioData->mBuffers[b].mDataByteSize);
        }
    }
    return noErr;
}

cm_status cm_playback_create(cm_playback_io **out, uint32_t device_id) {
    if (!out) return CM_ERR_INVALID_ARGUMENT;
    *out = NULL;
    if (device_id == 0) return CM_ERR_INVALID_ARGUMENT;
    AudioComponentDescription desc;
    memset(&desc, 0, sizeof(desc));
    desc.componentType = kAudioUnitType_Output;
    desc.componentSubType = kAudioUnitSubType_HALOutput;
    desc.componentManufacturer = kAudioUnitManufacturer_Apple;
    AudioComponent comp = AudioComponentFindNext(NULL, &desc);
    if (!comp) return CM_ERR_DEVICE;

    cm_playback_io *io = (cm_playback_io *)calloc(1, sizeof(cm_playback_io));
    if (!io) return CM_ERR_NO_MEMORY;
    io->scratch_cap = (size_t)CM_IO_SCRATCH_FRAMES * (size_t)CM_IO_MAX_PLAYBACK_CHANNELS;
    io->scratch = (float *)calloc(io->scratch_cap, sizeof(float));
    if (!io->scratch) {
        free(io);
        return CM_ERR_NO_MEMORY;
    }
    io->device_id = (AudioDeviceID)device_id;

    OSStatus err = AudioComponentInstanceNew(comp, &io->unit);
    if (err != noErr) goto fail;
    err = cm_io_set_device(io->unit, (AudioDeviceID)device_id);
    if (err != noErr) goto fail;

    double rate = cm_hal_nominal_rate((AudioDeviceID)device_id);
    UInt32 dev_ch = cm_hal_channels((AudioDeviceID)device_id, kAudioObjectPropertyScopeOutput);
    UInt32 negotiated_ch = 2;
    {
        UInt32 cand[3] = {2u, dev_ch, 1u};
        OSStatus last = kAudioUnitErr_FormatNotSupported;
        int ok = 0;
        for (int i = 0; i < 3; i++) {
            UInt32 ch = cand[i];
            if (ch == 0 || ch > CM_IO_MAX_PLAYBACK_CHANNELS) continue;
            if ((i == 1 && ch == cand[0]) || (i == 2 && (ch == cand[0] || ch == cand[1]))) continue;
            AudioStreamBasicDescription fmt = cm_io_asbd(rate, ch);
            last = AudioUnitSetProperty(io->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &fmt,
                                        sizeof(fmt));
            if (last == noErr) {
                negotiated_ch = ch;
                ok = 1;
                break;
            }
        }
        if (!ok) {
            err = last;
            goto fail;
        }
    }

    AURenderCallbackStruct cb;
    cb.inputProc = cm_playback_au_callback;
    cb.inputProcRefCon = io;
    err = AudioUnitSetProperty(io->unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb,
                               sizeof(cb));
    if (err != noErr) goto fail;
    err = AudioUnitInitialize(io->unit);
    if (err != noErr) goto fail;

    io->channels = negotiated_ch;
    io->sample_rate = rate;
    {
        AudioStreamBasicDescription actual;
        UInt32 size = sizeof(actual);
        if (AudioUnitGetProperty(io->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &actual, &size) ==
                noErr &&
            actual.mChannelsPerFrame > 0) {
            if (actual.mChannelsPerFrame > CM_IO_MAX_PLAYBACK_CHANNELS) goto fail;
            io->channels = actual.mChannelsPerFrame;
            if (actual.mSampleRate > 0.0) io->sample_rate = actual.mSampleRate;
        }
    }
    *out = io;
    return CM_OK;

fail:
    if (io->unit) AudioComponentInstanceDispose(io->unit);
    free(io->scratch);
    free(io);
    return CM_ERR_DEVICE;
}

void cm_playback_attach_engine(cm_playback_io *io, cm_engine *engine) {
    if (!io) return;
    io->engine = engine;
}

void cm_playback_destroy(cm_playback_io *io) {
    if (!io) return;
    if (io->unit) {
        if (atomic_load_explicit(&io->running, memory_order_acquire)) {
            atomic_store_explicit(&io->running, 0, memory_order_release);
            AudioOutputUnitStop(io->unit);
        }
        AudioUnitUninitialize(io->unit);
        AudioComponentInstanceDispose(io->unit);
    }
    free(io->scratch);
    free(io);
}

cm_status cm_playback_start(cm_playback_io *io) {
    if (!io) return CM_ERR_INVALID_ARGUMENT;
    if (atomic_load_explicit(&io->running, memory_order_acquire)) return CM_OK;
    atomic_store_explicit(&io->running, 1, memory_order_release);
    OSStatus err = AudioOutputUnitStart(io->unit);
    if (err != noErr) {
        atomic_store_explicit(&io->running, 0, memory_order_release);
        return CM_ERR_DEVICE;
    }
    return CM_OK;
}

cm_status cm_playback_stop(cm_playback_io *io) {
    if (!io) return CM_ERR_INVALID_ARGUMENT;
    atomic_store_explicit(&io->running, 0, memory_order_release);
    if (io->unit) AudioOutputUnitStop(io->unit);
    return CM_OK;
}

double cm_playback_sample_rate(const cm_playback_io *io) { return io ? io->sample_rate : 0.0; }
uint32_t cm_playback_channels(const cm_playback_io *io) { return io ? io->channels : 0; }
uint64_t cm_playback_callbacks(const cm_playback_io *io) {
    return io ? atomic_load_explicit(&io->callbacks, memory_order_relaxed) : 0;
}
uint32_t cm_playback_last_frames(const cm_playback_io *io) {
    return io ? atomic_load_explicit(&io->last_frames, memory_order_relaxed) : 0;
}

#else /* !__APPLE__ */

cm_status cm_capture_create(cm_capture_io **out, uint32_t device_id) {
    (void)out; (void)device_id; return CM_ERR_DEVICE;
}
void cm_capture_attach_engine(cm_capture_io *io, cm_engine *engine) { (void)io; (void)engine; }
void cm_capture_destroy(cm_capture_io *io) { (void)io; }
cm_status cm_capture_start(cm_capture_io *io) { (void)io; return CM_ERR_DEVICE; }
cm_status cm_capture_stop(cm_capture_io *io) { (void)io; return CM_ERR_DEVICE; }
double cm_capture_sample_rate(const cm_capture_io *io) { (void)io; return 0; }
uint32_t cm_capture_channels(const cm_capture_io *io) { (void)io; return 0; }
uint64_t cm_capture_callbacks(const cm_capture_io *io) { (void)io; return 0; }
uint64_t cm_capture_render_errors(const cm_capture_io *io) { (void)io; return 0; }
uint32_t cm_capture_last_frames(const cm_capture_io *io) { (void)io; return 0; }
cm_status cm_playback_create(cm_playback_io **out, uint32_t device_id) { (void)out; (void)device_id; return CM_ERR_DEVICE; }
void cm_playback_attach_engine(cm_playback_io *io, cm_engine *engine) { (void)io; (void)engine; }
void cm_playback_destroy(cm_playback_io *io) { (void)io; }
cm_status cm_playback_start(cm_playback_io *io) { (void)io; return CM_ERR_DEVICE; }
cm_status cm_playback_stop(cm_playback_io *io) { (void)io; return CM_ERR_DEVICE; }
double cm_playback_sample_rate(const cm_playback_io *io) { (void)io; return 0; }
uint32_t cm_playback_channels(const cm_playback_io *io) { (void)io; return 0; }
uint64_t cm_playback_callbacks(const cm_playback_io *io) { (void)io; return 0; }
uint32_t cm_playback_last_frames(const cm_playback_io *io) { (void)io; return 0; }

#endif
