package com.macconnect.app.ui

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
import com.macconnect.app.service.ThemePreference

/**
 * Unified DroidLink v3.1.0 Continuity Design Tokens shared across Android, macOS, and iOS.
 * Built with DroidLink by Vaibhav Tripathi.
 *
 * Obsidian-Slate Dark Mode (default):
 *  - Canvas: #0B0F17
 *  - Bento Cards: #131A26
 *  - Hairline 1px Borders: #1E293B
 *  - Emerald Live Badges: #10B981
 *  - Sky Highlights: #38BDF8
 *
 * Adaptive Alabaster Light Mode:
 *  - Canvas: #F8FAFC
 *  - Bento Cards: #FFFFFF
 *  - Hairline Borders: #E2E8F0
 */
object ContinuityTokens {
    // Dark Obsidian-Slate Palette (v3.1.0 Default)
    val ObsidianCanvas = Color(0xFF0B0F17)
    val ElevatedCard = Color(0xFF131A26)
    val ElevatedSurfaceHigh = Color(0xFF182232)
    val HairlineBorder = Color(0xFF1E293B)
    val HairlineSubtle = Color(0xFF172030)

    // Light Alabaster-Slate Palette
    val LightCanvas = Color(0xFFF8FAFC)
    val LightCard = Color(0xFFFFFFFF)
    val LightSurfaceHigh = Color(0xFFF1F5F9)
    val LightBorder = Color(0xFFE2E8F0)

    // Semantic Continuity Accents
    val EmeraldLive = Color(0xFF10B981)
    val EmeraldLiveLight = Color(0xFF059669)
    val SkyHighlight = Color(0xFF38BDF8)
    val SkyHighlightLight = Color(0xFF0284C7)
    val CobaltAction = Color(0xFF2563EB)
    val AmberWarn = Color(0xFFF59E0B)
    val CrimsonDanger = Color(0xFFEF4444)
    val VioletAccent = Color(0xFFA78BFA)

    const val VERSION_LABEL = "v3.1.0"
    const val ATTRIBUTION_LABEL = "Built with DroidLink by Vaibhav Tripathi"
}

// Unified Apple-Native / Sequoia + Linear Obsidian-Slate Dark Palette (v3.1.0 Default)
private val ContinuityObsidianDarkColors = darkColorScheme(
    primary = ContinuityTokens.SkyHighlight,
    onPrimary = Color(0xFF041A2B),
    primaryContainer = Color(0xFF0C2A42),
    onPrimaryContainer = Color(0xFFE0F2FE),
    secondary = ContinuityTokens.EmeraldLive,
    onSecondary = Color(0xFF022C22),
    secondaryContainer = Color(0xFF064E3B),
    onSecondaryContainer = Color(0xFFD1FAE5),
    tertiary = Color(0xFF94A3B8),
    background = ContinuityTokens.ObsidianCanvas,
    onBackground = Color(0xFFF1F5F9),
    surface = ContinuityTokens.ObsidianCanvas,
    onSurface = Color(0xFFF1F5F9),
    surfaceContainerLowest = Color(0xFF070A10),
    surfaceContainerLow = Color(0xFF0F1520),
    surfaceContainer = ContinuityTokens.ElevatedCard,
    surfaceContainerHigh = ContinuityTokens.ElevatedSurfaceHigh,
    surfaceContainerHighest = Color(0xFF1F2B3F),
    surfaceVariant = ContinuityTokens.ElevatedSurfaceHigh,
    onSurfaceVariant = Color(0xFF94A3B8),
    outline = ContinuityTokens.HairlineBorder,
    outlineVariant = ContinuityTokens.HairlineBorder,
    error = Color(0xFFF87171),
    errorContainer = Color(0xFF3B1219),
    onErrorContainer = Color(0xFFFECACA)
)

// Pure AMOLED variant (#000000 backdrop with crisp #131A26 elevated cards & #1E293B borders)
private val ContinuityAmoledColors = ContinuityObsidianDarkColors.copy(
    background = Color(0xFF000000),
    surface = Color(0xFF05080F),
    surfaceContainerLowest = Color(0xFF000000),
    surfaceContainerLow = Color(0xFF0A0F18),
    surfaceContainer = ContinuityTokens.ElevatedCard,
    surfaceContainerHigh = ContinuityTokens.ElevatedSurfaceHigh,
    outline = ContinuityTokens.HairlineBorder,
    outlineVariant = ContinuityTokens.HairlineBorder
)

// Clean Alabaster Light Palette for adaptive Light/Dark mode switching
private val ContinuityAlabasterLightColors = lightColorScheme(
    primary = ContinuityTokens.SkyHighlightLight,
    onPrimary = Color.White,
    primaryContainer = Color(0xFFE0F2FE),
    onPrimaryContainer = Color(0xFF0C4A6E),
    secondary = ContinuityTokens.EmeraldLiveLight,
    onSecondary = Color.White,
    secondaryContainer = Color(0xFFECFDF5),
    onSecondaryContainer = Color(0xFF064E3B),
    tertiary = Color(0xFF64748B),
    background = ContinuityTokens.LightCanvas,
    onBackground = Color(0xFF0F172A),
    surface = ContinuityTokens.LightCard,
    onSurface = Color(0xFF0F172A),
    surfaceContainerLowest = Color(0xFFFFFFFF),
    surfaceContainerLow = Color(0xFFF8FAFC),
    surfaceContainer = ContinuityTokens.LightCard,
    surfaceContainerHigh = ContinuityTokens.LightSurfaceHigh,
    surfaceContainerHighest = Color(0xFFE2E8F0),
    surfaceVariant = ContinuityTokens.LightSurfaceHigh,
    onSurfaceVariant = Color(0xFF475569),
    outline = ContinuityTokens.LightBorder,
    outlineVariant = Color(0xFFCBD5E1),
    error = Color(0xFFDC2626),
    errorContainer = Color(0xFFFEF2F2),
    onErrorContainer = Color(0xFF991B1B)
)

private val ContinuityTypography = Typography(
    headlineSmall = TextStyle(
        fontSize = 23.sp,
        lineHeight = 29.sp,
        fontWeight = FontWeight.SemiBold,
        letterSpacing = (-0.3).sp
    ),
    titleLarge = TextStyle(
        fontSize = 19.sp,
        lineHeight = 25.sp,
        fontWeight = FontWeight.SemiBold,
        letterSpacing = (-0.2).sp
    ),
    titleMedium = TextStyle(
        fontSize = 16.sp,
        lineHeight = 22.sp,
        fontWeight = FontWeight.SemiBold,
        letterSpacing = (-0.1).sp
    ),
    titleSmall = TextStyle(
        fontSize = 13.5.sp,
        lineHeight = 19.sp,
        fontWeight = FontWeight.SemiBold
    ),
    bodyMedium = TextStyle(
        fontSize = 14.sp,
        lineHeight = 20.sp,
        fontWeight = FontWeight.Normal
    ),
    bodySmall = TextStyle(
        fontSize = 12.5.sp,
        lineHeight = 17.5.sp,
        fontWeight = FontWeight.Normal
    ),
    labelMedium = TextStyle(
        fontSize = 11.5.sp,
        lineHeight = 15.sp,
        fontWeight = FontWeight.Medium,
        letterSpacing = 0.2.sp
    ),
    labelSmall = TextStyle(
        fontSize = 10.5.sp,
        lineHeight = 14.sp,
        fontWeight = FontWeight.SemiBold,
        letterSpacing = 0.4.sp
    )
)

@Composable
fun MacConnectTheme(
    preference: ThemePreference = ThemePreference.OBSIDIAN_DARK,
    content: @Composable () -> Unit
) {
    val systemDark = isSystemInDarkTheme()
    val colorScheme = when (preference) {
        ThemePreference.OBSIDIAN_DARK -> ContinuityObsidianDarkColors
        ThemePreference.PURE_AMOLED -> ContinuityAmoledColors
        ThemePreference.LIGHT -> ContinuityAlabasterLightColors
        ThemePreference.SYSTEM_ADAPTIVE -> {
            if (systemDark) ContinuityObsidianDarkColors else ContinuityAlabasterLightColors
        }
    }

    MaterialTheme(
        colorScheme = colorScheme,
        typography = ContinuityTypography,
        content = content
    )
}
