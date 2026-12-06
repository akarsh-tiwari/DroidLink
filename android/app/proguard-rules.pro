# Aggressive R8 full-mode shrinking, name mangling, package flattening, and metadata stripping
-optimizationpasses 5
-repackageclasses 'o'
-allowaccessmodification
-overloadaggressively
-renamesourcefileattribute ""

# Strip debug, verbose, and info logs completely from release bytecode
-assumenosideeffects class android.util.Log {
    public static boolean isLoggable(java.lang.String, int);
    public static int v(...);
    public static int d(...);
    public static int i(...);
}

# Preserve Gson TypeToken generic signatures and @SerializedName annotated fields while mangling field names
-keepattributes Signature, *Annotation*
-keep class com.google.gson.reflect.TypeToken { *; }
-keep class * extends com.google.gson.reflect.TypeToken
-keepclassmembers class com.macconnect.app.protocol.** {
    @com.google.gson.annotations.SerializedName <fields>;
    <init>(...);
}
-keepclassmembers class com.macconnect.app.security.TrustedMacDevice {
    @com.google.gson.annotations.SerializedName <fields>;
    <init>(...);
}

-dontwarn okhttp3.**
-dontwarn okio.**
-dontwarn org.conscrypt.**
-dontwarn org.bouncycastle.**
-dontwarn org.openjsse.**
