package com.droidlink.app

import com.droidlink.app.productivity.MacRemoteActionKind
import com.droidlink.app.productivity.OtpCodeExtractor
import com.droidlink.app.protocol.FocusTimerSyncPayload
import com.droidlink.app.protocol.HandoffActivityPayload
import com.droidlink.app.protocol.HandoffResumePayload
import com.droidlink.app.protocol.MacActionExecPayload
import com.droidlink.app.protocol.MacActionResultPayload
import com.droidlink.app.protocol.OtpCodeBridgePayload
import com.droidlink.app.protocol.ProtocolCodec
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class Phase4ContinuityV3Test {

    @Test
    fun otpCodeExtractor_extractsReal2faCodesAndRejectsNonOtpNumbers() {
        assertEquals("482910", OtpCodeExtractor.extract("G-482910 is your Google verification code."))
        assertEquals("739201", OtpCodeExtractor.extract("Your GitHub login verification code is 739201. Do not share it."))
        assertEquals("314159", OtpCodeExtractor.extract("Use 314-159 as your one-time security passcode."))
        assertEquals("820411", OtpCodeExtractor.extract("Your 2FA code: 820 411"))
        assertEquals("90418273", OtpCodeExtractor.extract("Confirm sign-in with authentication code 90418273"))

        // Non-OTP messages must never trigger false positives
        assertNull(OtpCodeExtractor.extract("Your package #847291 has shipped for $1299."))
        assertNull(OtpCodeExtractor.extract("See you in 2026 at gate 4510!"))
        assertNull(OtpCodeExtractor.extract("Meeting reminder: call 5551234 at 3pm"))
        assertNull(OtpCodeExtractor.extract(""))
    }

    @Test
    fun macRemoteActionKind_enforcesStrictAllowlist() {
        assertTrue(MacRemoteActionKind.isAllowed("lock_screen"))
        assertTrue(MacRemoteActionKind.isAllowed("toggle_caffeine"))
        assertTrue(MacRemoteActionKind.isAllowed("capture_screenshot"))
        assertTrue(MacRemoteActionKind.isAllowed("toggle_mute"))
        assertTrue(MacRemoteActionKind.isAllowed("toggle_dark_mode"))
        assertTrue(MacRemoteActionKind.isAllowed("sleep_display"))
        assertTrue(MacRemoteActionKind.isAllowed("open_clipboard_url"))

        assertFalse(MacRemoteActionKind.isAllowed("rm -rf /"))
        assertFalse(MacRemoteActionKind.isAllowed("sh -c id"))
        assertNull(MacRemoteActionKind.fromWire("arbitrary_shell_command"))
    }

    @Test
    fun phase4ContinuityPayloads_roundTripCleanly() {
        val handoff = HandoffActivityPayload(
            activityId = "act-1",
            kind = "browser_url",
            title = "GitHub PR #300",
            url = "https://github.com/example/droidlink/pull/300",
            sourceDeviceName = "Pixel 9 Pro",
            sourcePlatform = "android",
            expiresAtMs = 1_800_000_000_000L
        )
        assertEquals(
            handoff,
            ProtocolCodec.json.decodeFromString(
                HandoffActivityPayload.serializer(),
                ProtocolCodec.json.encodeToString(HandoffActivityPayload.serializer(), handoff)
            )
        )

        val resume = HandoffResumePayload(activityId = "act-1", accepted = true, targetPlatform = "macos")
        assertEquals(
            resume,
            ProtocolCodec.json.decodeFromString(
                HandoffResumePayload.serializer(),
                ProtocolCodec.json.encodeToString(HandoffResumePayload.serializer(), resume)
            )
        )

        val exec = MacActionExecPayload(actionId = "a-9", actionKind = "toggle_caffeine")
        assertEquals(
            exec,
            ProtocolCodec.json.decodeFromString(
                MacActionExecPayload.serializer(),
                ProtocolCodec.json.encodeToString(MacActionExecPayload.serializer(), exec)
            )
        )

        val res = MacActionResultPayload(
            actionId = "a-9",
            actionKind = "toggle_caffeine",
            success = true,
            message = "Mac Keep Awake enabled",
            caffeineActive = true
        )
        assertEquals(
            res,
            ProtocolCodec.json.decodeFromString(
                MacActionResultPayload.serializer(),
                ProtocolCodec.json.encodeToString(MacActionResultPayload.serializer(), res)
            )
        )

        val otp = OtpCodeBridgePayload(
            otpId = "otp-7",
            code = "654321",
            sender = "GitHub",
            appName = "Messages",
            receivedAtMs = 1_700_000_000_000L,
            expiresAtMs = 1_700_000_090_000L
        )
        assertEquals(
            otp,
            ProtocolCodec.json.decodeFromString(
                OtpCodeBridgePayload.serializer(),
                ProtocolCodec.json.encodeToString(OtpCodeBridgePayload.serializer(), otp)
            )
        )

        val focus = FocusTimerSyncPayload(
            sessionId = "focus-25",
            label = "Deep Focus",
            phase = "focus",
            durationSeconds = 1500,
            remainingSeconds = 1420,
            isRunning = true,
            updatedAtMs = 1_700_000_080_000L,
            autoDndEnabled = true
        )
        assertEquals(
            focus,
            ProtocolCodec.json.decodeFromString(
                FocusTimerSyncPayload.serializer(),
                ProtocolCodec.json.encodeToString(FocusTimerSyncPayload.serializer(), focus)
            )
        )
    }
}
