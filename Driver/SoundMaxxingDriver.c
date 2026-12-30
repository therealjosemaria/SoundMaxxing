// SoundMaxxing's lip-sync output: a sound output called "SoundMaxxing" that plays nothing itself.
//
// While Multi-Speaker plays, the Mac uses it as its output. SoundMaxxing captures every app's sound (as
// it always does) and plays it on every speaker, a shared delay later; this output tells apps that delay
// as its latency, so video players hold the picture back to match, the way they do for Bluetooth
// headphones. Its volume control is what the volume keys move.
//
// It's an AudioServerPlugIn, loaded by macOS's sound service (coreaudiod) from
// /Library/Audio/Plug-Ins/HAL. SoundMaxxing installs it when you turn on lip sync (it asks for your Mac
// password once); uninstalling SoundMaxxing removes it.
//
// Safety: the output exists only while SoundMaxxing says so ('ssac' on the plug-in, refreshed every
// second). If SoundMaxxing stops refreshing it (it quit or crashed), the output goes away within five
// seconds and macOS falls back to another output.
//
// Its volume scale is the Mac's own speakers': -63.5 to 0 dB, with the scalar the square of the position
// (as macOS does for the built-in speakers), so the volume shows the same percentage on screen.
//
// Talking to it (from SoundMaxxing): custom properties holding a CFNumber.
//   'ssac' on the plug-in: 1 = present (and "I'm still here"), 0 = gone.
//   'sslt' on the device:  the latency to report, in milliseconds.

#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreFoundation/CFPlugInCOM.h>
#include <dispatch/dispatch.h>
#include <mach/mach_time.h>
#include <os/log.h>
#include <stddef.h>
#include <pthread.h>
#include <stdbool.h>
#include <math.h>
#include <stdint.h>
#include <string.h>

enum {
    kObjectID_PlugIn = kAudioObjectPlugInObject,
    kObjectID_Device = 2,
    kObjectID_Stream = 3,
    kObjectID_Volume = 4,
    kObjectID_Mute = 5,
};

#define kDeviceUID CFSTR("SoundMaxxing_Device")
#define kDeviceModelUID CFSTR("SoundMaxxing_Model")
#define kRingBufferSize 16384
#define kVolumeMinDb (-63.5f)
#define kWatchdogSeconds 5.0
#define kSelectorActive 0x73736163   /* 'ssac' */
#define kSelectorLatency 0x73736c74  /* 'sslt' */

static pthread_mutex_t gState = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t gIOClock = PTHREAD_MUTEX_INITIALIZER;  // the IO clock only, so property calls never hold up IO
static UInt32 gRefCount = 0;
static AudioServerPlugInHostRef gHost = NULL;
static Float64 gTicksPerSecond = 0;
static Float64 gSampleRate = 48000.0;
static Float64 gHostTicksPerFrame = 0;
static UInt64 gIORunning = 0;
static UInt64 gAnchorHostTime = 0;
static UInt64 gTimeStamps = 0;
static Float32 gVolume = 0.5f;
static bool gMute = false;
static Float64 gLatencyMs = 0;
static bool gActive = false;
static UInt64 gLastHeartbeat = 0;
static dispatch_source_t gWatchdog = NULL;

// MARK: - Interface

static HRESULT SS_QueryInterface(void* inDriver, REFIID inUUID, LPVOID* outInterface);
static ULONG SS_AddRef(void* inDriver);
static ULONG SS_Release(void* inDriver);
static OSStatus SS_Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost);
static OSStatus SS_CreateDevice(AudioServerPlugInDriverRef inDriver, CFDictionaryRef inDescription,
                                const AudioServerPlugInClientInfo* inClientInfo, AudioObjectID* outDeviceObjectID);
static OSStatus SS_DestroyDevice(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID);
static OSStatus SS_AddDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                   const AudioServerPlugInClientInfo* inClientInfo);
static OSStatus SS_RemoveDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                      const AudioServerPlugInClientInfo* inClientInfo);
static OSStatus SS_PerformDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                                    UInt64 inChangeAction, void* inChangeInfo);
static OSStatus SS_AbortDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                                  UInt64 inChangeAction, void* inChangeInfo);
static Boolean SS_HasProperty(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                              const AudioObjectPropertyAddress* inAddress);
static OSStatus SS_IsPropertySettable(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                                      const AudioObjectPropertyAddress* inAddress, Boolean* outIsSettable);
static OSStatus SS_GetPropertyDataSize(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                                       const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize,
                                       const void* inQualifierData, UInt32* outDataSize);
static OSStatus SS_GetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                                   const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize,
                                   const void* inQualifierData, UInt32 inDataSize, UInt32* outDataSize, void* outData);
static OSStatus SS_SetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                                   const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize,
                                   const void* inQualifierData, UInt32 inDataSize, const void* inData);
static OSStatus SS_StartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID);
static OSStatus SS_StopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID);
static OSStatus SS_GetZeroTimeStamp(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID,
                                    Float64* outSampleTime, UInt64* outHostTime, UInt64* outSeed);
static OSStatus SS_WillDoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID,
                                     UInt32 inOperationID, Boolean* outWillDo, Boolean* outWillDoInPlace);
static OSStatus SS_BeginIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID,
                                    UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo);
static OSStatus SS_DoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, AudioObjectID inStreamObjectID,
                                 UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize,
                                 const AudioServerPlugInIOCycleInfo* inIOCycleInfo, void* ioMainBuffer, void* ioSecondaryBuffer);
static OSStatus SS_EndIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID,
                                  UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo);

static AudioServerPlugInDriverInterface gInterface = {
    NULL, SS_QueryInterface, SS_AddRef, SS_Release, SS_Initialize, SS_CreateDevice, SS_DestroyDevice, SS_AddDeviceClient,
    SS_RemoveDeviceClient, SS_PerformDeviceConfigurationChange, SS_AbortDeviceConfigurationChange, SS_HasProperty,
    SS_IsPropertySettable, SS_GetPropertyDataSize, SS_GetPropertyData, SS_SetPropertyData, SS_StartIO, SS_StopIO,
    SS_GetZeroTimeStamp, SS_WillDoIOOperation, SS_BeginIOOperation, SS_DoIOOperation, SS_EndIOOperation
};
static AudioServerPlugInDriverInterface* gInterfacePtr = &gInterface;
static AudioServerPlugInDriverRef gDriverRef = &gInterfacePtr;

// The factory named in Info.plist.
void* SoundMaxxing_Create(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID) {
    (void)inAllocator;
    if (CFEqual(inRequestedTypeUUID, kAudioServerPlugInTypeUUID)) return gDriverRef;
    return NULL;
}

static HRESULT SS_QueryInterface(void* inDriver, REFIID inUUID, LPVOID* outInterface) {
    if (inDriver != gDriverRef || outInterface == NULL) return kAudioHardwareBadObjectError;
    CFUUIDRef requested = CFUUIDCreateFromUUIDBytes(NULL, inUUID);
    HRESULT result = E_NOINTERFACE;
    if (CFEqual(requested, IUnknownUUID) || CFEqual(requested, kAudioServerPlugInDriverInterfaceUUID)) {
        pthread_mutex_lock(&gState);
        ++gRefCount;
        pthread_mutex_unlock(&gState);
        *outInterface = gDriverRef;
        result = 0;
    }
    CFRelease(requested);
    return result;
}

static ULONG SS_AddRef(void* inDriver) {
    if (inDriver != gDriverRef) return 0;
    pthread_mutex_lock(&gState);
    ULONG count = ++gRefCount;
    pthread_mutex_unlock(&gState);
    return count;
}

static ULONG SS_Release(void* inDriver) {
    if (inDriver != gDriverRef) return 0;
    pthread_mutex_lock(&gState);
    if (gRefCount > 0) --gRefCount;
    ULONG count = gRefCount;
    pthread_mutex_unlock(&gState);
    return count;
}

// MARK: - Presence

static bool isActive(void) {
    pthread_mutex_lock(&gState);
    bool active = gActive;
    pthread_mutex_unlock(&gState);
    return active;
}

static void sendDeviceListChanged(void* context) {
    (void)context;
    if (gHost == NULL) return;
    AudioObjectPropertyAddress changed[2] = {
        { kAudioPlugInPropertyDeviceList, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain },
        { kAudioObjectPropertyOwnedObjects, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain },
    };
    gHost->PropertiesChanged(gHost, kObjectID_PlugIn, 2, changed);
}

// Adding or removing the device from inside a property call can deadlock the HAL: tell it from a queue.
static void deviceListChanged(void) {
    os_log(OS_LOG_DEFAULT, "SoundMaxxingDriver: output %{public}s", isActive() ? "shown" : "removed");
    dispatch_async_f(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), NULL, sendDeviceListChanged);
}

static void watchdog(void* context) {
    (void)context;
    bool changed = false;
    pthread_mutex_lock(&gState);
    if (gActive && (Float64)(mach_absolute_time() - gLastHeartbeat) > kWatchdogSeconds * gTicksPerSecond) {
        gActive = false;
        changed = true;
    }
    pthread_mutex_unlock(&gState);
    if (changed) deviceListChanged();
}

static OSStatus SS_Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost) {
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    gHost = inHost;
    mach_timebase_info_data_t timebase;
    mach_timebase_info(&timebase);
    gTicksPerSecond = 1e9 * (Float64)timebase.denom / (Float64)timebase.numer;
    gHostTicksPerFrame = gTicksPerSecond / gSampleRate;
    gWatchdog = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    if (gWatchdog != NULL) {
        dispatch_source_set_timer(gWatchdog, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC, NSEC_PER_SEC / 10);
        dispatch_source_set_event_handler_f(gWatchdog, watchdog);
        dispatch_resume(gWatchdog);
    }
    return 0;
}

static OSStatus SS_CreateDevice(AudioServerPlugInDriverRef inDriver, CFDictionaryRef inDescription,
                                const AudioServerPlugInClientInfo* inClientInfo, AudioObjectID* outDeviceObjectID) {
    (void)inDriver; (void)inDescription; (void)inClientInfo; (void)outDeviceObjectID;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus SS_DestroyDevice(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID) {
    (void)inDriver; (void)inDeviceObjectID;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus SS_AddDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                   const AudioServerPlugInClientInfo* inClientInfo) {
    (void)inClientInfo;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    return 0;
}

static OSStatus SS_RemoveDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                      const AudioServerPlugInClientInfo* inClientInfo) {
    (void)inClientInfo;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    return 0;
}

static OSStatus SS_PerformDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                                    UInt64 inChangeAction, void* inChangeInfo) {
    (void)inChangeInfo;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    if (inChangeAction != 44100 && inChangeAction != 48000) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gState);
    gSampleRate = (Float64)inChangeAction;
    pthread_mutex_unlock(&gState);
    pthread_mutex_lock(&gIOClock);
    gHostTicksPerFrame = gTicksPerSecond / (Float64)inChangeAction;
    pthread_mutex_unlock(&gIOClock);
    return 0;
}

static OSStatus SS_AbortDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                                  UInt64 inChangeAction, void* inChangeInfo) {
    (void)inChangeAction; (void)inChangeInfo;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    return 0;
}

// MARK: - Helpers for properties

// Logs a property the HAL asked for and didn't get (first 200 only), with its name in the clear.
static int gRefusals = 0;
static OSStatus refused(const char* what, AudioObjectID object, const AudioObjectPropertyAddress* address) {
    if (gRefusals < 200 && address != NULL) {
        ++gRefusals;
        char selector[5], scope[5];
        for (int i = 0; i < 4; i++) {
            char c = (char)((address->mSelector >> (24 - 8 * i)) & 0xff);
            char d = (char)((address->mScope >> (24 - 8 * i)) & 0xff);
            selector[i] = (c >= 32 && c < 127) ? c : '?';
            scope[i] = (d >= 32 && d < 127) ? d : '?';
        }
        selector[4] = scope[4] = 0;
        os_log_error(OS_LOG_DEFAULT, "SoundMaxxingDriver: %{public}s refused: object %u '%{public}s' scope '%{public}s' element %u",
                     what, object, selector, scope, address->mElement);
    }
    return kAudioHardwareUnknownPropertyError;
}

static UInt32 stereoLayoutSize(void) {
    return (UInt32)(offsetof(AudioChannelLayout, mChannelDescriptions) + 2 * sizeof(AudioChannelDescription));
}

static AudioStreamBasicDescription streamFormat(Float64 rate) {
    AudioStreamBasicDescription format;
    memset(&format, 0, sizeof(format));
    format.mSampleRate = rate;
    format.mFormatID = kAudioFormatLinearPCM;
    format.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked;
    format.mBytesPerPacket = 8;
    format.mFramesPerPacket = 1;
    format.mBytesPerFrame = 8;
    format.mChannelsPerFrame = 2;
    format.mBitsPerChannel = 32;
    return format;
}

// The Mac's speakers' curve: the scalar is the square of the position along the dB range.
static Float32 dbForScalar(Float32 scalar) {
    if (scalar < 0) scalar = 0;
    if (scalar > 1) scalar = 1;
    return kVolumeMinDb + (0 - kVolumeMinDb) * sqrtf(scalar);
}

static Float32 scalarForDb(Float32 db) {
    if (db < kVolumeMinDb) db = kVolumeMinDb;
    if (db > 0) db = 0;
    Float32 position = (db - kVolumeMinDb) / (0 - kVolumeMinDb);
    return position * position;
}

static bool knownObject(AudioObjectID inObjectID) {
    if (inObjectID == kObjectID_PlugIn) return true;
    if (inObjectID == kObjectID_Device || inObjectID == kObjectID_Stream || inObjectID == kObjectID_Volume || inObjectID == kObjectID_Mute) {
        return isActive();
    }
    return false;
}

static void notify(AudioObjectID object, AudioObjectPropertySelector a, AudioObjectPropertySelector b) {
    if (gHost == NULL) return;
    AudioObjectPropertyAddress changed[2] = {
        { a, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain },
        { b, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain },
    };
    gHost->PropertiesChanged(gHost, object, b == 0 ? 1 : 2, changed);
}

// MARK: - Has / settable

static Boolean SS_HasProperty(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                              const AudioObjectPropertyAddress* inAddress) {
    (void)inClientProcessID;
    if (inDriver != gDriverRef || inAddress == NULL || !knownObject(inObjectID)) return false;
    AudioObjectPropertySelector s = inAddress->mSelector;
    switch (inObjectID) {
    case kObjectID_PlugIn:
        return s == kAudioObjectPropertyBaseClass || s == kAudioObjectPropertyClass || s == kAudioObjectPropertyOwner
            || s == kAudioObjectPropertyManufacturer || s == kAudioObjectPropertyOwnedObjects || s == kAudioPlugInPropertyBoxList
            || s == kAudioPlugInPropertyTranslateUIDToBox || s == kAudioPlugInPropertyDeviceList
            || s == kAudioPlugInPropertyTranslateUIDToDevice || s == kAudioPlugInPropertyResourceBundle
            || s == kAudioObjectPropertyCustomPropertyInfoList || s == kSelectorActive;
    case kObjectID_Device:
        switch (s) {
        case kAudioObjectPropertyBaseClass: case kAudioObjectPropertyClass: case kAudioObjectPropertyOwner:
        case kAudioObjectPropertyName: case kAudioObjectPropertyManufacturer: case kAudioObjectPropertyOwnedObjects:
        case kAudioDevicePropertyDeviceUID: case kAudioDevicePropertyModelUID: case kAudioDevicePropertyTransportType:
        case kAudioDevicePropertyRelatedDevices: case kAudioDevicePropertyClockDomain: case kAudioDevicePropertyDeviceIsAlive:
        case kAudioDevicePropertyDeviceIsRunning: case kAudioObjectPropertyControlList: case kAudioDevicePropertyNominalSampleRate:
        case kAudioDevicePropertyAvailableNominalSampleRates: case kAudioDevicePropertyIsHidden:
        case kAudioDevicePropertyZeroTimeStampPeriod: case kAudioDevicePropertyStreams:
        case kAudioObjectPropertyCustomPropertyInfoList: case kSelectorLatency: case kAudioDevicePropertyIcon:
            return true;
        // Answered in every scope, input too (as in Apple's NullAudio): the HAL asks for both directions.
        case kAudioDevicePropertyDeviceCanBeDefaultDevice: case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
        case kAudioDevicePropertyLatency: case kAudioDevicePropertySafetyOffset: case kAudioDevicePropertyPreferredChannelsForStereo:
        case kAudioDevicePropertyPreferredChannelLayout:
            return true;
        default:
            return false;
        }
    case kObjectID_Stream:
        switch (s) {
        case kAudioObjectPropertyBaseClass: case kAudioObjectPropertyClass: case kAudioObjectPropertyOwner:
        case kAudioObjectPropertyOwnedObjects: case kAudioStreamPropertyIsActive: case kAudioStreamPropertyDirection:
        case kAudioStreamPropertyTerminalType: case kAudioStreamPropertyStartingChannel: case kAudioStreamPropertyLatency:
        case kAudioStreamPropertyVirtualFormat: case kAudioStreamPropertyPhysicalFormat:
        case kAudioStreamPropertyAvailableVirtualFormats: case kAudioStreamPropertyAvailablePhysicalFormats:
            return true;
        default:
            return false;
        }
    case kObjectID_Volume:
        switch (s) {
        case kAudioObjectPropertyBaseClass: case kAudioObjectPropertyClass: case kAudioObjectPropertyOwner:
        case kAudioObjectPropertyOwnedObjects: case kAudioControlPropertyScope: case kAudioControlPropertyElement:
        case kAudioLevelControlPropertyScalarValue: case kAudioLevelControlPropertyDecibelValue:
        case kAudioLevelControlPropertyDecibelRange: case kAudioLevelControlPropertyConvertScalarToDecibels:
        case kAudioLevelControlPropertyConvertDecibelsToScalar:
            return true;
        default:
            return false;
        }
    case kObjectID_Mute:
        switch (s) {
        case kAudioObjectPropertyBaseClass: case kAudioObjectPropertyClass: case kAudioObjectPropertyOwner:
        case kAudioObjectPropertyOwnedObjects: case kAudioControlPropertyScope: case kAudioControlPropertyElement:
        case kAudioBooleanControlPropertyValue:
            return true;
        default:
            return false;
        }
    }
    return false;
}

static OSStatus SS_IsPropertySettable(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                                      const AudioObjectPropertyAddress* inAddress, Boolean* outIsSettable) {
    if (inDriver != gDriverRef || outIsSettable == NULL || inAddress == NULL) return kAudioHardwareIllegalOperationError;
    if (!SS_HasProperty(inDriver, inObjectID, inClientProcessID, inAddress)) return refused("settable", inObjectID, inAddress);
    AudioObjectPropertySelector s = inAddress->mSelector;
    *outIsSettable = (inObjectID == kObjectID_PlugIn && s == kSelectorActive)
        || (inObjectID == kObjectID_Device && (s == kSelectorLatency || s == kAudioDevicePropertyNominalSampleRate))
        || (inObjectID == kObjectID_Volume && (s == kAudioLevelControlPropertyScalarValue || s == kAudioLevelControlPropertyDecibelValue))
        || (inObjectID == kObjectID_Mute && s == kAudioBooleanControlPropertyValue);
    return 0;
}

// MARK: - Sizes

static OSStatus SS_GetPropertyDataSize(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                                       const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize,
                                       const void* inQualifierData, UInt32* outDataSize) {
    (void)inQualifierDataSize; (void)inQualifierData;
    if (inDriver != gDriverRef || outDataSize == NULL || inAddress == NULL) return kAudioHardwareIllegalOperationError;
    if (!SS_HasProperty(inDriver, inObjectID, inClientProcessID, inAddress)) return refused("size", inObjectID, inAddress);
    AudioObjectPropertySelector s = inAddress->mSelector;
    bool active = isActive();
    switch (s) {
    case kAudioObjectPropertyBaseClass: case kAudioObjectPropertyClass:
        *outDataSize = sizeof(AudioClassID); return 0;
    case kAudioObjectPropertyOwner:
        *outDataSize = sizeof(AudioObjectID); return 0;
    case kAudioObjectPropertyName: case kAudioObjectPropertyManufacturer: case kAudioDevicePropertyDeviceUID:
    case kAudioDevicePropertyModelUID: case kAudioPlugInPropertyResourceBundle:
        *outDataSize = sizeof(CFStringRef); return 0;
    case kSelectorActive: case kSelectorLatency:
        *outDataSize = sizeof(CFPropertyListRef); return 0;
    case kAudioObjectPropertyCustomPropertyInfoList:
        *outDataSize = sizeof(AudioServerPlugInCustomPropertyInfo); return 0;
    default:
        break;
    }
    switch (inObjectID) {
    case kObjectID_PlugIn:
        if (s == kAudioObjectPropertyOwnedObjects || s == kAudioPlugInPropertyDeviceList) { *outDataSize = active ? sizeof(AudioObjectID) : 0; return 0; }
        if (s == kAudioPlugInPropertyBoxList) { *outDataSize = 0; return 0; }
        if (s == kAudioPlugInPropertyTranslateUIDToBox || s == kAudioPlugInPropertyTranslateUIDToDevice) { *outDataSize = sizeof(AudioObjectID); return 0; }
        break;
    case kObjectID_Device:
        switch (s) {
        case kAudioObjectPropertyOwnedObjects:
            *outDataSize = (inAddress->mScope == kAudioObjectPropertyScopeInput ? 0 : 3) * sizeof(AudioObjectID); return 0;
        case kAudioDevicePropertyStreams:
            *outDataSize = (inAddress->mScope == kAudioObjectPropertyScopeInput ? 0 : 1) * sizeof(AudioObjectID); return 0;
        case kAudioObjectPropertyControlList:
            *outDataSize = 2 * sizeof(AudioObjectID); return 0;
        case kAudioDevicePropertyRelatedDevices:
            *outDataSize = sizeof(AudioObjectID); return 0;
        case kAudioDevicePropertyTransportType: case kAudioDevicePropertyClockDomain: case kAudioDevicePropertyDeviceIsAlive:
        case kAudioDevicePropertyDeviceIsRunning: case kAudioDevicePropertyDeviceCanBeDefaultDevice:
        case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: case kAudioDevicePropertyLatency:
        case kAudioDevicePropertySafetyOffset: case kAudioDevicePropertyIsHidden: case kAudioDevicePropertyZeroTimeStampPeriod:
            *outDataSize = sizeof(UInt32); return 0;
        case kAudioDevicePropertyNominalSampleRate:
            *outDataSize = sizeof(Float64); return 0;
        case kAudioDevicePropertyAvailableNominalSampleRates:
            *outDataSize = 2 * sizeof(AudioValueRange); return 0;
        case kAudioDevicePropertyPreferredChannelsForStereo:
            *outDataSize = 2 * sizeof(UInt32); return 0;
        case kAudioDevicePropertyPreferredChannelLayout:
            *outDataSize = stereoLayoutSize(); return 0;
        case kAudioDevicePropertyIcon:
            *outDataSize = sizeof(CFURLRef); return 0;
        }
        break;
    case kObjectID_Stream:
        switch (s) {
        case kAudioObjectPropertyOwnedObjects: *outDataSize = 0; return 0;
        case kAudioStreamPropertyIsActive: case kAudioStreamPropertyDirection: case kAudioStreamPropertyTerminalType:
        case kAudioStreamPropertyStartingChannel: case kAudioStreamPropertyLatency:
            *outDataSize = sizeof(UInt32); return 0;
        case kAudioStreamPropertyVirtualFormat: case kAudioStreamPropertyPhysicalFormat:
            *outDataSize = sizeof(AudioStreamBasicDescription); return 0;
        case kAudioStreamPropertyAvailableVirtualFormats: case kAudioStreamPropertyAvailablePhysicalFormats:
            *outDataSize = 2 * sizeof(AudioStreamRangedDescription); return 0;
        }
        break;
    case kObjectID_Volume:
        switch (s) {
        case kAudioObjectPropertyOwnedObjects: *outDataSize = 0; return 0;
        case kAudioControlPropertyScope: *outDataSize = sizeof(AudioObjectPropertyScope); return 0;
        case kAudioControlPropertyElement: *outDataSize = sizeof(AudioObjectPropertyElement); return 0;
        case kAudioLevelControlPropertyScalarValue: case kAudioLevelControlPropertyDecibelValue:
        case kAudioLevelControlPropertyConvertScalarToDecibels: case kAudioLevelControlPropertyConvertDecibelsToScalar:
            *outDataSize = sizeof(Float32); return 0;
        case kAudioLevelControlPropertyDecibelRange: *outDataSize = sizeof(AudioValueRange); return 0;
        }
        break;
    case kObjectID_Mute:
        switch (s) {
        case kAudioObjectPropertyOwnedObjects: *outDataSize = 0; return 0;
        case kAudioControlPropertyScope: *outDataSize = sizeof(AudioObjectPropertyScope); return 0;
        case kAudioControlPropertyElement: *outDataSize = sizeof(AudioObjectPropertyElement); return 0;
        case kAudioBooleanControlPropertyValue: *outDataSize = sizeof(UInt32); return 0;
        }
        break;
    }
    return refused("size", inObjectID, inAddress);
}

// MARK: - Get

#define NEED(size) do { if (inDataSize < (size)) return kAudioHardwareBadPropertySizeError; *outDataSize = (size); } while (0)

static OSStatus SS_GetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                                   const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize,
                                   const void* inQualifierData, UInt32 inDataSize, UInt32* outDataSize, void* outData) {
    if (inDriver != gDriverRef || outDataSize == NULL || outData == NULL || inAddress == NULL) return kAudioHardwareIllegalOperationError;
    if (!SS_HasProperty(inDriver, inObjectID, inClientProcessID, inAddress)) return refused("get", inObjectID, inAddress);
    AudioObjectPropertySelector s = inAddress->mSelector;
    bool output = inAddress->mScope != kAudioObjectPropertyScopeInput;
    pthread_mutex_lock(&gState);
    bool active = gActive;
    Float64 rate = gSampleRate;
    Float32 volume = gVolume;
    bool mute = gMute;
    Float64 latencyMs = gLatencyMs;
    pthread_mutex_unlock(&gState);
    pthread_mutex_lock(&gIOClock);
    UInt64 running = gIORunning;
    pthread_mutex_unlock(&gIOClock);

    switch (inObjectID) {
    case kObjectID_PlugIn:
        switch (s) {
        case kAudioObjectPropertyBaseClass: NEED(sizeof(AudioClassID)); *(AudioClassID*)outData = kAudioObjectClassID; return 0;
        case kAudioObjectPropertyClass: NEED(sizeof(AudioClassID)); *(AudioClassID*)outData = kAudioPlugInClassID; return 0;
        case kAudioObjectPropertyOwner: NEED(sizeof(AudioObjectID)); *(AudioObjectID*)outData = kAudioObjectUnknown; return 0;
        case kAudioObjectPropertyManufacturer: NEED(sizeof(CFStringRef)); *(CFStringRef*)outData = CFSTR("SoundMaxxing"); return 0;
        case kAudioObjectPropertyOwnedObjects: case kAudioPlugInPropertyDeviceList:
            if (active && inDataSize >= sizeof(AudioObjectID)) {
                *(AudioObjectID*)outData = kObjectID_Device;
                *outDataSize = sizeof(AudioObjectID);
            } else {
                *outDataSize = 0;
            }
            return 0;
        case kAudioPlugInPropertyBoxList: *outDataSize = 0; return 0;
        case kAudioPlugInPropertyTranslateUIDToBox: NEED(sizeof(AudioObjectID)); *(AudioObjectID*)outData = kAudioObjectUnknown; return 0;
        case kAudioPlugInPropertyTranslateUIDToDevice: {
            NEED(sizeof(AudioObjectID));
            CFStringRef uid = (inQualifierDataSize == sizeof(CFStringRef) && inQualifierData != NULL) ? *(const CFStringRef*)inQualifierData : NULL;
            *(AudioObjectID*)outData = (active && uid != NULL && CFStringCompare(uid, kDeviceUID, 0) == kCFCompareEqualTo) ? kObjectID_Device : kAudioObjectUnknown;
            return 0;
        }
        case kAudioPlugInPropertyResourceBundle: NEED(sizeof(CFStringRef)); *(CFStringRef*)outData = CFSTR(""); return 0;
        case kAudioObjectPropertyCustomPropertyInfoList: {
            NEED(sizeof(AudioServerPlugInCustomPropertyInfo));
            AudioServerPlugInCustomPropertyInfo* info = (AudioServerPlugInCustomPropertyInfo*)outData;
            info->mSelector = kSelectorActive;
            info->mPropertyDataType = kAudioServerPlugInCustomPropertyDataTypeCFPropertyList;
            info->mQualifierDataType = kAudioServerPlugInCustomPropertyDataTypeNone;
            return 0;
        }
        case kSelectorActive: {
            NEED(sizeof(CFPropertyListRef));
            int value = active ? 1 : 0;
            *(CFPropertyListRef*)outData = CFNumberCreate(NULL, kCFNumberIntType, &value);
            return 0;
        }
        }
        break;

    case kObjectID_Device:
        switch (s) {
        case kAudioObjectPropertyBaseClass: NEED(sizeof(AudioClassID)); *(AudioClassID*)outData = kAudioObjectClassID; return 0;
        case kAudioObjectPropertyClass: NEED(sizeof(AudioClassID)); *(AudioClassID*)outData = kAudioDeviceClassID; return 0;
        case kAudioObjectPropertyOwner: NEED(sizeof(AudioObjectID)); *(AudioObjectID*)outData = kObjectID_PlugIn; return 0;
        case kAudioObjectPropertyName: NEED(sizeof(CFStringRef)); *(CFStringRef*)outData = CFSTR("SoundMaxxing"); return 0;
        case kAudioObjectPropertyManufacturer: NEED(sizeof(CFStringRef)); *(CFStringRef*)outData = CFSTR("SoundMaxxing"); return 0;
        case kAudioDevicePropertyDeviceUID: NEED(sizeof(CFStringRef)); *(CFStringRef*)outData = kDeviceUID; return 0;
        case kAudioDevicePropertyModelUID: NEED(sizeof(CFStringRef)); *(CFStringRef*)outData = kDeviceModelUID; return 0;
        case kAudioObjectPropertyOwnedObjects: {
            AudioObjectID objects[3] = { kObjectID_Stream, kObjectID_Volume, kObjectID_Mute };
            UInt32 count = output ? 3 : 0;
            if (inDataSize / sizeof(AudioObjectID) < count) count = inDataSize / sizeof(AudioObjectID);
            memcpy(outData, objects, count * sizeof(AudioObjectID));
            *outDataSize = count * sizeof(AudioObjectID);
            return 0;
        }
        case kAudioDevicePropertyStreams: {
            UInt32 count = (output && inDataSize >= sizeof(AudioObjectID)) ? 1 : 0;
            if (count) *(AudioObjectID*)outData = kObjectID_Stream;
            *outDataSize = count * sizeof(AudioObjectID);
            return 0;
        }
        case kAudioObjectPropertyControlList: {
            AudioObjectID controls[2] = { kObjectID_Volume, kObjectID_Mute };
            UInt32 count = 2;
            if (inDataSize / sizeof(AudioObjectID) < count) count = inDataSize / sizeof(AudioObjectID);
            memcpy(outData, controls, count * sizeof(AudioObjectID));
            *outDataSize = count * sizeof(AudioObjectID);
            return 0;
        }
        case kAudioDevicePropertyRelatedDevices: NEED(sizeof(AudioObjectID)); *(AudioObjectID*)outData = kObjectID_Device; return 0;
        case kAudioDevicePropertyTransportType: NEED(sizeof(UInt32)); *(UInt32*)outData = kAudioDeviceTransportTypeVirtual; return 0;
        case kAudioDevicePropertyClockDomain: NEED(sizeof(UInt32)); *(UInt32*)outData = 0; return 0;
        case kAudioDevicePropertyDeviceIsAlive: NEED(sizeof(UInt32)); *(UInt32*)outData = active ? 1 : 0; return 0;
        case kAudioDevicePropertyDeviceIsRunning: NEED(sizeof(UInt32)); *(UInt32*)outData = running > 0 ? 1 : 0; return 0;
        case kAudioDevicePropertyDeviceCanBeDefaultDevice: NEED(sizeof(UInt32)); *(UInt32*)outData = output ? 1 : 0; return 0;
        case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: NEED(sizeof(UInt32)); *(UInt32*)outData = 0; return 0;
        case kAudioDevicePropertyLatency:
            NEED(sizeof(UInt32));
            *(UInt32*)outData = output ? (UInt32)(latencyMs * rate / 1000.0 + 0.5) : 0;
            return 0;
        case kAudioDevicePropertySafetyOffset: NEED(sizeof(UInt32)); *(UInt32*)outData = 0; return 0;
        case kAudioDevicePropertyNominalSampleRate: NEED(sizeof(Float64)); *(Float64*)outData = rate; return 0;
        case kAudioDevicePropertyAvailableNominalSampleRates: {
            AudioValueRange rates[2] = { { 44100, 44100 }, { 48000, 48000 } };
            UInt32 count = 2;
            if (inDataSize / sizeof(AudioValueRange) < count) count = inDataSize / sizeof(AudioValueRange);
            memcpy(outData, rates, count * sizeof(AudioValueRange));
            *outDataSize = count * sizeof(AudioValueRange);
            return 0;
        }
        case kAudioDevicePropertyIsHidden: NEED(sizeof(UInt32)); *(UInt32*)outData = 0; return 0;
        case kAudioDevicePropertyZeroTimeStampPeriod: NEED(sizeof(UInt32)); *(UInt32*)outData = kRingBufferSize; return 0;
        case kAudioDevicePropertyPreferredChannelsForStereo: {
            NEED(2 * sizeof(UInt32));
            ((UInt32*)outData)[0] = 1;
            ((UInt32*)outData)[1] = 2;
            return 0;
        }
        case kAudioDevicePropertyPreferredChannelLayout: {
            NEED(stereoLayoutSize());
            AudioChannelLayout* layout = (AudioChannelLayout*)outData;
            memset(layout, 0, stereoLayoutSize());
            layout->mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions;
            layout->mNumberChannelDescriptions = 2;
            layout->mChannelDescriptions[0].mChannelLabel = kAudioChannelLabel_Left;
            layout->mChannelDescriptions[1].mChannelLabel = kAudioChannelLabel_Right;
            return 0;
        }
        case kAudioDevicePropertyIcon: {
            // macOS's own speaker icon (always there, and readable by the apps that show it).
            NEED(sizeof(CFURLRef));
            *(CFURLRef*)outData = CFURLCreateWithFileSystemPath(
                NULL, CFSTR("/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/GenericSpeaker.icns"),
                kCFURLPOSIXPathStyle, false);  // the caller releases it
            return 0;
        }
        case kAudioObjectPropertyCustomPropertyInfoList: {
            NEED(sizeof(AudioServerPlugInCustomPropertyInfo));
            AudioServerPlugInCustomPropertyInfo* info = (AudioServerPlugInCustomPropertyInfo*)outData;
            info->mSelector = kSelectorLatency;
            info->mPropertyDataType = kAudioServerPlugInCustomPropertyDataTypeCFPropertyList;
            info->mQualifierDataType = kAudioServerPlugInCustomPropertyDataTypeNone;
            return 0;
        }
        case kSelectorLatency: {
            NEED(sizeof(CFPropertyListRef));
            *(CFPropertyListRef*)outData = CFNumberCreate(NULL, kCFNumberFloat64Type, &latencyMs);
            return 0;
        }
        }
        break;

    case kObjectID_Stream:
        switch (s) {
        case kAudioObjectPropertyBaseClass: NEED(sizeof(AudioClassID)); *(AudioClassID*)outData = kAudioObjectClassID; return 0;
        case kAudioObjectPropertyClass: NEED(sizeof(AudioClassID)); *(AudioClassID*)outData = kAudioStreamClassID; return 0;
        case kAudioObjectPropertyOwner: NEED(sizeof(AudioObjectID)); *(AudioObjectID*)outData = kObjectID_Device; return 0;
        case kAudioObjectPropertyOwnedObjects: *outDataSize = 0; return 0;
        case kAudioStreamPropertyIsActive: NEED(sizeof(UInt32)); *(UInt32*)outData = 1; return 0;
        case kAudioStreamPropertyDirection: NEED(sizeof(UInt32)); *(UInt32*)outData = 0; return 0;
        case kAudioStreamPropertyTerminalType: NEED(sizeof(UInt32)); *(UInt32*)outData = kAudioStreamTerminalTypeSpeaker; return 0;
        case kAudioStreamPropertyStartingChannel: NEED(sizeof(UInt32)); *(UInt32*)outData = 1; return 0;
        case kAudioStreamPropertyLatency: NEED(sizeof(UInt32)); *(UInt32*)outData = 0; return 0;
        case kAudioStreamPropertyVirtualFormat: case kAudioStreamPropertyPhysicalFormat:
            NEED(sizeof(AudioStreamBasicDescription));
            *(AudioStreamBasicDescription*)outData = streamFormat(rate);
            return 0;
        case kAudioStreamPropertyAvailableVirtualFormats: case kAudioStreamPropertyAvailablePhysicalFormats: {
            AudioStreamRangedDescription formats[2];
            formats[0].mFormat = streamFormat(44100);
            formats[0].mSampleRateRange.mMinimum = formats[0].mSampleRateRange.mMaximum = 44100;
            formats[1].mFormat = streamFormat(48000);
            formats[1].mSampleRateRange.mMinimum = formats[1].mSampleRateRange.mMaximum = 48000;
            UInt32 count = 2;
            if (inDataSize / sizeof(AudioStreamRangedDescription) < count) count = inDataSize / sizeof(AudioStreamRangedDescription);
            memcpy(outData, formats, count * sizeof(AudioStreamRangedDescription));
            *outDataSize = count * sizeof(AudioStreamRangedDescription);
            return 0;
        }
        }
        break;

    case kObjectID_Volume:
        switch (s) {
        case kAudioObjectPropertyBaseClass: NEED(sizeof(AudioClassID)); *(AudioClassID*)outData = kAudioLevelControlClassID; return 0;
        case kAudioObjectPropertyClass: NEED(sizeof(AudioClassID)); *(AudioClassID*)outData = kAudioVolumeControlClassID; return 0;
        case kAudioObjectPropertyOwner: NEED(sizeof(AudioObjectID)); *(AudioObjectID*)outData = kObjectID_Device; return 0;
        case kAudioObjectPropertyOwnedObjects: *outDataSize = 0; return 0;
        case kAudioControlPropertyScope: NEED(sizeof(AudioObjectPropertyScope)); *(AudioObjectPropertyScope*)outData = kAudioObjectPropertyScopeOutput; return 0;
        case kAudioControlPropertyElement: NEED(sizeof(AudioObjectPropertyElement)); *(AudioObjectPropertyElement*)outData = kAudioObjectPropertyElementMain; return 0;
        case kAudioLevelControlPropertyScalarValue: NEED(sizeof(Float32)); *(Float32*)outData = volume; return 0;
        case kAudioLevelControlPropertyDecibelValue: NEED(sizeof(Float32)); *(Float32*)outData = dbForScalar(volume); return 0;
        case kAudioLevelControlPropertyDecibelRange: {
            NEED(sizeof(AudioValueRange));
            ((AudioValueRange*)outData)->mMinimum = kVolumeMinDb;
            ((AudioValueRange*)outData)->mMaximum = 0;
            return 0;
        }
        case kAudioLevelControlPropertyConvertScalarToDecibels:
            NEED(sizeof(Float32)); *(Float32*)outData = dbForScalar(*(Float32*)outData); return 0;
        case kAudioLevelControlPropertyConvertDecibelsToScalar:
            NEED(sizeof(Float32)); *(Float32*)outData = scalarForDb(*(Float32*)outData); return 0;
        }
        break;

    case kObjectID_Mute:
        switch (s) {
        case kAudioObjectPropertyBaseClass: NEED(sizeof(AudioClassID)); *(AudioClassID*)outData = kAudioBooleanControlClassID; return 0;
        case kAudioObjectPropertyClass: NEED(sizeof(AudioClassID)); *(AudioClassID*)outData = kAudioMuteControlClassID; return 0;
        case kAudioObjectPropertyOwner: NEED(sizeof(AudioObjectID)); *(AudioObjectID*)outData = kObjectID_Device; return 0;
        case kAudioObjectPropertyOwnedObjects: *outDataSize = 0; return 0;
        case kAudioControlPropertyScope: NEED(sizeof(AudioObjectPropertyScope)); *(AudioObjectPropertyScope*)outData = kAudioObjectPropertyScopeOutput; return 0;
        case kAudioControlPropertyElement: NEED(sizeof(AudioObjectPropertyElement)); *(AudioObjectPropertyElement*)outData = kAudioObjectPropertyElementMain; return 0;
        case kAudioBooleanControlPropertyValue: NEED(sizeof(UInt32)); *(UInt32*)outData = mute ? 1 : 0; return 0;
        }
        break;
    }
    return refused("get", inObjectID, inAddress);
}

// MARK: - Set

// Asked from a queue, as in Apple's NullAudio sample: the HAL calls back to make the change.
static void requestRate(void* context) {
    if (gHost != NULL) gHost->RequestDeviceConfigurationChange(gHost, kObjectID_Device, (UInt64)(uintptr_t)context, NULL);
}

static bool numberValue(UInt32 inDataSize, const void* inData, Float64* value) {
    if (inDataSize < sizeof(CFPropertyListRef) || inData == NULL) return false;
    CFPropertyListRef list = *(const CFPropertyListRef*)inData;
    if (list == NULL || CFGetTypeID(list) != CFNumberGetTypeID()) return false;
    return CFNumberGetValue((CFNumberRef)list, kCFNumberFloat64Type, value);
}

static OSStatus SS_SetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                                   const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize,
                                   const void* inQualifierData, UInt32 inDataSize, const void* inData) {
    (void)inQualifierDataSize; (void)inQualifierData;
    if (inDriver != gDriverRef || inAddress == NULL || inData == NULL) return kAudioHardwareIllegalOperationError;
    Boolean settable = false;
    OSStatus status = SS_IsPropertySettable(inDriver, inObjectID, inClientProcessID, inAddress, &settable);
    if (status != 0) return status;
    if (!settable) return kAudioHardwareIllegalOperationError;
    AudioObjectPropertySelector s = inAddress->mSelector;

    if (inObjectID == kObjectID_PlugIn && s == kSelectorActive) {
        Float64 value = 0;
        if (!numberValue(inDataSize, inData, &value)) return kAudioHardwareBadPropertySizeError;
        pthread_mutex_lock(&gState);
        bool was = gActive;
        gActive = value != 0;
        gLastHeartbeat = mach_absolute_time();
        bool changed = was != gActive;
        pthread_mutex_unlock(&gState);
        if (changed) deviceListChanged();
        return 0;
    }
    if (inObjectID == kObjectID_Device && s == kSelectorLatency) {
        Float64 value = 0;
        if (!numberValue(inDataSize, inData, &value)) return kAudioHardwareBadPropertySizeError;
        if (value < 0) value = 0;
        if (value > 2000) value = 2000;
        pthread_mutex_lock(&gState);
        bool changed = gLatencyMs != value;
        gLatencyMs = value;
        pthread_mutex_unlock(&gState);
        if (changed && gHost != NULL) {
            AudioObjectPropertyAddress latency[2] = {
                { kAudioDevicePropertyLatency, kAudioObjectPropertyScopeOutput, kAudioObjectPropertyElementMain },
                { kAudioDevicePropertyLatency, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain },
            };
            gHost->PropertiesChanged(gHost, kObjectID_Device, 2, latency);
        }
        return 0;
    }
    if (inObjectID == kObjectID_Device && s == kAudioDevicePropertyNominalSampleRate) {
        if (inDataSize < sizeof(Float64)) return kAudioHardwareBadPropertySizeError;
        Float64 rate = *(const Float64*)inData;
        if (rate != 44100 && rate != 48000) return kAudioDeviceUnsupportedFormatError;
        pthread_mutex_lock(&gState);
        bool same = rate == gSampleRate;
        pthread_mutex_unlock(&gState);
        if (!same) dispatch_async_f(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), (void*)(uintptr_t)rate, requestRate);
        return 0;
    }
    if (inObjectID == kObjectID_Volume) {
        if (inDataSize < sizeof(Float32)) return kAudioHardwareBadPropertySizeError;
        Float32 value = *(const Float32*)inData;
        Float32 scalar = s == kAudioLevelControlPropertyDecibelValue ? scalarForDb(value) : (value < 0 ? 0 : value > 1 ? 1 : value);
        pthread_mutex_lock(&gState);
        bool changed = scalar != gVolume;
        gVolume = scalar;
        pthread_mutex_unlock(&gState);
        if (changed) notify(kObjectID_Volume, kAudioLevelControlPropertyScalarValue, kAudioLevelControlPropertyDecibelValue);
        return 0;
    }
    if (inObjectID == kObjectID_Mute) {
        if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
        bool value = *(const UInt32*)inData != 0;
        pthread_mutex_lock(&gState);
        bool changed = value != gMute;
        gMute = value;
        pthread_mutex_unlock(&gState);
        if (changed) notify(kObjectID_Mute, kAudioBooleanControlPropertyValue, 0);
        return 0;
    }
    return kAudioHardwareUnknownPropertyError;
}

// MARK: - IO (it plays nothing; SoundMaxxing captures the apps' sound itself)

static OSStatus SS_StartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    (void)inClientID;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gIOClock);
    if (gIORunning == 0) {
        gTimeStamps = 0;
        gAnchorHostTime = mach_absolute_time();
    }
    ++gIORunning;
    pthread_mutex_unlock(&gIOClock);
    return 0;
}

static OSStatus SS_StopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    (void)inClientID;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gIOClock);
    if (gIORunning > 0) --gIORunning;
    pthread_mutex_unlock(&gIOClock);
    return 0;
}

static OSStatus SS_GetZeroTimeStamp(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID,
                                    Float64* outSampleTime, UInt64* outHostTime, UInt64* outSeed) {
    (void)inClientID;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gIOClock);
    Float64 ticksPerRing = gHostTicksPerFrame * (Float64)kRingBufferSize;
    UInt64 now = mach_absolute_time();
    UInt64 next = gAnchorHostTime + (UInt64)((Float64)(gTimeStamps + 1) * ticksPerRing);
    if (next <= now) ++gTimeStamps;
    *outSampleTime = (Float64)(gTimeStamps * kRingBufferSize);
    *outHostTime = gAnchorHostTime + (UInt64)((Float64)gTimeStamps * ticksPerRing);
    *outSeed = 1;
    pthread_mutex_unlock(&gIOClock);
    return 0;
}

static OSStatus SS_WillDoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID,
                                     UInt32 inOperationID, Boolean* outWillDo, Boolean* outWillDoInPlace) {
    (void)inClientID;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    if (outWillDo) *outWillDo = inOperationID == kAudioServerPlugInIOOperationWriteMix;
    if (outWillDoInPlace) *outWillDoInPlace = true;
    return 0;
}

static OSStatus SS_BeginIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID,
                                    UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo) {
    (void)inClientID; (void)inOperationID; (void)inIOBufferFrameSize; (void)inIOCycleInfo;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    return 0;
}

static OSStatus SS_DoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, AudioObjectID inStreamObjectID,
                                 UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize,
                                 const AudioServerPlugInIOCycleInfo* inIOCycleInfo, void* ioMainBuffer, void* ioSecondaryBuffer) {
    (void)inStreamObjectID; (void)inClientID; (void)inOperationID; (void)inIOBufferFrameSize; (void)inIOCycleInfo;
    (void)ioMainBuffer; (void)ioSecondaryBuffer;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    return 0;
}

static OSStatus SS_EndIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID,
                                  UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo) {
    (void)inClientID; (void)inOperationID; (void)inIOBufferFrameSize; (void)inIOCycleInfo;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    return 0;
}
