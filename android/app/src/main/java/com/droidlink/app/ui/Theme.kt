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

/**
 * DroidLink v3.1.0 Unified Color Tokens — Obsidian-Slate Dark Mode (default) + Alabaster Light Mode.
 * Built with DroidLink by Vaibhav Tripathi.
 */
object DroidLinkColors {
    // Dark Obsidian-Slate Continuity Palette (#0B0F17 canvas, #131A26 cards, #1E293B 1px borders)
    val DarkBackground = Color(0xFF0B0F17)
    val DarkSurface = Color(0xFF131A26)
    val DarkSurfaceVariant = Color(0xFF182232)
    val DarkOutline = Color(0xFF1E293B)
    val DarkOnSurface = Color(0xFFF1F5F9)
    val DarkOnSurfaceVariant = Color(0xFF94A3B8)

    // Light Alabaster-Slate Palette
    val LightBackground = Color(0xFFF8FAFC)
    val LightSurface = Color(0xFFFFFFFF)
    val LightSurfaceVariant = Color(0xFFF1F5F9)
    val LightOutline = Color(0xFFE2E8F0)
    val LightOnSurface = Color(0xFF0F172A)
    val LightOnSurfaceVariant = Color(0xFF475569)

    // Continuity Accents (Emerald #10B981 live status + Sky-Blue #38BDF8 active highlights)
    val CobaltDark = Color(0xFF38BDF8)
    val CobaltLight = Color(0xFF0284C7)
    val SkyHighlight = Color(0xFF38BDF8)
    val EmeraldDark = Color(0xFF10B981)
    val EmeraldLight = Color(0xFF059669)
    val Amber = Color(0xFFF59E0B)
    val Danger = Color(0xFFEF4444)
}

enum class DroidLinkAppearanceMode(val label: String) {
    OBSIDIAN_DARK("Obsidian Dark"),
    ALABASTER_LIGHT("Alabaster Light"),
    SYSTEM("System Auto")
}

private val DarkColors = darkColorScheme(
    primary = DroidLinkColors.SkyHighlight,
    onPrimary = Color(0xFF041A2B),
    primaryContainer = Color(0xFF0C2A42),
    onPrimaryContainer = Color(0xFFE0F2FE),
    secondary = DroidLinkColors.EmeraldDark,
    onSecondary = Color(0xFF022C22),
    secondaryContainer = Color(0xFF064E3B),
    onSecondaryContainer = Color(0xFFD1FAE5),
    background = DroidLinkColors.DarkBackground,
    onBackground = DroidLinkColors.DarkOnSurface,
    surface = DroidLinkColors.DarkSurface,
    onSurface = DroidLinkColors.DarkOnSurface,
    surfaceContainerLow = Color(0xFF0F1520),
    surfaceContainer = DroidLinkColors.DarkSurface,
    surfaceContainerHigh = DroidLinkColors.DarkSurfaceVariant,
    surfaceVariant = DroidLinkColors.DarkSurfaceVariant,
    onSurfaceVariant = DroidLinkColors.DarkOnSurfaceVariant,
    outline = DroidLinkColors.DarkOutline,
    outlineVariant = DroidLinkColors.DarkOutline,
    error = DroidLinkColors.Danger,
    errorContainer = Color(0xFF3B1219),
    onErrorContainer = Color(0xFFFECACA)
)

private val LightColors = lightColorScheme(
    primary = DroidLinkColors.CobaltLight,
    onPrimary = Color.White,
    primaryContainer = Color(0xFFE0F2FE),
    onPrimaryContainer = Color(0xFF0C4A6E),
    secondary = DroidLinkColors.EmeraldLight,
    onSecondary = Color.White,
    secondaryContainer = Color(0xFFECFDF5),
    onSecondaryContainer = Color(0xFF064E3B),
    background = DroidLinkColors.LightBackground,
    onBackground = DroidLinkColors.LightOnSurface,
    surface = DroidLinkColors.LightSurface,
    onSurface = DroidLinkColors.LightOnSurface,
    surfaceContainerLow = Color(0xFFF8FAFC),
    surfaceContainer = DroidLinkColors.LightSurface,
    surfaceContainerHigh = DroidLinkColors.LightSurfaceVariant,
    surfaceVariant = DroidLinkColors.LightSurfaceVariant,
    onSurfaceVariant = DroidLinkColors.LightOnSurfaceVariant,
    outline = DroidLinkColors.LightOutline,
    outlineVariant = DroidLinkColors.LightOutline,
    error = DroidLinkColors.Danger,
    errorContainer = Color(0xFFFEF2F2),
    onErrorContainer = Color(0xFF991B1B)
)

private val DroidLinkTypography = Typography(
    headlineSmall = TextStyle(fontSize = 22.sp, fontWeight = FontWeight.SemiBold, letterSpacing = (-0.3).sp),
    titleLarge = TextStyle(fontSize = 18.sp, fontWeight = FontWeight.SemiBold, letterSpacing = (-0.2).sp),
    titleMedium = TextStyle(fontSize = 15.sp, fontWeight = FontWeight.SemiBold),
    titleSmall = TextStyle(fontSize = 13.sp, fontWeight = FontWeight.SemiBold),
    bodyMedium = TextStyle(fontSize = 14.sp, fontWeight = FontWeight.Normal),
    bodySmall = TextStyle(fontSize = 12.sp, fontWeight = FontWeight.Normal),
    labelMedium = TextStyle(fontSize = 12.sp, fontWeight = FontWeight.Medium),
    labelSmall = TextStyle(fontSize = 10.5.sp, fontWeight = FontWeight.SemiBold, letterSpacing = 0.4.sp)
)

@Composable
fun DroidLinkTheme(
    darkTheme: Boolean = true,
    content: @Composable () -> Unit
) {
    MaterialTheme(
        colorScheme = if (darkTheme) DarkColors else LightColors,
        typography = DroidLinkTypography,
        content = content
    )
}

@Composable
fun DroidLinkTheme(
    mode: DroidLinkAppearanceMode,
    content: @Composable () -> Unit
) {
    val resolvedDark = when (mode) {
        DroidLinkAppearanceMode.OBSIDIAN_DARK -> true
        DroidLinkAppearanceMode.ALABASTER_LIGHT -> false
        DroidLinkAppearanceMode.SYSTEM -> isSystemInDarkTheme()
    }
    DroidLinkTheme(darkTheme = resolvedDark, content = content)
}
