package com.macconnect.app.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.CloudOff
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Sync
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.droidlink.app.protocol.QuickNoteItem
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * DroidLink v3.1.0: Shared Quick Notes / Scratchpad screen on Android with offline Room persistence,
 * instant search, Markdown preview, Obsidian/Alabaster 1px Bento cards, and conflict-safe LWW sync with macOS.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun QuickNotesScreen(
    notes: List<QuickNoteItem>,
    onUpsertNote: (noteId: String?, title: String, bodyMarkdown: String, isPinned: Boolean) -> Unit,
    onDeleteNote: (noteId: String) -> Unit,
    onRequestSync: () -> Unit,
    onBack: () -> Unit,
    pendingOfflineCount: Int = 0
) {
    var searchQuery by remember { mutableStateOf("") }
    var editingNote by remember { mutableStateOf<QuickNoteItem?>(null) }
    var isCreatingNew by remember { mutableStateOf(false) }

    BackHandler {
        if (editingNote != null || isCreatingNew) {
            editingNote = null
            isCreatingNew = false
        } else {
            onBack()
        }
    }

    if (editingNote != null || isCreatingNew) {
        QuickNoteEditorScreen(
            initialNote = editingNote,
            onSave = { title, body, pinned ->
                onUpsertNote(editingNote?.noteId, title, body, pinned)
                editingNote = null
                isCreatingNew = false
            },
            onDelete = editingNote?.let { target ->
                {
                    onDeleteNote(target.noteId)
                    editingNote = null
                }
            },
            onBack = {
                editingNote = null
                isCreatingNew = false
            }
        )
        return
    }

    val filteredNotes = remember(notes, searchQuery) {
        val q = searchQuery.trim().lowercase()
        if (q.isEmpty()) notes
        else notes.filter {
            it.title.lowercase().contains(q) || it.bodyMarkdown.lowercase().contains(q)
        }
    }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        topBar = {
            TopAppBar(
                colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.background),
                navigationIcon = {
                    IconButton(
                        onClick = onBack,
                        modifier = Modifier.testTag("quick_notes_back_button")
                    ) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                    }
                },
                title = {
                    Column {
                        Text("Shared Quick Notes", fontWeight = FontWeight.SemiBold)
                        Text(
                            text = if (pendingOfflineCount > 0) "$pendingOfflineCount queued · Offline LWW Sync" else "Room Offline Storage · mTLS Sync",
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                },
                actions = {
                    IconButton(
                        onClick = onRequestSync,
                        modifier = Modifier.testTag("quick_notes_sync_button")
                    ) {
                        Icon(Icons.Default.Sync, contentDescription = "Sync notes with Mac")
                    }
                }
            )
        },
        floatingActionButton = {
            ExtendedFloatingActionButton(
                onClick = { isCreatingNew = true },
                icon = { Icon(Icons.Default.Add, contentDescription = "New note") },
                text = { Text("New Note") },
                modifier = Modifier.testTag("quick_notes_new_button")
            )
        }
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .navigationBarsPadding()
                .padding(horizontal = 16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            if (pendingOfflineCount > 0) {
                Surface(
                    shape = CircleShape,
                    color = MaterialTheme.colorScheme.surfaceContainer,
                    border = BorderStroke(1.dp, ContinuityTokens.AmberWarn.copy(alpha = 0.55f)),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Icon(Icons.Default.CloudOff, contentDescription = null, tint = ContinuityTokens.AmberWarn, modifier = Modifier.size(16.dp))
                        Text(
                            text = "$pendingOfflineCount note edit(s) queued — will sync silently on reconnect.",
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurface
                        )
                    }
                }
            }

            OutlinedTextField(
                value = searchQuery,
                onValueChange = { searchQuery = it },
                placeholder = { Text("Search notes & Markdown…") },
                leadingIcon = { Icon(Icons.Default.Search, contentDescription = "Search notes") },
                singleLine = true,
                shape = RoundedCornerShape(14.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("quick_notes_search_input")
            )

            if (filteredNotes.isEmpty()) {
                Box(
                    modifier = Modifier.fillMaxSize(),
                    contentAlignment = Alignment.Center
                ) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        Text(
                            text = if (searchQuery.isBlank()) "No shared notes yet" else "No matching notes",
                            style = MaterialTheme.typography.titleMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                        Spacer(Modifier.height(6.dp))
                        Text(
                            text = "Notes sync automatically across Android & Mac with offline Room storage.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }
            } else {
                LazyColumn(
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                    contentPadding = PaddingValues(bottom = 88.dp)
                ) {
                    items(filteredNotes, key = { it.noteId }) { note ->
                        QuickNoteListCard(
                            note = note,
                            onClick = { editingNote = note },
                            onDelete = { onDeleteNote(note.noteId) }
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun QuickNoteListCard(
    note: QuickNoteItem,
    onClick: () -> Unit,
    onDelete: () -> Unit
) {
    val formattedDate = remember(note.updatedAtMs) {
        SimpleDateFormat("MMM d, HH:mm", Locale.getDefault()).format(Date(note.updatedAtMs))
    }

    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .testTag("quick_note_card_${note.noteId}"),
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
    ) {
        Row(
            modifier = Modifier.padding(14.dp),
            verticalAlignment = Alignment.Top
        ) {
            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    if (note.isPinned) {
                        Icon(
                            Icons.Default.PushPin,
                            contentDescription = "Pinned note",
                            tint = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.size(16.dp)
                        )
                    }
                    Text(
                        text = note.title,
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
                Text(
                    text = note.bodyMarkdown.ifBlank { "Empty note" },
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 3,
                    overflow = TextOverflow.Ellipsis
                )
                Text(
                    text = "Updated $formattedDate",
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            IconButton(
                onClick = onDelete,
                modifier = Modifier.testTag("quick_note_delete_${note.noteId}")
            ) {
                Icon(Icons.Default.Delete, contentDescription = "Delete note", tint = MaterialTheme.colorScheme.error)
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun QuickNoteEditorScreen(
    initialNote: QuickNoteItem?,
    onSave: (title: String, bodyMarkdown: String, isPinned: Boolean) -> Unit,
    onDelete: (() -> Unit)?,
    onBack: () -> Unit
) {
    var title by remember(initialNote?.noteId) { mutableStateOf(initialNote?.title.orEmpty()) }
    var body by remember(initialNote?.noteId) { mutableStateOf(initialNote?.bodyMarkdown.orEmpty()) }
    var isPinned by remember(initialNote?.noteId) { mutableStateOf(initialNote?.isPinned ?: false) }
    var previewMode by remember { mutableStateOf(false) }

    BackHandler { onBack() }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        topBar = {
            TopAppBar(
                colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.background),
                navigationIcon = {
                    IconButton(onClick = onBack, modifier = Modifier.testTag("note_editor_back")) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Cancel editing")
                    }
                },
                title = { Text(if (initialNote == null) "New Note" else "Edit Note") },
                actions = {
                    IconButton(
                        onClick = { isPinned = !isPinned },
                        modifier = Modifier.testTag("note_editor_pin_toggle")
                    ) {
                        Icon(
                            Icons.Default.PushPin,
                            contentDescription = "Pin note",
                            tint = if (isPinned) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    IconButton(
                        onClick = { previewMode = !previewMode },
                        modifier = Modifier.testTag("note_editor_preview_toggle")
                    ) {
                        Icon(
                            if (previewMode) Icons.Default.Edit else Icons.Default.Visibility,
                            contentDescription = if (previewMode) "Edit Markdown" else "Preview Markdown"
                        )
                    }
                    if (onDelete != null) {
                        IconButton(onClick = onDelete, modifier = Modifier.testTag("note_editor_delete")) {
                            Icon(Icons.Default.Delete, contentDescription = "Delete note", tint = MaterialTheme.colorScheme.error)
                        }
                    }
                    TextButton(
                        onClick = { onSave(title, body, isPinned) },
                        modifier = Modifier
                            .heightIn(min = 48.dp)
                            .testTag("note_editor_save")
                    ) {
                        Text("Save", fontWeight = FontWeight.SemiBold)
                    }
                }
            )
        }
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .navigationBarsPadding()
                .imePadding()
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            OutlinedTextField(
                value = title,
                onValueChange = { title = it },
                label = { Text("Title") },
                singleLine = true,
                shape = RoundedCornerShape(14.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("note_editor_title_input")
            )

            if (previewMode) {
                Surface(
                    modifier = Modifier
                        .fillMaxWidth()
                        .weight(1f),
                    shape = RoundedCornerShape(16.dp),
                    color = MaterialTheme.colorScheme.surfaceContainer,
                    border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxSize()
                            .verticalScroll(rememberScrollState())
                            .padding(16.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        MarkdownPreviewContent(markdown = body)
                    }
                }
            } else {
                OutlinedTextField(
                    value = body,
                    onValueChange = { body = it },
                    label = { Text("Markdown content (# Heading, **bold**, - list, `code`)") },
                    shape = RoundedCornerShape(14.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .weight(1f)
                        .testTag("note_editor_body_input")
                )
            }
        }
    }
}

@Composable
private fun MarkdownPreviewContent(markdown: String) {
    if (markdown.isBlank()) {
        Text("Nothing to preview yet.", color = MaterialTheme.colorScheme.onSurfaceVariant)
        return
    }
    markdown.lines().forEach { line ->
        when {
            line.startsWith("### ") -> Text(
                text = line.removePrefix("### "),
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.Bold
            )
            line.startsWith("## ") -> Text(
                text = line.removePrefix("## "),
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.Bold
            )
            line.startsWith("# ") -> Text(
                text = line.removePrefix("# "),
                style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.Bold
            )
            line.trimStart().startsWith("- ") || line.trimStart().startsWith("* ") -> {
                Text(
                    text = "• ${line.trimStart().drop(2)}",
                    style = MaterialTheme.typography.bodyMedium
                )
            }
            else -> {
                Text(
                    text = parseInlineMarkdown(line),
                    style = MaterialTheme.typography.bodyMedium.copy(lineHeight = 20.sp)
                )
            }
        }
    }
}

private fun parseInlineMarkdown(line: String) = buildAnnotatedString {
    var i = 0
    while (i < line.length) {
        when {
            line.startsWith("**", i) -> {
                val end = line.indexOf("**", i + 2)
                if (end > i + 2) {
                    withStyle(SpanStyle(fontWeight = FontWeight.Bold)) {
                        append(line.substring(i + 2, end))
                    }
                    i = end + 2
                } else {
                    append(line[i])
                    i++
                }
            }
            line.startsWith("`", i) -> {
                val end = line.indexOf('`', i + 1)
                if (end > i + 1) {
                    withStyle(SpanStyle(fontFamily = FontFamily.Monospace)) {
                        append(line.substring(i + 1, end))
                    }
                    i = end + 1
                } else {
                    append(line[i])
                    i++
                }
            }
            line.startsWith("*", i) -> {
                val end = line.indexOf('*', i + 1)
                if (end > i + 1) {
                    withStyle(SpanStyle(fontStyle = FontStyle.Italic)) {
                        append(line.substring(i + 1, end))
                    }
                    i = end + 1
                } else {
                    append(line[i])
                    i++
                }
            }
            else -> {
                append(line[i])
                i++
            }
        }
    }
}
