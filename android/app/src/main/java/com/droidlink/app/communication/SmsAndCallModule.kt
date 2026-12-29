package com.droidlink.app.communication

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.CallLog
import android.provider.ContactsContract
import android.provider.Telephony
import android.telecom.PhoneAccountHandle
import android.telecom.TelecomManager
import android.telephony.SmsManager
import android.telephony.SubscriptionManager
import android.telephony.TelephonyCallback
import android.telephony.TelephonyManager
import androidx.core.content.ContextCompat
import com.droidlink.app.protocol.CallDeclinePayload
import com.droidlink.app.protocol.CallDialPayload
import com.droidlink.app.protocol.CallDialResultPayload
import com.droidlink.app.protocol.CallHistoryEntry
import com.droidlink.app.protocol.CallHistoryRequestPayload
import com.droidlink.app.protocol.CallHistoryResponsePayload
import com.droidlink.app.protocol.CallMissedAlertPayload
import com.droidlink.app.protocol.CallMutePayload
import com.droidlink.app.protocol.CallStatePayload
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.droidlink.app.protocol.SmsMessageItem
import com.droidlink.app.protocol.SmsMessagesRequestPayload
import com.droidlink.app.protocol.SmsMessagesResponsePayload
import com.droidlink.app.protocol.SmsSendPayload
import com.droidlink.app.protocol.SmsSendResultPayload
import com.droidlink.app.protocol.SmsThreadItem
import com.droidlink.app.protocol.SmsThreadsRequestPayload
import com.droidlink.app.protocol.SmsThreadsResponsePayload
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/**
 * Full Android Communication Suite backend:
 * - Reads SMS & MMS threads and messages via ContentResolver with contact display name lookup
 * - Sends SMS replies from Mac via SmsManager with sent-status callback
 * - Streams real-time incoming SMS to Mac
 * - Dials, answers, declines, ends, and mutes calls via TelecomManager + AudioManager
 * - Detects missed calls (RINGING -> IDLE without OFFHOOK) and pushes `call_missed_alert` to Mac
 */
class SmsAndCallModule(
    context: Context,
    private val router: DroidLinkTransportRouter
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val telecomManager = appContext.getSystemService(Context.TELECOM_SERVICE) as TelecomManager
    private val telephonyManager = appContext.getSystemService(Context.TELEPHONY_SERVICE) as TelephonyManager
    private val audioManager = appContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager

    override val handledTypes: Set<String> = setOf(
        MessageTypes.SMS_THREADS_REQUEST,
        MessageTypes.SMS_MESSAGES_REQUEST,
        MessageTypes.SMS_SEND,
        MessageTypes.CALL_DIAL,
        MessageTypes.CALL_ANSWER,
        MessageTypes.CALL_DECLINE,
        MessageTypes.CALL_END,
        MessageTypes.CALL_MUTE,
        MessageTypes.CALL_HISTORY_REQUEST
    )

    private val _requireDialConfirmation = MutableStateFlow(false)
    val requireDialConfirmation: StateFlow<Boolean> = _requireDialConfirmation.asStateFlow()

    private val _pendingDialRequest = MutableStateFlow<String?>(null)
    val pendingDialRequest: StateFlow<String?> = _pendingDialRequest.asStateFlow()

    @Volatile
    private var pendingDialSimSlot: Int? = null

    /** Optional hook forwarding incoming SMS to `[FEAT-19]` Smart OTP Auto-Fill. */
    @Volatile
    var onIncomingSmsObserved: ((sender: String, body: String) -> Unit)? = null

    /** Optional hook forwarding live call state transitions to `[FEAT-15]` Context-Aware Automation. */
    @Volatile
    var onCallStateObserved: ((CallStatePayload) -> Unit)? = null

    fun setRequireDialConfirmation(enabled: Boolean) {
        _requireDialConfirmation.value = enabled
    }

    fun confirmPendingDial() {
        val number = _pendingDialRequest.value ?: return
        val slot = pendingDialSimSlot
        _pendingDialRequest.value = null
        pendingDialSimSlot = null
        scope.launch {
            val result = dialPhoneNumber(number, simSlot = slot, forceConfirmed = true)
            router.send(
                type = MessageTypes.CALL_DIAL_RESULT,
                payload = result,
                serializer = CallDialResultPayload.serializer()
            )
        }
    }

    fun cancelPendingDial() {
        val number = _pendingDialRequest.value ?: return
        _pendingDialRequest.value = null
        scope.launch {
            router.send(
                type = MessageTypes.CALL_DIAL_RESULT,
                payload = CallDialResultPayload(
                    phoneNumber = number,
                    accepted = false,
                    message = "Call cancelled on Android"
                ),
                serializer = CallDialResultPayload.serializer()
            )
        }
    }

    private val contactNameCache = ConcurrentHashMap<String, String>()
    private var smsReceivedReceiver: BroadcastReceiver? = null
    private var phoneStateReceiver: BroadcastReceiver? = null
    private var telephonyCallback: Any? = null

    @Volatile
    private var currentCallId: String? = null

    @Volatile
    private var currentCallNumber: String = ""

    @Volatile
    private var currentCallState: Int = TelephonyManager.CALL_STATE_IDLE

    @Volatile
    private var wasRingingWithoutAnswer: Boolean = false

    @Volatile
    private var currentCallStartedAt: Long? = null

    fun startMonitoring() {
        registerSmsReceiver()
        registerCallStateMonitoring()
    }

    fun stopMonitoring() {
        smsReceivedReceiver?.let { runCatching { appContext.unregisterReceiver(it) } }
        smsReceivedReceiver = null
        phoneStateReceiver?.let { runCatching { appContext.unregisterReceiver(it) } }
        phoneStateReceiver = null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            (telephonyCallback as? TelephonyCallback)?.let { cb ->
                runCatching { telephonyManager.unregisterTelephonyCallback(cb) }
            }
        }
        telephonyCallback = null
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.SMS_THREADS_REQUEST -> {
                val req = ProtocolCodec.decodePayload(envelope, SmsThreadsRequestPayload.serializer())
                val threads = querySmsThreads(limit = req.limit, offset = req.offset)
                router.send(
                    type = MessageTypes.SMS_THREADS_RESPONSE,
                    payload = SmsThreadsResponsePayload(threads = threads),
                    serializer = SmsThreadsResponsePayload.serializer(),
                    targetDeviceId = envelope.deviceId
                )
            }

            MessageTypes.SMS_MESSAGES_REQUEST -> {
                val req = ProtocolCodec.decodePayload(envelope, SmsMessagesRequestPayload.serializer())
                val messages = queryThreadMessages(
                    threadId = req.threadId,
                    limit = req.limit,
                    beforeTimestamp = req.beforeTimestamp
                )
                router.send(
                    type = MessageTypes.SMS_MESSAGES_RESPONSE,
                    payload = SmsMessagesResponsePayload(threadId = req.threadId, messages = messages),
                    serializer = SmsMessagesResponsePayload.serializer(),
                    targetDeviceId = envelope.deviceId
                )
            }

            MessageTypes.SMS_SEND -> {
                val req = ProtocolCodec.decodePayload(envelope, SmsSendPayload.serializer())
                sendSmsMessage(req, requesterDeviceId = envelope.deviceId)
            }

            MessageTypes.CALL_DIAL -> {
                val req = ProtocolCodec.decodePayload(envelope, CallDialPayload.serializer())
                val result = dialPhoneNumber(
                    phoneNumber = req.phoneNumber,
                    simSlot = req.simSlot,
                    forceConfirmed = req.confirmed && !_requireDialConfirmation.value
                )
                router.send(
                    type = MessageTypes.CALL_DIAL_RESULT,
                    payload = result,
                    serializer = CallDialResultPayload.serializer(),
                    targetDeviceId = envelope.deviceId
                )
            }

            MessageTypes.CALL_HISTORY_REQUEST -> {
                val req = ProtocolCodec.decodePayload(envelope, CallHistoryRequestPayload.serializer())
                val resp = queryCallHistory(limit = req.limit, offset = req.offset)
                router.send(
                    type = MessageTypes.CALL_HISTORY_RESPONSE,
                    payload = resp,
                    serializer = CallHistoryResponsePayload.serializer(),
                    targetDeviceId = envelope.deviceId
                )
            }

            MessageTypes.CALL_ANSWER -> answerIncomingCall()
            MessageTypes.CALL_DECLINE -> {
                val decline = runCatching {
                    ProtocolCodec.decodePayload(envelope, CallDeclinePayload.serializer())
                }.getOrNull()
                val callerToReply = currentCallNumber.takeIf { it.isNotBlank() && it != "Unknown" }
                declineOrEndCall()
                val quickReply = decline?.rejectSms?.trim()
                if (!quickReply.isNullOrEmpty() && callerToReply != null) {
                    sendSmsMessage(
                        SmsSendPayload(
                            requestId = UUID.randomUUID().toString(),
                            address = callerToReply,
                            body = quickReply
                        ),
                        requesterDeviceId = envelope.deviceId
                    )
                }
            }
            MessageTypes.CALL_END -> declineOrEndCall()

            MessageTypes.CALL_MUTE -> {
                val req = ProtocolCodec.decodePayload(envelope, CallMutePayload.serializer())
                audioManager.isMicrophoneMute = req.muted
                emitCurrentCallState()
            }
        }
    }

    // MARK: - SMS / MMS Reading

    private fun querySmsThreads(limit: Int, offset: Int): List<SmsThreadItem> {
        if (!hasPermission(Manifest.permission.READ_SMS)) return emptyList()

        // Aggregate SMS + MMS threads cleanly by thread_id from Telephony.Sms & Telephony.Mms
        val threadMap = LinkedHashMap<String, SmsThreadItem>()
        val smsUri = Telephony.Sms.CONTENT_URI
        val projection = arrayOf(
            Telephony.Sms.THREAD_ID,
            Telephony.Sms.ADDRESS,
            Telephony.Sms.BODY,
            Telephony.Sms.DATE,
            Telephony.Sms.READ
        )

        appContext.contentResolver.query(
            smsUri,
            projection,
            null,
            null,
            "${Telephony.Sms.DATE} DESC"
        )?.use { cursor ->
            val threadCol = cursor.getColumnIndexOrThrow(Telephony.Sms.THREAD_ID)
            val addrCol = cursor.getColumnIndexOrThrow(Telephony.Sms.ADDRESS)
            val bodyCol = cursor.getColumnIndexOrThrow(Telephony.Sms.BODY)
            val dateCol = cursor.getColumnIndexOrThrow(Telephony.Sms.DATE)
            val readCol = cursor.getColumnIndexOrThrow(Telephony.Sms.READ)

            while (cursor.moveToNext()) {
                val tid = cursor.getString(threadCol) ?: continue
                val addr = cursor.getString(addrCol).orEmpty()
                val body = cursor.getString(bodyCol).orEmpty()
                val date = cursor.getLong(dateCol)
                val unread = if (cursor.getInt(readCol) == 0) 1 else 0

                val existing = threadMap[tid]
                if (existing == null) {
                    threadMap[tid] = SmsThreadItem(
                        threadId = tid,
                        addresses = if (addr.isNotBlank()) listOf(addr) else emptyList(),
                        contactName = resolveContactName(addr),
                        snippet = body,
                        timestamp = date,
                        unreadCount = unread,
                        isMms = false
                    )
                } else {
                    threadMap[tid] = existing.copy(unreadCount = existing.unreadCount + unread)
                }
            }
        }

        // Merge recent MMS threads
        runCatching {
            appContext.contentResolver.query(
                Telephony.Mms.CONTENT_URI,
                arrayOf(Telephony.Mms._ID, Telephony.Mms.THREAD_ID, Telephony.Mms.DATE, Telephony.Mms.READ),
                null,
                null,
                "${Telephony.Mms.DATE} DESC"
            )?.use { cursor ->
                val idCol = cursor.getColumnIndexOrThrow(Telephony.Mms._ID)
                val threadCol = cursor.getColumnIndexOrThrow(Telephony.Mms.THREAD_ID)
                val dateCol = cursor.getColumnIndexOrThrow(Telephony.Mms.DATE)
                val readCol = cursor.getColumnIndexOrThrow(Telephony.Mms.READ)

                while (cursor.moveToNext()) {
                    val mmsId = cursor.getString(idCol) ?: continue
                    val tid = cursor.getString(threadCol) ?: continue
                    val tsMs = cursor.getLong(dateCol) * 1000L
                    val unread = if (cursor.getInt(readCol) == 0) 1 else 0
                    val existing = threadMap[tid]
                    if (existing == null || tsMs > existing.timestamp) {
                        val (mmsText, _) = readMmsParts(mmsId)
                        val addr = readMmsSenderAddress(mmsId) ?: existing?.addresses?.firstOrNull().orEmpty()
                        threadMap[tid] = SmsThreadItem(
                            threadId = tid,
                            addresses = if (addr.isNotBlank()) listOf(addr) else existing?.addresses.orEmpty(),
                            contactName = resolveContactName(addr) ?: existing?.contactName,
                            snippet = mmsText.ifBlank { "[MMS Attachment]" },
                            timestamp = tsMs,
                            unreadCount = (existing?.unreadCount ?: 0) + unread,
                            isMms = true
                        )
                    }
                }
            }
        }

        return threadMap.values
            .sortedByDescending { it.timestamp }
            .drop(offset)
            .take(limit)
    }

    private fun queryThreadMessages(
        threadId: String,
        limit: Int,
        beforeTimestamp: Long?
    ): List<SmsMessageItem> {
        if (!hasPermission(Manifest.permission.READ_SMS)) return emptyList()
        val results = mutableListOf<SmsMessageItem>()

        // 1. Query SMS in thread
        val selection = buildString {
            append("${Telephony.Sms.THREAD_ID} = ?")
            if (beforeTimestamp != null) append(" AND ${Telephony.Sms.DATE} < ?")
        }
        val selectionArgs = if (beforeTimestamp != null) {
            arrayOf(threadId, beforeTimestamp.toString())
        } else {
            arrayOf(threadId)
        }

        appContext.contentResolver.query(
            Telephony.Sms.CONTENT_URI,
            arrayOf(
                Telephony.Sms._ID,
                Telephony.Sms.ADDRESS,
                Telephony.Sms.BODY,
                Telephony.Sms.DATE,
                Telephony.Sms.TYPE
            ),
            selection,
            selectionArgs,
            "${Telephony.Sms.DATE} DESC"
        )?.use { cursor ->
            val idCol = cursor.getColumnIndexOrThrow(Telephony.Sms._ID)
            val addrCol = cursor.getColumnIndexOrThrow(Telephony.Sms.ADDRESS)
            val bodyCol = cursor.getColumnIndexOrThrow(Telephony.Sms.BODY)
            val dateCol = cursor.getColumnIndexOrThrow(Telephony.Sms.DATE)
            val typeCol = cursor.getColumnIndexOrThrow(Telephony.Sms.TYPE)

            var count = 0
            while (cursor.moveToNext() && count < limit) {
                val addr = cursor.getString(addrCol).orEmpty()
                val type = cursor.getInt(typeCol)
                val isIncoming = (type == Telephony.Sms.MESSAGE_TYPE_INBOX)
                results.add(
                    SmsMessageItem(
                        messageId = "sms_${cursor.getString(idCol)}",
                        threadId = threadId,
                        address = addr,
                        contactName = resolveContactName(addr),
                        body = cursor.getString(bodyCol).orEmpty(),
                        timestamp = cursor.getLong(dateCol),
                        isIncoming = isIncoming,
                        isMms = false,
                        status = if (isIncoming) "received" else "sent",
                        attachmentMimeTypes = emptyList()
                    )
                )
                count++
            }
        }

        // 2. Query MMS in thread
        runCatching {
            appContext.contentResolver.query(
                Telephony.Mms.CONTENT_URI,
                arrayOf(
                    Telephony.Mms._ID,
                    Telephony.Mms.DATE,
                    Telephony.Mms.MESSAGE_BOX
                ),
                "${Telephony.Mms.THREAD_ID} = ?",
                arrayOf(threadId),
                "${Telephony.Mms.DATE} DESC"
            )?.use { cursor ->
                val idCol = cursor.getColumnIndexOrThrow(Telephony.Mms._ID)
                val dateCol = cursor.getColumnIndexOrThrow(Telephony.Mms.DATE)
                val boxCol = cursor.getColumnIndexOrThrow(Telephony.Mms.MESSAGE_BOX)

                var count = 0
                while (cursor.moveToNext() && count < limit) {
                    val mmsId = cursor.getString(idCol) ?: continue
                    val tsMs = cursor.getLong(dateCol) * 1000L
                    if (beforeTimestamp != null && tsMs >= beforeTimestamp) continue
                    val isIncoming = cursor.getInt(boxCol) == Telephony.Mms.MESSAGE_BOX_INBOX
                    val (bodyText, mimeTypes) = readMmsParts(mmsId)
                    val addr = readMmsSenderAddress(mmsId).orEmpty()
                    results.add(
                        SmsMessageItem(
                            messageId = "mms_$mmsId",
                            threadId = threadId,
                            address = addr,
                            contactName = resolveContactName(addr),
                            body = bodyText.ifBlank { "[MMS: ${mimeTypes.joinToString()}]" },
                            timestamp = tsMs,
                            isIncoming = isIncoming,
                            isMms = true,
                            status = if (isIncoming) "received" else "sent",
                            attachmentMimeTypes = mimeTypes
                        )
                    )
                    count++
                }
            }
        }

        return results.sortedBy { it.timestamp }.takeLast(limit)
    }

    private fun readMmsParts(mmsId: String): Pair<String, List<String>> {
        val textBuilder = StringBuilder()
        val mimes = mutableListOf<String>()
        val partUri = Uri.parse("content://mms/part")
        appContext.contentResolver.query(
            partUri,
            arrayOf("_id", "ct", "text"),
            "mid = ?",
            arrayOf(mmsId),
            null
        )?.use { c ->
            val ctCol = c.getColumnIndex("ct")
            val textCol = c.getColumnIndex("text")
            while (c.moveToNext()) {
                val ct = if (ctCol >= 0) c.getString(ctCol).orEmpty() else ""
                if (ct == "text/plain") {
                    val t = if (textCol >= 0) c.getString(textCol).orEmpty() else ""
                    if (t.isNotBlank()) {
                        if (textBuilder.isNotEmpty()) textBuilder.append('\n')
                        textBuilder.append(t)
                    }
                } else if (ct.isNotBlank() && ct != "application/smil") {
                    mimes.add(ct)
                }
            }
        }
        return textBuilder.toString() to mimes
    }

    private fun readMmsSenderAddress(mmsId: String): String? {
        val addrUri = Uri.parse("content://mms/$mmsId/addr")
        return appContext.contentResolver.query(
            addrUri,
            arrayOf("address", "type"),
            null,
            null,
            null
        )?.use { c ->
            val addrCol = c.getColumnIndex("address")
            while (c.moveToNext()) {
                val addr = if (addrCol >= 0) c.getString(addrCol) else null
                if (!addr.isNullOrBlank() && addr != "insert-address-token") {
                    return@use addr
                }
            }
            null
        }
    }

    // MARK: - SMS Sending

    private fun sendSmsMessage(req: SmsSendPayload, requesterDeviceId: String) {
        if (!hasPermission(Manifest.permission.SEND_SMS)) {
            sendSmsResult(
                requesterDeviceId,
                SmsSendResultPayload(
                    requestId = req.requestId,
                    success = false,
                    errorMessage = "SEND_SMS permission not granted on Android"
                )
            )
            return
        }

        val actionSent = "com.droidlink.app.SMS_SENT_${req.requestId}"
        val sentReceiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                runCatching { appContext.unregisterReceiver(this) }
                val ok = resultCode == Activity.RESULT_OK
                sendSmsResult(
                    requesterDeviceId,
                    SmsSendResultPayload(
                        requestId = req.requestId,
                        success = ok,
                        messageId = if (ok) "sent_${req.requestId}" else null,
                        threadId = req.threadId,
                        errorMessage = if (ok) null else "SMS carrier send failed (code=$resultCode)"
                    )
                )
            }
        }

        ContextCompat.registerReceiver(
            appContext,
            sentReceiver,
            IntentFilter(actionSent),
            ContextCompat.RECEIVER_NOT_EXPORTED
        )

        runCatching {
            val smsManager = resolveSmsManagerForSlot(req.simSlot)
            val parts = smsManager.divideMessage(req.body)
            val sentIntent = PendingIntent.getBroadcast(
                appContext,
                req.requestId.hashCode(),
                Intent(actionSent).setPackage(appContext.packageName),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )

            if (parts.size <= 1) {
                smsManager.sendTextMessage(req.address, null, req.body, sentIntent, null)
            } else {
                val sentIntents = ArrayList<PendingIntent>(parts.size).apply {
                    add(sentIntent)
                    repeat(parts.size - 1) {
                        add(
                            PendingIntent.getBroadcast(
                                appContext,
                                (req.requestId.hashCode() + it + 1),
                                Intent("com.droidlink.app.SMS_PART_NOOP").setPackage(appContext.packageName),
                                PendingIntent.FLAG_IMMUTABLE
                            )
                        )
                    }
                }
                smsManager.sendMultipartTextMessage(req.address, null, parts, sentIntents, null)
            }
        }.onFailure { err ->
            runCatching { appContext.unregisterReceiver(sentReceiver) }
            sendSmsResult(
                requesterDeviceId,
                SmsSendResultPayload(
                    requestId = req.requestId,
                    success = false,
                    errorMessage = err.localizedMessage ?: "Failed to dispatch SMS"
                )
            )
        }
    }

    private fun sendSmsResult(targetDeviceId: String, result: SmsSendResultPayload) {
        scope.launch {
            router.send(
                type = MessageTypes.SMS_SEND_RESULT,
                payload = result,
                serializer = SmsSendResultPayload.serializer(),
                targetDeviceId = targetDeviceId
            )
        }
    }

    // MARK: - Real-time Incoming SMS Broadcast Receiver

    private fun registerSmsReceiver() {
        if (smsReceivedReceiver != null) return
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
                val messages = Telephony.Sms.Intents.getMessagesFromIntent(intent)
                if (messages.isNullOrEmpty()) return

                val address = messages.first().originatingAddress.orEmpty()
                val body = messages.joinToString("") { it.messageBody.orEmpty() }
                val ts = messages.first().timestampMillis
                val threadId = runCatching {
                    Telephony.Threads.getOrCreateThreadId(appContext, address).toString()
                }.getOrDefault(address)

                val item = SmsMessageItem(
                    messageId = "incoming_${UUID.randomUUID()}",
                    threadId = threadId,
                    address = address,
                    contactName = resolveContactName(address),
                    body = body,
                    timestamp = ts,
                    isIncoming = true,
                    isMms = false,
                    status = "received",
                    attachmentMimeTypes = emptyList()
                )

                onIncomingSmsObserved?.invoke(address, body)

                scope.launch {
                    router.send(
                        type = MessageTypes.SMS_RECEIVED,
                        payload = item,
                        serializer = SmsMessageItem.serializer()
                    )
                }
            }
        }
        ContextCompat.registerReceiver(
            appContext,
            receiver,
            IntentFilter(Telephony.Sms.Intents.SMS_RECEIVED_ACTION),
            ContextCompat.RECEIVER_EXPORTED
        )
        smsReceivedReceiver = receiver
    }

    // MARK: - Call Dial, Answer, Decline, End & Missed Call Detection

    /**
     * Phase 3 (#5): Queries Android CallLog.Calls with pagination (`limit`, `offset`) and contact lookup.
     */
    fun queryCallHistory(limit: Int = 50, offset: Int = 0): CallHistoryResponsePayload {
        val safeLimit = limit.coerceIn(1, 200)
        val safeOffset = offset.coerceAtLeast(0)
        if (!hasPermission(Manifest.permission.READ_CALL_LOG)) {
            return CallHistoryResponsePayload(
                entries = emptyList(),
                offset = safeOffset,
                limit = safeLimit,
                hasMore = false,
                permissionGranted = false
            )
        }

        val allEntries = mutableListOf<CallHistoryEntry>()
        val projection = arrayOf(
            CallLog.Calls._ID,
            CallLog.Calls.NUMBER,
            CallLog.Calls.CACHED_NAME,
            CallLog.Calls.TYPE,
            CallLog.Calls.DATE,
            CallLog.Calls.DURATION
        )

        runCatching {
            appContext.contentResolver.query(
                CallLog.Calls.CONTENT_URI,
                projection,
                null,
                null,
                "${CallLog.Calls.DATE} DESC"
            )?.use { cursor ->
                val idCol = cursor.getColumnIndex(CallLog.Calls._ID)
                val numCol = cursor.getColumnIndex(CallLog.Calls.NUMBER)
                val nameCol = cursor.getColumnIndex(CallLog.Calls.CACHED_NAME)
                val typeCol = cursor.getColumnIndex(CallLog.Calls.TYPE)
                val dateCol = cursor.getColumnIndex(CallLog.Calls.DATE)
                val durCol = cursor.getColumnIndex(CallLog.Calls.DURATION)

                var rowIndex = 0
                val targetEnd = safeOffset + safeLimit + 1
                while (cursor.moveToNext() && rowIndex < targetEnd) {
                    if (rowIndex >= safeOffset) {
                        val callId = if (idCol >= 0) cursor.getString(idCol) else rowIndex.toString()
                        val number = if (numCol >= 0) cursor.getString(numCol).orEmpty() else ""
                        val cachedName = if (nameCol >= 0) cursor.getString(nameCol)?.takeIf { it.isNotBlank() } else null
                        val rawType = if (typeCol >= 0) cursor.getInt(typeCol) else CallLog.Calls.INCOMING_TYPE
                        val date = if (dateCol >= 0) cursor.getLong(dateCol) else 0L
                        val duration = if (durCol >= 0) cursor.getLong(durCol) else 0L

                        allEntries.add(
                            CallHistoryEntry(
                                callId = callId,
                                phoneNumber = number.ifBlank { "Unknown" },
                                contactName = cachedName ?: resolveContactName(number),
                                callType = mapCallLogType(rawType),
                                timestamp = date,
                                durationSeconds = duration.coerceAtLeast(0L)
                            )
                        )
                    }
                    rowIndex++
                }
            }
        }

        val hasMore = allEntries.size > safeLimit
        val page = if (hasMore) allEntries.take(safeLimit) else allEntries
        return CallHistoryResponsePayload(
            entries = page,
            offset = safeOffset,
            limit = safeLimit,
            hasMore = hasMore,
            permissionGranted = true
        )
    }

    @SuppressLint("MissingPermission")
    private fun resolveSmsManagerForSlot(simSlot: Int?): SmsManager {
        val defaultManager = appContext.getSystemService(SmsManager::class.java)
        if (simSlot == null || !hasPermission(Manifest.permission.READ_PHONE_STATE)) {
            return defaultManager
        }
        val subManager = appContext.getSystemService(Context.TELEPHONY_SUBSCRIPTION_SERVICE) as? SubscriptionManager
            ?: return defaultManager
        val subs = runCatching { subManager.activeSubscriptionInfoList.orEmpty() }.getOrDefault(emptyList())
        val slots = subs.map { SimSlotDescriptor(slotIndex = it.simSlotIndex, subscriptionId = it.subscriptionId) }
        val resolvedSubId = DualSimSelector.resolveSubscriptionId(slots, simSlot) ?: return defaultManager
        return runCatching { defaultManager.createForSubscriptionId(resolvedSubId) }.getOrDefault(defaultManager)
    }

    @SuppressLint("MissingPermission")
    private fun resolvePhoneAccountHandleForSlot(simSlot: Int?): PhoneAccountHandle? {
        if (simSlot == null || !hasPermission(Manifest.permission.READ_PHONE_STATE)) return null
        val handles = runCatching { telecomManager.callCapablePhoneAccounts }.getOrDefault(emptyList())
        return DualSimSelector.selectPhoneAccount(handles, simSlot)
    }

    @SuppressLint("MissingPermission")
    internal fun dialPhoneNumber(
        phoneNumber: String,
        simSlot: Int? = null,
        forceConfirmed: Boolean = true
    ): CallDialResultPayload {
        val sanitized = phoneNumber.filter { it.isDigit() || it in "+*#-" }.trim()
        if (sanitized.isEmpty()) {
            return CallDialResultPayload(
                phoneNumber = phoneNumber,
                accepted = false,
                message = "Invalid phone number"
            )
        }
        if (_requireDialConfirmation.value && !forceConfirmed) {
            _pendingDialRequest.value = sanitized
            pendingDialSimSlot = simSlot
            return CallDialResultPayload(
                phoneNumber = sanitized,
                accepted = false,
                awaitingConfirmation = true,
                message = "Waiting for confirmation on Android"
            )
        }
        val uri = Uri.fromParts("tel", sanitized, null)
        val selectedAccount = resolvePhoneAccountHandleForSlot(simSlot)
        if (hasPermission(Manifest.permission.CALL_PHONE)) {
            val placed = runCatching {
                val extras = if (selectedAccount != null) {
                    Bundle().apply {
                        putParcelable(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE, selectedAccount)
                    }
                } else {
                    null
                }
                telecomManager.placeCall(uri, extras)
                true
            }.getOrDefault(false)
            if (placed) {
                val slotSuffix = simSlot?.let { " (SIM ${it + 1})" }.orEmpty()
                return CallDialResultPayload(
                    phoneNumber = sanitized,
                    accepted = true,
                    message = "Dialing $sanitized$slotSuffix"
                )
            }
            val callIntent = Intent(Intent.ACTION_CALL, uri).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                if (selectedAccount != null) {
                    putExtra(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE, selectedAccount)
                }
            }
            val started = runCatching { appContext.startActivity(callIntent); true }.getOrDefault(false)
            if (started) {
                val slotSuffix = simSlot?.let { " (SIM ${it + 1})" }.orEmpty()
                return CallDialResultPayload(
                    phoneNumber = sanitized,
                    accepted = true,
                    message = "Dialing $sanitized$slotSuffix"
                )
            }
        }
        val dialIntent = Intent(Intent.ACTION_DIAL, uri).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        runCatching { appContext.startActivity(dialIntent) }
        return CallDialResultPayload(
            phoneNumber = sanitized,
            accepted = false,
            permissionMissing = true,
            message = "CALL_PHONE permission missing — opened Android dialer with $sanitized"
        )
    }

    companion object {
        fun mapCallLogType(rawType: Int): String = when (rawType) {
            CallLog.Calls.OUTGOING_TYPE -> "outgoing"
            CallLog.Calls.MISSED_TYPE -> "missed"
            CallLog.Calls.REJECTED_TYPE, CallLog.Calls.BLOCKED_TYPE -> "rejected"
            else -> "incoming"
        }
    }

    @SuppressLint("MissingPermission")
    @Suppress("DEPRECATION")
    private fun answerIncomingCall() {
        if (!hasPermission(Manifest.permission.ANSWER_PHONE_CALLS)) return
        runCatching { telecomManager.acceptRingingCall() }
    }

    @SuppressLint("MissingPermission")
    @Suppress("DEPRECATION")
    private fun declineOrEndCall() {
        if (!hasPermission(Manifest.permission.ANSWER_PHONE_CALLS)) return
        runCatching { telecomManager.endCall() }
    }

    private fun registerCallStateMonitoring() {
        if (!hasPermission(Manifest.permission.READ_PHONE_STATE)) return

        // Broadcast receiver captures incoming phone number when READ_CALL_LOG is granted
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action != TelephonyManager.ACTION_PHONE_STATE_CHANGED) return
                @Suppress("DEPRECATION")
                val incomingNumber = intent.getStringExtra(TelephonyManager.EXTRA_INCOMING_NUMBER)
                if (!incomingNumber.isNullOrBlank()) {
                    currentCallNumber = incomingNumber
                }
                val stateStr = intent.getStringExtra(TelephonyManager.EXTRA_STATE)
                val mappedState = when (stateStr) {
                    TelephonyManager.EXTRA_STATE_RINGING -> TelephonyManager.CALL_STATE_RINGING
                    TelephonyManager.EXTRA_STATE_OFFHOOK -> TelephonyManager.CALL_STATE_OFFHOOK
                    else -> TelephonyManager.CALL_STATE_IDLE
                }
                handlePhoneStateTransition(mappedState)
            }
        }
        ContextCompat.registerReceiver(
            appContext,
            receiver,
            IntentFilter(TelephonyManager.ACTION_PHONE_STATE_CHANGED),
            ContextCompat.RECEIVER_EXPORTED
        )
        phoneStateReceiver = receiver

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val cb = object : TelephonyCallback(), TelephonyCallback.CallStateListener {
                override fun onCallStateChanged(state: Int) {
                    handlePhoneStateTransition(state)
                }
            }
            runCatching {
                telephonyManager.registerTelephonyCallback(appContext.mainExecutor, cb)
                telephonyCallback = cb
            }
        }
    }

    @Synchronized
    private fun handlePhoneStateTransition(newState: Int) {
        if (newState == currentCallState) return
        val prevState = currentCallState
        currentCallState = newState

        when (newState) {
            TelephonyManager.CALL_STATE_RINGING -> {
                currentCallId = UUID.randomUUID().toString()
                wasRingingWithoutAnswer = true
                currentCallStartedAt = null
                emitCurrentCallState()
            }

            TelephonyManager.CALL_STATE_OFFHOOK -> {
                if (currentCallId == null) {
                    currentCallId = UUID.randomUUID().toString()
                }
                wasRingingWithoutAnswer = false
                currentCallStartedAt = System.currentTimeMillis()
                emitCurrentCallState()
            }

            TelephonyManager.CALL_STATE_IDLE -> {
                val endedCallId = currentCallId ?: UUID.randomUUID().toString()
                val number = currentCallNumber.ifBlank { "Unknown" }
                val isMissed = (prevState == TelephonyManager.CALL_STATE_RINGING && wasRingingWithoutAnswer)

                emitCallState(
                    CallStatePayload(
                        callId = endedCallId,
                        state = "disconnected",
                        phoneNumber = number,
                        contactName = resolveContactName(number),
                        isIncoming = isMissed,
                        startedAt = currentCallStartedAt,
                        isMuted = false
                    )
                )

                if (isMissed) {
                    val missedAlert = CallMissedAlertPayload(
                        callId = endedCallId,
                        phoneNumber = number,
                        contactName = resolveContactName(number),
                        timestamp = System.currentTimeMillis()
                    )
                    scope.launch {
                        router.send(
                            type = MessageTypes.CALL_MISSED_ALERT,
                            payload = missedAlert,
                            serializer = CallMissedAlertPayload.serializer()
                        )
                    }
                }

                currentCallId = null
                currentCallNumber = ""
                currentCallStartedAt = null
                wasRingingWithoutAnswer = false
            }
        }
    }

    private fun emitCurrentCallState() {
        val stateName = when (currentCallState) {
            TelephonyManager.CALL_STATE_RINGING -> "ringing"
            TelephonyManager.CALL_STATE_OFFHOOK -> "offhook"
            else -> "idle"
        }
        val num = currentCallNumber.ifBlank { "Unknown" }
        emitCallState(
            CallStatePayload(
                callId = currentCallId ?: UUID.randomUUID().toString(),
                state = stateName,
                phoneNumber = num,
                contactName = resolveContactName(num),
                isIncoming = wasRingingWithoutAnswer,
                startedAt = currentCallStartedAt,
                isMuted = audioManager.isMicrophoneMute
            )
        )
    }

    private fun emitCallState(payload: CallStatePayload) {
        onCallStateObserved?.invoke(payload)
        scope.launch {
            router.send(
                type = MessageTypes.CALL_STATE,
                payload = payload,
                serializer = CallStatePayload.serializer()
            )
        }
    }

    // MARK: - Helpers

    private fun resolveContactName(phoneNumber: String): String? {
        if (phoneNumber.isBlank() || phoneNumber == "Unknown") return null
        contactNameCache[phoneNumber]?.let { return it }
        if (!hasPermission(Manifest.permission.READ_CONTACTS)) return null

        val lookupUri = Uri.withAppendedPath(
            ContactsContract.PhoneLookup.CONTENT_FILTER_URI,
            Uri.encode(phoneNumber)
        )
        return runCatching {
            appContext.contentResolver.query(
                lookupUri,
                arrayOf(ContactsContract.PhoneLookup.DISPLAY_NAME),
                null,
                null,
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val name = cursor.getString(0)
                    if (!name.isNullOrBlank()) {
                        contactNameCache[phoneNumber] = name
                        name
                    } else null
                } else null
            }
        }.getOrNull()
    }

    private fun hasPermission(permission: String): Boolean =
        ContextCompat.checkSelfPermission(appContext, permission) == PackageManager.PERMISSION_GRANTED
}

/**
 * `[FIX-6]` Lightweight descriptor for an active SIM subscription slot.
 */
data class SimSlotDescriptor(
    val slotIndex: Int,
    val subscriptionId: Int
)

/**
 * `[FIX-6]` Pure dual-SIM slot resolver supporting 0-based physical `simSlot` indices (0 = SIM 1, 1 = SIM 2)
 * with graceful fallback to matching subscriptionId or first active SIM.
 */
object DualSimSelector {
    fun resolveSubscriptionId(activeSlots: List<SimSlotDescriptor>, requestedSimSlot: Int?): Int? {
        if (activeSlots.isEmpty() || requestedSimSlot == null) return null
        val sorted = activeSlots.sortedBy { it.slotIndex }
        sorted.firstOrNull { it.slotIndex == requestedSimSlot }?.let { return it.subscriptionId }
        sorted.firstOrNull { it.subscriptionId == requestedSimSlot }?.let { return it.subscriptionId }
        return sorted.getOrNull(requestedSimSlot)?.subscriptionId ?: sorted.first().subscriptionId
    }

    fun <T> selectPhoneAccount(accounts: List<T>, requestedSimSlot: Int?): T? {
        if (accounts.isEmpty() || requestedSimSlot == null) return null
        return accounts.getOrNull(requestedSimSlot) ?: accounts.firstOrNull()
    }
}
