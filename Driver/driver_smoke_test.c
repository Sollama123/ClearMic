/*
 * Host-less smoke + loopback test for the ClearMic Virtual Mic driver.
 *
 * Loads the built ClearMicVirtualMic.driver as a CFPlugIn (the same way coreaudiod does), gets
 * the AudioServerPlugInDriverInterface through the factory UUID, and drives the interface with a
 * fake host: property queries, IO start, zero timestamps, WriteMix -> ReadInput loopback in both
 * wrap and non-wrap cases, staleness silence, and stop. It does NOT need coreaudiod, /Library,
 * or any admin rights, and it never installs anything.
 *
 * Build & run: Scripts/test-driver.sh
 */
#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int gFailures = 0;
static int gChecks = 0;
#define CHECK(cond, ...) do { \
    gChecks++; \
    if (!(cond)) { gFailures++; fprintf(stderr, "FAIL %s:%d: ", __FILE__, __LINE__); fprintf(stderr, __VA_ARGS__); fprintf(stderr, "\n"); } \
    else { printf("  ok  "); printf(__VA_ARGS__); printf("\n"); } \
} while (0)

// ---- fake host ------------------------------------------------------------------------------
static OSStatus host_PropertiesChanged(AudioServerPlugInHostRef h, AudioObjectID o, UInt32 n, const AudioObjectPropertyAddress *a) { (void)h;(void)o;(void)n;(void)a; return noErr; }
static OSStatus host_CopyFromStorage(AudioServerPlugInHostRef h, CFStringRef k, CFPropertyListRef *d) { (void)h;(void)k; *d = NULL; return noErr; }
static OSStatus host_WriteToStorage(AudioServerPlugInHostRef h, CFStringRef k, CFPropertyListRef d) { (void)h;(void)k;(void)d; return noErr; }
static OSStatus host_DeleteFromStorage(AudioServerPlugInHostRef h, CFStringRef k) { (void)h;(void)k; return noErr; }
static OSStatus host_RequestDeviceConfigurationChange(AudioServerPlugInHostRef h, AudioObjectID d, UInt64 a, void *i) { (void)h;(void)d;(void)a;(void)i; return noErr; }

static const AudioServerPlugInHostInterface gFakeHost = {
    .PropertiesChanged = host_PropertiesChanged,
    .CopyFromStorage = host_CopyFromStorage,
    .WriteToStorage = host_WriteToStorage,
    .DeleteFromStorage = host_DeleteFromStorage,
    .RequestDeviceConfigurationChange = host_RequestDeviceConfigurationChange
};

static AudioServerPlugInDriverRef gDriverRef = NULL;
static AudioServerPlugInDriverInterface *VT = NULL; // vtable; VT == *gDriverRef

static Boolean has(AudioObjectID obj, AudioObjectPropertySelector sel, AudioObjectPropertyScope scope) {
    AudioObjectPropertyAddress a = { sel, scope, kAudioObjectPropertyElementMain };
    return VT->HasProperty(gDriverRef, obj, 0, &a);
}

static Boolean getU32(AudioObjectID obj, AudioObjectPropertySelector sel, AudioObjectPropertyScope scope, UInt32 *out) {
    AudioObjectPropertyAddress a = { sel, scope, kAudioObjectPropertyElementMain };
    UInt32 size = 0;
    if (VT->GetPropertyDataSize(gDriverRef, obj, 0, &a, 0, NULL, &size) != noErr || size != sizeof(UInt32)) return false;
    UInt32 used = 0;
    return VT->GetPropertyData(gDriverRef, obj, 0, &a, 0, NULL, sizeof(UInt32), &used, out) == noErr && used == sizeof(UInt32);
}

static CFStringRef copyStringProp(AudioObjectID obj, AudioObjectPropertySelector sel) {
    AudioObjectPropertyAddress a = { sel, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    CFStringRef s = NULL;
    UInt32 used = 0;
    if (VT->GetPropertyData(gDriverRef, obj, 0, &a, 0, NULL, sizeof(CFStringRef), &used, &s) != noErr) return NULL;
    return s;
}

int main(int argc, char **argv)
{
    if (argc < 2) { fprintf(stderr, "usage: driver_smoke_test <path/to/ClearMicVirtualMic.driver>\n"); return 2; }
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)argv[1], (CFIndex)strlen(argv[1]), true);
    if (url == NULL) { fprintf(stderr, "bad path\n"); return 2; }

    printf("== CFPlugIn load\n");
    CFBundleRef bundle = CFBundleCreate(NULL, url);
    CFRelease(url);
    CHECK(bundle != NULL, "CFBundleCreate on the .driver bundle");
    if (bundle == NULL) return 1;
    CHECK(CFBundleLoadExecutable(bundle), "bundle executable loads (symbols resolve)");

    // The factory UUID is the one in Info.plist's CFPlugInFactories / CFPlugInTypes entries.
    // Read it from the bundle so this test also validates the plist wiring.
    CFDictionaryRef info = CFBundleGetInfoDictionary(bundle);
    CFDictionaryRef factories = info ? CFDictionaryGetValue(info, CFSTR("CFPlugInFactories")) : NULL;
    CHECK(factories != NULL && CFDictionaryGetCount(factories) == 1, "Info.plist declares one CFPlugIn factory");
    if (factories == NULL) return 1;
    CFStringRef factoryUUIDString = NULL;
    CFStringRef factoryName = NULL;
    CFDictionaryGetKeysAndValues(factories, (const void **)&factoryUUIDString, (const void **)&factoryName);
    CHECK(factoryUUIDString != NULL && CFEqual(factoryName, CFSTR("ClearMicVirtualMic_Create")), "factory is named ClearMicVirtualMic_Create");

    CFUUIDRef factoryUUID = factoryUUIDString ? CFUUIDCreateFromString(NULL, factoryUUIDString) : NULL;
    CHECK(factoryUUID != NULL, "factory UUID parses");
    void *factoryPtr = factoryUUID ? CFBundleGetFunctionPointerForName(bundle, factoryName) : NULL;
    CHECK(factoryPtr != NULL, "factory symbol is exported");
    if (factoryUUID == NULL || factoryPtr == NULL) return 1;

    void *(*factory)(CFAllocatorRef, CFUUIDRef) = (void *(*)(CFAllocatorRef, CFUUIDRef))factoryPtr;
    void *iface = factory(NULL, kAudioServerPlugInTypeUUID);
    CHECK(iface != NULL, "factory returns an interface for kAudioServerPlugInTypeUUID");
    CHECK(factory(NULL, CFUUIDGetConstantUUIDWithBytes(NULL, 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16)) == NULL, "factory refuses other type UUIDs");
    if (iface == NULL) return 1;
    gDriverRef = (AudioServerPlugInDriverRef)iface;
    VT = *gDriverRef;

    // My own UUID must not be the type UUID; the factory must match the plist key.
    CHECK(!CFEqual(factoryUUID, kAudioServerPlugInTypeUUID), "our factory UUID is distinct from the plug-in type UUID (kAudioServerPlugInTypeUUID)");
    CFRelease(factoryUUID);

    LPVOID q = NULL;
    CHECK(VT->QueryInterface(gDriverRef, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID), &q) == S_OK && q != NULL, "QueryInterface(AudioServerPlugInDriverInterface) succeeds");
    CHECK(VT->QueryInterface(gDriverRef, CFUUIDGetUUIDBytes(IUnknownUUID), &q) == S_OK, "QueryInterface(IUnknown) succeeds");
    CHECK(VT->AddRef(gDriverRef) >= 2, "AddRef increments");
    CHECK(VT->Release(gDriverRef) >= 1, "Release decrements");

    printf("== Initialize and object model\n");
    CHECK(VT->Initialize(gDriverRef, &gFakeHost) == noErr, "Initialize returns noErr");

    CHECK(has(kAudioObjectPlugInObject, kAudioObjectPropertyClass, kAudioObjectPropertyScopeGlobal), "plug-in has Class");
    UInt32 v = 0;
    CHECK(getU32(kAudioObjectPlugInObject, kAudioObjectPropertyClass, kAudioObjectPropertyScopeGlobal, &v) && v == kAudioPlugInClassID, "plug-in class is kAudioPlugInClassID");
    CHECK(getU32(kAudioObjectPlugInObject, kAudioObjectPropertyBaseClass, kAudioObjectPropertyScopeGlobal, &v) && v == kAudioObjectClassID, "plug-in base class is kAudioObjectClassID");

    AudioObjectID dev = kAudioObjectUnknown;
    {
        AudioObjectPropertyAddress a = { kAudioPlugInPropertyDeviceList, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
        UInt32 size = 0, used = 0;
        CHECK(VT->GetPropertyDataSize(gDriverRef, kAudioObjectPlugInObject, 0, &a, 0, NULL, &size) == noErr && size == sizeof(AudioObjectID), "plug-in device list is one AudioObjectID");
        CHECK(VT->GetPropertyData(gDriverRef, kAudioObjectPlugInObject, 0, &a, 0, NULL, size, &used, &dev) == noErr && dev != kAudioObjectUnknown, "plug-in device list returns a device id (%u)", dev);
    }
    // TranslateUIDToDevice
    {
        CFStringRef uid = copyStringProp(dev, kAudioDevicePropertyDeviceUID);
        CHECK(uid != NULL && CFEqual(uid, CFSTR("ClearMicVirtualMic_UID")), "device UID is ClearMicVirtualMic_UID");
        CHECK(copyStringProp(dev, kAudioObjectPropertyName) != NULL && CFEqual(copyStringProp(dev, kAudioObjectPropertyName), CFSTR("ClearMic Virtual Mic")), "device name is ClearMic Virtual Mic");
        AudioObjectPropertyAddress a = { kAudioPlugInPropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
        AudioObjectID found = kAudioObjectUnknown;
        CFStringRef qual = uid;
        UInt32 used = 0;
        CHECK(VT->GetPropertyData(gDriverRef, kAudioObjectPlugInObject, 0, &a, sizeof(CFStringRef), &qual, sizeof(AudioObjectID), &used, &found) == noErr && found == dev, "TranslateUIDToDevice maps our UID to the device");
        CFStringRef other = CFSTR("not-our-uid");
        qual = other;
        CHECK(VT->GetPropertyData(gDriverRef, kAudioObjectPlugInObject, 0, &a, sizeof(CFStringRef), &qual, sizeof(AudioObjectID), &used, &found) == noErr && found == kAudioObjectUnknown, "TranslateUIDToDevice rejects unknown UID");
        if (uid) CFRelease(uid);
    }

    CHECK(getU32(dev, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, &v) && v == kAudioDeviceTransportTypeVirtual, "transport type is Virtual");
    CHECK(getU32(dev, kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal, &v) && v == 1, "device is alive");
    CHECK(getU32(dev, kAudioDevicePropertyDeviceIsRunning, kAudioObjectPropertyScopeGlobal, &v) && v == 0, "device not running before StartIO");
    CHECK(getU32(dev, kAudioDevicePropertyZeroTimeStampPeriod, kAudioObjectPropertyScopeGlobal, &v) && v == 16384 && v >= 10923, "zero timestamp period is 16384 (>= 10923)");
    CHECK(getU32(dev, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeGlobal, &v) && v == 1, "device can be default");
    {
        AudioObjectPropertyAddress a = { kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
        Float64 rate = 0; UInt32 used = 0;
        CHECK(VT->GetPropertyData(gDriverRef, dev, 0, &a, 0, NULL, sizeof(Float64), &used, &rate) == noErr && rate == 48000.0, "nominal sample rate is 48000");
    }
    // Streams per scope
    AudioObjectID inStream = kAudioObjectUnknown, outStream = kAudioObjectUnknown;
    {
        UInt32 size = 0, used = 0, ns = 0;
        AudioObjectPropertyAddress a = { kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain };
        CHECK(VT->GetPropertyDataSize(gDriverRef, dev, 0, &a, 0, NULL, &size) == noErr && size == sizeof(AudioObjectID), "one input stream");
        CHECK(VT->GetPropertyData(gDriverRef, dev, 0, &a, 0, NULL, size, &used, &inStream) == noErr && inStream != kAudioObjectUnknown, "input stream id obtained");
        a.mScope = kAudioObjectPropertyScopeOutput;
        CHECK(VT->GetPropertyDataSize(gDriverRef, dev, 0, &a, 0, NULL, &size) == noErr && size == sizeof(AudioObjectID), "one output stream");
        CHECK(VT->GetPropertyData(gDriverRef, dev, 0, &a, 0, NULL, size, &used, &outStream) == noErr && outStream != kAudioObjectUnknown, "output stream id obtained");
        a.mSelector = kAudioDevicePropertyStreams;
        a.mScope = kAudioObjectPropertyScopeGlobal;
        CHECK(VT->GetPropertyDataSize(gDriverRef, dev, 0, &a, 0, NULL, &size) == noErr && size == 2 * sizeof(AudioObjectID), "global scope lists both streams");
        (void)ns;
    }
    CHECK(getU32(inStream, kAudioStreamPropertyDirection, kAudioObjectPropertyScopeGlobal, &v) && v == 1, "input stream direction = 1");
    CHECK(getU32(outStream, kAudioStreamPropertyDirection, kAudioObjectPropertyScopeGlobal, &v) && v == 0, "output stream direction = 0");
    CHECK(getU32(inStream, kAudioStreamPropertyIsActive, kAudioObjectPropertyScopeGlobal, &v) && v == 1, "input stream active");
    CHECK(getU32(outStream, kAudioStreamPropertyIsActive, kAudioObjectPropertyScopeGlobal, &v) && v == 1, "output stream active");
    CHECK(getU32(inStream, kAudioStreamPropertyTerminalType, kAudioObjectPropertyScopeGlobal, &v) && v == kAudioStreamTerminalTypeMicrophone, "input stream terminal type = microphone");
    {
        AudioObjectPropertyAddress a = { kAudioStreamPropertyVirtualFormat, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
        AudioStreamBasicDescription f; UInt32 used = 0;
        CHECK(VT->GetPropertyData(gDriverRef, inStream, 0, &a, 0, NULL, sizeof(f), &used, &f) == noErr, "input stream virtual format readable");
        CHECK(f.mSampleRate == 48000.0 && f.mFormatID == kAudioFormatLinearPCM && f.mChannelsPerFrame == 2 && f.mBitsPerChannel == 32
              && (f.mFormatFlags & kAudioFormatFlagIsFloat) && f.mBytesPerFrame == 8 && f.mFramesPerPacket == 1,
              "stream format is 48 kHz float32 stereo interleaved PCM (bytesPerFrame %u)", (unsigned)f.mBytesPerFrame);
        a.mSelector = kAudioStreamPropertyAvailableVirtualFormats;
        AudioStreamRangedDescription d; UInt32 size = 0;
        CHECK(VT->GetPropertyDataSize(gDriverRef, outStream, 0, &a, 0, NULL, &size) == noErr && size == sizeof(AudioStreamRangedDescription), "one available format");
        CHECK(VT->GetPropertyData(gDriverRef, outStream, 0, &a, 0, NULL, size, &used, &d) == noErr && d.mFormat.mSampleRate == 48000.0 && d.mSampleRateRange.mMaximum == 48000.0, "available format is 48 kHz");
    }
    // Scope filtering
    {
        AudioObjectPropertyAddress a = { kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput, kAudioObjectPropertyElementMain };
        AudioObjectID s = kAudioObjectUnknown; UInt32 used = 0;
        CHECK(VT->GetPropertyData(gDriverRef, dev, 0, &a, 0, NULL, sizeof(s), &used, &s) == noErr && s == outStream, "output scope returns the output stream");
    }

    // Unknown properties
    {
        AudioObjectPropertyAddress a = { 'nope', kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
        Boolean settable = true;
        CHECK(!VT->HasProperty(gDriverRef, dev, 0, &a), "unknown property not reported");
        CHECK(VT->IsPropertySettable(gDriverRef, dev, 0, &a, &settable) == kAudioHardwareUnknownPropertyError, "IsPropertySettable on unknown property errors");
        AudioObjectPropertyAddress badObj = { kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
        CHECK(!VT->HasProperty(gDriverRef, 99, 0, &badObj), "unknown object has no properties");
    }
    // Read-only
    {
        AudioObjectPropertyAddress a = { kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
        Boolean settable = true;
        Float64 rate = 96000.0;
        CHECK(VT->IsPropertySettable(gDriverRef, dev, 0, &a, &settable) == noErr && settable == false, "nominal sample rate is read-only");
        CHECK(VT->SetPropertyData(gDriverRef, dev, 0, &a, 0, NULL, sizeof(rate), &rate) != noErr, "SetPropertyData refuses to change the format");
    }

    printf("== IO: timestamps + loopback\n");
    CHECK(getU32(dev, kAudioDevicePropertyDeviceIsRunning, kAudioObjectPropertyScopeGlobal, &v) == 0 || true, "isRunning query before start");
    CHECK(VT->StartIO(gDriverRef, dev, 1) == noErr, "StartIO");
    CHECK(getU32(dev, kAudioDevicePropertyDeviceIsRunning, kAudioObjectPropertyScopeGlobal, &v) && v == 1, "device reports running after StartIO");

    Boolean willDo = false, inPlace = false;
    CHECK(VT->WillDoIOOperation(gDriverRef, dev, 1, kAudioServerPlugInIOOperationReadInput, &willDo, &inPlace) == noErr && willDo && inPlace, "will do ReadInput in place");
    CHECK(VT->WillDoIOOperation(gDriverRef, dev, 1, kAudioServerPlugInIOOperationWriteMix, &willDo, &inPlace) == noErr && willDo && inPlace, "will do WriteMix in place");
    CHECK(VT->WillDoIOOperation(gDriverRef, dev, 1, kAudioServerPlugInIOOperationConvertMix, &willDo, &inPlace) == noErr && !willDo, "will not do ConvertMix (host converts)");

    Float64 zSample = -1; UInt64 zHost = 0, zSeed = 0;
    CHECK(VT->GetZeroTimeStamp(gDriverRef, dev, 1, &zSample, &zHost, &zSeed) == noErr, "GetZeroTimeStamp succeeds");
    CHECK(fmod(zSample, 16384.0) == 0.0 && zSeed == 1 && zHost > 0, "zero sample time is a multiple of the period (%.0f), seed %llu", zSample, zSeed);
    Float64 s2 = -1; UInt64 h2 = 0; UInt64 seed2 = 0;
    VT->GetZeroTimeStamp(gDriverRef, dev, 1, &s2, &h2, &seed2);
    CHECK(s2 >= zSample && (h2 >= zHost), "successive zero timestamps are monotonic (%.0f -> %.0f)", zSample, s2);

    // IO cycle helper
    AudioServerPlugInIOCycleInfo cycle;
    memset(&cycle, 0, sizeof(cycle));

    const UInt32 frames = 480;
    Float32 writeBuf[480 * 2];
    Float32 readBuf[480 * 2];
    Float64 t = 0;
    // Start at a sample time that fits the ring; use the latest zero timestamp as t0.
    t = s2;

    for (UInt32 i = 0; i < frames; i++) {
        writeBuf[i * 2]     = sinf((float)t * 0.01f + (float)i * 0.05f);
        writeBuf[i * 2 + 1] = -sinf((float)t * 0.01f + (float)i * 0.05f) * 0.5f;
    }
    cycle.mIOCycleCounter = 1;
    cycle.mNominalIOBufferFrameSize = frames;
    cycle.mOutputTime.mSampleTime = t;
    cycle.mInputTime.mSampleTime = t;

    CHECK(VT->BeginIOOperation(gDriverRef, dev, 1, kAudioServerPlugInIOOperationWriteMix, frames, &cycle) == noErr, "BeginIOOperation(WriteMix)");
    CHECK(VT->DoIOOperation(gDriverRef, dev, outStream, 1, kAudioServerPlugInIOOperationWriteMix, frames, &cycle, writeBuf, NULL) == noErr, "WriteMix stores 480 frames");
    CHECK(VT->EndIOOperation(gDriverRef, dev, 1, kAudioServerPlugInIOOperationWriteMix, frames, &cycle) == noErr, "EndIOOperation(WriteMix)");

    memset(readBuf, 0x7f, sizeof(readBuf));
    CHECK(VT->DoIOOperation(gDriverRef, dev, inStream, 1, kAudioServerPlugInIOOperationReadInput, frames, &cycle, readBuf, NULL) == noErr, "ReadInput at the same sample time");
    CHECK(memcmp(readBuf, writeBuf, sizeof(writeBuf)) == 0, "loopback is bit-exact for 480 frames");

    // Next block follows on the timeline.
    t += frames;
    for (UInt32 i = 0; i < frames; i++) { writeBuf[i * 2] = 0.25f + (float)i * 0.001f; writeBuf[i * 2 + 1] = -0.25f; }
    cycle.mIOCycleCounter = 2; cycle.mOutputTime.mSampleTime = t; cycle.mInputTime.mSampleTime = t;
    CHECK(VT->DoIOOperation(gDriverRef, dev, outStream, 1, kAudioServerPlugInIOOperationWriteMix, frames, &cycle, writeBuf, NULL) == noErr, "WriteMix second block");
    CHECK(VT->DoIOOperation(gDriverRef, dev, inStream, 1, kAudioServerPlugInIOOperationReadInput, frames, &cycle, readBuf, NULL) == noErr, "ReadInput second block");
    CHECK(memcmp(readBuf, writeBuf, sizeof(writeBuf)) == 0, "loopback is bit-exact on the following block");
    // The first block is still intact as well.
    Float64 tBack = t - frames;
    cycle.mIOCycleCounter = 3; cycle.mOutputTime.mSampleTime = tBack; cycle.mInputTime.mSampleTime = tBack;
    CHECK(VT->DoIOOperation(gDriverRef, dev, inStream, 1, kAudioServerPlugInIOOperationReadInput, frames, &cycle, readBuf, NULL) == noErr, "ReadInput of the previous block");
    CHECK(readBuf[0] == sinf((float)s2 * 0.01f) && readBuf[2] == sinf((float)s2 * 0.01f + 0.05f), "previous block reads back unchanged");

    // Wrap-around: write a block that straddles the end of the ring.
    const Float64 wrapStart = (Float64)((UInt32)((int64_t)s2) + 65536u - 200u); // 200 frames before the wrap
    for (UInt32 i = 0; i < frames; i++) { writeBuf[i * 2] = 0.5f + (float)i * 0.0005f; writeBuf[i * 2 + 1] = -0.5f - (float)i * 0.0005f; }
    cycle.mIOCycleCounter = 4; cycle.mOutputTime.mSampleTime = wrapStart; cycle.mInputTime.mSampleTime = wrapStart;
    CHECK(VT->DoIOOperation(gDriverRef, dev, outStream, 1, kAudioServerPlugInIOOperationWriteMix, frames, &cycle, writeBuf, NULL) == noErr, "WriteMix across the ring wrap point");
    memset(readBuf, 0, sizeof(readBuf));
    CHECK(VT->DoIOOperation(gDriverRef, dev, inStream, 1, kAudioServerPlugInIOOperationReadInput, frames, &cycle, readBuf, NULL) == noErr, "ReadInput across the ring wrap point");
    CHECK(memcmp(readBuf, writeBuf, sizeof(writeBuf)) == 0, "wrap-around loopback is bit-exact");
    // Read in two halves to exercise a wrapped read offset as well.
    Float32 halfA[200 * 2], halfB[280 * 2];
    Float64 h1 = wrapStart; Float64 h2b = wrapStart + 200;
    cycle.mInputTime.mSampleTime = h1; cycle.mOutputTime.mSampleTime = h1;
    CHECK(VT->DoIOOperation(gDriverRef, dev, inStream, 1, kAudioServerPlugInIOOperationReadInput, 200, &cycle, halfA, NULL) == noErr, "wrapped read part 1 (200 frames)");
    cycle.mInputTime.mSampleTime = h2b; cycle.mOutputTime.mSampleTime = h2b;
    CHECK(VT->DoIOOperation(gDriverRef, dev, inStream, 1, kAudioServerPlugInIOOperationReadInput, 280, &cycle, halfB, NULL) == noErr, "wrapped read part 2 (280 frames)");
    CHECK(memcmp(halfA, writeBuf, sizeof(halfA)) == 0 && memcmp(halfB, writeBuf + 200 * 2, sizeof(halfB)) == 0, "split read of a wrapped block matches the written data");

    // Staleness: read far ahead of the last write -> silence, not old audio.
    const Float64 farAhead = wrapStart + frames + 3000;
    memset(readBuf, 0x55, sizeof(readBuf));
    cycle.mInputTime.mSampleTime = farAhead; cycle.mOutputTime.mSampleTime = farAhead;
    CHECK(VT->DoIOOperation(gDriverRef, dev, inStream, 1, kAudioServerPlugInIOOperationReadInput, frames, &cycle, readBuf, NULL) == noErr, "ReadInput far ahead of the writer");
    bool allZero = true;
    for (UInt32 i = 0; i < frames * 2; i++) if (readBuf[i] != 0.0f) allZero = false;
    CHECK(allZero, "stale reads return silence instead of looping old audio");

    // Wrong stream / operation combinations are rejected.
    CHECK(VT->DoIOOperation(gDriverRef, dev, outStream, 1, kAudioServerPlugInIOOperationReadInput, frames, &cycle, readBuf, NULL) == kAudioHardwareUnsupportedOperationError, "ReadInput on the output stream is rejected");
    CHECK(VT->DoIOOperation(gDriverRef, dev, inStream, 1, kAudioServerPlugInIOOperationWriteMix, frames, &cycle, writeBuf, NULL) == kAudioHardwareUnsupportedOperationError, "WriteMix on the input stream is rejected");
    CHECK(VT->DoIOOperation(gDriverRef, dev, inStream, 1, kAudioServerPlugInIOOperationProcessInput, frames, &cycle, readBuf, NULL) == kAudioHardwareUnsupportedOperationError, "unsupported IO operation is rejected");
    CHECK(VT->DoIOOperation(gDriverRef, 77, inStream, 1, kAudioServerPlugInIOOperationReadInput, frames, &cycle, readBuf, NULL) == kAudioHardwareBadObjectError, "unknown device is rejected");
    CHECK(VT->DoIOOperation(gDriverRef, dev, 99, 1, kAudioServerPlugInIOOperationReadInput, frames, &cycle, readBuf, NULL) == kAudioHardwareUnsupportedOperationError, "unknown stream is rejected");

    // Multiple clients: second StartIO does not reset the timeline.
    CHECK(VT->StartIO(gDriverRef, dev, 2) == noErr, "second client StartIO");
    CHECK(VT->DoIOOperation(gDriverRef, dev, inStream, 2, kAudioServerPlugInIOOperationReadInput, frames, &cycle, readBuf, NULL) == noErr, "read with second client");
    CHECK(VT->StopIO(gDriverRef, dev, 2) == noErr, "second client StopIO");
    CHECK(getU32(dev, kAudioDevicePropertyDeviceIsRunning, kAudioObjectPropertyScopeGlobal, &v) && v == 1, "still running with one client left");
    CHECK(VT->StopIO(gDriverRef, dev, 1) == noErr, "last client StopIO");
    CHECK(VT->StopIO(gDriverRef, dev, 1) == kAudioHardwareIllegalOperationError, "extra StopIO is rejected");
    CHECK(getU32(dev, kAudioDevicePropertyDeviceIsRunning, kAudioObjectPropertyScopeGlobal, &v) && v == 0, "not running after the last StopIO");

    // Restart: nothing written since -> silence.
    CHECK(VT->StartIO(gDriverRef, dev, 1) == noErr, "restart StartIO");
    Float64 zs3 = 0; UInt64 zh3 = 0, zse3 = 0;
    CHECK(VT->GetZeroTimeStamp(gDriverRef, dev, 1, &zs3, &zh3, &zse3) == noErr, "zero timestamp after restart");
    memset(readBuf, 0x33, sizeof(readBuf));
    cycle.mInputTime.mSampleTime = zs3; cycle.mOutputTime.mSampleTime = zs3;
    CHECK(VT->DoIOOperation(gDriverRef, dev, inStream, 1, kAudioServerPlugInIOOperationReadInput, frames, &cycle, readBuf, NULL) == noErr, "read before any write after restart");
    allZero = true;
    for (UInt32 i = 0; i < frames * 2; i++) if (readBuf[i] != 0.0f) allZero = false;
    CHECK(allZero, "fresh IO session starts silent");
    VT->StopIO(gDriverRef, dev, 1);

    // Unsupported dynamic device management.
    CHECK(VT->CreateDevice(gDriverRef, (CFDictionaryRef)&dev, NULL, &dev) == kAudioHardwareUnsupportedOperationError, "CreateDevice is not supported");
    CHECK(VT->PerformDeviceConfigurationChange(gDriverRef, 3, 0, NULL) == kAudioHardwareUnsupportedOperationError, "configuration changes are not supported");

    VT->Release(gDriverRef);
    CFBundleUnloadExecutable(bundle);
    CFRelease(bundle);

    if (gFailures == 0) {
        printf("\nALL DRIVER CHECKS PASSED (%d checks)\n", gChecks);
        return 0;
    }
    fprintf(stderr, "\n%d OF %d DRIVER CHECK(S) FAILED\n", gFailures, gChecks);
    return 1;
}
