package com.macconnect.app.sync

import android.Manifest
import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.provider.CallLog
import android.provider.ContactsContract
import android.telecom.TelecomManager
import android.telephony.SmsManager
import android.telephony.TelephonyCallback
import android.telephony.TelephonyManager
import androidx.core.content.ContextCompat
import com.macconnect.app.protocol.BatteryStatusPayload
import com.macconnect.app.protocol.CallActionPayload
import com.macconnect.app.protocol.CallEventPayload
import com.macconnect.app.protocol.SmsReplyPayload
import java.util.UUID

class CallAndSmsMonitor(
    context: Context,
    private val onBatteryChanged: (BatteryStatusPayload) -> Unit,
    private val onCallEvent: (CallEventPayload) -> Unit
) {
    private val appContext = context.applicationContext
    private val telephony = appContext.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
    private val telecom = appContext.getSystemService(Context.TELECOM_SERVICE) as? TelecomManager

    private var batteryReceiverRegistered = false
    private var callCallback: CallStateCallbackImpl? = null
    private var lastBatterySent: BatteryStatusPayload? = null
    private var activeCallId: String? = null
    private var lastCallState: Int = TelephonyManager.CALL_STATE_IDLE
    private var lastRingingNumber: String = ""

    private val batteryReceiver = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context?, intent: Intent?) {
            val data = intent ?: return
            val level = data.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
            val scale = data.getIntExtra(BatteryManager.EXTRA_SCALE, 100).coerceAtLeast(1)
            if (level < 0) return
            val pct = ((level.toDouble() * 100.0) / scale.toDouble()).toInt().coerceIn(0, 100)
            val status = data.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
            val charging = status == BatteryManager.BATTERY_STATUS_CHARGING
            val full = status == BatteryManager.BATTERY_STATUS_FULL
            val tempTenths = data.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, -1)
            val tempC = if (tempTenths > 0) tempTenths / 10.0 else null
            val payload = BatteryStatusPayload(
                percent = pct,
                isCharging = charging,
                isFull = full,
                temperatureC = tempC,
                lowBatteryWarning = pct <= 15 && !charging
            )
            // [OPT-6] Debounce strictly to % / charging / full / low-battery transitions (ignore thermal jitter)
            val prev = lastBatterySent
            val meaningfulChange = prev == null ||
                prev.percent != payload.percent ||
                prev.isCharging != payload.isCharging ||
                prev.isFull != payload.isFull ||
                prev.lowBatteryWarning != payload.lowBatteryWarning
            if (meaningfulChange) {
                lastBatterySent = payload
                onBatteryChanged(payload)
            }
        }
    }

    private inner class CallStateCallbackImpl : TelephonyCallback(), TelephonyCallback.CallStateListener {
        override fun onCallStateChanged(state: Int) = handleCallStateChange(state)
    }

    fun start() {
        if (!batteryReceiverRegistered) {
            val sticky = appContext.registerReceiver(batteryReceiver, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            batteryReceiverRegistered = true
            sticky?.let { batteryReceiver.onReceive(appContext, it) }
        }
        registerTelephonyIfPermitted()
    }

    fun refreshPermissions() {
        registerTelephonyIfPermitted()
    }

    fun currentBatterySnapshot(): BatteryStatusPayload? = lastBatterySent

    fun stop() {
        if (batteryReceiverRegistered) {
            try { appContext.unregisterReceiver(batteryReceiver) } catch (_: Exception) {}
            batteryReceiverRegistered = false
        }
        callCallback?.let {
            try { telephony?.unregisterTelephonyCallback(it) } catch (_: Exception) {}
        }
        callCallback = null
    }

    private fun registerTelephonyIfPermitted() {
        if (callCallback != null) return
        if (ContextCompat.checkSelfPermission(appContext, Manifest.permission.READ_PHONE_STATE) != PackageManager.PERMISSION_GRANTED) {
            return
        }
        val cb = CallStateCallbackImpl()
        try {
            telephony?.registerTelephonyCallback(appContext.mainExecutor, cb)
            callCallback = cb
        } catch (_: SecurityException) {
        }
    }

    private fun handleCallStateChange(newState: Int) {
        val canControlCalls = ContextCompat.checkSelfPermission(
            appContext,
            Manifest.permission.ANSWER_PHONE_CALLS
        ) == PackageManager.PERMISSION_GRANTED

        when (newState) {
            TelephonyManager.CALL_STATE_RINGING -> {
                val cid = UUID.randomUUID().toString()
                activeCallId = cid
                val number = queryLatestIncomingNumber().ifEmpty { "Incoming Call" }
                lastRingingNumber = number
                onCallEvent(
                    CallEventPayload(
                        callId = cid,
                        state = "ringing",
                        phoneNumber = number,
                        callerName = lookupContactName(appContext, number),
                        timestampMs = System.currentTimeMillis(),
                        canAnswer = canControlCalls,
                        canReject = canControlCalls
                    )
                )
            }
            TelephonyManager.CALL_STATE_OFFHOOK -> {
                val cid = activeCallId ?: UUID.randomUUID().toString().also { activeCallId = it }
                val num = lastRingingNumber.ifEmpty { "Active Call" }
                onCallEvent(
                    CallEventPayload(
                        callId = cid,
                        state = "ongoing",
                        phoneNumber = num,
                        callerName = lookupContactName(appContext, num),
                        timestampMs = System.currentTimeMillis(),
                        canAnswer = false,
                        canReject = canControlCalls
                    )
                )
            }
            TelephonyManager.CALL_STATE_IDLE -> {
                val cid = activeCallId
                if (cid != null) {
                    val missed = lastCallState == TelephonyManager.CALL_STATE_RINGING
                    val num = lastRingingNumber.ifEmpty { "Caller" }
                    onCallEvent(
                        CallEventPayload(
                            callId = cid,
                            state = if (missed) "missed" else "ended",
                            phoneNumber = num,
                            callerName = lookupContactName(appContext, num),
                            timestampMs = System.currentTimeMillis(),
                            canAnswer = false,
                            canReject = false
                        )
                    )
                }
                activeCallId = null
                lastRingingNumber = ""
            }
        }
        lastCallState = newState
    }

    @SuppressLint("MissingPermission")
    @Suppress("DEPRECATION")
    fun handleMacCallAction(action: CallActionPayload) {
        if (ContextCompat.checkSelfPermission(appContext, Manifest.permission.ANSWER_PHONE_CALLS) != PackageManager.PERMISSION_GRANTED) {
            return
        }
        try {
            when (action.action) {
                "answer" -> telecom?.acceptRingingCall()
                "reject" -> telecom?.endCall()
            }
        } catch (_: Exception) {
        }
    }

    fun handleMacSmsReply(reply: SmsReplyPayload) {
        val text = reply.body.trim()
        if (text.isEmpty()) return

        if (!reply.notifKey.isNullOrEmpty() &&
            MacConnectNotificationListener.sendInlineReplyFromMac(appContext, reply.notifKey, text)
        ) {
            return
        }

        if (ContextCompat.checkSelfPermission(appContext, Manifest.permission.SEND_SMS) != PackageManager.PERMISSION_GRANTED) {
            return
        }
        if (reply.recipientNumber.isBlank()) return
        try {
            val smsManager = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                appContext.getSystemService(SmsManager::class.java)
            } else {
                @Suppress("DEPRECATION")
                SmsManager.getDefault()
            }
            val parts = smsManager?.divideMessage(text)
            if (parts != null && parts.size > 1) {
                smsManager.sendMultipartTextMessage(reply.recipientNumber, null, parts, null, null)
            } else {
                smsManager?.sendTextMessage(reply.recipientNumber, null, text, null, null)
            }
        } catch (_: Exception) {
        }
    }

    private fun queryLatestIncomingNumber(): String {
        if (ContextCompat.checkSelfPermission(appContext, Manifest.permission.READ_CALL_LOG) != PackageManager.PERMISSION_GRANTED) {
            return ""
        }
        return try {
            appContext.contentResolver.query(
                CallLog.Calls.CONTENT_URI,
                arrayOf(CallLog.Calls.NUMBER),
                null,
                null,
                "${CallLog.Calls.DATE} DESC"
            )?.use { c ->
                if (c.moveToFirst()) c.getString(0).orEmpty() else ""
            }.orEmpty()
        } catch (_: Exception) {
            ""
        }
    }

    companion object {
        fun lookupContactName(context: Context, phoneNumber: String): String? {
            if (phoneNumber.isBlank()) return null
            if (ContextCompat.checkSelfPermission(context, Manifest.permission.READ_CONTACTS) != PackageManager.PERMISSION_GRANTED) {
                return null
            }
            return try {
                val uri = Uri.withAppendedPath(ContactsContract.PhoneLookup.CONTENT_FILTER_URI, Uri.encode(phoneNumber))
                context.contentResolver.query(
                    uri,
                    arrayOf(ContactsContract.PhoneLookup.DISPLAY_NAME),
                    null,
                    null,
                    null
                )?.use { cursor ->
                    if (cursor.moveToFirst()) cursor.getString(0) else null
                }
            } catch (_: Exception) {
                null
            }
        }
    }
}
