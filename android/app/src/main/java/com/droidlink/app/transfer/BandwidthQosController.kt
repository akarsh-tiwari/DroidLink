// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.transfer

import androidx.annotation.Keep
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlin.math.ceil
import kotlin.math.roundToInt

@Keep
enum class QosActivityReason(
    val defaultCapMbps: Double,
    val displayLabel: String,
    val displayPriority: Int
) {
    PHONE_CALL(16.0, "Phone Call Active", 0),
    CONFERENCE_CALL(16.0, "Conference Call Active", 1),
    VIRTUAL_WEBCAM(24.0, "Webcam Stream Live", 2),
    SCREEN_MIRROR(24.0, "Screen Mirror Live", 3),
    MANUAL_CAP(250.0, "Manual Cap", 4)
}

@Keep
data class QosThrottleStatus(
    val isThrottled: Boolean = false,
    val effectiveCapMbps: Double? = null,
    val effectiveCapBytesPerSecond: Double? = null,
    val activeReasons: Set<QosActivityReason> = emptySet(),
    val primaryReasonLabel: String = "Full Speed",
    val badgeText: String = "QoS Unlimited"
) {
    companion object {
        val UNLIMITED = QosThrottleStatus()
    }
}

/**
 * Deterministic token-bucket rate limiter for `ParallelChunkedTransferEngine` (`[FEAT-20]`).
 *
 * Uses an injectable monotonic nanosecond clock (`clockNanos`) for deterministic JVM testing with
 * zero background polling threads.
 */
class TokenBucketRateLimiter(
    private val burstWindowSeconds: Double = 0.25,
    private val clockNanos: () -> Long = { System.nanoTime() }
) {
    private var rateBytesPerSecond: Double? = null
    private var capacityBytes: Double = 0.0
    private var availableTokens: Double = 0.0
    private var lastRefillNanos: Long = clockNanos()

    @Synchronized
    fun currentRateBytesPerSecond(): Double? = rateBytesPerSecond

    /**
     * Updates the aggregate rate cap in bytes/second (`null` or `<= 0` restores full unlimited speed).
     */
    @Synchronized
    fun setRateLimitBytesPerSecond(bytesPerSecond: Double?) {
        val now = clockNanos()
        if (bytesPerSecond != null && bytesPerSecond.isFinite() && bytesPerSecond > 0.0) {
            refillLocked(now)
            val newCapacity = maxOf(65_536.0, bytesPerSecond * burstWindowSeconds.coerceAtLeast(0.05))
            val wasUnlimited = rateBytesPerSecond == null
            rateBytesPerSecond = bytesPerSecond
            capacityBytes = newCapacity
            availableTokens = if (wasUnlimited) newCapacity else minOf(availableTokens, newCapacity)
            lastRefillNanos = now
        } else {
            rateBytesPerSecond = null
            capacityBytes = 0.0
            availableTokens = 0.0
            lastRefillNanos = now
        }
    }

    /**
     * Reserves tokens for `byteCount` bytes and returns exact wait time in milliseconds (`0` = immediate).
     */
    @Synchronized
    fun reserveDelayMs(byteCount: Int, nowNanos: Long = clockNanos()): Long {
        if (byteCount <= 0) return 0L
        val rate = rateBytesPerSecond ?: return 0L
        if (rate <= 0.0) return 0L

        refillLocked(nowNanos)
        availableTokens -= byteCount.toDouble()
        if (availableTokens >= 0.0) {
            return 0L
        }
        val deficit = -availableTokens
        val delaySeconds = deficit / rate
        return ceil(delaySeconds * 1000.0).toLong().coerceIn(0L, 10_000L)
    }

    /**
     * Suspends cooperatively only when throttling requires pacing (zero busy-wait loops).
     */
    suspend fun acquireBytes(byteCount: Int) {
        val waitMs = reserveDelayMs(byteCount)
        if (waitMs > 0L) {
            delay(waitMs)
        }
    }

    private fun refillLocked(nowNanos: Long) {
        val rate = rateBytesPerSecond ?: run {
            lastRefillNanos = nowNanos
            return
        }
        val elapsedNanos = (nowNanos - lastRefillNanos).coerceAtLeast(0L)
        if (elapsedNanos > 0L) {
            val elapsedSec = elapsedNanos / 1_000_000_000.0
            availableTokens = minOf(capacityBytes, availableTokens + elapsedSec * rate)
            lastRefillNanos = nowNanos
        }
    }
}

/**
 * `[FEAT-20]` Android Smart Bandwidth Throttling (QoS) Controller.
 *
 * Automatically caps `ParallelChunkedTransferEngine` aggregate throughput whenever an active phone
 * call (`FEAT-3`), Mac conference call (`FEAT-15`), live Zero-ADB screen mirror, or virtual webcam
 * stream is running, and restores full speed cleanly once those sessions end.
 */
class BandwidthQosController(
    clockNanos: () -> Long = { System.nanoTime() }
) {
    val rateLimiter = TokenBucketRateLimiter(clockNanos = clockNanos)

    private val lock = Any()
    private val activeAutoReasons = linkedSetOf<QosActivityReason>()
    private var conferenceAppName: String? = null
    private var manualCapMbps: Double? = null

    private val _status = MutableStateFlow(QosThrottleStatus.UNLIMITED)
    val status: StateFlow<QosThrottleStatus> = _status.asStateFlow()

    fun setPhoneCallActive(active: Boolean) {
        updateAutoReason(QosActivityReason.PHONE_CALL, active)
    }

    fun setConferenceCallActive(active: Boolean, appName: String? = null) {
        synchronized(lock) {
            conferenceAppName = if (active) appName?.takeIf { it.isNotBlank() } else null
        }
        updateAutoReason(QosActivityReason.CONFERENCE_CALL, active)
    }

    fun setScreenMirrorActive(active: Boolean) {
        updateAutoReason(QosActivityReason.SCREEN_MIRROR, active)
    }

    fun setWebcamStreamActive(active: Boolean) {
        updateAutoReason(QosActivityReason.VIRTUAL_WEBCAM, active)
    }

    fun setManualCapMbps(mbps: Double?) {
        synchronized(lock) {
            manualCapMbps = if (mbps != null && mbps.isFinite() && mbps > 0.0 && mbps < 1000.0) {
                mbps
            } else {
                null
            }
            recomputeLocked()
        }
    }

    fun clearAllAutomaticSignals() {
        synchronized(lock) {
            activeAutoReasons.clear()
            conferenceAppName = null
            recomputeLocked()
        }
    }

    suspend fun acquireBytes(byteCount: Int) {
        rateLimiter.acquireBytes(byteCount)
    }

    private fun updateAutoReason(reason: QosActivityReason, active: Boolean) {
        synchronized(lock) {
            if (active) {
                activeAutoReasons.add(reason)
            } else {
                activeAutoReasons.remove(reason)
            }
            recomputeLocked()
        }
    }

    private fun recomputeLocked() {
        val reasons = activeAutoReasons.toMutableSet()
        val candidates = mutableListOf<Pair<QosActivityReason, Double>>()
        activeAutoReasons.forEach { candidates.add(it to it.defaultCapMbps) }
        manualCapMbps?.let { cap ->
            reasons.add(QosActivityReason.MANUAL_CAP)
            candidates.add(QosActivityReason.MANUAL_CAP to cap)
        }

        if (candidates.isEmpty()) {
            rateLimiter.setRateLimitBytesPerSecond(null)
            _status.value = QosThrottleStatus.UNLIMITED
            return
        }

        val winning = candidates.minWith(
            compareBy<Pair<QosActivityReason, Double>> { it.second }
                .thenBy { it.first.displayPriority }
        )

        val capMbps = winning.second
        val capBps = (capMbps * 1_000_000.0) / 8.0
        rateLimiter.setRateLimitBytesPerSecond(capBps)

        val reasonLabel = if (winning.first == QosActivityReason.CONFERENCE_CALL && !conferenceAppName.isNullOrBlank()) {
            "$conferenceAppName Call Active"
        } else {
            winning.first.displayLabel
        }
        val rounded = capMbps.roundToInt()
        val badge = if (winning.first == QosActivityReason.MANUAL_CAP) {
            "QoS $rounded Mbps"
        } else {
            "QoS $rounded Mbps · $reasonLabel"
        }

        _status.value = QosThrottleStatus(
            isThrottled = true,
            effectiveCapMbps = capMbps,
            effectiveCapBytesPerSecond = capBps,
            activeReasons = reasons.toSet(),
            primaryReasonLabel = reasonLabel,
            badgeText = badge
        )
    }
}
