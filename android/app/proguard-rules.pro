# ==============================================================================
# DroidLink v3.1.0 — Airtight Android R8 / ProGuard Rules
# ==============================================================================
# Enables full R8 minification, optimization, and log stripping while keeping
# ProtocolV2/v3 serialization, Room DB, CameraX, ML Kit, MediaProjection,
# AccessibilityService, Glance Widgets, WorkManager, mTLS, and JNI safe.

-optimizationpasses 5
-allowaccessmodification
-renamesourcefileattribute "SourceFile"
-keepattributes SourceFile,LineNumberTable,Signature,InnerClasses,EnclosingMethod,*Annotation*

# Strip verbose, debug, and info logs from release bytecode
-assumenosideeffects class android.util.Log {
    public static boolean isLoggable(java.lang.String, int);
    public static int v(...);
    public static int d(...);
    public static int i(...);
}

# Preserve all JNI native methods
-keepclasseswithmembernames,includedescriptorclasses class * {
    native <methods>;
}

# ------------------------------------------------------------------------------
# 1. kotlinx.serialization & ProtocolV2 / v3.0.0 Wire Models
# ------------------------------------------------------------------------------
-keepattributes RuntimeVisibleAnnotations,AnnotationDefault
-keepclassmembers class kotlinx.serialization.json.** {
    *** Companion;
}
-keepclasseswithmembers class kotlinx.serialization.json.** {
    kotlinx.serialization.KSerializer serializer(...);
}
-keep,includedescriptorclasses class **$$serializer {
    *;
}
-keepclassmembers class * {
    @kotlinx.serialization.SerialName <fields>;
}
-keep @kotlinx.serialization.Serializable class * {
    *;
}
-keepclassmembers class * {
    public static final *** Companion;
}
-keepclassmembers class *$Companion {
    public kotlinx.serialization.KSerializer serializer(...);
}
# Keep all DroidLink ProtocolV2/v3 envelopes, payloads, and pairing records intact
-keep class com.droidlink.app.protocol.** { *; }
-keep class com.droidlink.app.pairing.PairedMacRecord { *; }
-keep class com.droidlink.app.pairing.PairedMacRecord$** { *; }
-keep class com.droidlink.app.power.** { *; }
-keep class com.droidlink.app.security.** { *; }
-keep class com.droidlink.app.sync.** { *; }
-keep class com.droidlink.app.diagnostics.** { *; }
-keep class com.droidlink.app.vfs.** { *; }
-keep class com.droidlink.app.installer.** { *; }
-keep class com.droidlink.app.ocr.** { *; }
-keep class com.droidlink.app.transfer.** { *; }
-keep class com.droidlink.app.display.** { *; }
-keep class com.droidlink.app.input.** { *; }
-keep class com.droidlink.app.proximity.** { *; }
-keep class com.droidlink.app.scanner.** { *; }
-keep class com.droidlink.app.automation.** { *; }
-keep class com.droidlink.app.webcam.** { *; }
-keep class com.droidlink.app.update.** { *; }
-keep @androidx.annotation.Keep class * { *; }

# ------------------------------------------------------------------------------
# 2. Gson Wire Models (Legacy/Core Compatibility)
# ------------------------------------------------------------------------------
-keep class com.google.gson.reflect.TypeToken { *; }
-keep class * extends com.google.gson.reflect.TypeToken
-keep class com.macconnect.app.protocol.** { *; }
-keep class com.macconnect.app.security.TrustedMacDevice { *; }
-keepclassmembers class * {
    @com.google.gson.annotations.SerializedName <fields>;
    <init>(...);
}

# ------------------------------------------------------------------------------
# 3. Room Persistence (TransferDatabase & DroidLinkProductivityDatabase)
# ------------------------------------------------------------------------------
-keep class * extends androidx.room.RoomDatabase { *; }
-keep class **_Impl { *; }
-keep @androidx.room.Entity class * { *; }
-keep @androidx.room.Dao interface * { *; }
-keep class com.droidlink.app.transfer.db.** { *; }
-keep class com.droidlink.app.productivity.db.** { *; }

# ------------------------------------------------------------------------------
# 4. Android Framework Entry Points (Mirroring, Accessibility, Services, Tiles)
# ------------------------------------------------------------------------------
-keep class com.droidlink.app.mirror.ScreenMirrorService { *; }
-keep class com.droidlink.app.mirror.DroidLinkAccessibilityService { *; }
-keep class com.droidlink.app.mirror.SingleAppMirrorLauncher { *; }
-keep class com.droidlink.app.communication.DroidLinkNotificationListenerService { *; }
-keep class com.droidlink.app.transfer.DroidLinkClipboardTileService { *; }
-keep class com.droidlink.app.tiles.** { *; }
-keep class com.droidlink.app.control.FindMyPhoneAlertActivity { *; }
-keep class com.droidlink.app.display.SidecarDisplayActivity { *; }
-keep class com.droidlink.app.display.MacRemoteDesktopActivity { *; }
-keep class com.droidlink.app.scanner.DocumentScannerActivity { *; }
-keep class com.droidlink.app.scanner.PdfMarkupActivity { *; }
-keep class com.droidlink.app.security.RemoteAuthPromptActivity { *; }
-keep class com.droidlink.app.installer.ApkInstallResultReceiver { *; }
-keep class com.macconnect.app.MacConnectApplication { *; }
-keep class com.macconnect.app.service.MacConnectService { *; }
-keep class com.macconnect.app.service.BootCompletedReceiver { *; }
-keep class com.macconnect.app.sync.MacConnectNotificationListener { *; }
-keep class com.macconnect.app.sync.MacConnectTileService { *; }
-keep class com.macconnect.app.sync.SmsReceiver { *; }
-keep class com.macconnect.app.sync.ClipboardSyncActivity { *; }
-keep class com.macconnect.app.transfer.InstantShareActivity { *; }
-keep class com.macconnect.app.ui.MainActivity { *; }

# ------------------------------------------------------------------------------
# 5. Jetpack Glance Home-Screen Widgets & WorkManager Scheduled Backups
# ------------------------------------------------------------------------------
-keep class com.droidlink.app.widget.** { *; }
-keep class * extends androidx.glance.appwidget.GlanceAppWidget { *; }
-keep class * extends androidx.glance.appwidget.GlanceAppWidgetReceiver { *; }
-keep class * implements androidx.glance.appwidget.action.ActionCallback {
    public <init>();
    *;
}
-keep class * extends androidx.work.ListenableWorker {
    public <init>(android.content.Context, androidx.work.WorkerParameters);
    *;
}
-keep class com.droidlink.app.backup.** { *; }

# ------------------------------------------------------------------------------
# 6. CameraX Virtual Webcam & ML Kit Fast QR Scanner
# ------------------------------------------------------------------------------
-keep class androidx.camera.core.impl.** { *; }
-keep class androidx.camera.camera2.** { *; }
-keep class * implements androidx.camera.core.CameraXConfig$Provider {
    public <init>();
    *;
}
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.gms.common.annotation.KeepName { *; }
-keep @com.google.android.gms.common.annotation.KeepName class * { *; }

# ------------------------------------------------------------------------------
# 7. mTLS 1.3, Cryptography, Runtime Integrity & Coroutines
# ------------------------------------------------------------------------------
-keep class com.macconnect.app.security.IdentityStore { *; }
-keep class com.macconnect.app.security.IdentityStore$** { *; }
-keep class com.macconnect.app.security.RuntimeIntegrityGuard { *; }
-keep class javax.net.ssl.** { *; }
-keep class java.security.** { *; }
-keepclassmembers class kotlinx.coroutines.scheduling.CoroutineScheduler {
    private volatile long controlState;
}
-keepclassmembers class kotlinx.coroutines.scheduling.CoroutineScheduler$Worker {
    volatile int workerCtl;
}

# ------------------------------------------------------------------------------
# 8. Benign Optional Dependency Warnings
# ------------------------------------------------------------------------------
-dontwarn okhttp3.**
-dontwarn okio.**
-dontwarn org.conscrypt.**
-dontwarn org.bouncycastle.**
-dontwarn org.openjsse.**
-dontwarn javax.annotation.**
-dontwarn com.google.errorprone.**
-dontwarn java.lang.invoke.StringConcatFactory
