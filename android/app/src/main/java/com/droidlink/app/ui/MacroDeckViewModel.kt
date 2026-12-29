// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.ui

import android.content.Context
import androidx.lifecycle.ViewModel
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MacroDeckButtonItem
import com.droidlink.app.protocol.MacroDeckResultPayload
import com.droidlink.app.protocol.MacroDeckStatePayload
import com.droidlink.app.protocol.MacroDeckTriggerPayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import java.util.UUID

sealed class MacroDeckValidationResult {
    data class Allowed(val actionKind: String, val shortcutName: String? = null) : MacroDeckValidationResult()
    data class Rejected(val reason: String) : MacroDeckValidationResult()
}

/**
 * `[FEAT-16]` Client-side allowlist mirror of macOS `MacroDeckAllowlistValidator`.
 * Blocks arbitrary shell strings, flag injection, path traversal, and unallowlisted Shortcuts.
 */
object MacroDeckAllowlist {
    const val ACTION_MUTE_CONFERENCE_MIC = "mute_conference_mic"
    const val ACTION_TOGGLE_VIRTUAL_CAM = "toggle_virtual_cam"
    const val ACTION_CAPTURE_SCREENSHOT = "capture_screenshot"
    const val ACTION_SPLIT_WINDOW_LEFT = "split_window_left"
    const val ACTION_SPLIT_WINDOW_RIGHT = "split_window_right"
    const val ACTION_TOGGLE_DARK_MODE = "toggle_dark_mode"
    const val ACTION_TOGGLE_CAFFEINE = "toggle_caffeine"
    const val ACTION_MEDIA_PLAY_PAUSE = "media_play_pause"
    const val ACTION_VOLUME_UP = "volume_up"
    const val ACTION_VOLUME_DOWN = "volume_down"
    const val ACTION_VOLUME_MUTE = "volume_mute"
    const val ACTION_VSCODE_BUILD = "vscode_build"
    const val ACTION_RUN_SHORTCUT = "run_shortcut"

    private const val MAX_SHORTCUT_LEN = 64

    val ALLOWED_ACTIONS: Set<String> = setOf(
        ACTION_MUTE_CONFERENCE_MIC,
        ACTION_TOGGLE_VIRTUAL_CAM,
        ACTION_CAPTURE_SCREENSHOT,
        ACTION_SPLIT_WINDOW_LEFT,
        ACTION_SPLIT_WINDOW_RIGHT,
        ACTION_TOGGLE_DARK_MODE,
        ACTION_TOGGLE_CAFFEINE,
        ACTION_MEDIA_PLAY_PAUSE,
        ACTION_VOLUME_UP,
        ACTION_VOLUME_DOWN,
        ACTION_VOLUME_MUTE,
        ACTION_VSCODE_BUILD,
        ACTION_RUN_SHORTCUT
    )

    fun isSafeShortcutName(raw: String): Boolean {
        val trimmed = raw.trim()
        if (trimmed.isEmpty() || trimmed.length > MAX_SHORTCUT_LEN) return false
        if (trimmed.startsWith("-") || trimmed.contains("..")) return false
        return trimmed.all { ch ->
            ch in 'a'..'z' || ch in 'A'..'Z' || ch in '0'..'9' ||
                ch == ' ' || ch == '_' || ch == '-' || ch == '.'
        }
    }

    fun validate(
        actionKind: String,
        argument: String?,
        allowedShortcuts: Set<String>
    ): MacroDeckValidationResult {
        val normalized = actionKind.trim().lowercase()
        if (normalized !in ALLOWED_ACTIONS) {
            return MacroDeckValidationResult.Rejected(
                "Action '$actionKind' is not in the DroidLink Macro Deck allowlist"
            )
        }
        if (normalized == ACTION_RUN_SHORTCUT) {
            val name = argument?.trim().orEmpty()
            if (name.isEmpty()) {
                return MacroDeckValidationResult.Rejected("Shortcut name is required")
            }
            if (!isSafeShortcutName(name)) {
                return MacroDeckValidationResult.Rejected("Shortcut name contains disallowed characters")
            }
            if (name !in allowedShortcuts) {
                return MacroDeckValidationResult.Rejected("Shortcut '$name' is not allowlisted")
            }
            return MacroDeckValidationResult.Allowed(ACTION_RUN_SHORTCUT, name)
        }
        return MacroDeckValidationResult.Allowed(normalized, null)
    }
}

@Serializable
data class PersistedMacroOrderEntry(
    val buttonId: String,
    val visible: Boolean = true
)

data class MacroDeckItemUi(
    val button: MacroDeckButtonItem,
    val isVisible: Boolean = true
)

data class MacroDeckUiState(
    val deckId: String = "default",
    val profileName: String = "DroidLink Studio Deck",
    val items: List<MacroDeckItemUi> = emptyList(),
    val allowedShortcuts: Set<String> = setOf("Morning Workspace"),
    val isEditMode: Boolean = false,
    val lastFeedbackMessage: String? = null,
    val lastTriggeredButtonId: String? = null
) {
    val visibleItems: List<MacroDeckItemUi>
        get() = items.filter { it.isVisible }
}

/**
 * `[FEAT-16]` Phone & Tablet Touch Macro Deck ("Stream Deck Mode") ViewModel & Protocol V2 module.
 * - Persists customizable ordering, visibility, and allowlisted Mac Shortcut names in SharedPreferences.
 * - Dispatches `macro_deck_trigger` envelopes over mTLS 1.3 and synchronizes live `isActive` badges
 *   from macOS `macro_deck_result` and `macro_deck_state` envelopes.
 */
class MacroDeckViewModel(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
    prefsName: String = PREFS_NAME
) : ViewModel(), DroidLinkFeatureModule {

    private val prefs = context.applicationContext.getSharedPreferences(prefsName, Context.MODE_PRIVATE)
    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }

    override val handledTypes: Set<String> = setOf(
        MessageTypes.MACRO_DECK_STATE,
        MessageTypes.MACRO_DECK_RESULT
    )

    private val _uiState = MutableStateFlow(buildInitialState())
    val uiState: StateFlow<MacroDeckUiState> = _uiState.asStateFlow()

    fun setEditMode(enabled: Boolean) {
        _uiState.update { it.copy(isEditMode = enabled) }
    }

    fun requestRemoteDeckState() {
        val current = _uiState.value
        scope.launch {
            router.send(
                type = MessageTypes.MACRO_DECK_STATE,
                payload = MacroDeckStatePayload(
                    deckId = current.deckId,
                    profileName = current.profileName,
                    buttons = current.items.map { it.button }
                ),
                serializer = MacroDeckStatePayload.serializer()
            )
        }
    }

    fun triggerButton(item: MacroDeckButtonItem): MacroDeckValidationResult {
        val shortcutArg = if (item.actionKind == MacroDeckAllowlist.ACTION_RUN_SHORTCUT) {
            item.badgeText ?: item.label
        } else {
            null
        }
        return triggerValidated(
            buttonId = item.buttonId,
            actionKind = item.actionKind,
            argument = shortcutArg
        )
    }

    fun triggerDirectAction(actionKind: String, argument: String? = null): MacroDeckValidationResult {
        val existing = _uiState.value.items.firstOrNull { it.button.actionKind == actionKind }?.button
        return triggerValidated(
            buttonId = existing?.buttonId ?: actionKind,
            actionKind = actionKind,
            argument = argument
        )
    }

    private fun triggerValidated(
        buttonId: String,
        actionKind: String,
        argument: String?
    ): MacroDeckValidationResult {
        val current = _uiState.value
        val validation = MacroDeckAllowlist.validate(
            actionKind = actionKind,
            argument = argument,
            allowedShortcuts = current.allowedShortcuts
        )
        if (validation is MacroDeckValidationResult.Rejected) {
            _uiState.update { it.copy(lastFeedbackMessage = validation.reason) }
            return validation
        }
        val allowed = validation as MacroDeckValidationResult.Allowed
        val payload = MacroDeckTriggerPayload(
            invocationId = UUID.randomUUID().toString(),
            deckId = current.deckId,
            buttonId = buttonId,
            pressKind = "tap",
            argument = allowed.shortcutName
        )
        _uiState.update {
            it.copy(
                lastTriggeredButtonId = buttonId,
                lastFeedbackMessage = "Sent macro: $buttonId"
            )
        }
        scope.launch {
            router.send(
                type = MessageTypes.MACRO_DECK_TRIGGER,
                payload = payload,
                serializer = MacroDeckTriggerPayload.serializer()
            )
        }
        return validation
    }

    fun moveButtonUp(buttonId: String) {
        _uiState.update { state ->
            val idx = state.items.indexOfFirst { it.button.buttonId == buttonId }
            if (idx <= 0) return@update state
            val mutable = state.items.toMutableList()
            val moved = mutable.removeAt(idx)
            mutable.add(idx - 1, moved)
            persistOrder(mutable)
            state.copy(items = mutable)
        }
    }

    fun moveButtonDown(buttonId: String) {
        _uiState.update { state ->
            val idx = state.items.indexOfFirst { it.button.buttonId == buttonId }
            if (idx < 0 || idx >= state.items.lastIndex) return@update state
            val mutable = state.items.toMutableList()
            val moved = mutable.removeAt(idx)
            mutable.add(idx + 1, moved)
            persistOrder(mutable)
            state.copy(items = mutable)
        }
    }

    fun toggleButtonVisibility(buttonId: String) {
        _uiState.update { state ->
            val updated = state.items.map { item ->
                if (item.button.buttonId == buttonId) item.copy(isVisible = !item.isVisible) else item
            }
            persistOrder(updated)
            state.copy(items = updated)
        }
    }

    fun addAllowedShortcut(rawName: String): Boolean {
        val trimmed = rawName.trim()
        if (!MacroDeckAllowlist.isSafeShortcutName(trimmed)) {
            _uiState.update { it.copy(lastFeedbackMessage = "Shortcut name contains disallowed characters") }
            return false
        }
        _uiState.update { state ->
            val nextShortcuts = state.allowedShortcuts + trimmed
            persistShortcuts(nextShortcuts)
            val shortcutButtonId = "shortcut_${trimmed.lowercase().replace(Regex("[^a-z0-9]+"), "_")}"
            val exists = state.items.any { it.button.buttonId == shortcutButtonId }
            val nextItems = if (exists) {
                state.items
            } else {
                val added = MacroDeckItemUi(
                    button = MacroDeckButtonItem(
                        buttonId = shortcutButtonId,
                        label = trimmed,
                        iconName = "sparkles",
                        accentHex = "#EC4899",
                        actionKind = MacroDeckAllowlist.ACTION_RUN_SHORTCUT,
                        isToggle = false,
                        isActive = false,
                        badgeText = trimmed
                    ),
                    isVisible = true
                )
                (state.items + added).also { persistOrder(it) }
            }
            state.copy(
                allowedShortcuts = nextShortcuts,
                items = nextItems,
                lastFeedbackMessage = "Added allowlisted Shortcut: $trimmed"
            )
        }
        return true
    }

    fun removeAllowedShortcut(name: String) {
        _uiState.update { state ->
            val nextShortcuts = state.allowedShortcuts - name
            persistShortcuts(nextShortcuts)
            val nextItems = state.items.filterNot {
                it.button.actionKind == MacroDeckAllowlist.ACTION_RUN_SHORTCUT && it.button.badgeText == name
            }
            persistOrder(nextItems)
            state.copy(allowedShortcuts = nextShortcuts, items = nextItems)
        }
    }

    fun resetDefaults() {
        prefs.edit().remove(KEY_ORDER).remove(KEY_SHORTCUTS).apply()
        val shortcuts = DEFAULT_SHORTCUTS
        val items = defaultButtons(shortcuts).map { MacroDeckItemUi(it, isVisible = true) }
        _uiState.value = MacroDeckUiState(
            items = items,
            allowedShortcuts = shortcuts,
            isEditMode = false,
            lastFeedbackMessage = "Reset Macro Deck to defaults"
        )
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.MACRO_DECK_RESULT -> {
                val result = ProtocolCodec.decodePayload(envelope, MacroDeckResultPayload.serializer())
                applyResult(result)
            }

            MessageTypes.MACRO_DECK_STATE -> {
                val remoteState = ProtocolCodec.decodePayload(envelope, MacroDeckStatePayload.serializer())
                applyRemoteState(remoteState)
            }
        }
    }

    fun applyResult(result: MacroDeckResultPayload) {
        _uiState.update { state ->
            val updatedItems = state.items.map { item ->
                if (item.button.buttonId == result.buttonId && result.isActive != null) {
                    val active = result.isActive
                    item.copy(
                        button = item.button.copy(
                            isActive = active,
                            badgeText = badgeForState(item.button, active)
                        )
                    )
                } else {
                    item
                }
            }
            state.copy(
                items = updatedItems,
                lastFeedbackMessage = result.feedbackMessage ?: if (result.success) "Done" else "Macro failed"
            )
        }
    }

    fun applyRemoteState(remote: MacroDeckStatePayload) {
        _uiState.update { state ->
            val remoteById = remote.buttons.associateBy { it.buttonId }
            val merged = state.items.map { item ->
                val remoteBtn = remoteById[item.button.buttonId]
                if (remoteBtn != null) {
                    item.copy(button = remoteBtn)
                } else {
                    item
                }
            }.toMutableList()
            val existingIds = merged.map { it.button.buttonId }.toSet()
            for (remoteBtn in remote.buttons) {
                if (remoteBtn.buttonId !in existingIds) {
                    merged.add(MacroDeckItemUi(remoteBtn, isVisible = true))
                }
            }
            val remoteShortcuts = remote.buttons
                .filter { it.actionKind == MacroDeckAllowlist.ACTION_RUN_SHORTCUT }
                .mapNotNull { it.badgeText }
                .filter { MacroDeckAllowlist.isSafeShortcutName(it) }
                .toSet()
            state.copy(
                deckId = remote.deckId,
                profileName = remote.profileName,
                items = merged,
                allowedShortcuts = state.allowedShortcuts + remoteShortcuts
            )
        }
    }

    private fun buildInitialState(): MacroDeckUiState {
        val savedShortcuts = prefs.getStringSet(KEY_SHORTCUTS, null)
            ?.filter { MacroDeckAllowlist.isSafeShortcutName(it) }
            ?.toSet()
            ?: DEFAULT_SHORTCUTS
        val defaults = defaultButtons(savedShortcuts)
        val savedOrder = prefs.getString(KEY_ORDER, null)?.let { raw ->
            runCatching { json.decodeFromString(ListSerializer(PersistedMacroOrderEntry.serializer()), raw) }.getOrNull()
        }.orEmpty()

        val byId = defaults.associateBy { it.buttonId }
        val ordered = mutableListOf<MacroDeckItemUi>()
        val seen = mutableSetOf<String>()
        for (entry in savedOrder) {
            val btn = byId[entry.buttonId] ?: continue
            if (seen.add(entry.buttonId)) {
                ordered.add(MacroDeckItemUi(btn, isVisible = entry.visible))
            }
        }
        for (btn in defaults) {
            if (seen.add(btn.buttonId)) {
                ordered.add(MacroDeckItemUi(btn, isVisible = true))
            }
        }
        return MacroDeckUiState(
            items = ordered,
            allowedShortcuts = savedShortcuts
        )
    }

    private fun persistOrder(items: List<MacroDeckItemUi>) {
        val entries = items.map { PersistedMacroOrderEntry(it.button.buttonId, it.isVisible) }
        val encoded = json.encodeToString(ListSerializer(PersistedMacroOrderEntry.serializer()), entries)
        prefs.edit().putString(KEY_ORDER, encoded).apply()
    }

    private fun persistShortcuts(shortcuts: Set<String>) {
        prefs.edit().putStringSet(KEY_SHORTCUTS, shortcuts).apply()
    }

    private fun badgeForState(button: MacroDeckButtonItem, isActive: Boolean): String? {
        return when (button.actionKind) {
            MacroDeckAllowlist.ACTION_MUTE_CONFERENCE_MIC -> if (isActive) "MUTED" else "LIVE"
            MacroDeckAllowlist.ACTION_TOGGLE_VIRTUAL_CAM -> if (isActive) "ON AIR" else "OFF"
            MacroDeckAllowlist.ACTION_TOGGLE_DARK_MODE -> if (isActive) "DARK" else "LIGHT"
            MacroDeckAllowlist.ACTION_TOGGLE_CAFFEINE -> if (isActive) "AWAKE" else "IDLE"
            else -> button.badgeText
        }
    }

    companion object {
        private const val PREFS_NAME = "droidlink_macro_deck_v31"
        private const val KEY_ORDER = "macro_order_json"
        private const val KEY_SHORTCUTS = "allowed_shortcuts"
        private val DEFAULT_SHORTCUTS = setOf("Morning Workspace")

        fun defaultButtons(allowedShortcuts: Set<String> = DEFAULT_SHORTCUTS): List<MacroDeckButtonItem> {
            val base = mutableListOf(
                MacroDeckButtonItem(
                    buttonId = "mute_mic",
                    label = "Mute Mic",
                    iconName = "mic_off",
                    accentHex = "#EF4444",
                    actionKind = MacroDeckAllowlist.ACTION_MUTE_CONFERENCE_MIC,
                    isToggle = true,
                    isActive = false,
                    badgeText = "LIVE"
                ),
                MacroDeckButtonItem(
                    buttonId = "virtual_cam",
                    label = "Virtual Cam",
                    iconName = "videocam",
                    accentHex = "#10B981",
                    actionKind = MacroDeckAllowlist.ACTION_TOGGLE_VIRTUAL_CAM,
                    isToggle = true,
                    isActive = false,
                    badgeText = "OFF"
                ),
                MacroDeckButtonItem(
                    buttonId = "screenshot",
                    label = "Screenshot",
                    iconName = "screenshot",
                    accentHex = "#38BDF8",
                    actionKind = MacroDeckAllowlist.ACTION_CAPTURE_SCREENSHOT,
                    isToggle = false,
                    isActive = false,
                    badgeText = "MAC"
                ),
                MacroDeckButtonItem(
                    buttonId = "split_left",
                    label = "Split Left",
                    iconName = "split_left",
                    accentHex = "#6366F1",
                    actionKind = MacroDeckAllowlist.ACTION_SPLIT_WINDOW_LEFT,
                    isToggle = false,
                    isActive = false,
                    badgeText = "50%"
                ),
                MacroDeckButtonItem(
                    buttonId = "split_right",
                    label = "Split Right",
                    iconName = "split_right",
                    accentHex = "#6366F1",
                    actionKind = MacroDeckAllowlist.ACTION_SPLIT_WINDOW_RIGHT,
                    isToggle = false,
                    isActive = false,
                    badgeText = "50%"
                ),
                MacroDeckButtonItem(
                    buttonId = "dark_mode",
                    label = "Dark Mode",
                    iconName = "dark_mode",
                    accentHex = "#8B5CF6",
                    actionKind = MacroDeckAllowlist.ACTION_TOGGLE_DARK_MODE,
                    isToggle = true,
                    isActive = false,
                    badgeText = "LIGHT"
                ),
                MacroDeckButtonItem(
                    buttonId = "caffeine",
                    label = "Caffeine",
                    iconName = "coffee",
                    accentHex = "#F59E0B",
                    actionKind = MacroDeckAllowlist.ACTION_TOGGLE_CAFFEINE,
                    isToggle = true,
                    isActive = false,
                    badgeText = "IDLE"
                ),
                MacroDeckButtonItem(
                    buttonId = "media_play_pause",
                    label = "Play / Pause",
                    iconName = "play_pause",
                    accentHex = "#10B981",
                    actionKind = MacroDeckAllowlist.ACTION_MEDIA_PLAY_PAUSE,
                    isToggle = false,
                    isActive = false,
                    badgeText = "MEDIA"
                ),
                MacroDeckButtonItem(
                    buttonId = "volume_down",
                    label = "Vol -",
                    iconName = "volume_down",
                    accentHex = "#38BDF8",
                    actionKind = MacroDeckAllowlist.ACTION_VOLUME_DOWN,
                    isToggle = false,
                    isActive = false,
                    badgeText = "-10%"
                ),
                MacroDeckButtonItem(
                    buttonId = "volume_up",
                    label = "Vol +",
                    iconName = "volume_up",
                    accentHex = "#38BDF8",
                    actionKind = MacroDeckAllowlist.ACTION_VOLUME_UP,
                    isToggle = false,
                    isActive = false,
                    badgeText = "+10%"
                ),
                MacroDeckButtonItem(
                    buttonId = "vscode_build",
                    label = "VS Code Build",
                    iconName = "build",
                    accentHex = "#0EA5E9",
                    actionKind = MacroDeckAllowlist.ACTION_VSCODE_BUILD,
                    isToggle = false,
                    isActive = false,
                    badgeText = "⌘⇧B"
                )
            )
            allowedShortcuts.sorted().forEachIndexed { idx, shortcut ->
                val id = if (idx == 0) {
                    "shortcut_primary"
                } else {
                    "shortcut_${shortcut.lowercase().replace(Regex("[^a-z0-9]+"), "_")}"
                }
                base.add(
                    MacroDeckButtonItem(
                        buttonId = id,
                        label = shortcut,
                        iconName = "sparkles",
                        accentHex = "#EC4899",
                        actionKind = MacroDeckAllowlist.ACTION_RUN_SHORTCUT,
                        isToggle = false,
                        isActive = false,
                        badgeText = shortcut
                    )
                )
            }
            return base
        }
    }
}
