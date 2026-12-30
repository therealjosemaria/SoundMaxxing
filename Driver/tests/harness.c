// Loads SoundMaxxing.driver the way coreaudiod does (CFPlugIn) and exercises every object and property
// with a fake host, so problems show up here instead of in the Mac's sound service.
#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static int gChanges = 0, gRateRequests = 0;
static UInt64 gRequestedRate = 0;
static int failures = 0;
#define CHECK(cond, ...) do { if (!(cond)) { failures++; printf("FAIL: "); printf(__VA_ARGS__); printf("\n"); } } while (0)

static OSStatus hostPropertiesChanged(AudioServerPlugInHostRef h, AudioObjectID obj, UInt32 n, const AudioObjectPropertyAddress* a) {
    (void)h;
    gChanges += (int)n;
    for (UInt32 i = 0; i < n; i++) printf("  host: changed obj %u '%.4s'\n", obj, (char*)&(UInt32){CFSwapInt32HostToBig(a[i].mSelector)});
    return 0;
}
static OSStatus hostCopy(AudioServerPlugInHostRef h, CFStringRef k, CFPropertyListRef* d) { (void)h; (void)k; *d = NULL; return 0; }
static OSStatus hostWrite(AudioServerPlugInHostRef h, CFStringRef k, CFPropertyListRef d) { (void)h; (void)k; (void)d; return 0; }
static OSStatus hostDelete(AudioServerPlugInHostRef h, CFStringRef k) { (void)h; (void)k; return 0; }
static OSStatus hostRequest(AudioServerPlugInHostRef h, AudioObjectID dev, UInt64 action, void* info) {
    (void)h; (void)dev; (void)info;
    gRateRequests++;
    gRequestedRate = action;
    printf("  host: config change requested %llu\n", action);
    return 0;
}
static AudioServerPlugInHostInterface gHost = { hostPropertiesChanged, hostCopy, hostWrite, hostDelete, hostRequest };

static AudioServerPlugInDriverRef d;

static void setNumber(AudioObjectID obj, UInt32 sel, double v) {
    CFNumberRef n = CFNumberCreate(NULL, kCFNumberDoubleType, &v);
    AudioObjectPropertyAddress a = { sel, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    OSStatus st = (*d)->SetPropertyData(d, obj, 0, &a, 0, NULL, sizeof(CFNumberRef), &n);
    CHECK(st == 0, "set '%.4s' on %u -> %d", (char*)&(UInt32){CFSwapInt32HostToBig(sel)}, obj, (int)st);
    CFRelease(n);
}

static UInt32 deviceCount(void) {
    AudioObjectPropertyAddress a = { kAudioPlugInPropertyDeviceList, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    UInt32 size = 0;
    (*d)->GetPropertyDataSize(d, kAudioObjectPlugInObject, 0, &a, 0, NULL, &size);
    AudioObjectID ids[4];
    UInt32 out = 0;
    (*d)->GetPropertyData(d, kAudioObjectPlugInObject, 0, &a, 0, NULL, sizeof(ids), &out, ids);
    CHECK(size == out, "device list size %u vs data %u", size, out);
    return out / sizeof(AudioObjectID);
}

// Asks every object for every selector in a long list, in each scope, and checks sizes line up.
static void sweep(void) {
    UInt32 selectors[] = {
        kAudioObjectPropertyBaseClass, kAudioObjectPropertyClass, kAudioObjectPropertyOwner, kAudioObjectPropertyName,
        kAudioObjectPropertyModelName, kAudioObjectPropertyManufacturer, kAudioObjectPropertyElementName,
        kAudioObjectPropertyOwnedObjects, kAudioObjectPropertyCustomPropertyInfoList, kAudioPlugInPropertyBoxList,
        kAudioPlugInPropertyDeviceList, kAudioPlugInPropertyResourceBundle, kAudioDevicePropertyDeviceUID,
        kAudioDevicePropertyModelUID, kAudioDevicePropertyTransportType, kAudioDevicePropertyRelatedDevices,
        kAudioDevicePropertyClockDomain, kAudioDevicePropertyDeviceIsAlive, kAudioDevicePropertyDeviceIsRunning,
        kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioDevicePropertyDeviceCanBeDefaultSystemDevice,
        kAudioDevicePropertyLatency, kAudioDevicePropertyStreams, kAudioObjectPropertyControlList,
        kAudioDevicePropertySafetyOffset, kAudioDevicePropertyNominalSampleRate, kAudioDevicePropertyAvailableNominalSampleRates,
        kAudioDevicePropertyIsHidden, kAudioDevicePropertyPreferredChannelsForStereo, kAudioDevicePropertyPreferredChannelLayout,
        kAudioDevicePropertyZeroTimeStampPeriod, kAudioDevicePropertyIcon, kAudioStreamPropertyIsActive,
        kAudioStreamPropertyDirection, kAudioStreamPropertyTerminalType, kAudioStreamPropertyStartingChannel,
        kAudioStreamPropertyLatency, kAudioStreamPropertyVirtualFormat, kAudioStreamPropertyPhysicalFormat,
        kAudioStreamPropertyAvailableVirtualFormats, kAudioStreamPropertyAvailablePhysicalFormats,
        kAudioControlPropertyScope, kAudioControlPropertyElement, kAudioLevelControlPropertyScalarValue,
        kAudioLevelControlPropertyDecibelValue, kAudioLevelControlPropertyDecibelRange,
        kAudioLevelControlPropertyConvertScalarToDecibels, kAudioLevelControlPropertyConvertDecibelsToScalar,
        kAudioBooleanControlPropertyValue, 'ssac', 'sslt', 'zzzz',
    };
    UInt32 scopes[] = { kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyScopeOutput, kAudioObjectPropertyScopeInput };
    int answered = 0;
    for (AudioObjectID obj = 1; obj <= 7; obj++) {
        for (size_t i = 0; i < sizeof(selectors) / sizeof(*selectors); i++) {
            for (size_t sc = 0; sc < 3; sc++) {
                AudioObjectPropertyAddress a = { selectors[i], scopes[sc], kAudioObjectPropertyElementMain };
                if (!(*d)->HasProperty(d, obj, 0, &a)) continue;
                UInt32 size = 0;
                OSStatus st = (*d)->GetPropertyDataSize(d, obj, 0, &a, 0, NULL, &size);
                CHECK(st == 0, "size of '%.4s' on %u: %d", (char*)&(UInt32){CFSwapInt32HostToBig(a.mSelector)}, obj, (int)st);
                Boolean settable = 0;
                st = (*d)->IsPropertySettable(d, obj, 0, &a, &settable);
                CHECK(st == 0, "settable '%.4s' on %u: %d", (char*)&(UInt32){CFSwapInt32HostToBig(a.mSelector)}, obj, (int)st);
                unsigned char buffer[1024];
                memset(buffer, 0, sizeof(buffer));
                UInt32 out = 0;
                CFStringRef uid = CFSTR("SoundMaxxing_Device");
                const void* qualifier = a.mSelector == kAudioPlugInPropertyTranslateUIDToDevice ? &uid : NULL;
                st = (*d)->GetPropertyData(d, obj, 0, &a, qualifier ? sizeof(uid) : 0, qualifier, size, &out, buffer);
                CHECK(st == 0, "get '%.4s' on %u scope %.4s: %d", (char*)&(UInt32){CFSwapInt32HostToBig(a.mSelector)}, obj,
                      (char*)&(UInt32){CFSwapInt32HostToBig(a.mScope)}, (int)st);
                CHECK(out <= size, "'%.4s' on %u wrote %u > %u", (char*)&(UInt32){CFSwapInt32HostToBig(a.mSelector)}, obj, out, size);
                if (a.mSelector == 'ssac' || a.mSelector == 'sslt' || a.mSelector == kAudioObjectPropertyName
                    || a.mSelector == kAudioObjectPropertyManufacturer || a.mSelector == kAudioDevicePropertyDeviceUID
                    || a.mSelector == kAudioDevicePropertyModelUID || a.mSelector == kAudioPlugInPropertyResourceBundle) {
                    CFTypeRef value = *(CFTypeRef*)buffer;
                    CHECK(value != NULL, "null CF value");
                    if (value && (a.mSelector == 'ssac' || a.mSelector == 'sslt')) CFRelease(value);  // created for the caller
                }
                // A too-small buffer must be refused, not overrun.
                if (size > 0) {
                    st = (*d)->GetPropertyData(d, obj, 0, &a, qualifier ? sizeof(uid) : 0, qualifier, 0, &out, buffer);
                    CHECK(st != 0 || out == 0, "'%.4s' on %u accepted a zero-size buffer and wrote %u",
                          (char*)&(UInt32){CFSwapInt32HostToBig(a.mSelector)}, obj, out);
                }
                answered++;
            }
        }
    }
    printf("  sweep: %d answers\n", answered);
}

static double getLatencyFrames(void) {
    AudioObjectPropertyAddress a = { kAudioDevicePropertyLatency, kAudioObjectPropertyScopeOutput, kAudioObjectPropertyElementMain };
    UInt32 v = 0, out = 0;
    (*d)->GetPropertyData(d, 2, 0, &a, 0, NULL, sizeof(v), &out, &v);
    return v;
}

int main(int argc, char** argv) {
    const char* path = argc > 1 ? argv[1] : "SoundMaxxing.driver";
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8*)path, (CFIndex)strlen(path), true);
    CFPlugInRef plugIn = CFPlugInCreate(NULL, url);
    CHECK(plugIn != NULL, "load");
    CFArrayRef factories = CFPlugInFindFactoriesForPlugInTypeInPlugIn(kAudioServerPlugInTypeUUID, plugIn);
    CHECK(factories && CFArrayGetCount(factories) == 1, "factory");
    void* instance = CFPlugInInstanceCreate(NULL, (CFUUIDRef)CFArrayGetValueAtIndex(factories, 0), kAudioServerPlugInTypeUUID);
    CHECK(instance != NULL, "instance");
    IUnknownVTbl** unknown = (IUnknownVTbl**)instance;
    HRESULT hr = (*unknown)->QueryInterface(unknown, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID), (LPVOID*)&d);
    CHECK(hr == 0 && d != NULL, "query interface");
    if (failures) return 1;
    CHECK((*d)->Initialize(d, &gHost) == 0, "initialize");

    printf("1. Inactive at start\n");
    CHECK(deviceCount() == 0, "a device before SoundMaxxing asked");
    sweep();

    printf("2. SoundMaxxing turns it on\n");
    setNumber(kAudioObjectPlugInObject, 'ssac', 1);
    usleep(200000);
    CHECK(gChanges >= 2, "no device list notification (%d)", gChanges);
    CHECK(deviceCount() == 1, "device didn't appear");
    sweep();

    printf("3. Latency\n");
    setNumber(2, 'sslt', 320);
    CHECK(getLatencyFrames() == 15360, "latency %.0f frames, wanted 15360", getLatencyFrames());
    setNumber(2, 'sslt', 99999);
    CHECK(getLatencyFrames() == 96000, "latency clamp %.0f", getLatencyFrames());
    setNumber(2, 'sslt', 320);

    printf("4. Volume scale matches the Mac's speakers\n");
    {
        AudioObjectPropertyAddress a = { kAudioLevelControlPropertyDecibelValue, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
        Float32 db = -21.5f;
        CHECK((*d)->SetPropertyData(d, 4, 0, &a, 0, NULL, sizeof(db), &db) == 0, "set dB");
        AudioObjectPropertyAddress s = { kAudioLevelControlPropertyScalarValue, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
        Float32 scalar = 0; UInt32 out = 0;
        (*d)->GetPropertyData(d, 4, 0, &s, 0, NULL, sizeof(scalar), &out, &scalar);
        CHECK(scalar > 0.4372f && scalar < 0.4378f, "scalar %f for -21.5 dB (Mac speakers: 0.4375)", scalar);
        AudioObjectPropertyAddress c = { kAudioLevelControlPropertyConvertScalarToDecibels, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
        Float32 v = 0.5f;
        (*d)->GetPropertyData(d, 4, 0, &c, 0, NULL, sizeof(v), &out, &v);
        CHECK(v > -18.61f && v < -18.59f, "0.5 -> %f dB, Mac speakers say -18.60", v);
        AudioObjectPropertyAddress m = { kAudioBooleanControlPropertyValue, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
        UInt32 mute = 1;
        CHECK((*d)->SetPropertyData(d, 5, 0, &m, 0, NULL, sizeof(mute), &mute) == 0, "mute");
        mute = 0;
        (*d)->SetPropertyData(d, 5, 0, &m, 0, NULL, sizeof(mute), &mute);
    }

    printf("5. Clock\n");
    {
        CHECK((*d)->StartIO(d, 2, 0) == 0, "start io");
        Float64 lastSample = -1; UInt64 lastHost = 0, seed = 0;
        UInt64 begin = mach_absolute_time();
        int steps = 0;
        mach_timebase_info_data_t tb; mach_timebase_info(&tb);
        while ((double)(mach_absolute_time() - begin) * tb.numer / tb.denom < 0.8e9) {
            Float64 sample; UInt64 hostTime;
            (*d)->GetZeroTimeStamp(d, 2, 0, &sample, &hostTime, &seed);
            if (sample != lastSample) {
                if (lastSample >= 0) {
                    double ms = (double)(hostTime - lastHost) * tb.numer / tb.denom / 1e6;
                    CHECK(sample - lastSample == 16384, "step %.0f", sample - lastSample);
                    CHECK(ms > 341.0 && ms < 341.5, "period %.3f ms (16384 frames at 48 kHz = 341.33)", ms);
                }
                lastSample = sample; lastHost = hostTime; steps++;
            }
            usleep(1000);
        }
        CHECK(steps >= 3, "only %d periods in 0.8 s", steps);
        Boolean willDo = 0, inPlace = 0;
        (*d)->WillDoIOOperation(d, 2, 0, kAudioServerPlugInIOOperationWriteMix, &willDo, &inPlace);
        CHECK(willDo, "write mix");
        float buffer[512 * 2] = {0};
        AudioServerPlugInIOCycleInfo info; memset(&info, 0, sizeof(info));
        CHECK((*d)->DoIOOperation(d, 2, 3, 0, kAudioServerPlugInIOOperationWriteMix, 512, &info, buffer, NULL) == 0, "do io");
        CHECK((*d)->StopIO(d, 2, 0) == 0, "stop io");
    }

    printf("6. Sample rate change goes through the host\n");
    {
        AudioObjectPropertyAddress a = { kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
        Float64 rate = 44100;
        CHECK((*d)->SetPropertyData(d, 2, 0, &a, 0, NULL, sizeof(rate), &rate) == 0, "set rate");
        usleep(200000);
        CHECK(gRateRequests == 1 && gRequestedRate == 44100, "request %d %llu", gRateRequests, gRequestedRate);
        CHECK((*d)->PerformDeviceConfigurationChange(d, 2, 44100, NULL) == 0, "perform");
        Float64 now = 0; UInt32 out = 0;
        (*d)->GetPropertyData(d, 2, 0, &a, 0, NULL, sizeof(now), &out, &now);
        CHECK(now == 44100, "rate now %f", now);
        CHECK(getLatencyFrames() == 14112, "latency at 44.1 kHz %.0f, wanted 14112", getLatencyFrames());
        rate = 96000;
        CHECK((*d)->SetPropertyData(d, 2, 0, &a, 0, NULL, sizeof(rate), &rate) != 0, "96 kHz accepted");
        (*d)->PerformDeviceConfigurationChange(d, 2, 48000, NULL);
    }

    printf("7. Heartbeats keep it; silence removes it within 5 s\n");
    for (int i = 0; i < 4; i++) { setNumber(kAudioObjectPlugInObject, 'ssac', 1); sleep(1); }
    CHECK(deviceCount() == 1, "removed despite heartbeats");
    int before = gChanges;
    sleep(6);
    CHECK(deviceCount() == 0, "still there 6 s after the last heartbeat");
    CHECK(gChanges > before, "no notification on removal");
    {
        AudioObjectPropertyAddress a = { kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
        CHECK(!(*d)->HasProperty(d, 2, 0, &a), "removed device still answers");
    }

    printf("8. Turned on and off directly\n");
    setNumber(kAudioObjectPlugInObject, 'ssac', 1);
    usleep(100000);
    CHECK(deviceCount() == 1, "didn't come back");
    setNumber(kAudioObjectPlugInObject, 'ssac', 0);
    usleep(100000);
    CHECK(deviceCount() == 0, "didn't go away");

    printf(failures ? "\n%d FAILED\n" : "\nAll passed\n", failures);
    return failures ? 1 : 0;
}
