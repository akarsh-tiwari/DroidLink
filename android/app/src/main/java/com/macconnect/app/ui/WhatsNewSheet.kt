// Built with DroidLink by Vaibhav Tripathi.
package com.macconnect.app.ui

import android.content.SharedPreferences
import androidx.annotation.StringRes
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.DesktopMac
import androidx.compose.material.icons.filled.EnergySavingsLeaf
import androidx.compose.material.icons.filled.Fingerprint
import androidx.compose.material.icons.filled.Lan
import androidx.compose.material.icons.filled.ScreenshotMonitor
import androidx.compose.material.icons.filled.SystemUpdate
import androidx.compose.material.icons.filled.VerifiedUser
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.macconnect.app.R

/**
 * Single source of truth for the current release's post-update "What's New" state.
 * Displays ONLY the current release ([CURRENT_VERSION]) — never prior version history.
 */
object WhatsNewVersionStore {
    const val CURRENT_VERSION = "3.1.0"
    const val KEY_LAST_SEEN_VERSION = "lastSeenWhatsNewVersion"

    fun shouldShowOnLaunch(
        prefs: SharedPreferences,
        installedVersion: String = CURRENT_VERSION
    ): Boolean = prefs.getString(KEY_LAST_SEEN_VERSION, null) != installedVersion

    fun markSeen(
        prefs: SharedPreferences,
        installedVersion: String = CURRENT_VERSION
    ) {
        prefs.edit().putString(KEY_LAST_SEEN_VERSION, installedVersion).apply()
    }
}

data class WhatsNewHighlight(
    val id: String,
    val icon: ImageVector,
    @StringRes val titleRes: Int,
    @StringRes val descriptionRes: Int
)

val currentReleaseWhatsNewHighlights: List<WhatsNewHighlight> = listOf(
    WhatsNewHighlight(
        id = "feat_23_remote_desktop",
        icon = Icons.Default.DesktopMac,
        titleRes = R.string.whats_new_item_remote_desktop_title,
        descriptionRes = R.string.whats_new_item_remote_desktop_desc
    ),
    WhatsNewHighlight(
        id = "feat_24_github_updater",
        icon = Icons.Default.SystemUpdate,
        titleRes = R.string.whats_new_item_github_updater_title,
        descriptionRes = R.string.whats_new_item_github_updater_desc
    ),
    WhatsNewHighlight(
        id = "feat_11_vpn_routing",
        icon = Icons.Default.Lan,
        titleRes = R.string.whats_new_item_vpn_routing_title,
        descriptionRes = R.string.whats_new_item_vpn_routing_desc
    ),
    WhatsNewHighlight(
        id = "feat_4_5_sidecar_control",
        icon = Icons.Default.ScreenshotMonitor,
        titleRes = R.string.whats_new_item_sidecar_control_title,
        descriptionRes = R.string.whats_new_item_sidecar_control_desc
    ),
    WhatsNewHighlight(
        id = "feat_8_bio_auth",
        icon = Icons.Default.Fingerprint,
        titleRes = R.string.whats_new_item_bio_auth_title,
        descriptionRes = R.string.whats_new_item_bio_auth_desc
    ),
    WhatsNewHighlight(
        id = "eco_privacy_diagnostics",
        icon = Icons.Default.EnergySavingsLeaf,
        titleRes = R.string.whats_new_item_eco_privacy_title,
        descriptionRes = R.string.whats_new_item_eco_privacy_desc
    )
)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun WhatsNewSheet(onDismiss: () -> Unit) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val currentVersion = WhatsNewVersionStore.CURRENT_VERSION

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = MaterialTheme.colorScheme.surface,
        modifier = Modifier.testTag("whats_new_sheet")
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Box(
                    modifier = Modifier
                        .size(44.dp)
                        .clip(RoundedCornerShape(12.dp))
                        .background(MaterialTheme.colorScheme.primary.copy(alpha = 0.14f)),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = Icons.Default.AutoAwesome,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary
                    )
                }
                Column {
                    Text(
                        text = stringResource(R.string.whats_new_title, currentVersion),
                        style = MaterialTheme.typography.titleLarge,
                        fontWeight = FontWeight.Bold,
                        color = MaterialTheme.colorScheme.onSurface
                    )
                    Text(
                        text = stringResource(R.string.whats_new_subtitle),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }

            LazyColumn(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = 420.dp)
                    .testTag("whats_new_highlights_list"),
                contentPadding = PaddingValues(vertical = 4.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                items(
                    items = currentReleaseWhatsNewHighlights,
                    key = { it.id }
                ) { item ->
                    Surface(
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(14.dp),
                        color = MaterialTheme.colorScheme.surfaceContainer,
                        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                    ) {
                        Row(
                            modifier = Modifier.padding(12.dp),
                            verticalAlignment = Alignment.Top,
                            horizontalArrangement = Arrangement.spacedBy(12.dp)
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(34.dp)
                                    .clip(CircleShape)
                                    .background(MaterialTheme.colorScheme.primary.copy(alpha = 0.12f)),
                                contentAlignment = Alignment.Center
                            ) {
                                Icon(
                                    imageVector = item.icon,
                                    contentDescription = null,
                                    tint = MaterialTheme.colorScheme.primary,
                                    modifier = Modifier.size(18.dp)
                                )
                            }
                            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                Text(
                                    text = stringResource(item.titleRes),
                                    style = MaterialTheme.typography.titleSmall,
                                    fontWeight = FontWeight.SemiBold,
                                    color = MaterialTheme.colorScheme.onSurface
                                )
                                Text(
                                    text = stringResource(item.descriptionRes),
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                        }
                    }
                }
            }

            Text(
                text = stringResource(R.string.whats_new_attribution),
                style = MaterialTheme.typography.labelMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.align(Alignment.CenterHorizontally)
            )

            Button(
                onClick = onDismiss,
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 48.dp)
                    .testTag("whats_new_continue_button"),
                shape = RoundedCornerShape(14.dp)
            ) {
                Text(stringResource(R.string.whats_new_continue_cta, currentVersion))
            }
        }
    }
}

@Composable
fun LicenseAndCreditsCard(modifier: Modifier = Modifier) {
    Surface(
        modifier = modifier
            .fillMaxWidth()
            .testTag("license_credits_card"),
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
    ) {
        Column(
            modifier = Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Icon(
                    imageVector = Icons.Default.VerifiedUser,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.secondary,
                    modifier = Modifier.size(20.dp)
                )
                Text(
                    text = stringResource(R.string.whats_new_license_title),
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface
                )
            }
            Text(
                text = stringResource(R.string.whats_new_license_body, WhatsNewVersionStore.CURRENT_VERSION),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurface
            )
            Text(
                text = stringResource(R.string.whats_new_license_attribution),
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
    }
}
