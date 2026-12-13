#ifndef DROIDLINK_AUDIO_SHARED_RING_H
#define DROIDLINK_AUDIO_SHARED_RING_H

#include <stdint.h>
#include <stdatomic.h>

/*
 * Lock-free Single-Producer / Single-Consumer (SPSC) shared memory ring buffer
 * connecting DroidLink.app (producer) to DroidLinkAudio.driver inside coreaudiod (consumer).
 *
 * File path: /tmp/com.droidlink.macos/droidlink_virtual_mic.shm
 * Permissions: directory 0777, file 0666 so the _coreaudiod daemon user can mmap read-write.
 */

#define DROIDLINK_MIC_SHM_DIR            "/tmp/com.droidlink.macos"
#define DROIDLINK_MIC_SHM_PATH           "/tmp/com.droidlink.macos/droidlink_virtual_mic.shm"
#define DROIDLINK_MIC_RING_MAGIC         0x444C4D32u /* "DLM2" */
#define DROIDLINK_MIC_RING_VERSION       2u
#define DROIDLINK_MIC_SAMPLE_RATE        48000u
#define DROIDLINK_MIC_CHANNELS           2u
#define DROIDLINK_MIC_CAPACITY_FRAMES    48000u /* 1.0 second ring @ 48 kHz */
#define DROIDLINK_MIC_HEADER_BYTES       64u

#ifdef __cplusplus
extern "C" {
#endif

typedef struct __attribute__((aligned(64))) DroidLinkMicSharedRing {
    uint32_t magic;                 /* 0:  DROIDLINK_MIC_RING_MAGIC */
    uint32_t version;               /* 4:  DROIDLINK_MIC_RING_VERSION */
    uint32_t sampleRate;            /* 8:  48000 */
    uint32_t channels;              /* 12: 2 (interleaved Float32 L/R) */
    uint32_t capacityFrames;        /* 16: 48000 */
    _Atomic uint32_t isStreaming;   /* 20: 1 while Android mic audio is active */
    _Atomic uint64_t writeFrameIdx; /* 24: monotonically increasing frame count written by app */
    _Atomic uint64_t readFrameIdx;  /* 32: monotonically increasing frame count read by HAL */
    _Atomic uint64_t lastWriteNs;   /* 40: monotonic uptime ns of last audio write */
    uint64_t reserved[2];           /* 48..63: padding to 64-byte cache line */
    float samples[DROIDLINK_MIC_CAPACITY_FRAMES * DROIDLINK_MIC_CHANNELS];
} DroidLinkMicSharedRing;

#ifdef __cplusplus
}
#endif

#endif /* DROIDLINK_AUDIO_SHARED_RING_H */
