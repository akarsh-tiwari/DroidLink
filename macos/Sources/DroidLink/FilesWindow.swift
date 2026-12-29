import SwiftUI
import UniformTypeIdentifiers
#if canImport(QuickLookUI)
import QuickLookUI
#endif

/// Native macOS Quick Look panel controller supporting Spacebar preview for staged wireless Android files (`FEAT-1`).
@MainActor
final class QuickLookPreviewController: NSObject {
    static let shared = QuickLookPreviewController()
    private var previewURLs: [URL] = []

    func preview(url: URL) {
        previewURLs = [url]
        #if canImport(QuickLookUI)
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        if panel.isVisible {
            panel.orderFront(nil)
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
        #else
        NSWorkspace.shared.open(url)
        #endif
    }
}

#if canImport(QuickLookUI)
extension QuickLookPreviewController: QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewURLs.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        guard previewURLs.indices.contains(index) else { return nil }
        return previewURLs[index] as NSURL
    }
}
#endif

@MainActor
final class FilesWindowController: NSObject, NSWindowDelegate {
    static let shared = FilesWindowController()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let window = FilesWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 540),
                                     styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                     backing: .buffered, defer: false)
            window.title = "DroidLink — Android Files"
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(
                rootView: FilesView().environmentObject(FileBrowser.shared))
            window.setContentSize(NSSize(width: 760, height: 540))
            window.center()
            window.delegate = self
            self.window = window
        }
        NSApp.activate()
        if window?.isKeyWindow == true { FileBrowser.shared.reload() }
        window?.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        FileBrowser.shared.reload()
    }
}

final class FilesWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        if flags.isEmpty, event.keyCode == 49 { // Spacebar -> native macOS Quick Look
            if !(firstResponder is NSTextView) {
                MainActor.assumeIsolated {
                    if !FileBrowser.shared.selectedNames.isEmpty {
                        FileBrowser.shared.previewSelectedWithQuickLook()
                    }
                }
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

struct FilesView: View {
    @EnvironmentObject private var browser: FileBrowser
    @State private var showNewFolderSheet = false
    @State private var newFolderName = ""
    @State private var showRenameSheet = false
    @State private var renameDraft = ""

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            ZStack {
                if browser.viewMode == .grid {
                    FileThumbnailGridView(browser: browser)
                } else {
                    FileTable(browser: browser)
                }
                if let notice = browser.notice {
                    Text(notice)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .padding(24)
                        .allowsHitTesting(false)
                } else if browser.isLoading && browser.files.isEmpty {
                    ProgressView()
                }
            }
            Divider()
            bottomBar
        }
        .frame(minWidth: 640, minHeight: 380)
        .overlay {
            if browser.isDropTarget {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(2)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $browser.isDropTarget, perform: receive)
        .sheet(isPresented: $showNewFolderSheet) {
            VStack(alignment: .leading, spacing: 12) {
                Text("New Folder in “\(browser.folder.title)”")
                    .font(.headline)
                TextField("Folder name", text: $newFolderName)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("Cancel") { showNewFolderSheet = false }
                    Button("Create") {
                        browser.createFolder(named: newFolderName)
                        newFolderName = ""
                        showNewFolderSheet = false
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(16)
            .frame(width: 320)
        }
        .sheet(isPresented: $showRenameSheet) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Rename Selected Item")
                    .font(.headline)
                TextField("New name", text: $renameDraft)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("Cancel") { showRenameSheet = false }
                    Button("Rename") {
                        browser.renameSelected(to: renameDraft)
                        showRenameSheet = false
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(16)
            .frame(width: 320)
        }
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Button { browser.goUp() } label: { Image(systemName: "chevron.left") }
                .disabled(!browser.canGoUp)
                .help("Parent folder")
            Menu {
                ForEach(PhoneFolder.places, id: \.title) { place in
                    Button(place.title) { browser.open(place.folder) }
                }
            } label: {
                Label(browser.folder.title, systemImage: "folder.fill")
            }
            .fixedSize()
            Text(browser.folder.breadcrumb)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
            Spacer(minLength: 8)

            if browser.isUsingWirelessVfs {
                Button {
                    newFolderName = ""
                    showNewFolderSheet = true
                } label: { Image(systemName: "folder.badge.plus") }
                .help("New Folder")

                Button {
                    renameDraft = browser.selectedNames.first ?? ""
                    showRenameSheet = true
                } label: { Image(systemName: "pencil") }
                .disabled(browser.selectedNames.count != 1)
                .help("Rename Selected Item")

                Button {
                    browser.deleteSelected()
                } label: { Image(systemName: "trash") }
                .disabled(browser.selectedNames.isEmpty)
                .help("Delete Selected Item(s)")
            }

            Button {
                browser.previewSelectedWithQuickLook()
            } label: { Image(systemName: "eye") }
            .disabled(browser.selectedNames.isEmpty)
            .help("Quick Look Selected File (Space)")

            Picker("View", selection: $browser.viewMode) {
                Image(systemName: "list.bullet").tag(FileBrowser.ViewMode.list)
                Image(systemName: "square.grid.2x2").tag(FileBrowser.ViewMode.grid)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 68)
            .help("Switch between List and Photo/Video Thumbnail Grid")

            if !browser.linkLine.isEmpty {
                Text(browser.linkLine)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
            }
            Button { browser.reload() } label: { Image(systemName: "arrow.clockwise") }
                .keyboardShortcut("r")
                .help("Reload folder (⌘R)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var bottomBar: some View {
        HStack(spacing: 8) {
            if let activity = browser.activity {
                ProgressView().controlSize(.small)
                Text(activity)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text(browser.resultLine
                     ?? "Drag files or .apk from Finder to send to Android · Press Spacebar for Quick Look.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if browser.failureDetails != nil {
                    Button("Details…") { browser.showFailureDetails() }
                }
                if browser.canRetry {
                    Button("Retry") { browser.retryFailedTransfers() }
                }
            }
            Spacer(minLength: 8)
            if browser.activity != nil {
                Button("Cancel") { browser.cancelTransfers() }
            }
            Button("Send Files…") { browser.chooseFilesToSend(from: NSApp.keyWindow) }
                .disabled(!browser.isConnected)
            Button("Save to Downloads") { browser.saveSelectionToDownloads() }
                .disabled(browser.selectedNames.isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func receive(_ providers: [NSItemProvider]) -> Bool {
        let wanted = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !wanted.isEmpty else { return false }

        let browser = browser
        let collected = DroppedURLs()
        let allLoaded = DispatchGroup()
        for provider in wanted {
            allLoaded.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { collected.add(url) }
                allLoaded.leave()
            }
        }
        allLoaded.notify(queue: .main) {
            MainActor.assumeIsolated { browser.send(collected.all) }
        }
        return true
    }
}

private struct FileThumbnailGridView: View {
    @ObservedObject var browser: FileBrowser
    private let columns = [GridItem(.adaptive(minimum: 118, maximum: 148), spacing: 12)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(browser.files, id: \.name) { file in
                    let isSelected = browser.selectedNames.contains(file.name)
                    VStack(spacing: 6) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                                .frame(height: 86)

                            if let thumb = browser.thumbnail(for: file) {
                                Image(nsImage: thumb)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(maxWidth: .infinity, maxHeight: 86)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            } else {
                                Image(systemName: symbol(for: file))
                                    .font(.system(size: 30, weight: .medium))
                                    .foregroundStyle(file.isFolder ? Color.accentColor : Color.secondary)
                            }

                            if file.isVideo {
                                Image(systemName: "play.circle.fill")
                                    .font(.title2)
                                    .foregroundStyle(.white)
                                    .shadow(radius: 3)
                            }
                        }

                        Text(file.name)
                            .font(.caption)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                    }
                    .padding(6)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
                    )
                    .onAppear {
                        browser.requestThumbnail(for: file)
                    }
                    .onTapGesture(count: 2) {
                        if file.isFolder {
                            browser.open(browser.folder.child(file.name))
                        } else {
                            browser.previewFileWithQuickLook(file)
                        }
                    }
                    .onTapGesture {
                        browser.selectedNames = [file.name]
                    }
                }
            }
            .padding(14)
        }
    }

    private func symbol(for file: PhoneFile) -> String {
        if file.isFolder { return "folder.fill" }
        if file.isImage { return "photo" }
        if file.isVideo { return "film" }
        if file.isApk { return "shippingbox.fill" }
        return "doc"
    }
}

private final class DroppedURLs: @unchecked Sendable {
    private var urls: [URL] = []
    private let lock = NSLock()
    func add(_ url: URL) { lock.lock(); urls.append(url); lock.unlock() }
    var all: [URL] { lock.lock(); defer { lock.unlock() }; return urls }
}

struct FileTable: NSViewRepresentable {
    @ObservedObject var browser: FileBrowser

    func makeCoordinator() -> Coordinator { Coordinator(browser: browser) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.style = .fullWidth
        table.rowHeight = 24
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle

        table.addTableColumn(Self.column("name", "Name", width: 350, minWidth: 160, ascendingFirst: true))
        table.addTableColumn(Self.column("size", "Size", width: 95, minWidth: 70, ascendingFirst: false))
        table.addTableColumn(Self.column("date", "Date Modified", width: 195, minWidth: 130, ascendingFirst: false))
        table.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]

        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.target = context.coordinator
        table.doubleAction = #selector(Coordinator.openClickedRow)

        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask([], forLocal: true)

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        context.coordinator.table = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.show(browser.files, in: browser.folder)
    }

    private static func column(_ id: String, _ title: String, width: CGFloat, minWidth: CGFloat,
                               ascendingFirst: Bool) -> NSTableColumn {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        column.title = title
        column.width = width
        column.minWidth = minWidth
        column.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: ascendingFirst)
        return column
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private let browser: FileBrowser
        private let writer: PromiseWriter
        weak var table: NSTableView?

        private var received: [PhoneFile] = []
        private var folder = PhoneFolder()
        private var rows: [PhoneFile] = []
        private var icons: [String: NSImage] = [:]

        init(browser: FileBrowser) {
            self.browser = browser
            self.writer = PromiseWriter(transfers: browser.transfers)
        }

        func show(_ files: [PhoneFile], in newFolder: PhoneFolder) {
            guard let table, files != received || newFolder != folder else { return }
            let selected = newFolder == folder ? selectedNames(in: table) : []
            received = files
            folder = newFolder
            rows = sorted(files)
            table.reloadData()
            let keep = IndexSet(rows.indices.filter { selected.contains(rows[$0].name) })
            table.selectRowIndexes(keep, byExtendingSelection: false)
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        private func sorted(_ files: [PhoneFile]) -> [PhoneFile] {
            let order = table?.sortDescriptors.first
            let ascending = order?.ascending ?? false
            let byName: (PhoneFile, PhoneFile) -> ComparisonResult = { $0.name.localizedStandardCompare($1.name) }

            return files.sorted { first, second in
                if first.isFolder != second.isFolder { return first.isFolder }
                var result: ComparisonResult
                switch order?.key {
                case "name": result = byName(first, second)
                case "size": result = first.size == second.size ? .orderedSame
                                    : (first.size < second.size ? .orderedAscending : .orderedDescending)
                default:     result = first.modified.compare(second.modified)
                }
                if result == .orderedSame { return byName(first, second) == .orderedAscending }
                return ascending ? result == .orderedAscending : result == .orderedDescending
            }
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            let selected = selectedNames(in: tableView)
            rows = sorted(received)
            tableView.reloadData()
            let keep = IndexSet(rows.indices.filter { selected.contains(rows[$0].name) })
            tableView.selectRowIndexes(keep, byExtendingSelection: false)
        }

        private static let sizeText: ByteCountFormatter = {
            let formatter = ByteCountFormatter()
            formatter.countStyle = .file
            return formatter
        }()

        private static let dateText: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            formatter.doesRelativeDateFormatting = true
            return formatter
        }()

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let id = tableColumn?.identifier, rows.indices.contains(row) else { return nil }
            let file = rows[row]
            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? Self.makeCell(id)

            switch id.rawValue {
            case "name":
                cell.textField?.stringValue = file.name
                cell.imageView?.image = icon(for: file)
            case "size":
                cell.textField?.stringValue = file.isFolder ? "—" : Self.sizeText.string(fromByteCount: file.size)
            default:
                cell.textField?.stringValue = Self.dateText.string(from: file.modified)
            }
            return cell
        }

        private static func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
            let cell = NSTableCellView()
            cell.identifier = id

            let text = NSTextField(labelWithString: "")
            text.translatesAutoresizingMaskIntoConstraints = false
            text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            cell.addSubview(text)
            cell.textField = text

            var textStart = cell.leadingAnchor
            if id.rawValue == "name" {
                text.lineBreakMode = .byTruncatingMiddle
                let image = NSImageView()
                image.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(image)
                cell.imageView = image
                NSLayoutConstraint.activate([
                    image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                    image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    image.widthAnchor.constraint(equalToConstant: 18),
                    image.heightAnchor.constraint(equalToConstant: 18),
                ])
                textStart = image.trailingAnchor
            } else {
                text.lineBreakMode = .byTruncatingTail
                text.textColor = .secondaryLabelColor
                if id.rawValue == "size" { text.alignment = .right }
            }
            NSLayoutConstraint.activate([
                text.leadingAnchor.constraint(equalTo: textStart, constant: id.rawValue == "name" ? 6 : 2),
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }

        private func icon(for file: PhoneFile) -> NSImage {
            let ending = file.isFolder ? "/" : (file.name as NSString).pathExtension.lowercased()
            if let known = icons[ending] { return known }
            let type = file.isFolder ? UTType.folder : (UTType(filenameExtension: ending) ?? .data)
            let image = NSWorkspace.shared.icon(for: type)
            icons[ending] = image
            return image
        }

        func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
            rows.indices.contains(row) ? rows[row].name : nil
        }

        private func selectedNames(in tableView: NSTableView) -> Set<String> {
            Set(tableView.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].name : nil })
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard let table else { return }
            let names = selectedNames(in: table)
            DispatchQueue.main.async { [browser] in
                if browser.selectedNames != names { browser.selectedNames = names }
            }
        }

        @objc func openClickedRow() {
            guard let row = table?.clickedRow, rows.indices.contains(row), rows[row].isFolder else { return }
            browser.open(folder.child(rows[row].name))
        }

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            guard rows.indices.contains(row), let promised = browser.promise(for: rows[row]) else { return nil }
            let file = rows[row]
            let ending = (file.name as NSString).pathExtension
            let type = file.isFolder ? UTType.folder : (UTType(filenameExtension: ending) ?? .data)
            let provider = NSFilePromiseProvider(fileType: type.identifier, delegate: writer)
            provider.userInfo = promised
            return provider
        }

        private static let fileURLsOnly: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]

        func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                       proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
            if (info.draggingSource as AnyObject?) === tableView { return [] }
            guard browser.isConnected,
                  info.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: Self.fileURLsOnly) else { return [] }
            let ontoFolder = dropOperation == .on && rows.indices.contains(row) && rows[row].isFolder
            if !ontoFolder { tableView.setDropRow(-1, dropOperation: .on) }
            return .copy
        }

        func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                       dropOperation: NSTableView.DropOperation) -> Bool {
            let dropped = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: Self.fileURLsOnly)
            guard let urls = dropped as? [URL], !urls.isEmpty else { return false }
            let ontoFolder = dropOperation == .on && rows.indices.contains(row) && rows[row].isFolder
            browser.send(urls, to: ontoFolder ? folder.child(rows[row].name) : folder)
            return true
        }
    }
}

final class PromiseWriter: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    private let transfers: FileTransfers

    init(transfers: FileTransfers) {
        self.transfers = transfers
    }

    nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider,
                                         fileNameForType fileType: String) -> String {
        (filePromiseProvider.userInfo as? PromisedFile)?.item.name ?? "Android file"
    }

    nonisolated func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        transfers.queue
    }

    nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                                         completionHandler: @escaping (Error?) -> Void) {
        guard let promised = filePromiseProvider.userInfo as? PromisedFile else {
            return completionHandler(CocoaError(.fileNoSuchFile))
        }
        completionHandler(promised.transfers.writePromised(promised.item, to: url,
                                                           using: promised.adb, serial: promised.serial))
    }
}
