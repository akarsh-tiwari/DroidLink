import com.droidlink.app.network.DroidLinkConnectionManager;
import com.droidlink.app.network.PendingMacPairingPrompt;
import com.droidlink.app.network.TlsWebSocketServer;
import com.droidlink.app.protocol.*;
import com.droidlink.app.security.CryptoManager;
import com.droidlink.app.security.InMemoryTrustStore;
import com.droidlink.app.security.TrustedMacDevice;
import com.droidlink.app.transfer.AndroidTransferJob;
import com.droidlink.app.transfer.FileTransferManager;
import com.google.gson.JsonObject;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.security.SecureRandom;
import java.time.LocalTime;
import java.time.format.DateTimeFormatter;
import java.util.Arrays;
import java.util.Collections;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;

/**
 * End-to-End Pre-Deployment Dry Run Harness over Loopback (127.0.0.1).
 * Executes a Simulated Apple Silicon Mac Host (`MacBook Pro M4`) speaking the exact Swift wire protocol
 * against the real compiled Android `DroidLinkConnectionManager`, `CryptoManager`, and `FileTransferManager`
 * bytecode (`Motorola G82 5G`).
 */
public class LiveLoopbackDryRun {

    private static final DateTimeFormatter TS = DateTimeFormatter.ofPattern("HH:mm:ss.SSS");

    private static void log(String actor, String message) {
        System.out.printf("[%s] [%-16s] %s%n", LocalTime.now().format(TS), actor, message);
    }

    private static void requireTrue(boolean cond, String failureMsg) {
        if (!cond) {
            throw new IllegalStateException("VERIFICATION FAILED: " + failureMsg);
        }
    }

    private static <T> T parsePayload(String rawEnvelopeJson, Class<T> cls) {
        var gson = DroidLinkProtocol.INSTANCE.getGson();
        JsonObject env = gson.fromJson(rawEnvelopeJson, JsonObject.class);
        return gson.fromJson(env.get("payload"), cls);
    }

    public static void main(String[] args) throws Exception {
        System.out.println("================================================================================");
        System.out.println("  DROIDLINK PRE-DEPLOYMENT E2E DRY RUN (127.0.0.1 MUTUAL-TLS 1.3 LOOPBACK)");
        System.out.println("================================================================================");

        File tempWorkspace = Files.createTempDirectory("droidlink-dryrun-").toFile();
        File macDownloads = new File(tempWorkspace, "MacDownloads");
        File androidOutbox = new File(tempWorkspace, "AndroidOutbox");
        macDownloads.mkdirs();
        androidOutbox.mkdirs();

        // 1. Initialize Cryptographic Identities (ECDSA P-256 + Self-Signed X.509 v3 DER)
        CryptoManager macKeychainSim = CryptoManager.Companion.createForJvmTest(
                "DroidLink-MacBook-Pro", new InMemoryTrustStore("mac-m4-host-001")
        );
        CryptoManager androidKeystore = CryptoManager.Companion.createForJvmTest(
                "DroidLink-moto-g82-5G", new InMemoryTrustStore("android-motog82-001")
        );

        log("MAC-KEYCHAIN", "ECDSA P-256 X.509 Cert SHA-256: " + macKeychainSim.getCertificateFingerprint());
        log("ANDROID-KEYSTORE", "ECDSA P-256 X.509 Cert SHA-256: " + androidKeystore.getCertificateFingerprint());

        String oneTimeQrToken = "QrSecret2026MacContinuityX9";

        CountDownLatch qrPairedMacLatch = new CountDownLatch(1);
        CountDownLatch qrPairedAndroidLatch = new CountDownLatch(1);
        CountDownLatch clipAndroidToMacLatch = new CountDownLatch(1);
        CountDownLatch clipMacToAndroidLatch = new CountDownLatch(1);
        CountDownLatch notifToMacLatch = new CountDownLatch(1);
        CountDownLatch notifReplyToAndroidLatch = new CountDownLatch(1);
        CountDownLatch notifDismissToAndroidLatch = new CountDownLatch(1);
        CountDownLatch batteryToMacLatch = new CountDownLatch(1);
        CountDownLatch callToMacLatch = new CountDownLatch(1);
        CountDownLatch callActionToAndroidLatch = new CountDownLatch(1);
        CountDownLatch smsToMacLatch = new CountDownLatch(1);
        CountDownLatch smsReplyToAndroidLatch = new CountDownLatch(1);
        CountDownLatch transferDoneMacLatch = new CountDownLatch(2);
        CountDownLatch disconnectAndroidLatch = new CountDownLatch(1);
        CountDownLatch autoReconnectMacLatch = new CountDownLatch(1);
        CountDownLatch autoReconnectAndroidLatch = new CountDownLatch(1);
        CountDownLatch rttLatencyLatch = new CountDownLatch(1);

        AtomicReference<TlsWebSocketServer.ClientSession> activeMacServerSession = new AtomicReference<>();
        AtomicInteger measuredRttMs = new AtomicInteger(-1);

        FileTransferManager macTransferEngine = new FileTransferManager(
                macKeychainSim,
                () -> macDownloads,
                savedFile -> {
                    log("MAC-XFER-TLS", "Saved & verified in ~/Downloads: " + savedFile.getName()
                            + " (" + savedFile.length() + " bytes)");
                    return kotlin.Unit.INSTANCE;
                },
                0
        );
        macTransferEngine.startServer();

        TlsWebSocketServer macWsServer = new TlsWebSocketServer(
                macKeychainSim,
                0,
                new TlsWebSocketServer.Listener() {
                    @Override
                    public void onServerListening(int actualPort) {
                        log("MAC-SERVER", "Bonjour _droidlink._tcp TLS WebSocket listening on 127.0.0.1:" + actualPort
                                + " (TLS File Port: " + macTransferEngine.getBoundPort() + ")");
                    }

                    @Override
                    public void onClientConnected(TlsWebSocketServer.ClientSession session) {
                        log("MAC-TLS", "Inbound mTLS 1.3 handshake OK from " + session.getRemoteIp()
                                + " | Peer Cert SHA-256=" + session.getPeerCertFingerprint().substring(0, 24) + "...");
                    }

                    @Override
                    public void onClientMessage(TlsWebSocketServer.ClientSession session, String text) {
                        DroidLinkEnvelopeHeader hdr = DroidLinkProtocol.INSTANCE.decodeHeader(text);
                        if (hdr == null) return;
                        String peerFp = session.getPeerCertFingerprint().toUpperCase();

                        switch (hdr.getType()) {
                            case DroidLinkProtocol.MessageType.PAIR_REQUEST -> {
                                PairRequestPayload req = parsePayload(text, PairRequestPayload.class);
                                String expectedProof = DroidLinkProtocol.INSTANCE.qrPairingProof(
                                        oneTimeQrToken, peerFp, macKeychainSim.getCertificateFingerprint()
                                );
                                requireTrue(expectedProof.equalsIgnoreCase(req.getQrProof()), "QR HMAC-SHA256 proof mismatch!");
                                log("MAC-PAIRING", "Verified QR HMAC-SHA256 proof (" + expectedProof.substring(0, 16)
                                        + "...) for '" + req.getDeviceName() + "' (" + req.getModel() + ")");

                                TrustedMacDevice pinnedAndroid = new TrustedMacDevice(
                                        hdr.getDeviceId(), req.getDeviceName(), req.getModel(), peerFp,
                                        "127.0.0.1", 47921, req.getTransferPort(),
                                        System.currentTimeMillis(), System.currentTimeMillis()
                                );
                                macKeychainSim.saveTrustedDevice(pinnedAndroid);
                                activeMacServerSession.set(session);

                                PairResponsePayload resp = new PairResponsePayload(
                                        true, "Alex's MacBook Pro", "Mac16,1",
                                        macKeychainSim.getCertificateFingerprint(), null, macTransferEngine.getBoundPort()
                                );
                                session.sendText(DroidLinkProtocol.INSTANCE.encodeEnvelope(
                                        DroidLinkProtocol.MessageType.PAIR_RESPONSE, macKeychainSim.getLocalDeviceId(), resp
                                ));
                                qrPairedMacLatch.countDown();
                            }

                            case DroidLinkProtocol.MessageType.HELLO -> {
                                TrustedMacDevice trusted = macKeychainSim.isTrusted(peerFp);
                                requireTrue(trusted != null, "Untrusted peer attempted HELLO reconnect!");
                                activeMacServerSession.set(session);
                                log("MAC-RECONNECT", "Authenticated pinned X.509 certificate reconnect from '" + trusted.getName() + "'!");
                                HelloPayload ack = new HelloPayload(
                                        "Alex's MacBook Pro", "macos", "Mac16,1", "15.1",
                                        0, macTransferEngine.getBoundPort(),
                                        macKeychainSim.getCertificateFingerprint(),
                                        Arrays.asList("files", "clipboard", "notifications", "calls", "sms", "battery")
                                );
                                session.sendText(DroidLinkProtocol.INSTANCE.encodeEnvelope(
                                        DroidLinkProtocol.MessageType.HELLO_ACK, macKeychainSim.getLocalDeviceId(), ack
                                ));
                                autoReconnectMacLatch.countDown();
                            }

                            case DroidLinkProtocol.MessageType.PING -> {
                                PingPongPayload ping = parsePayload(text, PingPongPayload.class);
                                session.sendText(DroidLinkProtocol.INSTANCE.encodeEnvelope(
                                        DroidLinkProtocol.MessageType.PONG, macKeychainSim.getLocalDeviceId(), ping
                                ));
                            }

                            case DroidLinkProtocol.MessageType.CLIPBOARD_UPDATE -> {
                                ClipboardUpdatePayload clip = parsePayload(text, ClipboardUpdatePayload.class);
                                String actualHash = DroidLinkProtocol.INSTANCE.sha256Hex(clip.getTextContent().getBytes(StandardCharsets.UTF_8));
                                requireTrue(actualHash.equalsIgnoreCase(clip.getContentHash()), "Clipboard SHA-256 mismatch!");
                                log("MAC-PASTEBOARD", "Applied Android -> Mac NSPasteboard: \"" + clip.getTextContent()
                                        + "\" [SHA-256=" + actualHash.substring(0, 12) + "...]");
                                clipAndroidToMacLatch.countDown();
                            }

                            case DroidLinkProtocol.MessageType.NOTIFICATION_POST -> {
                                NotificationPostPayload n = parsePayload(text, NotificationPostPayload.class);
                                log("MAC-NOTIF", "Displayed UNNotification [" + n.getAppName() + "] "
                                        + n.getTitle() + ": \"" + n.getBody() + "\" (canReply=" + n.getCanReply() + ")");
                                notifToMacLatch.countDown();

                                NotificationReplyPayload reply = new NotificationReplyPayload(
                                        n.getNotifKey(), "Yes! Leaving in 10 mins."
                                );
                                session.sendText(DroidLinkProtocol.INSTANCE.encodeEnvelope(
                                        DroidLinkProtocol.MessageType.NOTIFICATION_REPLY, macKeychainSim.getLocalDeviceId(), reply
                                ));
                                session.sendText(DroidLinkProtocol.INSTANCE.encodeEnvelope(
                                        DroidLinkProtocol.MessageType.NOTIFICATION_DISMISS, macKeychainSim.getLocalDeviceId(),
                                        new NotificationDismissPayload(n.getNotifKey())
                                ));
                            }

                            case DroidLinkProtocol.MessageType.BATTERY_STATUS -> {
                                BatteryStatusPayload b = parsePayload(text, BatteryStatusPayload.class);
                                log("MAC-MENUBAR", String.format("Battery updated: %d%% (charging=%s, temp=%.1f °C)",
                                        b.getPercent(), b.isCharging(), b.getTemperatureC()));
                                batteryToMacLatch.countDown();
                            }

                            case DroidLinkProtocol.MessageType.CALL_EVENT -> {
                                CallEventPayload c = parsePayload(text, CallEventPayload.class);
                                log("MAC-CALL-ALERT", "Incoming Call Banner: " + c.getCallerName() + " (" + c.getPhoneNumber()
                                        + ") state=" + c.getState() + " -> Clicking [Answer on Phone]");
                                callToMacLatch.countDown();
                                session.sendText(DroidLinkProtocol.INSTANCE.encodeEnvelope(
                                        DroidLinkProtocol.MessageType.CALL_ACTION, macKeychainSim.getLocalDeviceId(),
                                        new CallActionPayload(c.getCallId(), "answer")
                                ));
                            }

                            case DroidLinkProtocol.MessageType.SMS_EVENT -> {
                                SmsEventPayload s = parsePayload(text, SmsEventPayload.class);
                                log("MAC-SMS-ALERT", "SMS Banner from " + s.getSenderName() + " (" + s.getSenderNumber()
                                        + "): \"" + s.getBody() + "\" -> Sending inline SMS reply");
                                smsToMacLatch.countDown();
                                session.sendText(DroidLinkProtocol.INSTANCE.encodeEnvelope(
                                        DroidLinkProtocol.MessageType.SMS_REPLY, macKeychainSim.getLocalDeviceId(),
                                        new SmsReplyPayload(s.getMessageId(), s.getSenderNumber(), "Joining call now!", null)
                                ));
                            }

                            case DroidLinkProtocol.MessageType.TRANSFER_OFFER -> {
                                TransferOfferPayload offer = parsePayload(text, TransferOfferPayload.class);
                                log("MAC-XFER-OFFER", "Accepted offer session=" + offer.getSessionId().substring(0, 8)
                                        + " (" + offer.getFiles().size() + " file(s), " + offer.getTotalBytes() + " bytes)");
                                macTransferEngine.handleInboundOffer(offer);
                            }
                        }
                    }

                    @Override
                    public void onClientDisconnected(TlsWebSocketServer.ClientSession session) {
                        log("MAC-SERVER", "Client session closed (" + session.getSessionId().substring(0, 8) + ")");
                    }
                }
        );

        macTransferEngine.setSendDecision(decision -> {
            TlsWebSocketServer.ClientSession s = activeMacServerSession.get();
            if (s != null) {
                s.sendText(DroidLinkProtocol.INSTANCE.encodeEnvelope(
                        decision.getAccepted() ? DroidLinkProtocol.MessageType.TRANSFER_ACCEPT : DroidLinkProtocol.MessageType.TRANSFER_REJECT,
                        macKeychainSim.getLocalDeviceId(),
                        decision
                ));
            }
            return kotlin.Unit.INSTANCE;
        });
        macTransferEngine.setOnJobUpdated(job -> {
            if (job.getState() == AndroidTransferJob.State.COMPLETED) {
                transferDoneMacLatch.countDown();
            }
            return kotlin.Unit.INSTANCE;
        });

        macWsServer.start();

        DroidLinkConnectionManager androidConn = new DroidLinkConnectionManager(
                androidKeystore, "Motorola G82 5G", "moto g82 5G", "13", 0
        );
        FileTransferManager androidXfer = new FileTransferManager(
                androidKeystore, () -> androidOutbox, null, 0
        );
        androidXfer.startServer();
        androidConn.setTransferServerPort(androidXfer.getBoundPort());

        androidXfer.setSendOffer(offer -> {
            androidConn.send(DroidLinkProtocol.MessageType.TRANSFER_OFFER, offer);
            return kotlin.Unit.INSTANCE;
        });

        androidConn.setEvents(new DroidLinkConnectionManager.Events() {
            @Override public void onListeningPortChanged(int port) {}
            @Override public void onPairingApprovalNeeded(PendingMacPairingPrompt prompt) {}
            @Override public void onPairingFailed(String reason) {
                log("ANDROID-ERR", "Pairing failed: " + reason);
            }
            @Override public void onTransferOfferReceived(TransferOfferPayload offer, String peerHost) {}
            @Override public void onTransferCancelReceived(TransferCancelPayload cancel) {}
            @Override public void onTransferCompleteReceived(TransferCompletePayload complete) {}
            @Override public void onUrlShared(UrlSharePayload payload) {}
            @Override public void onTextShared(TextSharePayload payload) {}

            @Override
            public void onMacConnected(TrustedMacDevice mac, boolean isUsb, String peerHost) {
                log("ANDROID-CONN", "Connected to '" + mac.getName() + "' (" + mac.getModel()
                        + ") | USBLoopback=" + isUsb + " | Pinned Cert=" + mac.getCertFingerprint().substring(0, 24) + "...");
                if (qrPairedAndroidLatch.getCount() > 0) {
                    qrPairedAndroidLatch.countDown();
                } else {
                    autoReconnectAndroidLatch.countDown();
                }
            }

            @Override
            public void onMacDisconnected() {
                log("ANDROID-CONN", "Disconnected from Mac (simulating cable unplug / Wi-Fi drop)");
                disconnectAndroidLatch.countDown();
            }

            @Override
            public void onLatencyMeasured(int rttMs) {
                measuredRttMs.set(rttMs);
                log("ANDROID-RTT", "Measured encrypted WebSocket Ping/Pong RTT = " + rttMs + " ms");
                rttLatencyLatch.countDown();
            }

            @Override
            public void onClipboardReceived(ClipboardUpdatePayload payload) {
                String computed = DroidLinkProtocol.INSTANCE.sha256Hex(payload.getTextContent().getBytes(StandardCharsets.UTF_8));
                requireTrue(computed.equalsIgnoreCase(payload.getContentHash()), "Mac->Android clipboard hash mismatch");
                log("ANDROID-CLIP", "Applied Mac -> Android ClipboardManager: \"" + payload.getTextContent()
                        + "\" [SHA-256=" + computed.substring(0, 12) + "...]");
                clipMacToAndroidLatch.countDown();
            }

            @Override
            public void onNotificationReplyRequested(NotificationReplyPayload payload) {
                log("ANDROID-NOTIF", "Executed RemoteInput PendingIntent for key=" + payload.getNotifKey()
                        + " with text=\"" + payload.getReplyText() + "\"");
                notifReplyToAndroidLatch.countDown();
            }

            @Override
            public void onNotificationDismissRequested(String notifKey) {
                log("ANDROID-NOTIF", "Cancelled Android status-bar notification key=" + notifKey);
                notifDismissToAndroidLatch.countDown();
            }

            @Override
            public void onCallActionRequested(CallActionPayload payload) {
                log("ANDROID-TELECOM", "Received Mac call action '" + payload.getAction() + "' for callId=" + payload.getCallId());
                callActionToAndroidLatch.countDown();
            }

            @Override
            public void onSmsReplyRequested(SmsReplyPayload payload) {
                log("ANDROID-SMS", "Dispatched SMS reply to " + payload.getRecipientNumber() + ": \"" + payload.getBody() + "\"");
                smsReplyToAndroidLatch.countDown();
            }

            @Override
            public void onTransferDecisionReceived(TransferDecisionPayload decision) {
                androidXfer.handlePeerDecision(decision);
            }
        });

        androidConn.start();

        try {
            // --- STEP A: QR Pairing Handshake & X.509 Certificate Pinning ---
            System.out.println("\n--- [A] QR Pairing Handshake & Mutual X.509 Certificate Pinning ---");
            DroidLinkPairingUri qrUri = new DroidLinkPairingUri(
                    macKeychainSim.getLocalDeviceId(),
                    "Alex's MacBook Pro",
                    "192.168.1.42",
                    macWsServer.getBoundPort(),
                    macTransferEngine.getBoundPort(),
                    macKeychainSim.getCertificateFingerprint(),
                    oneTimeQrToken
            );
            String qrRaw = qrUri.toUriString();
            log("MAC-QR-GEN", "Generated QR URI: " + qrRaw.substring(0, 88) + "...");
            DroidLinkPairingUri parsedQr = DroidLinkPairingUri.Companion.parse(qrRaw);
            requireTrue(parsedQr != null, "QR URI failed validation");

            androidConn.dialMac(
                    "127.0.0.1",
                    parsedQr.getControlPort(),
                    parsedQr.getCertFingerprint(),
                    parsedQr.getToken(),
                    true
            );
            requireTrue(qrPairedMacLatch.await(8, TimeUnit.SECONDS), "Mac pairing timed out");
            requireTrue(qrPairedAndroidLatch.await(8, TimeUnit.SECONDS), "Android pairing timed out");
            requireTrue(androidKeystore.isTrusted(macKeychainSim.getCertificateFingerprint()) != null, "Android failed to pin Mac cert");
            requireTrue(macKeychainSim.isTrusted(androidKeystore.getCertificateFingerprint()) != null, "Mac failed to pin Android cert");

            // --- STEP B: Bidirectional Universal Clipboard Sync ---
            System.out.println("\n--- [B] Bidirectional Universal Clipboard Sync ---");
            String androidCopied = "Copied on Motorola G82 5G: https://developer.android.com/about/versions/13";
            String androidClipHash = DroidLinkProtocol.INSTANCE.sha256Hex(androidCopied.getBytes(StandardCharsets.UTF_8));
            androidConn.send(DroidLinkProtocol.MessageType.CLIPBOARD_UPDATE,
                    new ClipboardUpdatePayload("clip-a1", "text/plain", androidClipHash, androidCopied, null));
            requireTrue(clipAndroidToMacLatch.await(5, TimeUnit.SECONDS), "Android->Mac clipboard sync failed");

            String macCopied = "Copied on MacBook Pro: git clone git@github.com:org/droidlink.git";
            String macClipHash = DroidLinkProtocol.INSTANCE.sha256Hex(macCopied.getBytes(StandardCharsets.UTF_8));
            activeMacServerSession.get().sendText(DroidLinkProtocol.INSTANCE.encodeEnvelope(
                    DroidLinkProtocol.MessageType.CLIPBOARD_UPDATE,
                    macKeychainSim.getLocalDeviceId(),
                    new ClipboardUpdatePayload("clip-m1", "text/plain", macClipHash, macCopied, null)
            ));
            requireTrue(clipMacToAndroidLatch.await(5, TimeUnit.SECONDS), "Mac->Android clipboard sync failed");

            // --- STEP C: Notification Mirroring, Inline Reply & Remote Dismissal ---
            System.out.println("\n--- [C] Notification Mirroring, Inline Reply & Dismissal ---");
            androidConn.send(DroidLinkProtocol.MessageType.NOTIFICATION_POST, new NotificationPostPayload(
                    "0|com.whatsapp|1042", "com.whatsapp", "WhatsApp",
                    "Priya Sharma", "Are we still meeting at 7 PM?",
                    System.currentTimeMillis(), true, Collections.singletonList("Reply"), "msg"
            ));
            requireTrue(notifToMacLatch.await(5, TimeUnit.SECONDS), "Notification post failed");
            requireTrue(notifReplyToAndroidLatch.await(5, TimeUnit.SECONDS), "Inline notification reply failed");
            requireTrue(notifDismissToAndroidLatch.await(5, TimeUnit.SECONDS), "Remote notification dismiss failed");

            // --- STEP D: Battery Status, Incoming Call Action & SMS Sync/Reply ---
            System.out.println("\n--- [D] Battery Telemetry, Incoming Call Alert/Action & SMS Sync ---");
            androidConn.send(DroidLinkProtocol.MessageType.BATTERY_STATUS,
                    new BatteryStatusPayload(82, true, false, 31.4, false));
            requireTrue(batteryToMacLatch.await(5, TimeUnit.SECONDS), "Battery status failed");

            androidConn.send(DroidLinkProtocol.MessageType.CALL_EVENT,
                    new CallEventPayload("call-77", "ringing", "+91 98765 43210", "Rohan Mehta",
                            System.currentTimeMillis(), true, true));
            requireTrue(callToMacLatch.await(5, TimeUnit.SECONDS), "Call event failed");
            requireTrue(callActionToAndroidLatch.await(5, TimeUnit.SECONDS), "Call answer action failed");

            androidConn.send(DroidLinkProtocol.MessageType.SMS_EVENT,
                    new SmsEventPayload("sms-901", "+91 98765 43210", "Rohan Mehta",
                            "Call me when free", System.currentTimeMillis(), null));
            requireTrue(smsToMacLatch.await(5, TimeUnit.SECONDS), "SMS event failed");
            requireTrue(smsReplyToAndroidLatch.await(5, TimeUnit.SECONDS), "SMS inline reply failed");

            // --- STEP E: Multi-File TLS TCP Transfer + SHA-256 Checksum + Non-Overwrite ---
            System.out.println("\n--- [E] Multi-File TLS 1.3 TCP Streaming & SHA-256 Integrity Verification ---");
            byte[] photoBytes = new byte[256 * 1024];
            byte[] pdfBytes = new byte[128 * 1024];
            byte[] pdfV2Bytes = new byte[64 * 1024];
            SecureRandom rng = new SecureRandom();
            rng.nextBytes(photoBytes);
            rng.nextBytes(pdfBytes);
            rng.nextBytes(pdfV2Bytes);

            File fPhoto = new File(androidOutbox, "IMG_20261129_MotoG82.jpg");
            File fPdf = new File(androidOutbox, "Architecture_Spec.pdf");
            Files.write(fPhoto.toPath(), photoBytes);
            Files.write(fPdf.toPath(), pdfBytes);

            String shaPhoto = DroidLinkProtocol.INSTANCE.sha256Hex(photoBytes);
            String shaPdf = DroidLinkProtocol.INSTANCE.sha256Hex(pdfBytes);
            String shaPdfV2 = DroidLinkProtocol.INSTANCE.sha256Hex(pdfV2Bytes);

            log("ANDROID-XFER", "Streaming batch #1 (2 files, 393,216 bytes) over TLS TCP to 127.0.0.1:" + macTransferEngine.getBoundPort());
            androidXfer.sendFiles(Arrays.asList(fPhoto, fPdf), "Alex's MacBook Pro", "127.0.0.1", "Motorola G82 5G");

            Thread.sleep(500);
            File subDir = new File(androidOutbox, "v2");
            subDir.mkdirs();
            File fPdfCollision = new File(subDir, "Architecture_Spec.pdf");
            Files.write(fPdfCollision.toPath(), pdfV2Bytes);
            log("ANDROID-XFER", "Streaming batch #2 (duplicate filename Architecture_Spec.pdf, 65,536 bytes) to verify collision safety");
            androidXfer.sendFiles(Collections.singletonList(fPdfCollision), "Alex's MacBook Pro", "127.0.0.1", "Motorola G82 5G");

            requireTrue(transferDoneMacLatch.await(12, TimeUnit.SECONDS), "Multi-file TLS TCP transfer timed out");

            File recvPhoto = new File(macDownloads, "IMG_20261129_MotoG82.jpg");
            File recvPdf1 = new File(macDownloads, "Architecture_Spec.pdf");
            File recvPdf2 = new File(macDownloads, "Architecture_Spec (2).pdf");
            requireTrue(recvPhoto.exists() && recvPdf1.exists() && recvPdf2.exists(), "Expected saved files missing");
            requireTrue(shaPhoto.equals(DroidLinkProtocol.INSTANCE.sha256Hex(Files.readAllBytes(recvPhoto.toPath()))), "Photo SHA-256 mismatch");
            requireTrue(shaPdf.equals(DroidLinkProtocol.INSTANCE.sha256Hex(Files.readAllBytes(recvPdf1.toPath()))), "PDF #1 SHA-256 mismatch");
            requireTrue(shaPdfV2.equals(DroidLinkProtocol.INSTANCE.sha256Hex(Files.readAllBytes(recvPdf2.toPath()))), "Collision PDF #2 SHA-256 mismatch");
            log("SHA256-CHECK", "IMG_20261129_MotoG82.jpg    SHA-256=" + shaPhoto.substring(0, 24) + "... MATCH");
            log("SHA256-CHECK", "Architecture_Spec.pdf       SHA-256=" + shaPdf.substring(0, 24) + "... MATCH (preserved untouched)");
            log("SHA256-CHECK", "Architecture_Spec (2).pdf   SHA-256=" + shaPdfV2.substring(0, 24) + "... MATCH (collision-safe rename)");

            // --- STEP F: Simulated Connection Drop & Automatic Pinned Reconnection ---
            System.out.println("\n--- [F] Simulated Connection Drop & Automatic Pinned Reconnect ---");
            androidConn.disconnectActive();
            requireTrue(disconnectAndroidLatch.await(5, TimeUnit.SECONDS), "Disconnect callback did not fire");

            log("ANDROID-RECONN", "Triggering automatic reconnect (HELLO / HELLO_ACK with pinned X.509 cert, zero re-pairing)...");
            androidConn.dialMac(
                    "127.0.0.1",
                    macWsServer.getBoundPort(),
                    macKeychainSim.getCertificateFingerprint(),
                    null,
                    false
            );
            requireTrue(autoReconnectMacLatch.await(6, TimeUnit.SECONDS), "Mac did not accept auto-reconnect");
            requireTrue(autoReconnectAndroidLatch.await(6, TimeUnit.SECONDS), "Android did not complete auto-reconnect");

            androidConn.send(DroidLinkProtocol.MessageType.PING, new PingPongPayload(System.currentTimeMillis()));
            requireTrue(rttLatencyLatch.await(5, TimeUnit.SECONDS), "Ping/Pong RTT check timed out");

            System.out.println("\n================================================================================");
            System.out.println("  ALL 6 E2E LOOPBACK VERIFICATION STAGES PASSED WITH ZERO ERRORS!");
            System.out.println("================================================================================");
        } finally {
            androidXfer.stop();
            androidConn.stop();
            macTransferEngine.stop();
            macWsServer.stop();
            deleteDir(tempWorkspace);
            System.exit(0);
        }
    }

    private static void deleteDir(File f) {
        File[] children = f.listFiles();
        if (children != null) {
            for (File c : children) deleteDir(c);
        }
        f.delete();
    }
}
