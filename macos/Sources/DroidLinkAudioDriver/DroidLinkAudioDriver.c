/*
 * DroidLinkAudioDriver.c
 *
 * Self-contained macOS CoreAudio HAL AudioServerPlugIn driver registering
 * "DroidLink Virtual Mic" directly in macOS Sound Input settings without BlackHole.
 *
 * Receives real-time 48 kHz Float32 PCM audio from DroidLink.app via the lock-free
 * shared-memory ring buffer defined in DroidLinkAudioSharedRing.h.
 */

#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include <math.h>

#include "DroidLinkAudioSharedRing.h"

#define kPlugIn_BundleID              "com.droidlink.audio.driver"
#define kDevice_UID                   "com.droidlink.audio.virtualmic.device"
#define kDevice_ModelUID              "com.droidlink.audio.virtualmic.model"
#define kDevice_Name                  "DroidLink Virtual Mic"
#define kDevice_Manufacturer          "DroidLink"
#define kStream_Input_Name            "DroidLink Android Mic Input"

enum {
    kObjectID_PlugIn              = kAudioObjectPlugInObject,
    kObjectID_Device              = 2,
    kObjectID_Stream_Input        = 3,
    kObjectID_Volume_Input_Master = 4,
    kObjectID_Mute_Input_Master   = 5
};

#define kSampleRate               48000.0
#define kRingBufferFrameSize      16384u
#define kDeviceLatencyFrames      0u
#define kDeviceSafetyOffsetFrames 128u
#define kVolumeMinDB              (-96.0f)
#define kVolumeMaxDB              0.0f

typedef struct DroidLinkDriverState {
    AudioServerPlugInDriverInterface* vtable;
    _Atomic uint32_t refCount;
    AudioServerPlugInHostRef host;

    pthread_mutex_t stateLock;
    uint32_t ioClientCount;
    Float64 hostTicksPerFrame;
    uint64_t anchorHostTime;
    uint64_t numberTimeStamps;

    Float32 inputVolumeScalar;
    bool inputMuted;

    int shmFd;
    DroidLinkMicSharedRing* shmRing;
    uint64_t localReadFrameIdx;
} DroidLinkDriverState;

static DroidLinkDriverState gDriverState;
static bool gDriverInitialized = false;

/* MARK: - Shared Memory Ring Buffer Helpers */

static void DroidLink_EnsureShmMapped(DroidLinkDriverState* st) {
    if (st->shmRing != NULL) {
        if (st->shmRing->magic == DROIDLINK_MIC_RING_MAGIC &&
            st->shmRing->version == DROIDLINK_MIC_RING_VERSION) {
            return;
        }
        munmap(st->shmRing, sizeof(DroidLinkMicSharedRing));
        st->shmRing = NULL;
        if (st->shmFd >= 0) {
            close(st->shmFd);
            st->shmFd = -1;
        }
    }

    int fd = open(DROIDLINK_MIC_SHM_PATH, O_RDWR);
    if (fd < 0) {
        return;
    }

    struct stat sb;
    if (fstat(fd, &sb) != 0 || sb.st_size < 0 || (size_t)sb.st_size < sizeof(DroidLinkMicSharedRing)) {
        close(fd);
        return;
    }

    void* ptr = mmap(NULL, sizeof(DroidLinkMicSharedRing), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (ptr == MAP_FAILED) {
        close(fd);
        return;
    }

    DroidLinkMicSharedRing* ring = (DroidLinkMicSharedRing*)ptr;
    if (ring->magic != DROIDLINK_MIC_RING_MAGIC || ring->version != DROIDLINK_MIC_RING_VERSION) {
        munmap(ptr, sizeof(DroidLinkMicSharedRing));
        close(fd);
        return;
    }

    st->shmFd = fd;
    st->shmRing = ring;
    st->localReadFrameIdx = atomic_load_explicit(&ring->writeFrameIdx, memory_order_acquire);
}

/*
 * Unity-gain soft-limiter with NaN/Inf sanitization.
 * Passes samples within [-0.85, +0.85] at pure unity gain (0 dB change) and smoothly
 * saturates peaks above 0.85 via tanhf toward +-0.985 to prevent digital clipping.
 */
static inline Float32 DroidLink_SoftLimitSample(Float32 sample) {
    if (!isfinite(sample)) {
        return 0.0f;
    }
    const Float32 knee = 0.85f;
    const Float32 headroom = 0.135f;
    Float32 absVal = fabsf(sample);
    if (absVal <= knee) {
        return sample;
    }
    Float32 limited = knee + headroom * tanhf((absVal - knee) / headroom);
    return (sample < 0.0f) ? -limited : limited;
}

static void DroidLink_ReadInputFrames(DroidLinkDriverState* st, UInt32 frameCount, Float32* outBuffer) {
    const size_t totalSamples = (size_t)frameCount * DROIDLINK_MIC_CHANNELS;

    if (st->inputMuted) {
        memset(outBuffer, 0, totalSamples * sizeof(Float32));
        return;
    }

    if (st->shmRing == NULL) {
        DroidLink_EnsureShmMapped(st);
    }

    DroidLinkMicSharedRing* ring = st->shmRing;
    if (ring == NULL) {
        memset(outBuffer, 0, totalSamples * sizeof(Float32));
        return;
    }

    uint32_t streaming = atomic_load_explicit(&ring->isStreaming, memory_order_acquire);
    if (streaming == 0) {
        memset(outBuffer, 0, totalSamples * sizeof(Float32));
        st->localReadFrameIdx = atomic_load_explicit(&ring->writeFrameIdx, memory_order_acquire);
        atomic_store_explicit(&ring->readFrameIdx, st->localReadFrameIdx, memory_order_release);
        return;
    }

    uint64_t writeIdx = atomic_load_explicit(&ring->writeFrameIdx, memory_order_acquire);
    uint64_t readIdx = st->localReadFrameIdx;

    if (writeIdx < readIdx) {
        readIdx = writeIdx;
    }

    /* Keep read pointer within capacity and cap latency at ~80ms (3840 frames) on backlog */
    uint64_t available = writeIdx - readIdx;
    if (available > DROIDLINK_MIC_CAPACITY_FRAMES) {
        readIdx = writeIdx - (DROIDLINK_MIC_CAPACITY_FRAMES / 4);
        available = writeIdx - readIdx;
    } else if (available > 9600u) {
        readIdx = writeIdx - 2400u;
        available = writeIdx - readIdx;
    }

    UInt32 toCopy = (available >= frameCount) ? frameCount : (UInt32)available;
    Float32 gain = st->inputVolumeScalar;

    for (UInt32 f = 0; f < toCopy; ++f) {
        uint64_t slot = (readIdx + f) % DROIDLINK_MIC_CAPACITY_FRAMES;
        size_t srcBase = (size_t)slot * DROIDLINK_MIC_CHANNELS;
        size_t dstBase = (size_t)f * DROIDLINK_MIC_CHANNELS;
        outBuffer[dstBase]     = DroidLink_SoftLimitSample(ring->samples[srcBase] * gain);
        outBuffer[dstBase + 1] = DroidLink_SoftLimitSample(ring->samples[srcBase + 1] * gain);
    }

    if (toCopy < frameCount) {
        size_t remainingSamples = (size_t)(frameCount - toCopy) * DROIDLINK_MIC_CHANNELS;
        memset(outBuffer + ((size_t)toCopy * DROIDLINK_MIC_CHANNELS), 0, remainingSamples * sizeof(Float32));
    }

    st->localReadFrameIdx = readIdx + toCopy;
    atomic_store_explicit(&ring->readFrameIdx, st->localReadFrameIdx, memory_order_release);
}

/* MARK: - Volume Conversion Helpers */

static Float32 ScalarToDecibels(Float32 scalar) {
    if (scalar <= 0.00001f) return kVolumeMinDB;
    if (scalar >= 1.0f) return kVolumeMaxDB;
    Float32 db = 20.0f * log10f(scalar);
    if (db < kVolumeMinDB) db = kVolumeMinDB;
    if (db > kVolumeMaxDB) db = kVolumeMaxDB;
    return db;
}

static Float32 DecibelsToScalar(Float32 db) {
    if (db <= kVolumeMinDB) return 0.0f;
    if (db >= kVolumeMaxDB) return 1.0f;
    return powf(10.0f, db / 20.0f);
}

/* MARK: - IUnknown Methods */

static HRESULT DroidLink_QueryInterface(void* inDriver, REFIID inUUID, LPVOID* outInterface) {
    if (outInterface == NULL) return kAudioHardwareIllegalOperationError;
    CFUUIDRef requested = CFUUIDCreateFromUUIDBytes(NULL, inUUID);
    Boolean match = CFEqual(requested, IUnknownUUID) || CFEqual(requested, kAudioServerPlugInDriverInterfaceUUID);
    CFRelease(requested);

    if (match) {
        atomic_fetch_add_explicit(&gDriverState.refCount, 1, memory_order_relaxed);
        *outInterface = inDriver;
        return kAudioHardwareNoError;
    }
    *outInterface = NULL;
    return E_NOINTERFACE;
}

static ULONG DroidLink_AddRef(void* inDriver) {
    (void)inDriver;
    return atomic_fetch_add_explicit(&gDriverState.refCount, 1, memory_order_relaxed) + 1;
}

static ULONG DroidLink_Release(void* inDriver) {
    (void)inDriver;
    uint32_t prev = atomic_fetch_sub_explicit(&gDriverState.refCount, 1, memory_order_acq_rel);
    return (prev > 0) ? (prev - 1) : 0;
}

/* MARK: - Basic PlugIn Lifecycle */

static OSStatus DroidLink_Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost) {
    (void)inDriver;
    pthread_mutex_lock(&gDriverState.stateLock);
    gDriverState.host = inHost;

    mach_timebase_info_data_t timebase;
    mach_timebase_info(&timebase);
    Float64 hostClockFreq = (Float64)timebase.denom / (Float64)timebase.numer * 1000000000.0;
    gDriverState.hostTicksPerFrame = hostClockFreq / kSampleRate;

    DroidLink_EnsureShmMapped(&gDriverState);
    pthread_mutex_unlock(&gDriverState.stateLock);
    return kAudioHardwareNoError;
}

static OSStatus DroidLink_CreateDevice(
    AudioServerPlugInDriverRef inDriver,
    CFDictionaryRef inDescription,
    const AudioServerPlugInClientInfo* inClientInfo,
    AudioObjectID* outDeviceObjectID
) {
    (void)inDriver; (void)inDescription; (void)inClientInfo; (void)outDeviceObjectID;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus DroidLink_DestroyDevice(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID) {
    (void)inDriver; (void)inDeviceObjectID;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus DroidLink_AddDeviceClient(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    const AudioServerPlugInClientInfo* inClientInfo
) {
    (void)inDriver; (void)inDeviceObjectID; (void)inClientInfo;
    return kAudioHardwareNoError;
}

static OSStatus DroidLink_RemoveDeviceClient(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    const AudioServerPlugInClientInfo* inClientInfo
) {
    (void)inDriver; (void)inDeviceObjectID; (void)inClientInfo;
    return kAudioHardwareNoError;
}

static OSStatus DroidLink_PerformDeviceConfigurationChange(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    UInt64 inChangeAction,
    void* inChangeInfo
) {
    (void)inDriver; (void)inDeviceObjectID; (void)inChangeAction; (void)inChangeInfo;
    return kAudioHardwareNoError;
}

static OSStatus DroidLink_AbortDeviceConfigurationChange(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    UInt64 inChangeAction,
    void* inChangeInfo
) {
    (void)inDriver; (void)inDeviceObjectID; (void)inChangeAction; (void)inChangeInfo;
    return kAudioHardwareNoError;
}

/* MARK: - Property Dispatch Helpers */

static Boolean DroidLink_HasProperty(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inObjectID,
    pid_t inClientProcessID,
    const AudioObjectPropertyAddress* inAddress
) {
    (void)inDriver; (void)inClientProcessID;
    if (inAddress == NULL) return false;

    switch (inObjectID) {
        case kObjectID_PlugIn:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                case kAudioObjectPropertyOwner:
                case kAudioObjectPropertyManufacturer:
                case kAudioObjectPropertyOwnedObjects:
                case kAudioPlugInPropertyDeviceList:
                case kAudioPlugInPropertyTranslateUIDToDevice:
                case kAudioPlugInPropertyResourceBundle:
                    return true;
                default:
                    return false;
            }

        case kObjectID_Device:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                case kAudioObjectPropertyOwner:
                case kAudioObjectPropertyName:
                case kAudioObjectPropertyManufacturer:
                case kAudioObjectPropertyOwnedObjects:
                case kAudioObjectPropertyControlList:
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
                case kAudioDevicePropertyStreams:
                case kAudioDevicePropertySafetyOffset:
                case kAudioDevicePropertyNominalSampleRate:
                case kAudioDevicePropertyAvailableNominalSampleRates:
                case kAudioDevicePropertyIsHidden:
                case kAudioDevicePropertyPreferredChannelsForStereo:
                case kAudioDevicePropertyPreferredChannelLayout:
                case kAudioDevicePropertyZeroTimeStampPeriod:
                case kAudioDevicePropertyIcon:
                    return true;
                default:
                    return false;
            }

        case kObjectID_Stream_Input:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                case kAudioObjectPropertyOwner:
                case kAudioObjectPropertyName:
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

        case kObjectID_Volume_Input_Master:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                case kAudioObjectPropertyOwner:
                case kAudioControlPropertyScope:
                case kAudioControlPropertyElement:
                case kAudioLevelControlPropertyScalarValue:
                case kAudioLevelControlPropertyDecibelValue:
                case kAudioLevelControlPropertyDecibelRange:
                case kAudioLevelControlPropertyConvertScalarToDecibels:
                case kAudioLevelControlPropertyConvertDecibelsToScalar:
                    return true;
                default:
                    return false;
            }

        case kObjectID_Mute_Input_Master:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                case kAudioObjectPropertyOwner:
                case kAudioControlPropertyScope:
                case kAudioControlPropertyElement:
                case kAudioBooleanControlPropertyValue:
                    return true;
                default:
                    return false;
            }

        default:
            return false;
    }
}

static OSStatus DroidLink_IsPropertySettable(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inObjectID,
    pid_t inClientProcessID,
    const AudioObjectPropertyAddress* inAddress,
    Boolean* outIsSettable
) {
    (void)inDriver; (void)inClientProcessID;
    if (inAddress == NULL || outIsSettable == NULL) return kAudioHardwareIllegalOperationError;
    *outIsSettable = false;

    if (inObjectID == kObjectID_Volume_Input_Master &&
        (inAddress->mSelector == kAudioLevelControlPropertyScalarValue ||
         inAddress->mSelector == kAudioLevelControlPropertyDecibelValue)) {
        *outIsSettable = true;
    } else if (inObjectID == kObjectID_Mute_Input_Master &&
               inAddress->mSelector == kAudioBooleanControlPropertyValue) {
        *outIsSettable = true;
    }
    return kAudioHardwareNoError;
}

static AudioStreamBasicDescription DroidLink_StreamASBD(void) {
    AudioStreamBasicDescription asbd;
    memset(&asbd, 0, sizeof(asbd));
    asbd.mSampleRate = kSampleRate;
    asbd.mFormatID = kAudioFormatLinearPCM;
    asbd.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked;
    asbd.mBytesPerPacket = sizeof(Float32) * DROIDLINK_MIC_CHANNELS;
    asbd.mFramesPerPacket = 1;
    asbd.mBytesPerFrame = sizeof(Float32) * DROIDLINK_MIC_CHANNELS;
    asbd.mChannelsPerFrame = DROIDLINK_MIC_CHANNELS;
    asbd.mBitsPerChannel = 32;
    return asbd;
}

static OSStatus DroidLink_GetPropertyDataSize(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inObjectID,
    pid_t inClientProcessID,
    const AudioObjectPropertyAddress* inAddress,
    UInt32 inQualifierDataSize,
    const void* inQualifierData,
    UInt32* outDataSize
) {
    (void)inDriver; (void)inClientProcessID; (void)inQualifierDataSize; (void)inQualifierData;
    if (inAddress == NULL || outDataSize == NULL) return kAudioHardwareIllegalOperationError;

    switch (inObjectID) {
        case kObjectID_PlugIn:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                    *outDataSize = sizeof(AudioClassID); return kAudioHardwareNoError;
                case kAudioObjectPropertyOwner:
                case kAudioPlugInPropertyTranslateUIDToDevice:
                case kAudioObjectPropertyOwnedObjects:
                case kAudioPlugInPropertyDeviceList:
                    *outDataSize = sizeof(AudioObjectID); return kAudioHardwareNoError;
                case kAudioObjectPropertyManufacturer:
                case kAudioPlugInPropertyResourceBundle:
                    *outDataSize = sizeof(CFStringRef); return kAudioHardwareNoError;
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        case kObjectID_Device:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                    *outDataSize = sizeof(AudioClassID); return kAudioHardwareNoError;
                case kAudioObjectPropertyOwner:
                case kAudioDevicePropertyRelatedDevices:
                    *outDataSize = sizeof(AudioObjectID); return kAudioHardwareNoError;
                case kAudioObjectPropertyName:
                case kAudioObjectPropertyManufacturer:
                case kAudioDevicePropertyDeviceUID:
                case kAudioDevicePropertyModelUID:
                    *outDataSize = sizeof(CFStringRef); return kAudioHardwareNoError;
                case kAudioDevicePropertyIcon:
                    *outDataSize = sizeof(CFURLRef); return kAudioHardwareNoError;
                case kAudioObjectPropertyOwnedObjects:
                    *outDataSize = (inAddress->mScope == kAudioObjectPropertyScopeOutput) ? 0 : (3 * sizeof(AudioObjectID));
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyControlList:
                    *outDataSize = (inAddress->mScope == kAudioObjectPropertyScopeOutput) ? 0 : (2 * sizeof(AudioObjectID));
                    return kAudioHardwareNoError;
                case kAudioDevicePropertyStreams:
                    *outDataSize = (inAddress->mScope == kAudioObjectPropertyScopeOutput) ? 0 : sizeof(AudioObjectID);
                    return kAudioHardwareNoError;
                case kAudioDevicePropertyTransportType:
                case kAudioDevicePropertyClockDomain:
                case kAudioDevicePropertyDeviceIsAlive:
                case kAudioDevicePropertyDeviceIsRunning:
                case kAudioDevicePropertyDeviceCanBeDefaultDevice:
                case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
                case kAudioDevicePropertyLatency:
                case kAudioDevicePropertySafetyOffset:
                case kAudioDevicePropertyIsHidden:
                case kAudioDevicePropertyZeroTimeStampPeriod:
                    *outDataSize = sizeof(UInt32); return kAudioHardwareNoError;
                case kAudioDevicePropertyNominalSampleRate:
                    *outDataSize = sizeof(Float64); return kAudioHardwareNoError;
                case kAudioDevicePropertyAvailableNominalSampleRates:
                    *outDataSize = sizeof(AudioValueRange); return kAudioHardwareNoError;
                case kAudioDevicePropertyPreferredChannelsForStereo:
                    *outDataSize = 2 * sizeof(UInt32); return kAudioHardwareNoError;
                case kAudioDevicePropertyPreferredChannelLayout:
                    *outDataSize = offsetof(AudioChannelLayout, mChannelDescriptions) + (DROIDLINK_MIC_CHANNELS * sizeof(AudioChannelDescription));
                    return kAudioHardwareNoError;
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        case kObjectID_Stream_Input:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                    *outDataSize = sizeof(AudioClassID); return kAudioHardwareNoError;
                case kAudioObjectPropertyOwner:
                    *outDataSize = sizeof(AudioObjectID); return kAudioHardwareNoError;
                case kAudioObjectPropertyName:
                    *outDataSize = sizeof(CFStringRef); return kAudioHardwareNoError;
                case kAudioStreamPropertyIsActive:
                case kAudioStreamPropertyDirection:
                case kAudioStreamPropertyTerminalType:
                case kAudioStreamPropertyStartingChannel:
                case kAudioStreamPropertyLatency:
                    *outDataSize = sizeof(UInt32); return kAudioHardwareNoError;
                case kAudioStreamPropertyVirtualFormat:
                case kAudioStreamPropertyPhysicalFormat:
                    *outDataSize = sizeof(AudioStreamBasicDescription); return kAudioHardwareNoError;
                case kAudioStreamPropertyAvailableVirtualFormats:
                case kAudioStreamPropertyAvailablePhysicalFormats:
                    *outDataSize = sizeof(AudioStreamRangedDescription); return kAudioHardwareNoError;
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        case kObjectID_Volume_Input_Master:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                    *outDataSize = sizeof(AudioClassID); return kAudioHardwareNoError;
                case kAudioObjectPropertyOwner:
                    *outDataSize = sizeof(AudioObjectID); return kAudioHardwareNoError;
                case kAudioControlPropertyScope:
                case kAudioControlPropertyElement:
                    *outDataSize = sizeof(UInt32); return kAudioHardwareNoError;
                case kAudioLevelControlPropertyScalarValue:
                case kAudioLevelControlPropertyDecibelValue:
                case kAudioLevelControlPropertyConvertScalarToDecibels:
                case kAudioLevelControlPropertyConvertDecibelsToScalar:
                    *outDataSize = sizeof(Float32); return kAudioHardwareNoError;
                case kAudioLevelControlPropertyDecibelRange:
                    *outDataSize = sizeof(AudioValueRange); return kAudioHardwareNoError;
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        case kObjectID_Mute_Input_Master:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                    *outDataSize = sizeof(AudioClassID); return kAudioHardwareNoError;
                case kAudioObjectPropertyOwner:
                    *outDataSize = sizeof(AudioObjectID); return kAudioHardwareNoError;
                case kAudioControlPropertyScope:
                case kAudioControlPropertyElement:
                case kAudioBooleanControlPropertyValue:
                    *outDataSize = sizeof(UInt32); return kAudioHardwareNoError;
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        default:
            return kAudioHardwareBadObjectError;
    }
}

static OSStatus DroidLink_GetPropertyData(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inObjectID,
    pid_t inClientProcessID,
    const AudioObjectPropertyAddress* inAddress,
    UInt32 inQualifierDataSize,
    const void* inQualifierData,
    UInt32 inDataSize,
    UInt32* outDataSize,
    void* outData
) {
    (void)inDriver; (void)inClientProcessID;
    if (inAddress == NULL || outDataSize == NULL || outData == NULL) {
        return kAudioHardwareIllegalOperationError;
    }

    switch (inObjectID) {
        case kObjectID_PlugIn:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                    *((AudioClassID*)outData) = kAudioObjectClassID;
                    *outDataSize = sizeof(AudioClassID);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyClass:
                    *((AudioClassID*)outData) = kAudioPlugInClassID;
                    *outDataSize = sizeof(AudioClassID);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyOwner:
                    *((AudioObjectID*)outData) = kAudioObjectUnknown;
                    *outDataSize = sizeof(AudioObjectID);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyManufacturer:
                    *((CFStringRef*)outData) = CFSTR(kDevice_Manufacturer);
                    *outDataSize = sizeof(CFStringRef);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyOwnedObjects:
                case kAudioPlugInPropertyDeviceList:
                    *((AudioObjectID*)outData) = kObjectID_Device;
                    *outDataSize = sizeof(AudioObjectID);
                    return kAudioHardwareNoError;
                case kAudioPlugInPropertyTranslateUIDToDevice: {
                    AudioObjectID result = kAudioObjectUnknown;
                    if (inQualifierDataSize == sizeof(CFStringRef) && inQualifierData != NULL) {
                        CFStringRef uid = *((const CFStringRef*)inQualifierData);
                        if (uid != NULL && CFEqual(uid, CFSTR(kDevice_UID))) {
                            result = kObjectID_Device;
                        }
                    }
                    *((AudioObjectID*)outData) = result;
                    *outDataSize = sizeof(AudioObjectID);
                    return kAudioHardwareNoError;
                }
                case kAudioPlugInPropertyResourceBundle:
                    *((CFStringRef*)outData) = CFSTR("");
                    *outDataSize = sizeof(CFStringRef);
                    return kAudioHardwareNoError;
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        case kObjectID_Device:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                    *((AudioClassID*)outData) = kAudioObjectClassID;
                    *outDataSize = sizeof(AudioClassID);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyClass:
                    *((AudioClassID*)outData) = kAudioDeviceClassID;
                    *outDataSize = sizeof(AudioClassID);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyOwner:
                    *((AudioObjectID*)outData) = kObjectID_PlugIn;
                    *outDataSize = sizeof(AudioObjectID);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyName:
                    *((CFStringRef*)outData) = CFSTR(kDevice_Name);
                    *outDataSize = sizeof(CFStringRef);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyManufacturer:
                    *((CFStringRef*)outData) = CFSTR(kDevice_Manufacturer);
                    *outDataSize = sizeof(CFStringRef);
                    return kAudioHardwareNoError;
                case kAudioDevicePropertyDeviceUID:
                    *((CFStringRef*)outData) = CFSTR(kDevice_UID);
                    *outDataSize = sizeof(CFStringRef);
                    return kAudioHardwareNoError;
                case kAudioDevicePropertyModelUID:
                    *((CFStringRef*)outData) = CFSTR(kDevice_ModelUID);
                    *outDataSize = sizeof(CFStringRef);
                    return kAudioHardwareNoError;
                case kAudioDevicePropertyTransportType:
                    *((UInt32*)outData) = kAudioDeviceTransportTypeVirtual;
                    *outDataSize = sizeof(UInt32);
                    return kAudioHardwareNoError;
                case kAudioDevicePropertyRelatedDevices:
                    *((AudioObjectID*)outData) = kObjectID_Device;
                    *outDataSize = sizeof(AudioObjectID);
                    return kAudioHardwareNoError;
                case kAudioDevicePropertyClockDomain:
                    *((UInt32*)outData) = 0;
                    *outDataSize = sizeof(UInt32);
                    return kAudioHardwareNoError;
                case kAudioDevicePropertyDeviceIsAlive:
                    *((UInt32*)outData) = 1;
                    *outDataSize = sizeof(UInt32);
                    return kAudioHardwareNoError;
                case kAudioDevicePropertyDeviceIsRunning:
                    pthread_mutex_lock(&gDriverState.stateLock);
                    *((UInt32*)outData) = (gDriverState.ioClientCount > 0) ? 1 : 0;
                    pthread_mutex_unlock(&gDriverState.stateLock);
                    *outDataSize = sizeof(UInt32);
                    return kAudioHardwareNoError;
                case kAudioDevicePropertyDeviceCanBeDefaultDevice:
                    *((UInt32*)outData) = (inAddress->mScope == kAudioObjectPropertyScopeInput) ? 1 : 0;
                    *outDataSize = sizeof(UInt32);
                    return kAudioHardwareNoError;
                case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
                    *((UInt32*)outData) = 0;
                    *outDataSize = sizeof(UInt32);
                    return kAudioHardwareNoError;
                case kAudioDevicePropertyLatency:
                    *((UInt32*)outData) = kDeviceLatencyFrames;
                    *outDataSize = sizeof(UInt32);
                    return kAudioHardwareNoError;
                case kAudioDevicePropertySafetyOffset:
                    *((UInt32*)outData) = kDeviceSafetyOffsetFrames;
                    *outDataSize = sizeof(UInt32);
                    return kAudioHardwareNoError;
                case kAudioDevicePropertyIsHidden:
                    *((UInt32*)outData) = 0;
                    *outDataSize = sizeof(UInt32);
                    return kAudioHardwareNoError;
                case kAudioDevicePropertyZeroTimeStampPeriod:
                    *((UInt32*)outData) = kRingBufferFrameSize;
                    *outDataSize = sizeof(UInt32);
                    return kAudioHardwareNoError;
                case kAudioDevicePropertyNominalSampleRate:
                    *((Float64*)outData) = kSampleRate;
                    *outDataSize = sizeof(Float64);
                    return kAudioHardwareNoError;
                case kAudioDevicePropertyAvailableNominalSampleRates: {
                    AudioValueRange range = { kSampleRate, kSampleRate };
                    *((AudioValueRange*)outData) = range;
                    *outDataSize = sizeof(AudioValueRange);
                    return kAudioHardwareNoError;
                }
                case kAudioDevicePropertyStreams:
                    if (inAddress->mScope == kAudioObjectPropertyScopeOutput) {
                        *outDataSize = 0;
                    } else {
                        *((AudioObjectID*)outData) = kObjectID_Stream_Input;
                        *outDataSize = sizeof(AudioObjectID);
                    }
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyOwnedObjects:
                    if (inAddress->mScope == kAudioObjectPropertyScopeOutput) {
                        *outDataSize = 0;
                    } else {
                        AudioObjectID ids[3] = {
                            kObjectID_Stream_Input,
                            kObjectID_Volume_Input_Master,
                            kObjectID_Mute_Input_Master
                        };
                        UInt32 count = inDataSize / sizeof(AudioObjectID);
                        if (count > 3) count = 3;
                        memcpy(outData, ids, count * sizeof(AudioObjectID));
                        *outDataSize = count * sizeof(AudioObjectID);
                    }
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyControlList:
                    if (inAddress->mScope == kAudioObjectPropertyScopeOutput) {
                        *outDataSize = 0;
                    } else {
                        AudioObjectID ids[2] = {
                            kObjectID_Volume_Input_Master,
                            kObjectID_Mute_Input_Master
                        };
                        UInt32 count = inDataSize / sizeof(AudioObjectID);
                        if (count > 2) count = 2;
                        memcpy(outData, ids, count * sizeof(AudioObjectID));
                        *outDataSize = count * sizeof(AudioObjectID);
                    }
                    return kAudioHardwareNoError;
                case kAudioDevicePropertyPreferredChannelsForStereo: {
                    UInt32 channels[2] = { 1, 2 };
                    memcpy(outData, channels, sizeof(channels));
                    *outDataSize = sizeof(channels);
                    return kAudioHardwareNoError;
                }
                case kAudioDevicePropertyPreferredChannelLayout: {
                    AudioChannelLayout* layout = (AudioChannelLayout*)outData;
                    layout->mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions;
                    layout->mChannelBitmap = 0;
                    layout->mNumberChannelDescriptions = DROIDLINK_MIC_CHANNELS;
                    layout->mChannelDescriptions[0].mChannelLabel = kAudioChannelLabel_Left;
                    layout->mChannelDescriptions[0].mChannelFlags = 0;
                    layout->mChannelDescriptions[1].mChannelLabel = kAudioChannelLabel_Right;
                    layout->mChannelDescriptions[1].mChannelFlags = 0;
                    *outDataSize = offsetof(AudioChannelLayout, mChannelDescriptions) + (DROIDLINK_MIC_CHANNELS * sizeof(AudioChannelDescription));
                    return kAudioHardwareNoError;
                }
                case kAudioDevicePropertyIcon: {
                    CFBundleRef bundle = CFBundleGetBundleWithIdentifier(CFSTR(kPlugIn_BundleID));
                    if (bundle != NULL) {
                        *((CFURLRef*)outData) = CFBundleCopyResourceURL(bundle, CFSTR("DeviceIcon"), CFSTR("icns"), NULL);
                    } else {
                        *((CFURLRef*)outData) = NULL;
                    }
                    *outDataSize = sizeof(CFURLRef);
                    return kAudioHardwareNoError;
                }
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        case kObjectID_Stream_Input:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                    *((AudioClassID*)outData) = kAudioObjectClassID;
                    *outDataSize = sizeof(AudioClassID);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyClass:
                    *((AudioClassID*)outData) = kAudioStreamClassID;
                    *outDataSize = sizeof(AudioClassID);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyOwner:
                    *((AudioObjectID*)outData) = kObjectID_Device;
                    *outDataSize = sizeof(AudioObjectID);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyName:
                    *((CFStringRef*)outData) = CFSTR(kStream_Input_Name);
                    *outDataSize = sizeof(CFStringRef);
                    return kAudioHardwareNoError;
                case kAudioStreamPropertyIsActive:
                    *((UInt32*)outData) = 1;
                    *outDataSize = sizeof(UInt32);
                    return kAudioHardwareNoError;
                case kAudioStreamPropertyDirection:
                    *((UInt32*)outData) = 1; /* 1 = Input */
                    *outDataSize = sizeof(UInt32);
                    return kAudioHardwareNoError;
                case kAudioStreamPropertyTerminalType:
                    *((UInt32*)outData) = kAudioStreamTerminalTypeMicrophone;
                    *outDataSize = sizeof(UInt32);
                    return kAudioHardwareNoError;
                case kAudioStreamPropertyStartingChannel:
                    *((UInt32*)outData) = 1;
                    *outDataSize = sizeof(UInt32);
                    return kAudioHardwareNoError;
                case kAudioStreamPropertyLatency:
                    *((UInt32*)outData) = 0;
                    *outDataSize = sizeof(UInt32);
                    return kAudioHardwareNoError;
                case kAudioStreamPropertyVirtualFormat:
                case kAudioStreamPropertyPhysicalFormat:
                    *((AudioStreamBasicDescription*)outData) = DroidLink_StreamASBD();
                    *outDataSize = sizeof(AudioStreamBasicDescription);
                    return kAudioHardwareNoError;
                case kAudioStreamPropertyAvailableVirtualFormats:
                case kAudioStreamPropertyAvailablePhysicalFormats: {
                    AudioStreamRangedDescription desc;
                    desc.mFormat = DroidLink_StreamASBD();
                    desc.mSampleRateRange.mMinimum = kSampleRate;
                    desc.mSampleRateRange.mMaximum = kSampleRate;
                    *((AudioStreamRangedDescription*)outData) = desc;
                    *outDataSize = sizeof(AudioStreamRangedDescription);
                    return kAudioHardwareNoError;
                }
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        case kObjectID_Volume_Input_Master:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                    *((AudioClassID*)outData) = kAudioLevelControlClassID;
                    *outDataSize = sizeof(AudioClassID);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyClass:
                    *((AudioClassID*)outData) = kAudioVolumeControlClassID;
                    *outDataSize = sizeof(AudioClassID);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyOwner:
                    *((AudioObjectID*)outData) = kObjectID_Device;
                    *outDataSize = sizeof(AudioObjectID);
                    return kAudioHardwareNoError;
                case kAudioControlPropertyScope:
                    *((AudioObjectPropertyScope*)outData) = kAudioObjectPropertyScopeInput;
                    *outDataSize = sizeof(AudioObjectPropertyScope);
                    return kAudioHardwareNoError;
                case kAudioControlPropertyElement:
                    *((AudioObjectPropertyElement*)outData) = kAudioObjectPropertyElementMain;
                    *outDataSize = sizeof(AudioObjectPropertyElement);
                    return kAudioHardwareNoError;
                case kAudioLevelControlPropertyScalarValue:
                    *((Float32*)outData) = gDriverState.inputVolumeScalar;
                    *outDataSize = sizeof(Float32);
                    return kAudioHardwareNoError;
                case kAudioLevelControlPropertyDecibelValue:
                    *((Float32*)outData) = ScalarToDecibels(gDriverState.inputVolumeScalar);
                    *outDataSize = sizeof(Float32);
                    return kAudioHardwareNoError;
                case kAudioLevelControlPropertyDecibelRange: {
                    AudioValueRange r = { kVolumeMinDB, kVolumeMaxDB };
                    *((AudioValueRange*)outData) = r;
                    *outDataSize = sizeof(AudioValueRange);
                    return kAudioHardwareNoError;
                }
                case kAudioLevelControlPropertyConvertScalarToDecibels: {
                    Float32 s = *((Float32*)outData);
                    *((Float32*)outData) = ScalarToDecibels(s);
                    *outDataSize = sizeof(Float32);
                    return kAudioHardwareNoError;
                }
                case kAudioLevelControlPropertyConvertDecibelsToScalar: {
                    Float32 db = *((Float32*)outData);
                    *((Float32*)outData) = DecibelsToScalar(db);
                    *outDataSize = sizeof(Float32);
                    return kAudioHardwareNoError;
                }
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        case kObjectID_Mute_Input_Master:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                    *((AudioClassID*)outData) = kAudioBooleanControlClassID;
                    *outDataSize = sizeof(AudioClassID);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyClass:
                    *((AudioClassID*)outData) = kAudioMuteControlClassID;
                    *outDataSize = sizeof(AudioClassID);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyOwner:
                    *((AudioObjectID*)outData) = kObjectID_Device;
                    *outDataSize = sizeof(AudioObjectID);
                    return kAudioHardwareNoError;
                case kAudioControlPropertyScope:
                    *((AudioObjectPropertyScope*)outData) = kAudioObjectPropertyScopeInput;
                    *outDataSize = sizeof(AudioObjectPropertyScope);
                    return kAudioHardwareNoError;
                case kAudioControlPropertyElement:
                    *((AudioObjectPropertyElement*)outData) = kAudioObjectPropertyElementMain;
                    *outDataSize = sizeof(AudioObjectPropertyElement);
                    return kAudioHardwareNoError;
                case kAudioBooleanControlPropertyValue:
                    *((UInt32*)outData) = gDriverState.inputMuted ? 1 : 0;
                    *outDataSize = sizeof(UInt32);
                    return kAudioHardwareNoError;
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        default:
            return kAudioHardwareBadObjectError;
    }
}

static OSStatus DroidLink_SetPropertyData(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inObjectID,
    pid_t inClientProcessID,
    const AudioObjectPropertyAddress* inAddress,
    UInt32 inQualifierDataSize,
    const void* inQualifierData,
    UInt32 inDataSize,
    const void* inData
) {
    (void)inDriver; (void)inClientProcessID; (void)inQualifierDataSize; (void)inQualifierData;
    if (inAddress == NULL || inData == NULL) return kAudioHardwareIllegalOperationError;

    if (inObjectID == kObjectID_Volume_Input_Master) {
        if (inAddress->mSelector == kAudioLevelControlPropertyScalarValue && inDataSize == sizeof(Float32)) {
            Float32 v = *((const Float32*)inData);
            if (v < 0.0f) v = 0.0f;
            if (v > 1.0f) v = 1.0f;
            gDriverState.inputVolumeScalar = v;
            return kAudioHardwareNoError;
        }
        if (inAddress->mSelector == kAudioLevelControlPropertyDecibelValue && inDataSize == sizeof(Float32)) {
            Float32 db = *((const Float32*)inData);
            gDriverState.inputVolumeScalar = DecibelsToScalar(db);
            return kAudioHardwareNoError;
        }
    } else if (inObjectID == kObjectID_Mute_Input_Master &&
               inAddress->mSelector == kAudioBooleanControlPropertyValue &&
               inDataSize == sizeof(UInt32)) {
        gDriverState.inputMuted = (*((const UInt32*)inData) != 0);
        return kAudioHardwareNoError;
    }

    return kAudioHardwareUnsupportedOperationError;
}

/* MARK: - Real-Time Audio IO Operations */

static OSStatus DroidLink_StartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    (void)inDriver; (void)inClientID;
    if (inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;

    pthread_mutex_lock(&gDriverState.stateLock);
    if (gDriverState.ioClientCount == 0) {
        gDriverState.anchorHostTime = mach_absolute_time();
        gDriverState.numberTimeStamps = 0;
        DroidLink_EnsureShmMapped(&gDriverState);
        if (gDriverState.shmRing != NULL) {
            gDriverState.localReadFrameIdx = atomic_load_explicit(&gDriverState.shmRing->writeFrameIdx, memory_order_acquire);
        }
    }
    gDriverState.ioClientCount++;
    pthread_mutex_unlock(&gDriverState.stateLock);
    return kAudioHardwareNoError;
}

static OSStatus DroidLink_StopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    (void)inDriver; (void)inClientID;
    if (inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;

    pthread_mutex_lock(&gDriverState.stateLock);
    if (gDriverState.ioClientCount > 0) {
        gDriverState.ioClientCount--;
    }
    pthread_mutex_unlock(&gDriverState.stateLock);
    return kAudioHardwareNoError;
}

static OSStatus DroidLink_GetZeroTimeStamp(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    UInt32 inClientID,
    Float64* outSampleTime,
    UInt64* outHostTime,
    UInt64* outSeed
) {
    (void)inDriver; (void)inClientID;
    if (inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;

    uint64_t currentHostTime = mach_absolute_time();
    Float64 ticksPerRing = gDriverState.hostTicksPerFrame * (Float64)kRingBufferFrameSize;
    uint64_t elapsedTicks = (currentHostTime >= gDriverState.anchorHostTime)
        ? (currentHostTime - gDriverState.anchorHostTime)
        : 0;
    uint64_t periods = (ticksPerRing > 0.0) ? (uint64_t)((Float64)elapsedTicks / ticksPerRing) : 0;

    *outSampleTime = (Float64)(periods * kRingBufferFrameSize);
    *outHostTime = gDriverState.anchorHostTime + (uint64_t)((Float64)periods * ticksPerRing);
    *outSeed = 1;
    return kAudioHardwareNoError;
}

static OSStatus DroidLink_WillDoIOOperation(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    UInt32 inClientID,
    UInt32 inOperationID,
    Boolean* outWillDo,
    Boolean* outWillDoInPlace
) {
    (void)inDriver; (void)inClientID;
    if (inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;

    bool willDo = (inOperationID == kAudioServerPlugInIOOperationReadInput);
    if (outWillDo != NULL) *outWillDo = willDo;
    if (outWillDoInPlace != NULL) *outWillDoInPlace = true;
    return kAudioHardwareNoError;
}

static OSStatus DroidLink_BeginIOOperation(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    UInt32 inClientID,
    UInt32 inOperationID,
    UInt32 inIOBufferFrameSize,
    const AudioServerPlugInIOCycleInfo* inIOCycleInfo
) {
    (void)inDriver; (void)inDeviceObjectID; (void)inClientID;
    (void)inOperationID; (void)inIOBufferFrameSize; (void)inIOCycleInfo;
    return kAudioHardwareNoError;
}

static OSStatus DroidLink_DoIOOperation(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    AudioObjectID inStreamObjectID,
    UInt32 inClientID,
    UInt32 inOperationID,
    UInt32 inIOBufferFrameSize,
    const AudioServerPlugInIOCycleInfo* inIOCycleInfo,
    void* ioMainBuffer,
    void* ioSecondaryBuffer
) {
    (void)inDriver; (void)inClientID; (void)inIOCycleInfo; (void)ioSecondaryBuffer;
    if (inDeviceObjectID != kObjectID_Device || inStreamObjectID != kObjectID_Stream_Input) {
        return kAudioHardwareBadObjectError;
    }

    if (inOperationID == kAudioServerPlugInIOOperationReadInput && ioMainBuffer != NULL) {
        DroidLink_ReadInputFrames(&gDriverState, inIOBufferFrameSize, (Float32*)ioMainBuffer);
    }
    return kAudioHardwareNoError;
}

static OSStatus DroidLink_EndIOOperation(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    UInt32 inClientID,
    UInt32 inOperationID,
    UInt32 inIOBufferFrameSize,
    const AudioServerPlugInIOCycleInfo* inIOCycleInfo
) {
    (void)inDriver; (void)inDeviceObjectID; (void)inClientID;
    (void)inOperationID; (void)inIOBufferFrameSize; (void)inIOCycleInfo;
    return kAudioHardwareNoError;
}

/* MARK: - Driver Interface VTable & CFPlugIn Factory */

static AudioServerPlugInDriverInterface gDroidLinkDriverVTable = {
    NULL,
    DroidLink_QueryInterface,
    DroidLink_AddRef,
    DroidLink_Release,
    DroidLink_Initialize,
    DroidLink_CreateDevice,
    DroidLink_DestroyDevice,
    DroidLink_AddDeviceClient,
    DroidLink_RemoveDeviceClient,
    DroidLink_PerformDeviceConfigurationChange,
    DroidLink_AbortDeviceConfigurationChange,
    DroidLink_HasProperty,
    DroidLink_IsPropertySettable,
    DroidLink_GetPropertyDataSize,
    DroidLink_GetPropertyData,
    DroidLink_SetPropertyData,
    DroidLink_StartIO,
    DroidLink_StopIO,
    DroidLink_GetZeroTimeStamp,
    DroidLink_WillDoIOOperation,
    DroidLink_BeginIOOperation,
    DroidLink_DoIOOperation,
    DroidLink_EndIOOperation
};

__attribute__((visibility("default")))
void* DroidLinkAudio_Create(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID) {
    (void)inAllocator;
    if (!CFEqual(inRequestedTypeUUID, kAudioServerPlugInTypeUUID)) {
        return NULL;
    }
    if (!gDriverInitialized) {
        memset(&gDriverState, 0, sizeof(gDriverState));
        gDriverState.vtable = &gDroidLinkDriverVTable;
        atomic_store(&gDriverState.refCount, 1);
        pthread_mutex_init(&gDriverState.stateLock, NULL);
        gDriverState.inputVolumeScalar = 1.0f;
        gDriverState.inputMuted = false;
        gDriverState.shmFd = -1;
        gDriverState.shmRing = NULL;
        gDriverInitialized = true;
    }
    return &gDriverState.vtable;
}
