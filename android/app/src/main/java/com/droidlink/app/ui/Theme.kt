package com.droidlink.app.ui

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp

object DroidLinkColors {
    // Dark palette (#0B0F17 canvas, refined neutral-slate + cobalt/emerald)
    val DarkBackground = Color(0xFF0B0F17)
    val DarkSurface = Color(0xFF111827)
    val DarkSurfaceVariant = Color(0xFF1E293B)
    val DarkOutline = Color(0xFF334155)
    val DarkOnSurface = Color(0xFFF1F5F9)
    val DarkOnSurfaceVariant = Color(0xFF94A3B8)

    // Light palette (#F8FAFC canvas, crisp hairline surfaces)
    val LightBackground = Color(0xFFF8FAFC)
    val LightSurface = Color(0xFFFFFFFF)
    val LightSurfaceVariant = Color(0xFFF1F5F9)
    val LightOutline = Color(0xFFE2E8F0)
    val LightOnSurface = Color(0xFF0F172A)
    val LightOnSurfaceVariant = Color(0xFF64748B)

    // Continuity Accents
    val CobaltDark = Color(0xFF3B82F6)
    val CobaltLight = Color(0xFF2563EB)
    val EmeraldDark = Color(0xFF10B981)
    val EmeraldLight = Color(0xFF059669)
    val Amber = Color(0xFFF59E0B)
    val Danger = Color(0xFFEF4444)
}

private val DarkColors = darkColorScheme(
    primary = DroidLinkColors.CobaltDark,
    onPrimary = Color.White,
    primaryContainer = Color(0xFF1E3A5F),
    onPrimaryContainer = Color(0xFFDBEAFE),
    secondary = DroidLinkColors.EmeraldDark,
    onSecondary = Color(0xFF022C22),
    secondaryContainer = Color(0xFF064E3B),
    onSecondaryContainer = Color(0xFFD1FAE5),
    background = DroidLinkColors.DarkBackground,
    onBackground = DroidLinkColors.DarkOnSurface,
    surface = DroidLinkColors.DarkSurface,
    onSurface = DroidLinkColors.DarkOnSurface,
    surfaceVariant = DroidLinkColors.DarkSurfaceVariant,
    onSurfaceVariant = DroidLinkColors.DarkOnSurfaceVariant,
    outline = DroidLinkColors.DarkOutline,
    error = DroidLinkColors.Danger
)

private val LightColors = lightColorScheme(
    primary = DroidLinkColors.CobaltLight,
    onPrimary = Color.White,
    primaryContainer = Color(0xFFDBEAFE),
    onPrimaryContainer = Color(0xFF1E3A8A),
    secondary = DroidLinkColors.EmeraldLight,
    onSecondary = Color.White,
    secondaryContainer = Color(0xFFD1FAE5),
    onSecondaryContainer = Color(0xFF064E3B),
    background = DroidLinkColors.LightBackground,
    onBackground = DroidLinkColors.LightOnSurface,
    surface = DroidLinkColors.LightSurface,
    onSurface = DroidLinkColors.LightOnSurface,
    surfaceVariant = DroidLinkColors.LightSurfaceVariant,
    onSurfaceVariant = DroidLinkColors.LightOnSurfaceVariant,
    outline = DroidLinkColors.LightOutline,
    error = DroidLinkColors.Danger
)

private val DroidLinkTypography = Typography(
    headlineSmall = TextStyle(fontSize = 22.sp, fontWeight = FontWeight.SemiBold, letterSpacing = (-0.3).sp),
    titleLarge = TextStyle(fontSize = 18.sp, fontWeight = FontWeight.SemiBold, letterSpacing = (-0.2).sp),
    titleMedium = TextStyle(fontSize = 15.sp, fontWeight = FontWeight.SemiBold),
    titleSmall = TextStyle(fontSize = 13.sp, fontWeight = FontWeight.SemiBold),
    bodyMedium = TextStyle(fontSize = 14.sp, fontWeight = FontWeight.Normal),
    bodySmall = TextStyle(fontSize = 12.sp, fontWeight = FontWeight.Normal),
    labelMedium = TextStyle(fontSize = 12.sp, fontWeight = FontWeight.Medium)
)

@Composable
fun DroidLinkTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    content: @Composable () -> Unit
) {
    MaterialTheme(
        colorScheme = if (darkTheme) DarkColors else LightColors,
        typography = DroidLinkTypography,
        content = content
    )
}
