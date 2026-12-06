package com.macconnect.app.ui

import android.os.Build
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import com.macconnect.app.service.ThemePreference

private val PureAmoledColors = darkColorScheme(
    primary = Color(0xFF34D399),
    onPrimary = Color(0xFF002116),
    primaryContainer = Color(0xFF053B2B),
    onPrimaryContainer = Color(0xFFD1FAE5),
    secondary = Color(0xFF60A5FA),
    onSecondary = Color(0xFF061B36),
    secondaryContainer = Color(0xFF132A5E),
    onSecondaryContainer = Color(0xFFDBEAFE),
    background = Color(0xFF000000),
    surface = Color(0xFF000000),
    surfaceContainer = Color(0xFF080B11),
    surfaceVariant = Color(0xFF0D121B),
    outline = Color(0xFF1F2937)
)

private val AdaptiveDarkColors = darkColorScheme(
    primary = Color(0xFF34D399),
    onPrimary = Color(0xFF022C22),
    primaryContainer = Color(0xFF064E3B),
    onPrimaryContainer = Color(0xFFD1FAE5),
    secondary = Color(0xFF60A5FA),
    onSecondary = Color(0xFF0B1F3A),
    secondaryContainer = Color(0xFF1E3A8A),
    onSecondaryContainer = Color(0xFFDBEAFE),
    background = Color(0xFF090D16),
    surface = Color(0xFF111827),
    surfaceVariant = Color(0xFF1E293B)
)

private val CrispLightColors = lightColorScheme(
    primary = Color(0xFF059669),
    onPrimary = Color.White,
    primaryContainer = Color(0xFFD1FAE5),
    onPrimaryContainer = Color(0xFF022C22),
    secondary = Color(0xFF2563EB),
    onSecondary = Color.White,
    secondaryContainer = Color(0xFFDBEAFE),
    onSecondaryContainer = Color(0xFF1E3A8A),
    background = Color(0xFFF8FAFC),
    surface = Color.White,
    surfaceVariant = Color(0xFFF1F5F9)
)

@Composable
fun MacConnectTheme(
    preference: ThemePreference = ThemePreference.PURE_AMOLED,
    content: @Composable () -> Unit
) {
    val systemDark = isSystemInDarkTheme()
    val colorScheme = when (preference) {
        ThemePreference.PURE_AMOLED -> PureAmoledColors
        ThemePreference.LIGHT -> CrispLightColors
        ThemePreference.SYSTEM_ADAPTIVE -> {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val ctx = LocalContext.current
                if (systemDark) dynamicDarkColorScheme(ctx) else dynamicLightColorScheme(ctx)
            } else {
                if (systemDark) AdaptiveDarkColors else CrispLightColors
            }
        }
    }

    MaterialTheme(
        colorScheme = colorScheme,
        content = content
    )
}
