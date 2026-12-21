/*
 * ClearMic Virtual Mic — a minimal AudioServerPlugIn loopback driver.
 *
 * Copyright (c) 2026 ClearMic contributors. MIT License (see LICENSE).
 *
 * WHAT THIS IS
 *   A Core Audio server plug-in that publishes one virtual device, "ClearMic Virtual Mic"
 *   (transport type: Virtual), with 2 channels at a fixed 48 kHz, float32.
 *   Audio written to the device's output stream (by ClearMic's playback unit) is placed in a
 *   ring buffer indexed by the device sample time; any app reading the device's input stream
 *   (Zoom, Meet, Discord, Teams, ...) reads from the same ring buffer. That is the whole job:
 *   a loopback cable inside software.
 *
 * WHY IT EXISTS
 *   macOS has no built-in way for a regular app to become an input device; only audio server
 *   plug-in drivers installed in /Library/Audio/Plug-Ins/HAL can. This is ClearMic's own
 *   driver, written from scratch against <CoreAudio/AudioServerPlugIn.h> (see that header for
 *   the contract). It does not use, bundle or derive from BlackHole or any other driver.
 *   ClearMic still works with BlackHole 2ch if that is what the user already has installed.
 *
 * DESIGN NOTES
 *   - Single fixed device, fixed format. No volume/mute/clock-source controls: ClearMic does
 *     its own gain and the HAL's per-device volume is not needed for a loopback.
 *   - Timing: GetZeroTimeStamp() derives a sample-time/host-time mapping from mach_absolute_time
 *     and the host ticks-per-frame, advancing in steps of kCMZeroTimeStampPeriod frames. This is
 *     a "clockless" device: it follows the host clock, like a virtual device should.
 *   - IO: only ReadInput (device -> client) and WriteMix (client mix -> device) are handled,
 *     in place. The HAL does any format conversion itself.
 *   - Real-time safety: DoIOOperation / GetZeroTimeStamp never allocate, never take a lock that
 *     a non-real-time thread holds for long (only a tiny state mutex around the timestamp, the
 *     same trade-off every virtual driver makes), and never call into the HAL.
 *   - Staleness: if nothing has been written recently, ReadInput returns silence rather than
 *     looping old audio forever.
 */

#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

//----------------------------------------------------------------------------------------------
// Tunables
//----------------------------------------------------------------------------------------------

#define kCMSampleRate            48000.0
#define kCMChannels              2
#define kCMBytesPerChannel       4
#define kCMRingFrames            65536u            // ring buffer length in frames (sample-time indexed)
#define kCMZeroTimeStampPeriod   16384u            // >= 10923 required by the HAL; divides the ring
#define kCMDeviceUID             "ClearMicVirtualMic_UID"
#define kCMDeviceName            "ClearMic Virtual Mic"
#define kCMModelUID              "com.clearmic.virtualmic:model"
#define kCMManufacturer          "ClearMic"
#define kCMInputStreamName       "ClearMic Virtual Mic Input"
#define kCMOutputStreamName      "ClearMic Virtual Mic Output"

//----------------------------------------------------------------------------------------------
// Object IDs
//----------------------------------------------------------------------------------------------

enum {
    kCMObj_PlugIn      = kAudioObjectPlugInObject,  // 1, fixed by the HAL
    kCMObj_Device      = 2,
    kCMObj_StreamInput = 3,   // device -> clients (what Zoom reads)
    kCMObj_StreamOutput = 4   // clients  -> device (what ClearMic writes)
};

typedef enum {
    kCMKind_Unknown = 0,
    kCMKind_PlugIn,
    kCMKind_Device,
    kCMKind_StreamInput,
    kCMKind_StreamOutput
} CMMKind;

static CMMKind CMMKindOf(AudioObjectID inObjectID)
{
    switch (inObjectID) {
        case kCMObj_PlugIn:       return kCMKind_PlugIn;
        case kCMObj_Device:       return kCMKind_Device;
        case kCMObj_StreamInput:  return kCMKind_StreamInput;
        case kCMObj_StreamOutput: return kCMKind_StreamOutput;
        default:                  return kCMKind_Unknown;
    }
}

//----------------------------------------------------------------------------------------------
// State
//----------------------------------------------------------------------------------------------

static pthread_mutex_t gStateLock = PTHREAD_MUTEX_INITIALIZER;

static AudioServerPlugInHostRef gHost = NULL;
static UInt32 gRefCount = 1;

// IO / clock state (guarded by gStateLock)
static UInt32 gIOClientCount = 0;
static UInt64 gAnchorHostTime = 0;
static Float64 gHostTicksPerFrame = 0;
static UInt64 gZeroTimeSteps = 0;
static Float64 gZeroTimeTicks = 0;

// Ring buffer: interleaved stereo float32, indexed by device sample time modulo kCMRingFrames.
static Float32 gRing[kCMRingFrames * kCMChannels];
static Float64 gLastWriteEndSample = 0;  // sample time just past the last frame written; 0 = nothing written
static bool gRingIsClear = true;

//----------------------------------------------------------------------------------------------
// Small helpers
//----------------------------------------------------------------------------------------------

static AudioStreamBasicDescription CMMStreamFormat(void)
{
    AudioStreamBasicDescription f;
    memset(&f, 0, sizeof(f));
    f.mSampleRate = kCMSampleRate;
    f.mFormatID = kAudioFormatLinearPCM;
    f.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked;
    f.mBytesPerPacket = kCMChannels * kCMBytesPerChannel;
    f.mFramesPerPacket = 1;
    f.mBytesPerFrame = kCMChannels * kCMBytesPerChannel;
    f.mChannelsPerFrame = kCMChannels;
    f.mBitsPerChannel = 32;
    return f;
}

static OSStatus CMMPutUInt32(UInt32 inValue, UInt32 inDataSize, UInt32 *outData, UInt32 *outSize)
{
    if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
    *(UInt32 *)outData = inValue;
    *outSize = sizeof(UInt32);
    return noErr;
}

static OSStatus CMMPutFloat64(Float64 inValue, UInt32 inDataSize, Float64 *outData, UInt32 *outSize)
{
    if (inDataSize < sizeof(Float64)) return kAudioHardwareBadPropertySizeError;
    *outData = inValue;
    *outSize = sizeof(Float64);
    return noErr;
}

static OSStatus CMMPutString(CFStringRef inValue, UInt32 inDataSize, void *outData, UInt32 *outSize)
{
    if (inDataSize < sizeof(CFStringRef)) return kAudioHardwareBadPropertySizeError;
    *(CFStringRef *)outData = CFRetain(inValue);
    *outSize = sizeof(CFStringRef);
    return noErr;
}

static void CMMClearRing(void)
{
    memset(gRing, 0, sizeof(gRing));
    gRingIsClear = true;
}

//----------------------------------------------------------------------------------------------
// CFPlugIn / IUnknown
//----------------------------------------------------------------------------------------------

static AudioServerPlugInDriverInterface gInterface;
static AudioServerPlugInDriverInterface *gInterfacePtr = &gInterface;
static AudioServerPlugInDriverRef gDriverRef = &gInterfacePtr;

static HRESULT CMM_QueryInterface(void *inDriver, REFIID inUUID, LPVOID *outInterface)
{
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (outInterface == NULL) return kAudioHardwareIllegalOperationError;

    CFUUIDRef requested = CFUUIDCreateFromUUIDBytes(NULL, inUUID);
    if (requested == NULL) return kAudioHardwareIllegalOperationError;

    HRESULT answer = E_NOINTERFACE;
    if (CFEqual(requested, IUnknownUUID) || CFEqual(requested, kAudioServerPlugInDriverInterfaceUUID)) {
        pthread_mutex_lock(&gStateLock);
        gRefCount += 1;
        pthread_mutex_unlock(&gStateLock);
        *outInterface = gDriverRef;
        answer = S_OK;
    }
    CFRelease(requested);
    return answer;
}

static ULONG CMM_AddRef(void *inDriver)
{
    if (inDriver != gDriverRef) return 0;
    pthread_mutex_lock(&gStateLock);
    gRefCount += 1;
    ULONG result = gRefCount;
    pthread_mutex_unlock(&gStateLock);
    return result;
}

static ULONG CMM_Release(void *inDriver)
{
    if (inDriver != gDriverRef) return 0;
    pthread_mutex_lock(&gStateLock);
    if (gRefCount > 0) gRefCount -= 1;
    ULONG result = gRefCount;
    pthread_mutex_unlock(&gStateLock);
    return result;
}

//----------------------------------------------------------------------------------------------
// Lifecycle
//----------------------------------------------------------------------------------------------

static OSStatus CMM_Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost)
{
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;

    mach_timebase_info_data_t timebase;
    mach_timebase_info(&timebase);
    const Float64 ticksPerSecond = 1e9 * (Float64)timebase.denom / (Float64)timebase.numer;

    pthread_mutex_lock(&gStateLock);
    gHost = inHost;
    gHostTicksPerFrame = ticksPerSecond / kCMSampleRate;
    gIOClientCount = 0;
    gAnchorHostTime = 0;
    gZeroTimeSteps = 0;
    gZeroTimeTicks = 0;
    gLastWriteEndSample = 0;
    CMMClearRing();
    pthread_mutex_unlock(&gStateLock);
    return noErr;
}

static OSStatus CMM_CreateDevice(AudioServerPlugInDriverRef inDriver, CFDictionaryRef inDescription,
                                 const AudioServerPlugInClientInfo *inClientInfo, AudioObjectID *outDeviceObjectID)
{
    // The one device is created by Initialize(); nothing dynamic to create.
    (void)inDriver; (void)inDescription; (void)inClientInfo; (void)outDeviceObjectID;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus CMM_DestroyDevice(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID)
{
    (void)inDriver; (void)inDeviceObjectID;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus CMM_AddDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                    const AudioServerPlugInClientInfo *inClientInfo)
{
    (void)inDriver; (void)inDeviceObjectID; (void)inClientInfo;
    return noErr; // nothing to track per client
}

static OSStatus CMM_RemoveDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                       const AudioServerPlugInClientInfo *inClientInfo)
{
    (void)inDriver; (void)inDeviceObjectID; (void)inClientInfo;
    return noErr;
}

static OSStatus CMM_PerformDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                                     UInt64 inChangeAction, void *inChangeInfo)
{
    (void)inDriver; (void)inDeviceObjectID; (void)inChangeAction; (void)inChangeInfo;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus CMM_AbortDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                                   UInt64 inChangeAction, void *inChangeInfo)
{
    (void)inDriver; (void)inDeviceObjectID; (void)inChangeAction; (void)inChangeInfo;
    return kAudioHardwareUnsupportedOperationError;
}

//----------------------------------------------------------------------------------------------
// Property: HasProperty
//----------------------------------------------------------------------------------------------

static Boolean CMM_HasProperty(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                               const AudioObjectPropertyAddress *inAddress)
{
    (void)inClientProcessID;
    if (inDriver != gDriverRef || inAddress == NULL) return false;

    switch (CMMKindOf(inObjectID)) {
        case kCMKind_PlugIn:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                case kAudioObjectPropertyOwner:
                case kAudioObjectPropertyManufacturer:
                case kAudioObjectPropertyOwnedObjects:
                case kAudioPlugInPropertyBoxList:
                case kAudioPlugInPropertyDeviceList:
                case kAudioPlugInPropertyTranslateUIDToDevice:
                    return true;
                default:
                    return false;
            }

        case kCMKind_Device:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                case kAudioObjectPropertyOwner:
                case kAudioObjectPropertyName:
                case kAudioObjectPropertyManufacturer:
                case kAudioObjectPropertyOwnedObjects:
                case kAudioDevicePropertyDeviceUID:
                case kAudioDevicePropertyModelUID:
                case kAudioDevicePropertyTransportType:
                case kAudioDevicePropertyRelatedDevices:
                case kAudioDevicePropertyClockDomain:
                case kAudioDevicePropertyDeviceIsAlive:
                case kAudioDevicePropertyDeviceIsRunning:
                case kAudioDevicePropertyDeviceCanBeDefaultDevice:
                case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
                case kAudioDevicePropertyLatency:
                case kAudioDevicePropertySafetyOffset:
                case kAudioDevicePropertyStreams:
                case kAudioObjectPropertyControlList:
                case kAudioDevicePropertyNominalSampleRate:
                case kAudioDevicePropertyAvailableNominalSampleRates:
                case kAudioDevicePropertyIsHidden:
                case kAudioDevicePropertyZeroTimeStampPeriod:
                case kAudioDevicePropertyClockIsStable:
                case kAudioDevicePropertyPreferredChannelsForStereo:
                case kAudioDevicePropertyPreferredChannelLayout:
                    return true;
                default:
                    return false;
            }

        case kCMKind_StreamInput:
        case kCMKind_StreamOutput:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                case kAudioObjectPropertyOwner:
                case kAudioObjectPropertyName:
                case kAudioObjectPropertyOwnedObjects:
                case kAudioStreamPropertyIsActive:
                case kAudioStreamPropertyDirection:
                case kAudioStreamPropertyTerminalType:
                case kAudioStreamPropertyStartingChannel:
                case kAudioStreamPropertyLatency:
                case kAudioStreamPropertyVirtualFormat:
                case kAudioStreamPropertyPhysicalFormat:
                case kAudioStreamPropertyAvailableVirtualFormats:
                case kAudioStreamPropertyAvailablePhysicalFormats:
                    return true;
                default:
                    return false;
            }

        default:
            return false;
    }
}

//----------------------------------------------------------------------------------------------
// Property: IsPropertySettable
//----------------------------------------------------------------------------------------------

static OSStatus CMM_IsPropertySettable(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                       pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress,
                                       Boolean *outIsSettable)
{
    if (outIsSettable == NULL) return kAudioHardwareIllegalOperationError;
    if (!CMM_HasProperty(inDriver, inObjectID, inClientProcessID, inAddress)) return kAudioHardwareUnknownPropertyError;
    // Everything this device exposes is read-only: fixed format, fixed rate, no controls.
    *outIsSettable = false;
    return noErr;
}

//----------------------------------------------------------------------------------------------
// Property: GetPropertyDataSize
//----------------------------------------------------------------------------------------------

static OSStatus CMM_GetPropertyDataSize(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                        pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress,
                                        UInt32 inQualifierDataSize, const void *inQualifierData, UInt32 *outDataSize)
{
    (void)inQualifierDataSize; (void)inQualifierData;
    if (outDataSize == NULL) return kAudioHardwareIllegalOperationError;
    if (!CMM_HasProperty(inDriver, inObjectID, inClientProcessID, inAddress)) return kAudioHardwareUnknownPropertyError;

    switch (CMMKindOf(inObjectID)) {
        case kCMKind_PlugIn:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyManufacturer:
                    *outDataSize = sizeof(CFStringRef); break;
                case kAudioPlugInPropertyBoxList:
                    *outDataSize = 0; break;
                case kAudioObjectPropertyOwnedObjects:
                case kAudioPlugInPropertyDeviceList:
                case kAudioPlugInPropertyTranslateUIDToDevice:
                    *outDataSize = sizeof(AudioObjectID); break;
                default:
                    *outDataSize = sizeof(AudioClassID); break; // BaseClass, Class, Owner
            }
            return noErr;

        case kCMKind_Device:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyName:
                case kAudioObjectPropertyManufacturer:
                case kAudioDevicePropertyDeviceUID:
                case kAudioDevicePropertyModelUID:
                    *outDataSize = sizeof(CFStringRef); break;
                case kAudioObjectPropertyOwnedObjects:
                    *outDataSize = 2 * sizeof(AudioObjectID); break;
                case kAudioDevicePropertyRelatedDevices:
                    *outDataSize = sizeof(AudioObjectID); break;
                case kAudioDevicePropertyStreams:
                    if (inAddress->mScope == kAudioObjectPropertyScopeGlobal) *outDataSize = 2 * sizeof(AudioObjectID);
                    else if (inAddress->mScope == kAudioObjectPropertyScopeInput || inAddress->mScope == kAudioObjectPropertyScopeOutput)
                        *outDataSize = sizeof(AudioObjectID);
                    else *outDataSize = 0;
                    break;
                case kAudioObjectPropertyControlList:
                    *outDataSize = 0; break;
                case kAudioDevicePropertyNominalSampleRate:
                    *outDataSize = sizeof(Float64); break;
                case kAudioDevicePropertyAvailableNominalSampleRates:
                    *outDataSize = sizeof(AudioValueRange); break;
                case kAudioDevicePropertyPreferredChannelsForStereo:
                    *outDataSize = 2 * sizeof(UInt32); break;
                case kAudioDevicePropertyPreferredChannelLayout:
                    *outDataSize = sizeof(AudioChannelLayout); break;
                default:
                    *outDataSize = sizeof(UInt32); break;
            }
            return noErr;

        case kCMKind_StreamInput:
        case kCMKind_StreamOutput:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyName:
                    *outDataSize = sizeof(CFStringRef); break;
                case kAudioObjectPropertyOwnedObjects:
                    *outDataSize = 0; break;
                case kAudioStreamPropertyVirtualFormat:
                case kAudioStreamPropertyPhysicalFormat:
                    *outDataSize = sizeof(AudioStreamBasicDescription); break;
                case kAudioStreamPropertyAvailableVirtualFormats:
                case kAudioStreamPropertyAvailablePhysicalFormats:
                    *outDataSize = sizeof(AudioStreamRangedDescription); break;
                default:
                    *outDataSize = sizeof(UInt32); break;
            }
            return noErr;

        default:
            return kAudioHardwareBadObjectError;
    }
}

//----------------------------------------------------------------------------------------------
// Property: GetPropertyData
//----------------------------------------------------------------------------------------------

static OSStatus CMM_GetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                    pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress,
                                    UInt32 inQualifierDataSize, const void *inQualifierData,
                                    UInt32 inDataSize, UInt32 *outDataSize, void *outData)
{
    (void)inQualifierDataSize; (void)inQualifierData;
    if (outDataSize == NULL || outData == NULL) return kAudioHardwareIllegalOperationError;
    if (!CMM_HasProperty(inDriver, inObjectID, inClientProcessID, inAddress)) return kAudioHardwareUnknownPropertyError;

    switch (CMMKindOf(inObjectID)) {
        case kCMKind_PlugIn:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                    return CMMPutUInt32(kAudioObjectClassID, inDataSize, outData, outDataSize);
                case kAudioObjectPropertyClass:
                    return CMMPutUInt32(kAudioPlugInClassID, inDataSize, outData, outDataSize);
                case kAudioObjectPropertyOwner:
                    return CMMPutUInt32(kAudioObjectUnknown, inDataSize, outData, outDataSize);
                case kAudioObjectPropertyManufacturer:
                    return CMMPutString(CFSTR(kCMManufacturer), inDataSize, outData, outDataSize);
                case kAudioObjectPropertyOwnedObjects:
                case kAudioPlugInPropertyDeviceList: {
                    if (inDataSize < sizeof(AudioObjectID)) return kAudioHardwareBadPropertySizeError;
                    ((AudioObjectID *)outData)[0] = kCMObj_Device;
                    *outDataSize = sizeof(AudioObjectID);
                    return noErr;
                }
                case kAudioPlugInPropertyBoxList:
                    *outDataSize = 0;
                    return noErr;
                case kAudioPlugInPropertyTranslateUIDToDevice: {
                    // qualifier: CFStringRef UID -> AudioObjectID (or kAudioObjectUnknown)
                    if (inDataSize < sizeof(AudioObjectID)) return kAudioHardwareBadPropertySizeError;
                    AudioObjectID found = kAudioObjectUnknown;
                    if (inQualifierDataSize == sizeof(CFStringRef) && inQualifierData != NULL) {
                        CFStringRef uid = *(const CFStringRef *)inQualifierData;
                        if (uid != NULL && CFEqual(uid, CFSTR(kCMDeviceUID))) found = kCMObj_Device;
                    }
                    ((AudioObjectID *)outData)[0] = found;
                    *outDataSize = sizeof(AudioObjectID);
                    return noErr;
                }
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        case kCMKind_Device:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                    return CMMPutUInt32(kAudioObjectClassID, inDataSize, outData, outDataSize);
                case kAudioObjectPropertyClass:
                    return CMMPutUInt32(kAudioDeviceClassID, inDataSize, outData, outDataSize);
                case kAudioObjectPropertyOwner:
                    return CMMPutUInt32(kCMObj_PlugIn, inDataSize, outData, outDataSize);
                case kAudioObjectPropertyName:
                    return CMMPutString(CFSTR(kCMDeviceName), inDataSize, outData, outDataSize);
                case kAudioObjectPropertyManufacturer:
                    return CMMPutString(CFSTR(kCMManufacturer), inDataSize, outData, outDataSize);
                case kAudioObjectPropertyOwnedObjects: {
                    if (inDataSize < 2 * sizeof(AudioObjectID)) return kAudioHardwareBadPropertySizeError;
                    ((AudioObjectID *)outData)[0] = kCMObj_StreamInput;
                    ((AudioObjectID *)outData)[1] = kCMObj_StreamOutput;
                    *outDataSize = 2 * sizeof(AudioObjectID);
                    return noErr;
                }
                case kAudioObjectPropertyControlList:
                    *outDataSize = 0;
                    return noErr;
                case kAudioDevicePropertyDeviceUID:
                    return CMMPutString(CFSTR(kCMDeviceUID), inDataSize, outData, outDataSize);
                case kAudioDevicePropertyModelUID:
                    return CMMPutString(CFSTR(kCMModelUID), inDataSize, outData, outDataSize);
                case kAudioDevicePropertyTransportType:
                    return CMMPutUInt32(kAudioDeviceTransportTypeVirtual, inDataSize, outData, outDataSize);
                case kAudioDevicePropertyRelatedDevices:
                    if (inDataSize < sizeof(AudioObjectID)) return kAudioHardwareBadPropertySizeError;
                    ((AudioObjectID *)outData)[0] = kCMObj_Device;
                    *outDataSize = sizeof(AudioObjectID);
                    return noErr;
                case kAudioDevicePropertyClockDomain:
                    return CMMPutUInt32(0, inDataSize, outData, outDataSize);
                case kAudioDevicePropertyDeviceIsAlive:
                    return CMMPutUInt32(1, inDataSize, outData, outDataSize);
                case kAudioDevicePropertyDeviceIsRunning: {
                    pthread_mutex_lock(&gStateLock);
                    UInt32 running = gIOClientCount > 0 ? 1 : 0;
                    pthread_mutex_unlock(&gStateLock);
                    return CMMPutUInt32(running, inDataSize, outData, outDataSize);
                }
                case kAudioDevicePropertyDeviceCanBeDefaultDevice:
                case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
                    return CMMPutUInt32(1, inDataSize, outData, outDataSize);
                case kAudioDevicePropertyLatency:
                case kAudioDevicePropertySafetyOffset:
                    return CMMPutUInt32(0, inDataSize, outData, outDataSize);
                case kAudioDevicePropertyStreams: {
                    AudioObjectID ids[2] = { kCMObj_StreamInput, kCMObj_StreamOutput };
                    AudioObjectID *list = ids;
                    UInt32 count = 2;
                    if (inAddress->mScope == kAudioObjectPropertyScopeInput) { list = &ids[0]; count = 1; }
                    else if (inAddress->mScope == kAudioObjectPropertyScopeOutput) { list = &ids[1]; count = 1; }
                    else if (inAddress->mScope != kAudioObjectPropertyScopeGlobal) { count = 0; }
                    if (inDataSize < count * sizeof(AudioObjectID)) return kAudioHardwareBadPropertySizeError;
                    if (count > 0) memcpy(outData, list, count * sizeof(AudioObjectID));
                    *outDataSize = count * sizeof(AudioObjectID);
                    return noErr;
                }
                case kAudioDevicePropertyNominalSampleRate:
                    return CMMPutFloat64(kCMSampleRate, inDataSize, outData, outDataSize);
                case kAudioDevicePropertyAvailableNominalSampleRates: {
                    if (inDataSize < sizeof(AudioValueRange)) return kAudioHardwareBadPropertySizeError;
                    AudioValueRange *r = (AudioValueRange *)outData;
                    r->mMinimum = kCMSampleRate;
                    r->mMaximum = kCMSampleRate;
                    *outDataSize = sizeof(AudioValueRange);
                    return noErr;
                }
                case kAudioDevicePropertyIsHidden:
                    return CMMPutUInt32(0, inDataSize, outData, outDataSize);
                case kAudioDevicePropertyZeroTimeStampPeriod:
                    return CMMPutUInt32(kCMZeroTimeStampPeriod, inDataSize, outData, outDataSize);
                case kAudioDevicePropertyClockIsStable:
                    return CMMPutUInt32(1, inDataSize, outData, outDataSize);
                case kAudioDevicePropertyPreferredChannelsForStereo:
                    if (inDataSize < 2 * sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                    ((UInt32 *)outData)[0] = 1;
                    ((UInt32 *)outData)[1] = 2;
                    *outDataSize = 2 * sizeof(UInt32);
                    return noErr;
                case kAudioDevicePropertyPreferredChannelLayout: {
                    if (inDataSize < sizeof(AudioChannelLayout)) return kAudioHardwareBadPropertySizeError;
                    AudioChannelLayout *layout = (AudioChannelLayout *)outData;
                    memset(layout, 0, sizeof(AudioChannelLayout));
                    layout->mChannelLayoutTag = kAudioChannelLayoutTag_Stereo;
                    layout->mNumberChannelDescriptions = 0;
                    *outDataSize = sizeof(AudioChannelLayout);
                    return noErr;
                }
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        case kCMKind_StreamInput:
        case kCMKind_StreamOutput: {
            const bool isInput = (CMMKindOf(inObjectID) == kCMKind_StreamInput);
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                    return CMMPutUInt32(kAudioObjectClassID, inDataSize, outData, outDataSize);
                case kAudioObjectPropertyClass:
                    return CMMPutUInt32(kAudioStreamClassID, inDataSize, outData, outDataSize);
                case kAudioObjectPropertyOwner:
                    return CMMPutUInt32(kCMObj_Device, inDataSize, outData, outDataSize);
                case kAudioObjectPropertyName:
                    return CMMPutString(isInput ? CFSTR(kCMInputStreamName) : CFSTR(kCMOutputStreamName), inDataSize, outData, outDataSize);
                case kAudioObjectPropertyOwnedObjects:
                    *outDataSize = 0;
                    return noErr;
                case kAudioStreamPropertyIsActive:
                    return CMMPutUInt32(1, inDataSize, outData, outDataSize);
                case kAudioStreamPropertyDirection:
                    return CMMPutUInt32(isInput ? 1 : 0, inDataSize, outData, outDataSize);
                case kAudioStreamPropertyTerminalType:
                    return CMMPutUInt32(isInput ? kAudioStreamTerminalTypeMicrophone : kAudioStreamTerminalTypeSpeaker,
                                        inDataSize, outData, outDataSize);
                case kAudioStreamPropertyStartingChannel:
                    return CMMPutUInt32(1, inDataSize, outData, outDataSize);
                case kAudioStreamPropertyLatency:
                    return CMMPutUInt32(0, inDataSize, outData, outDataSize);
                case kAudioStreamPropertyVirtualFormat:
                case kAudioStreamPropertyPhysicalFormat: {
                    if (inDataSize < sizeof(AudioStreamBasicDescription)) return kAudioHardwareBadPropertySizeError;
                    *(AudioStreamBasicDescription *)outData = CMMStreamFormat();
                    *outDataSize = sizeof(AudioStreamBasicDescription);
                    return noErr;
                }
                case kAudioStreamPropertyAvailableVirtualFormats:
                case kAudioStreamPropertyAvailablePhysicalFormats: {
                    if (inDataSize < sizeof(AudioStreamRangedDescription)) return kAudioHardwareBadPropertySizeError;
                    AudioStreamRangedDescription *d = (AudioStreamRangedDescription *)outData;
                    d->mFormat = CMMStreamFormat();
                    d->mSampleRateRange.mMinimum = kCMSampleRate;
                    d->mSampleRateRange.mMaximum = kCMSampleRate;
                    *outDataSize = sizeof(AudioStreamRangedDescription);
                    return noErr;
                }
                default:
                    return kAudioHardwareUnknownPropertyError;
            }
        }

        default:
            return kAudioHardwareBadObjectError;
    }
}

//----------------------------------------------------------------------------------------------
// Property: SetPropertyData (everything is rejected; the format and rate are fixed)
//----------------------------------------------------------------------------------------------

static OSStatus CMM_SetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                    pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress,
                                    UInt32 inQualifierDataSize, const void *inQualifierData,
                                    UInt32 inDataSize, const void *inData)
{
    (void)inQualifierDataSize; (void)inQualifierData; (void)inDataSize; (void)inData;
    if (!CMM_HasProperty(inDriver, inObjectID, inClientProcessID, inAddress)) return kAudioHardwareUnknownPropertyError;
    return kAudioHardwareIllegalOperationError;
}

//----------------------------------------------------------------------------------------------
// IO
//----------------------------------------------------------------------------------------------

static OSStatus CMM_StartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID)
{
    (void)inClientID;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (inDeviceObjectID != kCMObj_Device) return kAudioHardwareBadObjectError;

    pthread_mutex_lock(&gStateLock);
    if (gIOClientCount == UINT32_MAX) {
        pthread_mutex_unlock(&gStateLock);
        return kAudioHardwareIllegalOperationError;
    }
    if (gIOClientCount == 0) {
        // First client: start a fresh timeline anchored to now.
        gAnchorHostTime = mach_absolute_time();
        gZeroTimeSteps = 0;
        gZeroTimeTicks = 0;
        gLastWriteEndSample = 0;
        CMMClearRing();
    }
    gIOClientCount += 1;
    pthread_mutex_unlock(&gStateLock);
    return noErr;
}

static OSStatus CMM_StopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID)
{
    (void)inClientID;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (inDeviceObjectID != kCMObj_Device) return kAudioHardwareBadObjectError;

    pthread_mutex_lock(&gStateLock);
    if (gIOClientCount == 0) {
        pthread_mutex_unlock(&gStateLock);
        return kAudioHardwareIllegalOperationError;
    }
    gIOClientCount -= 1;
    if (gIOClientCount == 0) {
        gLastWriteEndSample = 0;
        CMMClearRing();
    }
    pthread_mutex_unlock(&gStateLock);
    return noErr;
}

static OSStatus CMM_GetZeroTimeStamp(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                     UInt32 inClientID, Float64 *outSampleTime, UInt64 *outHostTime, UInt64 *outSeed)
{
    (void)inClientID;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (inDeviceObjectID != kCMObj_Device) return kAudioHardwareBadObjectError;
    if (outSampleTime == NULL || outHostTime == NULL || outSeed == NULL) return kAudioHardwareIllegalOperationError;

    pthread_mutex_lock(&gStateLock);
    const UInt64 now = mach_absolute_time();
    const Float64 ticksPerPeriod = gHostTicksPerFrame * (Float64)kCMZeroTimeStampPeriod;
    if (gAnchorHostTime == 0) gAnchorHostTime = now;

    // Advance the zero time stamp until it is the most recent one at or before "now".
    if (ticksPerPeriod > 0) {
        Float64 next = gZeroTimeTicks + ticksPerPeriod;
        while ((Float64)gAnchorHostTime + next <= (Float64)now) {
            gZeroTimeSteps += 1;
            gZeroTimeTicks = next;
            next += ticksPerPeriod;
        }
    }
    *outSampleTime = (Float64)gZeroTimeSteps * (Float64)kCMZeroTimeStampPeriod;
    *outHostTime = gAnchorHostTime + (UInt64)gZeroTimeTicks;
    *outSeed = 1; // one timeline per IO start; a restart re-anchors but keeps the same seed value
    pthread_mutex_unlock(&gStateLock);
    return noErr;
}

static OSStatus CMM_WillDoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                      UInt32 inClientID, UInt32 inOperationID, Boolean *outWillDo, Boolean *outWillDoInPlace)
{
    (void)inClientID;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (inDeviceObjectID != kCMObj_Device) return kAudioHardwareBadObjectError;

    Boolean willDo = false;
    Boolean inPlace = true;
    switch (inOperationID) {
        case kAudioServerPlugInIOOperationReadInput:
        case kAudioServerPlugInIOOperationWriteMix:
            willDo = true;
            break;
        default:
            willDo = false;
            break;
    }
    if (outWillDo != NULL) *outWillDo = willDo;
    if (outWillDoInPlace != NULL) *outWillDoInPlace = inPlace;
    return noErr;
}

static OSStatus CMM_BeginIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                     UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize,
                                     const AudioServerPlugInIOCycleInfo *inIOCycleInfo)
{
    (void)inClientID; (void)inOperationID; (void)inIOBufferFrameSize; (void)inIOCycleInfo;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (inDeviceObjectID != kCMObj_Device) return kAudioHardwareBadObjectError;
    return noErr;
}

static OSStatus CMM_EndIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                   UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize,
                                   const AudioServerPlugInIOCycleInfo *inIOCycleInfo)
{
    (void)inClientID; (void)inOperationID; (void)inIOBufferFrameSize; (void)inIOCycleInfo;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (inDeviceObjectID != kCMObj_Device) return kAudioHardwareBadObjectError;
    return noErr;
}

static OSStatus CMM_DoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                  AudioObjectID inStreamObjectID, UInt32 inClientID, UInt32 inOperationID,
                                  UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo *inIOCycleInfo,
                                  void *ioMainBuffer, void *ioSecondaryBuffer)
{
    (void)inClientID; (void)ioSecondaryBuffer;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (inDeviceObjectID != kCMObj_Device) return kAudioHardwareBadObjectError;
    if (inIOCycleInfo == NULL) return kAudioHardwareIllegalOperationError;

    const UInt32 frames = inIOBufferFrameSize;
    if (frames == 0) return noErr;
    if (ioMainBuffer == NULL) return kAudioHardwareIllegalOperationError;
    if (frames > kCMRingFrames / 2) return kAudioHardwareIllegalOperationError; // refuse absurd blocks

    Float32 *buffer = (Float32 *)ioMainBuffer;

    if (inOperationID == kAudioServerPlugInIOOperationReadInput && inStreamObjectID == kCMObj_StreamInput) {
        const Float64 inputStart = inIOCycleInfo->mInputTime.mSampleTime;
        if (!(inputStart >= -1e15 && inputStart <= 1e15)) {
            memset(buffer, 0, (size_t)frames * kCMChannels * sizeof(Float32));
            return noErr;
        }

        const int64_t startFrame = (int64_t)inputStart;
        const UInt32 offset = (UInt32)((startFrame % (int64_t)kCMRingFrames + (int64_t)kCMRingFrames) % (int64_t)kCMRingFrames);
        const UInt32 first = (offset + frames <= kCMRingFrames) ? frames : (kCMRingFrames - offset);
        const UInt32 second = frames - first;

        // Hold gStateLock across the ring copy so ReadInput never races with WriteMix or ClearRing.
        pthread_mutex_lock(&gStateLock);
        // Silence when nothing has been written for this part of the timeline, or the writer is
        // more than one ring behind (old audio must not loop).
        bool silent = (gLastWriteEndSample == 0)
                   || ((gLastWriteEndSample - (Float64)frames) < inputStart)
                   || ((inputStart + (Float64)frames) <= (gLastWriteEndSample - (Float64)kCMRingFrames));
        if (silent) {
            if (!gRingIsClear) CMMClearRing();
            pthread_mutex_unlock(&gStateLock);
            memset(buffer, 0, (size_t)frames * kCMChannels * sizeof(Float32));
            return noErr;
        }
        memcpy(buffer, gRing + (size_t)offset * kCMChannels, (size_t)first * kCMChannels * sizeof(Float32));
        if (second > 0) {
            memcpy(buffer + (size_t)first * kCMChannels, gRing, (size_t)second * kCMChannels * sizeof(Float32));
        }
        pthread_mutex_unlock(&gStateLock);
        return noErr;
    }

    if (inOperationID == kAudioServerPlugInIOOperationWriteMix && inStreamObjectID == kCMObj_StreamOutput) {
        const Float64 outputStart = inIOCycleInfo->mOutputTime.mSampleTime;
        if (!(outputStart >= -1e15 && outputStart <= 1e15)) return kAudioHardwareIllegalOperationError;
        const int64_t startFrame = (int64_t)outputStart;
        const UInt32 offset = (UInt32)((startFrame % (int64_t)kCMRingFrames + (int64_t)kCMRingFrames) % (int64_t)kCMRingFrames);
        const UInt32 first = (offset + frames <= kCMRingFrames) ? frames : (kCMRingFrames - offset);
        const UInt32 second = frames - first;

        pthread_mutex_lock(&gStateLock);
        memcpy(gRing + (size_t)offset * kCMChannels, buffer, (size_t)first * kCMChannels * sizeof(Float32));
        if (second > 0) {
            memcpy(gRing, buffer + (size_t)first * kCMChannels, (size_t)second * kCMChannels * sizeof(Float32));
        }
        gLastWriteEndSample = outputStart + (Float64)frames;
        gRingIsClear = false;
        pthread_mutex_unlock(&gStateLock);
        return noErr;
    }

    // Any other operation is one we said we would not do.
    return kAudioHardwareUnsupportedOperationError;
}

//----------------------------------------------------------------------------------------------
// The driver vtable + factory
//----------------------------------------------------------------------------------------------

static AudioServerPlugInDriverInterface gInterface = {
    ._reserved = NULL,
    .QueryInterface = CMM_QueryInterface,
    .AddRef = CMM_AddRef,
    .Release = CMM_Release,
    .Initialize = CMM_Initialize,
    .CreateDevice = CMM_CreateDevice,
    .DestroyDevice = CMM_DestroyDevice,
    .AddDeviceClient = CMM_AddDeviceClient,
    .RemoveDeviceClient = CMM_RemoveDeviceClient,
    .PerformDeviceConfigurationChange = CMM_PerformDeviceConfigurationChange,
    .AbortDeviceConfigurationChange = CMM_AbortDeviceConfigurationChange,
    .HasProperty = CMM_HasProperty,
    .IsPropertySettable = CMM_IsPropertySettable,
    .GetPropertyDataSize = CMM_GetPropertyDataSize,
    .GetPropertyData = CMM_GetPropertyData,
    .SetPropertyData = CMM_SetPropertyData,
    .StartIO = CMM_StartIO,
    .StopIO = CMM_StopIO,
    .GetZeroTimeStamp = CMM_GetZeroTimeStamp,
    .WillDoIOOperation = CMM_WillDoIOOperation,
    .BeginIOOperation = CMM_BeginIOOperation,
    .DoIOOperation = CMM_DoIOOperation,
    .EndIOOperation = CMM_EndIOOperation
};

// CFPlugIn factory function, named in the bundle's Info.plist (CFPlugInFactories).
void *ClearMicVirtualMic_Create(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID)
{
    (void)inAllocator;
    if (inRequestedTypeUUID != NULL && CFEqual(inRequestedTypeUUID, kAudioServerPlugInTypeUUID)) {
        return gDriverRef;
    }
    return NULL;
}
