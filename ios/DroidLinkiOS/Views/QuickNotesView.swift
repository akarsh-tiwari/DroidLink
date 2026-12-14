// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import SwiftUI

public struct QuickNotesView: View {
    @EnvironmentObject private var manager: IOSConnectionManager
    @State private var editingNote: QuickNoteItem?
    @State private var showingNewEditor = false

    public init() {}

    public var body: some View {
        List {
            if manager.quickNotes.filteredNotes.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "note.text")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("No Quick Notes Yet")
                        .font(.headline)
                    Text("Notes persist offline (SwiftData on iOS 17+) and sync instantly with your Mac using LWW conflict resolution.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
            } else {
                ForEach(manager.quickNotes.filteredNotes) { note in
                    Button {
                        editingNote = note
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                if note.isPinned {
                                    Image(systemName: "pin.fill")
                                        .font(.caption)
                                        .foregroundStyle(DroidLinkTheme.cobalt)
                                }
                                Text(note.title)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text(Date(timeIntervalSince1970: Double(note.updatedAtMs) / 1000.0), style: .relative)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Text(note.bodyMarkdown)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .swipeActions(edge: .leading) {
                        Button {
                            manager.quickNotes.togglePin(noteId: note.noteId)
                        } label: {
                            Label(note.isPinned ? "Unpin" : "Pin", systemImage: note.isPinned ? "pin.slash" : "pin")
                        }
                        .tint(DroidLinkTheme.cobalt)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            manager.quickNotes.deleteNote(noteId: note.noteId)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .searchable(text: $manager.quickNotes.searchQuery, prompt: "Search notes")
        .navigationTitle("Quick Notes")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 12) {
                    Button {
                        manager.quickNotes.requestFullSync(deviceId: manager.activeProfile?.deviceId)
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                    .accessibilityLabel("Sync Notes")

                    Button {
                        showingNewEditor = true
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .accessibilityLabel("New Note")
                }
            }
        }
        .sheet(isPresented: $showingNewEditor) {
            QuickNoteEditorSheet(existing: nil) { title, body, pinned in
                manager.quickNotes.upsertNote(title: title, bodyMarkdown: body, isPinned: pinned)
            }
        }
        .sheet(item: $editingNote) { note in
            QuickNoteEditorSheet(existing: note) { title, body, pinned in
                manager.quickNotes.upsertNote(noteId: note.noteId, title: title, bodyMarkdown: body, isPinned: pinned)
            }
        }
    }
}

private struct QuickNoteEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let existing: QuickNoteItem?
    let onSave: (String, String, Bool) -> Void

    @State private var title: String
    @State private var bodyMarkdown: String
    @State private var isPinned: Bool
    @State private var showPreview = false

    init(existing: QuickNoteItem?, onSave: @escaping (String, String, Bool) -> Void) {
        self.existing = existing
        self.onSave = onSave
        _title = State(initialValue: existing?.title ?? "")
        _bodyMarkdown = State(initialValue: existing?.bodyMarkdown ?? "")
        _isPinned = State(initialValue: existing?.isPinned ?? false)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack {
                    TextField("Title", text: $title)
                        .font(.title3.weight(.semibold))
                    Toggle("Pin", isOn: $isPinned)
                        .labelsHidden()
                        .tint(DroidLinkTheme.cobalt)
                }
                .padding(.horizontal)

                Picker("Mode", selection: $showPreview) {
                    Text("Edit").tag(false)
                    Text("Markdown Preview").tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                if showPreview {
                    ScrollView {
                        Text(LocalizedStringKey(bodyMarkdown.isEmpty ? "_Nothing to preview_" : bodyMarkdown))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                } else {
                    TextEditor(text: $bodyMarkdown)
                        .font(.body.monospaced())
                        .padding(.horizontal, 12)
                }
            }
            .padding(.top, 8)
            .navigationTitle(existing == nil ? "New Quick Note" : "Edit Note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(title, bodyMarkdown, isPinned)
                        dismiss()
                    }
                }
            }
        }
    }
}
