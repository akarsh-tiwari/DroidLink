package com.macconnect.app.sync

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.provider.Telephony
import com.macconnect.app.MacConnectApplication
import com.macconnect.app.protocol.SmsEventPayload
import java.util.UUID

class SmsReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context?, intent: Intent?) {
        val ctx = context ?: return
        if (intent?.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
        val repo = MacConnectApplication.repository(ctx)
        if (!repo.settings.value.smsSyncEnabled) return

        val messages = Telephony.Sms.Intents.getMessagesFromIntent(intent) ?: return
        if (messages.isEmpty()) return

        val grouped = messages.groupBy { it.displayOriginatingAddress.orEmpty() }
        for ((sender, parts) in grouped) {
            if (sender.isBlank()) continue
            val fullBody = parts.joinToString("") { it.displayMessageBody.orEmpty() }.trim()
            if (fullBody.isEmpty()) continue
            repo.onIncomingSmsForSmartOtp(sender, fullBody)
            repo.sendSmsReceived(
                SmsEventPayload(
                    messageId = UUID.randomUUID().toString(),
                    senderNumber = sender,
                    senderName = CallAndSmsMonitor.lookupContactName(ctx, sender),
                    body = fullBody.take(1500),
                    timestampMs = parts.first().timestampMillis,
                    notifKey = null
                )
            )
        }
    }
}
