// Built with DroidLink by Vaibhav Tripathi.

import AppKit
import Foundation
import SwiftUI

// MARK: - #5 Mac Dialer & Paginated Call History View

public struct MacDialerAndCallHistoryView: View {
    @ObservedObject private var module: SmsAndCallModule
    private let deviceId: String

    @State private var dialDigits: String = ""
    @State private var showConfirmSheet: Bool = false

    private let accentSky = ContinuityTheme.skyBlue
    private let accentEmerald = ContinuityTheme.emerald

    private let keypadRows: [[(digit: String, letters: String)]] = [
        [("1", ""), ("2", "ABC"), ("3", "DEF")],
        [("4", "GHI"), ("5", "JKL"), ("6", "MNO")],
        [("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ")],
        [("*", ""), ("0", "+"), ("#", "")]
    ]

    public init(module: SmsAndCallModule, deviceId: String) {
        self.module = module
        self.deviceId = deviceId
    }

    private var entries: [CallHistoryEntry] {
        module.callHistoryByDevice[deviceId] ?? []
    }

    private var hasMore: Bool {
        module.hasMoreCallHistoryByDevice[deviceId] ?? false
    }

    private var permissionGranted: Bool {
        module.callLogPermissionGrantedByDevice[deviceId] ?? true
    }

    public var body: some View {
        VStack(spacing: 12) {
            IncomingCallBannerView(module: module, deviceId: deviceId)

            if let res = module.lastDialResult, let msg = res.message {
                HStack(spacing: 8) {
                    Image(systemName: res.accepted ? "phone.arrow.up.right" : "exclamationmark.triangle.fill")
                        .foregroundStyle(res.accepted ? accentEmerald : ContinuityTheme.amber)
                    Text("\(res.phoneNumber): \(msg)")
                        .font(.caption)
                    Spacer()
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(ContinuityTheme.elevatedSurface))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(ContinuityTheme.hairlineBorder, lineWidth: 1))
            }

            HSplitView {
                // Left: Interactive T9 Dialpad
                VStack(spacing: 12) {
                    HStack(spacing: 6) {
                        TextField("Enter phone number…", text: $dialDigits)
                            .textFieldStyle(.roundedBorder)
                            .font(.title3.monospacedDigit())
                            .accessibilityLabel("Phone number to dial")
                        if !dialDigits.isEmpty {
                            Button {
                                dialDigits.removeLast()
                            } label: {
                                Image(systemName: "delete.left")
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("Delete last digit")
                        }
                    }

                    VStack(spacing: 8) {
                        ForEach(0..<keypadRows.count, id: \.self) { rowIdx in
                            HStack(spacing: 8) {
                                ForEach(keypadRows[rowIdx], id: \.digit) { key in
                                    Button {
                                        dialDigits.append(key.digit)
                                    } label: {
                                        VStack(spacing: 1) {
                                            Text(key.digit)
                                                .font(.title3.weight(.semibold))
                                            if !key.letters.isEmpty {
                                                Text(key.letters)
                                                    .font(.system(size: 9, weight: .medium))
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        .frame(maxWidth: .infinity, minHeight: 46)
                                        .background(RoundedRectangle(cornerRadius: 10).fill(ContinuityTheme.elevatedSurface))
                                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(ContinuityTheme.hairlineBorder, lineWidth: 1))
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Dial \(key.digit)")
                                }
                            }
                        }
                    }

                    Toggle("Ask confirmation before dialing", isOn: $module.confirmBeforeDial)
                        .font(.caption)
                        .toggleStyle(.checkbox)

                    HStack(spacing: 10) {
                        Button {
                            triggerDial(number: dialDigits)
                        } label: {
                            Label("Call from Phone", systemImage: "phone.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(accentEmerald)
                        .disabled(dialDigits.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        if !dialDigits.isEmpty {
                            Button("Clear") { dialDigits = "" }
                                .buttonStyle(.bordered)
                        }
                    }

                    Spacer()
                }
                .padding(14)
                .frame(minWidth: 250, maxWidth: 300)

                // Right: Paginated Synced Call History
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Call History", systemImage: "clock.arrow.circlepath")
                            .font(.headline)
                        Spacer()
                        Button("Refresh") {
                            module.requestCallHistory(deviceId: deviceId, limit: 40, offset: 0)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if !permissionGranted {
                        Label(
                            "Grant Call Log permission on your Android phone to view call history here.",
                            systemImage: "lock.shield"
                        )
                        .font(.subheadline)
                        .foregroundStyle(ContinuityTheme.amber)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10).fill(ContinuityTheme.amber.opacity(0.12)))
                    } else if entries.isEmpty {
                        Text("No call history synced yet. Click Refresh to fetch recent calls from Android.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List {
                            ForEach(entries) { entry in
                                HStack(spacing: 10) {
                                    Image(systemName: iconForCallType(entry.callType))
                                        .foregroundStyle(colorForCallType(entry.callType))
                                        .frame(width: 22)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.contactName?.isEmpty == false ? entry.contactName! : entry.phoneNumber)
                                            .font(.subheadline.weight(.semibold))
                                        HStack(spacing: 6) {
                                            Text(entry.phoneNumber)
                                            Text("•")
                                            Text(entry.callType.capitalized)
                                            if entry.durationSeconds > 0 {
                                                Text("• \(formatDuration(entry.durationSeconds))")
                                            }
                                        }
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    }

                                    Spacer()

                                    Text(formatTimestamp(entry.timestamp))
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)

                                    Button {
                                        dialDigits = entry.phoneNumber
                                        triggerDial(number: entry.phoneNumber)
                                    } label: {
                                        Image(systemName: "phone.circle.fill")
                                            .font(.title3)
                                            .foregroundStyle(accentSky)
                                    }
                                    .buttonStyle(.plain)
                                    .help("Call \(entry.phoneNumber)")
                                    .accessibilityLabel("Call \(entry.phoneNumber)")
                                }
                                .padding(.vertical, 3)
                            }

                            if hasMore {
                                HStack {
                                    Spacer()
                                    Button("Load Older Calls…") {
                                        module.loadMoreCallHistory(deviceId: deviceId, pageSize: 40)
                                    }
                                    .buttonStyle(.bordered)
                                    Spacer()
                                }
                                .padding(.vertical, 6)
                            }
                        }
                    }
                }
                .padding(14)
            }
        }
        .padding(12)
        .background(ContinuityTheme.canvas)
        .onAppear {
            if entries.isEmpty {
                module.requestCallHistory(deviceId: deviceId, limit: 40, offset: 0)
            }
        }
        .confirmationDialog(
            "Place call on Android?",
            isPresented: $showConfirmSheet,
            titleVisibility: .visible
        ) {
            Button("Call \(dialDigits)") {
                module.dial(deviceId: deviceId, phoneNumber: dialDigits, confirmed: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your Android phone will dial \(dialDigits).")
        }
    }

    private func triggerDial(number: String) {
        let trimmed = number.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if module.confirmBeforeDial {
            dialDigits = trimmed
            showConfirmSheet = true
        } else {
            module.dial(deviceId: deviceId, phoneNumber: trimmed, confirmed: true)
        }
    }

    private func iconForCallType(_ type: String) -> String {
        switch type.lowercased() {
        case "incoming": return "phone.arrow.down.left"
        case "outgoing": return "phone.arrow.up.right"
        case "missed": return "phone.down.fill"
        case "rejected": return "phone.badge.minus"
        default: return "phone"
        }
    }

    private func colorForCallType(_ type: String) -> Color {
        switch type.lowercased() {
        case "incoming": return accentEmerald
        case "outgoing": return accentSky
        case "missed", "rejected": return ContinuityTheme.crimson
        default: return .secondary
        }
    }

    private func formatDuration(_ sec: Int64) -> String {
        let mins = sec / 60
        let rem = sec % 60
        return mins > 0 ? "\(mins)m \(rem)s" : "\(rem)s"
    }

    private func formatTimestamp(_ ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        return RelativeDateTimeFormatter().localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - #11 Live Storage & Battery Health Dashboard View

public struct StorageAndBatteryDashboardView: View {
    @ObservedObject private var module: SystemSyncModule
    private let deviceId: String

    public init(module: SystemSyncModule, deviceId: String) {
        self.module = module
        self.deviceId = deviceId
    }

    public var body: some View {
        let storage = module.storageStatusByDevice[deviceId]
        let battery = module.phoneBatteryByDevice[deviceId]

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Label("Android Storage & Battery Health", systemImage: "internaldrive.fill")
                        .font(.title3.bold())
                    Spacer()
                    Button("Refresh Telemetry") {
                        module.requestStorageStatus(deviceId: deviceId, includeMediaEstimate: true)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ContinuityTheme.skyBlue)
                    .controlSize(.small)
                }

                ContinuityBentoCard {
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Battery Level")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("\(storage?.batteryLevelPercent ?? battery?.levelPercent ?? 0)%")
                                .font(.system(size: 28, weight: .bold, design: .rounded))
                                .foregroundStyle((storage?.isCharging ?? battery?.isCharging) == true ? ContinuityTheme.emerald : .primary)
                            Text((storage?.isCharging ?? battery?.isCharging) == true ? "Charging" : "On Battery")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Divider()

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Battery Health")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text((storage?.batteryHealth ?? "good").replacingOccurrences(of: "_", with: " ").capitalized)
                                .font(.title3.weight(.semibold))
                            if let temp = storage?.temperatureC ?? battery?.temperatureC {
                                Text(String(format: "Temperature: %.1f°C", temp))
                                    .font(.caption)
                                    .foregroundStyle(temp >= 42 ? ContinuityTheme.crimson : .secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Divider()

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Low-Battery Alert")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("Below \(module.lowBatteryThresholdPercent)%")
                                .font(.title3.weight(.semibold))
                            Text("Throttled once per discharge cycle")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                if let storage {
                    storageBarCard(
                        title: "Internal Storage",
                        used: storage.internalUsedBytes,
                        free: storage.internalFreeBytes,
                        total: storage.internalTotalBytes,
                        photosEstimate: storage.photosMediaBytes,
                        tint: ContinuityTheme.skyBlue
                    )

                    if storage.externalTotalBytes > 0 {
                        storageBarCard(
                            title: "External / SD Storage",
                            used: storage.externalUsedBytes,
                            free: storage.externalFreeBytes,
                            total: storage.externalTotalBytes,
                            photosEstimate: nil,
                            tint: ContinuityTheme.emerald
                        )
                    }
                } else {
                    ContinuityBentoCard {
                        Text("Tap Refresh Telemetry to load live Android StatFs storage breakdown and Photos/Media estimate.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }

                if !module.lowBatteryAlerts.isEmpty {
                    ContinuityBentoCard(highlightBorder: ContinuityTheme.crimson.opacity(0.4)) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label("Recent Low-Battery Alerts", systemImage: "battery.0")
                                    .font(.headline)
                                    .foregroundStyle(ContinuityTheme.crimson)
                                Spacer()
                                Button("Clear") { module.clearLowBatteryAlerts() }
                                    .controlSize(.small)
                            }
                            ForEach(module.lowBatteryAlerts, id: \.cycleId) { alert in
                                HStack {
                                    Text("Battery dropped to \(alert.levelPercent)% (threshold \(alert.thresholdPercent)%)")
                                        .font(.subheadline)
                                    Spacer()
                                    Text(alert.isCharging ? "Charging" : "Discharging")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(8)
                                .background(RoundedRectangle(cornerRadius: 8).fill(ContinuityTheme.crimson.opacity(0.10)))
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .background(ContinuityTheme.canvas)
        .onAppear {
            if module.storageStatusByDevice[deviceId] == nil {
                module.requestStorageStatus(deviceId: deviceId, includeMediaEstimate: true)
            }
        }
    }

    @ViewBuilder
    private func storageBarCard(
        title: String,
        used: Int64,
        free: Int64,
        total: Int64,
        photosEstimate: Int64?,
        tint: Color
    ) -> some View {
        let fraction = total > 0 ? min(1.0, max(0.0, Double(used) / Double(total))) : 0.0
        ContinuityBentoCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(title).font(.headline)
                    Spacer()
                    Text("\(formatBytes(used)) used of \(formatBytes(total))")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                ProgressView(value: fraction)
                    .tint(fraction > 0.88 ? ContinuityTheme.crimson : tint)

                HStack(spacing: 18) {
                    Label("Free: \(formatBytes(free))", systemImage: "checkmark.circle")
                        .font(.caption)
                        .foregroundStyle(ContinuityTheme.emerald)
                    if let photosEstimate, photosEstimate > 0 {
                        Label("Photos & Media: ~\(formatBytes(photosEstimate))", systemImage: "photo.on.rectangle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(Int((fraction * 100).rounded()))% full")
                        .font(.caption.bold())
                        .foregroundStyle(fraction > 0.88 ? ContinuityTheme.crimson : .secondary)
                }
            }
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}

// MARK: - #18 Shared Quick Notes View (Instant Search + Markdown Preview)

public struct SharedQuickNotesView: View {
    @ObservedObject private var module: QuickNotesModule
    private let deviceId: String

    @State private var selectedNoteId: String?
    @State private var draftTitle: String = ""
    @State private var draftBody: String = ""
    @State private var draftPinned: Bool = false
    @State private var showMarkdownPreview: Bool = false

    public init(module: QuickNotesModule, deviceId: String) {
        self.module = module
        self.deviceId = deviceId
    }

    public var body: some View {
        HSplitView {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    TextField("Search notes…", text: $module.searchQuery)
                        .textFieldStyle(.roundedBorder)
                    Button {
                        let created = module.upsertNote(title: "New Note", bodyMarkdown: "")
                        selectNote(created)
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ContinuityTheme.skyBlue)
                    .help("New Quick Note")
                }
                .padding(.horizontal, 10)
                .padding(.top, 10)

                List(module.filteredNotes, selection: $selectedNoteId) { note in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            if note.isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.caption2)
                                    .foregroundStyle(ContinuityTheme.amber)
                            }
                            Text(note.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                        }
                        Text(note.bodyMarkdown.isEmpty ? "Empty scratchpad" : note.bodyMarkdown)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .tag(note.noteId)
                    .padding(.vertical, 2)
                }
                .onChange(of: selectedNoteId) { _, newId in
                    if let id = newId, let found = module.notes.first(where: { $0.noteId == id }) {
                        selectNote(found)
                    }
                }

                HStack {
                    Button("Sync with Phone") {
                        module.requestFullSync(deviceId: deviceId.isEmpty ? nil : deviceId)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Spacer()
                    Text("\(module.notes.count) notes")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
            }
            .frame(minWidth: 230, maxWidth: 300)

            VStack(alignment: .leading, spacing: 10) {
                if let currentId = selectedNoteId {
                    HStack(spacing: 8) {
                        TextField("Note title…", text: $draftTitle)
                            .textFieldStyle(.roundedBorder)
                            .font(.headline)

                        Toggle("Pin", isOn: $draftPinned)
                            .toggleStyle(.button)
                            .controlSize(.small)

                        Picker("Mode", selection: $showMarkdownPreview) {
                            Text("Edit").tag(false)
                            Text("Preview").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 130)

                        Button("Save & Sync") {
                            _ = module.upsertNote(
                                noteId: currentId,
                                title: draftTitle,
                                bodyMarkdown: draftBody,
                                isPinned: draftPinned
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ContinuityTheme.emerald)
                        .controlSize(.small)

                        Button(role: .destructive) {
                            module.deleteNote(noteId: currentId)
                            selectedNoteId = module.filteredNotes.first?.noteId
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if showMarkdownPreview {
                        ScrollView {
                            markdownPreviewView(draftBody)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                        }
                        .background(RoundedRectangle(cornerRadius: 10).fill(ContinuityTheme.elevatedSurface))
                    } else {
                        TextEditor(text: $draftBody)
                            .font(.system(.body, design: .monospaced))
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 10).fill(ContinuityTheme.elevatedSurface))
                    }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "note.text")
                            .font(.system(size: 36, weight: .light))
                            .foregroundStyle(.secondary)
                        Text("Select or create a Shared Quick Note")
                            .font(.headline)
                        Text("Notes sync offline-first with Last-Write-Wins conflict resolution between Mac and Android.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Create Note") {
                            let created = module.upsertNote(title: "Quick Note", bodyMarkdown: "# Scratchpad\n- ")
                            selectNote(created)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ContinuityTheme.skyBlue)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .padding(14)
        }
        .background(ContinuityTheme.canvas)
        .onAppear {
            if selectedNoteId == nil, let first = module.filteredNotes.first {
                selectNote(first)
            }
            if !deviceId.isEmpty {
                module.requestFullSync(deviceId: deviceId)
            }
        }
    }

    private func selectNote(_ note: QuickNoteItem) {
        selectedNoteId = note.noteId
        draftTitle = note.title
        draftBody = note.bodyMarkdown
        draftPinned = note.isPinned
    }

    @ViewBuilder
    private func markdownPreviewView(_ raw: String) -> some View {
        let lines = raw.components(separatedBy: .newlines)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                if line.hasPrefix("# ") {
                    Text(String(line.dropFirst(2))).font(.title2.bold())
                } else if line.hasPrefix("## ") {
                    Text(String(line.dropFirst(3))).font(.title3.bold())
                } else if let attributed = try? AttributedString(markdown: line) {
                    Text(attributed).font(.body)
                } else {
                    Text(line).font(.body)
                }
            }
        }
    }
}

// MARK: - #12 Pinned Snippets & Cross-Device File Copy-Paste View

public struct PinnedSnippetsAndFileClipboardView: View {
    @ObservedObject private var module: ClipboardHistoryModule
    private let deviceId: String

    @State private var newSnippetTitle: String = ""
    @State private var newSnippetText: String = ""

    public init(module: ClipboardHistoryModule, deviceId: String) {
        self.module = module
        self.deviceId = deviceId
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ContinuityBentoCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Cross-Device File Copy-Paste", systemImage: "doc.on.doc.fill")
                            .font(.headline)
                        Spacer()
                        Button("Copy File to Clipboard Handle…") {
                            let panel = NSOpenPanel()
                            panel.allowsMultipleSelection = false
                            panel.canChooseFiles = true
                            panel.canChooseDirectories = false
                            if panel.runModal() == .OK, let url = panel.url {
                                _ = module.stageLocalFileURL(url)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if let remote = module.remoteFileHandle {
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.down.doc.fill")
                                .foregroundStyle(ContinuityTheme.skyBlue)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Android Copied File: \(remote.fileName)")
                                    .font(.subheadline.bold())
                                Text("\(ByteCountFormatter.string(fromByteCount: remote.sizeBytes, countStyle: .file)) • \(remote.mimeType)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Paste File to Mac") {
                                module.requestPullRemoteFile(deviceId: deviceId.isEmpty ? nil : deviceId)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(ContinuityTheme.skyBlue)
                            .controlSize(.small)
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(ContinuityTheme.skyBlue.opacity(0.10)))
                    }

                    if let local = module.localFileHandle {
                        Text("Mac staged handle: \(local.fileName) (\(ByteCountFormatter.string(fromByteCount: local.sizeBytes, countStyle: .file))) — tap Paste File on Android.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            ContinuityBentoCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Pinned Snippets (\(module.pinnedSnippets.count))", systemImage: "pin.fill")
                            .font(.headline)
                        Spacer()
                        TextField("Search pinned…", text: $module.pinnedSearchQuery)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 180)
                    }

                    HStack(spacing: 8) {
                        TextField("Label", text: $newSnippetTitle)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 130)
                        TextField("Snippet text to pin & sync…", text: $newSnippetText)
                            .textFieldStyle(.roundedBorder)
                        Button("Pin") {
                            guard !newSnippetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                            _ = module.pinSnippet(title: newSnippetTitle, text: newSnippetText)
                            newSnippetTitle = ""
                            newSnippetText = ""
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ContinuityTheme.skyBlue)
                        .disabled(newSnippetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if module.filteredPinnedSnippets.isEmpty {
                        Text("No pinned snippets yet. Pin frequently used replies, links, or commands to sync across Mac and Android.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(module.filteredPinnedSnippets) { snippet in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(snippet.title)
                                        .font(.subheadline.bold())
                                    Text(snippet.text)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                Spacer()
                                Button("Copy") {
                                    module.copyPinnedSnippet(snippet, alsoPushToPhone: true)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                Button(role: .destructive) {
                                    module.unpinSnippet(snippetId: snippet.snippetId)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 8).fill(ContinuityTheme.elevatedSurface))
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }
}

// MARK: - #4 Per-App Notification Filter Settings View

public struct AppNotificationFilterSettingsView: View {
    @ObservedObject private var module: NotificationSyncModule
    private let deviceId: String
    @State private var searchText: String = ""

    public init(module: NotificationSyncModule, deviceId: String) {
        self.module = module
        self.deviceId = deviceId
    }

    private var filteredApps: [InstalledAppInfo] {
        let apps = module.installedAppsByDevice[deviceId] ?? []
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return apps }
        return apps.filter {
            $0.appName.lowercased().contains(q) || $0.packageName.lowercased().contains(q)
        }
    }

    public var body: some View {
        ContinuityBentoCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Per-App Notification Filter", systemImage: "line.3.horizontal.decrease.circle.fill")
                        .font(.headline)
                    Spacer()
                    Button("Sync Android Apps") {
                        module.requestInstalledApps(fromDeviceId: deviceId.isEmpty ? nil : deviceId, includeIcons: true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                TextField("Filter installed Android apps…", text: $searchText)
                    .textFieldStyle(.roundedBorder)

                if filteredApps.isEmpty {
                    Text("Click Sync Android Apps to fetch installed apps from your phone and toggle per-app notification mirroring.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(filteredApps) { app in
                                HStack(spacing: 10) {
                                    if let b64 = app.iconBase64,
                                       let data = Data(base64Encoded: b64),
                                       let nsImg = NSImage(data: data) {
                                        Image(nsImage: nsImg)
                                            .resizable()
                                            .frame(width: 24, height: 24)
                                            .clipShape(RoundedRectangle(cornerRadius: 6))
                                    } else {
                                        Image(systemName: "app.fill")
                                            .frame(width: 24, height: 24)
                                            .foregroundStyle(.secondary)
                                    }

                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(app.appName).font(.subheadline.weight(.medium))
                                        Text(app.packageName).font(.caption2).foregroundStyle(.secondary)
                                    }

                                    Spacer()

                                    Toggle("", isOn: Binding(
                                        get: { module.isPackageAllowed(app.packageName) },
                                        set: { allowed in
                                            module.setAppAllowed(
                                                deviceId: deviceId.isEmpty ? nil : deviceId,
                                                packageName: app.packageName,
                                                allowed: allowed
                                            )
                                        }
                                    ))
                                    .toggleStyle(.switch)
                                    .labelsHidden()
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(RoundedRectangle(cornerRadius: 8).fill(ContinuityTheme.elevatedSurface))
                            }
                        }
                    }
                    .frame(maxHeight: 260)
                }
            }
        }
    }
}

// MARK: - #8, #16, #19 Automation Settings (DND Focus Direction, Screenshot Auto-Push, Scheduled Auto-Backup)

public struct Phase3AutomationSettingsView: View {
    @ObservedObject private var systemSync: SystemSyncModule
    @ObservedObject private var screenshots: ScreenshotAutoPushModule
    @ObservedObject private var scheduledBackup: ScheduledBackupModule
    private let deviceId: String

    public init(
        systemSync: SystemSyncModule,
        screenshots: ScreenshotAutoPushModule,
        scheduledBackup: ScheduledBackupModule,
        deviceId: String
    ) {
        self.systemSync = systemSync
        self.screenshots = screenshots
        self.scheduledBackup = scheduledBackup
        self.deviceId = deviceId
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ContinuityBentoCard {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Bidirectional Focus / DND Sync", systemImage: "moon.fill")
                        .font(.headline)
                    Picker("Sync Direction", selection: Binding(
                        get: { systemSync.dndSyncDirection },
                        set: { dir in systemSync.setDndSyncDirection(dir, syncToDeviceId: deviceId.isEmpty ? nil : deviceId) }
                    )) {
                        ForEach(DndSyncDirection.allCases) { dir in
                            Text(dir.displayName).tag(dir)
                        }
                    }
                    .pickerStyle(.menu)
                    Text("For macOS Focus control, add Apple Shortcuts named \"DroidLink Focus On\" and \"DroidLink Focus Off\".")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            ContinuityBentoCard {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Screenshot Auto-Push", systemImage: "camera.viewfinder")
                        .font(.headline)
                    Toggle("Auto-receive Android screenshots", isOn: Binding(
                        get: { screenshots.enabled },
                        set: { val in
                            screenshots.updateConfig(
                                enabled: val,
                                autoCopyToClipboard: screenshots.autoCopyToClipboard,
                                syncToDeviceId: deviceId.isEmpty ? nil : deviceId
                            )
                        }
                    ))
                    Toggle("Automatically copy incoming screenshots to Mac clipboard", isOn: Binding(
                        get: { screenshots.autoCopyToClipboard },
                        set: { val in
                            screenshots.updateConfig(
                                enabled: screenshots.enabled,
                                autoCopyToClipboard: val,
                                syncToDeviceId: deviceId.isEmpty ? nil : deviceId
                            )
                        }
                    ))

                    if let latest = screenshots.recentScreenshots.first {
                        HStack {
                            Text("Latest: \(latest.payload.fileName)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Open") { screenshots.openScreenshot(latest) }.controlSize(.small)
                            Button("Copy") { screenshots.copyScreenshotToClipboard(latest) }.controlSize(.small)
                            Button("Save") { _ = screenshots.saveScreenshot(latest) }.controlSize(.small)
                        }
                    }
                }
            }

            ContinuityBentoCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Scheduled Nighttime Auto-Backup", systemImage: "clock.badge.checkmark")
                            .font(.headline)
                        Spacer()
                        Button("Open Backup Folder") {
                            scheduledBackup.openBackupFolderInFinder()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    Toggle("Enable Scheduled Auto-Backup (Wi-Fi + Charging Only)", isOn: Binding(
                        get: { scheduledBackup.config.enabled },
                        set: { enabled in
                            let c = scheduledBackup.config
                            scheduledBackup.pushConfig(
                                ScheduledBackupConfigPayload(
                                    enabled: enabled,
                                    windowStartHour: c.windowStartHour,
                                    windowStartMinute: c.windowStartMinute,
                                    windowEndHour: c.windowEndHour,
                                    windowEndMinute: c.windowEndMinute,
                                    wifiOnly: true,
                                    requiresCharging: true,
                                    includePhotos: c.includePhotos,
                                    includeFolders: c.includeFolders
                                ),
                                toDeviceId: deviceId.isEmpty ? nil : deviceId
                            )
                        }
                    ))

                    Text(
                        String(
                            format: "Nighttime window: %02d:%02d – %02d:%02d • %d hashed files backed up into YYYY/MM folders",
                            scheduledBackup.config.windowStartHour,
                            scheduledBackup.config.windowStartMinute,
                            scheduledBackup.config.windowEndHour,
                            scheduledBackup.config.windowEndMinute,
                            scheduledBackup.totalBackedUpCount
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }
}
