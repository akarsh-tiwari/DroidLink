// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.Build
import androidx.compose.material.icons.filled.CameraAlt
import androidx.compose.material.icons.filled.Coffee
import androidx.compose.material.icons.filled.DarkMode
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.filled.MicOff
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material.icons.automirrored.filled.ViewSidebar
import androidx.compose.material.icons.automirrored.filled.VolumeDown
import androidx.compose.material.icons.automirrored.filled.VolumeUp
import androidx.compose.material.icons.filled.Videocam
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.droidlink.app.protocol.MacroDeckButtonItem
import com.macconnect.app.R

/**
 * `[FEAT-16]` Phone & Tablet Touch Macro Deck ("Stream Deck Mode") Bento UI.
 * Adapts grid columns dynamically via `BoxWithConstraints` (2 columns compact portrait,
 * 3–4 columns on tablets/foldables/landscape), displays live active-state badges synced
 * over mTLS 1.3, and provides an inline customizable deck + allowlisted Shortcut editor.
 */
@Composable
fun MacroDeckScreen(
    viewModel: MacroDeckViewModel,
    modifier: Modifier = Modifier
) {
    val state by viewModel.uiState.collectAsState()
    val haptic = LocalHapticFeedback.current
    var shortcutInput by remember { mutableStateOf("") }

    LaunchedEffect(viewModel) {
        viewModel.requestRemoteDeckState()
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        // Header Bar
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = stringResource(R.string.macro_deck_title),
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.Bold,
                    color = MaterialTheme.colorScheme.onBackground
                )
                Text(
                    text = state.lastFeedbackMessage ?: stringResource(R.string.macro_deck_subtitle),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }

            Spacer(modifier = Modifier.width(8.dp))

            OutlinedButton(
                onClick = { viewModel.setEditMode(!state.isEditMode) },
                modifier = Modifier
                    .heightIn(min = 48.dp)
                    .testTag("macro_deck_customize_button"),
                shape = RoundedCornerShape(14.dp)
            ) {
                Icon(
                    imageVector = Icons.Default.Tune,
                    contentDescription = null,
                    modifier = Modifier.size(18.dp)
                )
                Spacer(modifier = Modifier.width(6.dp))
                Text(
                    text = stringResource(
                        if (state.isEditMode) R.string.macro_deck_done else R.string.macro_deck_customize
                    )
                )
            }
        }

        if (state.isEditMode) {
            MacroDeckCustomizePane(
                state = state,
                shortcutInput = shortcutInput,
                onShortcutInputChange = { shortcutInput = it },
                onAddShortcut = {
                    if (viewModel.addAllowedShortcut(shortcutInput)) {
                        shortcutInput = ""
                    }
                },
                onMoveUp = { viewModel.moveButtonUp(it) },
                onMoveDown = { viewModel.moveButtonDown(it) },
                onToggleVisibility = { viewModel.toggleButtonVisibility(it) },
                onResetDefaults = { viewModel.resetDefaults() },
                modifier = Modifier.weight(1f)
            )
        } else {
            BoxWithConstraints(modifier = Modifier.weight(1f)) {
                val columns = when {
                    maxWidth >= 720.dp -> 4
                    maxWidth >= 480.dp -> 3
                    else -> 2
                }
                LazyVerticalGrid(
                    columns = GridCells.Fixed(columns),
                    modifier = Modifier
                        .fillMaxSize()
                        .testTag("macro_deck_grid"),
                    contentPadding = PaddingValues(bottom = 16.dp),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    items(state.visibleItems, key = { it.button.buttonId }) { item ->
                        MacroDeckBentoTile(
                            button = item.button,
                            onClick = {
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                viewModel.triggerButton(item.button)
                            }
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun MacroDeckBentoTile(
    button: MacroDeckButtonItem,
    onClick: () -> Unit
) {
    val active = button.isActive
    val accentColor = remember(button.accentHex, active) {
        parseAccentColor(button.accentHex)
    }
    val containerColor = if (active) {
        accentColor.copy(alpha = 0.22f)
    } else {
        MaterialTheme.colorScheme.surface
    }
    val borderColor = if (active) {
        accentColor
    } else {
        MaterialTheme.colorScheme.outlineVariant
    }

    Card(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 108.dp)
            .clip(RoundedCornerShape(18.dp))
            .clickable(onClick = onClick)
            .semantics {
                contentDescription = "${button.label} macro${if (active) ", active" else ""}"
            }
            .testTag("macro_tile_${button.buttonId}"),
        shape = RoundedCornerShape(18.dp),
        colors = CardDefaults.cardColors(containerColor = containerColor),
        border = BorderStroke(if (active) 1.5.dp else 1.dp, borderColor)
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(14.dp),
            verticalArrangement = Arrangement.SpaceBetween
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Box(
                    modifier = Modifier
                        .size(36.dp)
                        .clip(CircleShape)
                        .background(accentColor.copy(alpha = if (active) 0.30f else 0.14f)),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = iconForMacro(button.iconName),
                        contentDescription = null,
                        tint = accentColor,
                        modifier = Modifier.size(20.dp)
                    )
                }

                val badge = button.badgeText ?: stringResource(
                    if (active) R.string.macro_deck_state_active else R.string.macro_deck_state_idle
                )
                Surface(
                    shape = RoundedCornerShape(999.dp),
                    color = if (active) accentColor else MaterialTheme.colorScheme.surfaceVariant
                ) {
                    Text(
                        text = badge,
                        style = MaterialTheme.typography.labelSmall,
                        fontWeight = FontWeight.SemiBold,
                        color = if (active) Color.White else MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp)
                    )
                }
            }

            Spacer(modifier = Modifier.height(10.dp))

            Text(
                text = button.label,
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onSurface,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

@Composable
private fun MacroDeckCustomizePane(
    state: MacroDeckUiState,
    shortcutInput: String,
    onShortcutInputChange: (String) -> Unit,
    onAddShortcut: () -> Unit,
    onMoveUp: (String) -> Unit,
    onMoveDown: (String) -> Unit,
    onToggleVisibility: (String) -> Unit,
    onResetDefaults: () -> Unit,
    modifier: Modifier = Modifier
) {
    Column(
        modifier = modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        // Add Allowlisted Mac Shortcut Card
        Card(
            shape = RoundedCornerShape(16.dp),
            colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
            border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Text(
                    text = stringResource(R.string.macro_deck_add_shortcut),
                    style = MaterialTheme.typography.labelLarge,
                    fontWeight = FontWeight.SemiBold
                )
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    OutlinedTextField(
                        value = shortcutInput,
                        onValueChange = onShortcutInputChange,
                        singleLine = true,
                        placeholder = { Text(stringResource(R.string.macro_deck_shortcut_placeholder)) },
                        modifier = Modifier
                            .weight(1f)
                            .testTag("macro_deck_shortcut_input")
                    )
                    Button(
                        onClick = onAddShortcut,
                        modifier = Modifier
                            .heightIn(min = 48.dp)
                            .testTag("macro_deck_add_shortcut_button")
                    ) {
                        Icon(Icons.Default.Add, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(modifier = Modifier.width(4.dp))
                        Text(stringResource(R.string.macro_deck_shortcut_add_cta))
                    }
                }
            }
        }

        // Reorder & Toggle List
        LazyColumn(
            modifier = Modifier
                .weight(1f)
                .testTag("macro_deck_customize_list"),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            itemsIndexed(state.items, key = { _, item -> item.button.buttonId }) { index, item ->
                Card(
                    shape = RoundedCornerShape(14.dp),
                    colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
                    border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 12.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Icon(
                            imageVector = iconForMacro(item.button.iconName),
                            contentDescription = null,
                            tint = parseAccentColor(item.button.accentHex),
                            modifier = Modifier.size(20.dp)
                        )
                        Spacer(modifier = Modifier.width(10.dp))
                        Text(
                            text = item.button.label,
                            style = MaterialTheme.typography.bodyMedium,
                            fontWeight = FontWeight.Medium,
                            modifier = Modifier.weight(1f),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                        IconButton(
                            onClick = { onMoveUp(item.button.buttonId) },
                            enabled = index > 0,
                            modifier = Modifier.testTag("macro_move_up_${item.button.buttonId}")
                        ) {
                            Icon(
                                imageVector = Icons.Default.KeyboardArrowUp,
                                contentDescription = stringResource(R.string.macro_deck_move_up)
                            )
                        }
                        IconButton(
                            onClick = { onMoveDown(item.button.buttonId) },
                            enabled = index < state.items.lastIndex,
                            modifier = Modifier.testTag("macro_move_down_${item.button.buttonId}")
                        ) {
                            Icon(
                                imageVector = Icons.Default.KeyboardArrowDown,
                                contentDescription = stringResource(R.string.macro_deck_move_down)
                            )
                        }
                        Switch(
                            checked = item.isVisible,
                            onCheckedChange = { onToggleVisibility(item.button.buttonId) },
                            modifier = Modifier
                                .semantics {
                                    contentDescription = "${item.button.label} visibility"
                                }
                                .testTag("macro_visible_${item.button.buttonId}")
                        )
                    }
                }
            }
        }

        OutlinedButton(
            onClick = onResetDefaults,
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 48.dp)
                .testTag("macro_deck_reset_button")
        ) {
            Icon(Icons.Default.Refresh, contentDescription = null, modifier = Modifier.size(18.dp))
            Spacer(modifier = Modifier.width(6.dp))
            Text(stringResource(R.string.macro_deck_reset))
        }
    }
}

private fun iconForMacro(iconName: String): ImageVector = when (iconName.lowercase()) {
    "mic_off", "mic.slash.fill" -> Icons.Default.MicOff
    "videocam", "video.fill" -> Icons.Default.Videocam
    "screenshot", "camera.viewfinder" -> Icons.Default.CameraAlt
    "split_left", "split_right", "rectangle.lefthalf.filled", "rectangle.righthalf.filled" -> Icons.AutoMirrored.Filled.ViewSidebar
    "dark_mode", "moon.stars.fill" -> Icons.Default.DarkMode
    "coffee", "cup.and.saucer.fill" -> Icons.Default.Coffee
    "play_pause", "playpause.fill" -> Icons.Default.PlayArrow
    "volume_down", "speaker.wave.1.fill" -> Icons.AutoMirrored.Filled.VolumeDown
    "volume_up", "speaker.wave.3.fill" -> Icons.AutoMirrored.Filled.VolumeUp
    "build", "hammer.fill" -> Icons.Default.Build
    else -> Icons.Default.AutoAwesome
}

private fun parseAccentColor(hex: String?): Color {
    val clean = hex?.removePrefix("#") ?: return DroidLinkColors.SkyHighlight
    val parsed = clean.toLongOrNull(16) ?: return DroidLinkColors.SkyHighlight
    return when (clean.length) {
        6 -> Color((0xFF000000L or parsed).toInt())
        8 -> Color(parsed.toInt())
        else -> DroidLinkColors.SkyHighlight
    }
}
