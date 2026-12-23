import AppKit
import Combine

/// DroidLink Android Storage Browser (`adb ls/push/pull` + Finder drag & drop file promises + DroidLink TLS fallback).
@MainActor
final class FileBrowser: ObservableObject {
    static let shared = FileBrowser()

    @Published private(set) var folder = PhoneFolder.downloads
    @Published private(set) var files: [PhoneFile] = []
    @Published private(set) var notice: String?
    @Published private(set) var isLoading = false
    @Published private(set) var linkLine = ""
    @Published private(set) var activity: String?
    @Published private(set) var resultLine: String?
    @Published private(set) var failureDetails: String?
    @Published private(set) var canRetry = false
    @Published var selectedNames: Set<String> = []
    @Published var isDropTarget = false

    let transfers = FileTransfers()

    var findPhone: @MainActor () async -> (adb: ADB?, devices: [Device], phone: Device?) = {
        guard let adb = AppState.shared.adb else { return (nil, [], nil) }
        let devices = await adb.devices()
        return (adb, devices, AppState.shared.pickDevice(from: devices))
    }

    private var adb: ADB?
    private var phone: Device?
    private var loadNumber = 0

    init() {
        transfers.onActivity = { [weak self] text in
            MainActor.assumeIsolated {
                self?.activity = text
                self?.resultLine = nil
                self?.failureDetails = nil
                self?.canRetry = false
            }
        }
        transfers.onFinished = { [weak self] summary in
            MainActor.assumeIsolated { self?.finished(summary) }
        }
    }

    var canGoUp: Bool { folder.parent != nil }
    var isConnected: Bool { phone != nil || AppState.shared.continuityConnected }

    func open(_ newFolder: PhoneFolder) {
        guard Validation.isSafePhonePath(newFolder.path) else { return }
        folder = newFolder
        files = []
        notice = nil
        selectedNames = []
        reload()
    }

    func goUp() {
        if let parent = folder.parent { open(parent) }
    }

    func reload() {
        loadNumber += 1
        let number = loadNumber
        let folder = folder
        isLoading = true
        Task {
            let found = await findPhone()
            var listing: FolderListing?
            if let adb = found.adb, let phone = found.phone {
                listing = await adb.list(folder, serial: phone.serial)
            }
            guard number == loadNumber else { return }
            isLoading = false
            adb = found.adb
            phone = found.phone
            show(listing, devices: found.devices)
        }
    }

    private func show(_ listing: FolderListing?, devices: [Device]) {
        guard adb != nil else {
            return showNotice("adb is missing.\nInstall it with: brew install --cask android-platform-tools")
        }
        guard let phone else {
            if AppState.shared.continuityConnected {
                linkLine = "DroidLink Wireless TLS"
                return showNotice("Connected via DroidLink Wireless Continuity.\nDrag files here to send instantly to your phone’s Downloads, or connect USB/Wireless ADB to browse /sdcard folders.")
            }
            linkLine = ""
            if devices.contains(where: { $0.state == "unauthorized" }) {
                return showNotice("Unlock your phone and tap “Allow”,\nthen click ↻")
            }
            return showNotice("Phone not found.\nPlug in USB or pair via DroidLink Dashboard, then click ↻")
        }
        linkLine = phone.connection == .usb ? "USB cable"
                                            : "Wi-Fi – slower; use the cable for big files"

        switch listing {
        case .files(let all, let folderSeen):
            files = all.filter(\.isListed)
            if !files.isEmpty {
                notice = nil
            } else if folderSeen {
                notice = "This folder is empty.\nDrag files here to copy them to your phone."
            } else {
                notice = "Nothing to show here.\nThis folder is empty, or it isn’t on your phone."
            }
        case .failed(let details):
            showNotice("Couldn’t read this folder.\n" + (details.split(separator: "\n").last.map(String.init) ?? ""))
        case nil:
            showNotice("Couldn’t read this folder.")
        }
        selectedNames.formIntersection(files.map(\.name))
    }

    private func showNotice(_ text: String) {
        files = []
        notice = text
    }

    // MARK: Mac → phone (ADB if browsing folder, or DroidLink TLS stream if wireless-only!)

    func send(_ urls: [URL], to target: PhoneFolder? = nil) {
        let urls = urls.filter(\.isFileURL)
        guard !urls.isEmpty else { return }
        if let adb, let phone {
            transfers.send(urls, into: target ?? folder, using: adb, serial: phone.serial)
        } else if AppState.shared.continuityConnected {
            AppState.shared.sendFilesViaContinuity(urls)
            resultLine = "✓ Queued \(urls.count) file(s) via DroidLink Continuity TLS stream"
        } else {
            resultLine = "Connect your phone first, then drop the files again."
        }
    }

    func chooseFilesToSend(from window: NSWindow?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = phone != nil
        panel.allowsMultipleSelection = true
        panel.prompt = "Send to Android"
        panel.message = "Choose files to send to “\(folder.title)” on your Android phone"
        let done: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            if response == .OK { self?.send(panel.urls) }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: done) } else { panel.begin(completionHandler: done) }
    }

    // MARK: Phone → Mac

    func promise(for file: PhoneFile) -> PromisedFile? {
        guard let adb, let phone, file.isListed else { return nil }
        return PromisedFile(item: item(for: file), adb: adb, serial: phone.serial, transfers: transfers)
    }

    private func item(for file: PhoneFile) -> PhoneItem {
        PhoneItem(name: file.name, path: folder.path(of: file.name), isFolder: file.isFolder, size: file.size)
    }

    func saveSelectionToDownloads() {
        let chosen = files.filter { selectedNames.contains($0.name) }.map(item(for:))
        guard !chosen.isEmpty, let adb, let phone,
              let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
        transfers.save(chosen, into: downloads, using: adb, serial: phone.serial) { saved in
            if !saved.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(saved) }
        }
    }

    func cancelTransfers() {
        transfers.cancel()
    }

    func retryFailedTransfers() {
        transfers.retryLastBatch()
    }

    func showFailureDetails() {
        if let failureDetails { FriendlyError.showDetails(failureDetails) }
    }

    private func finished(_ summary: FileTransfers.Summary) {
        activity = nil
        failureDetails = summary.failures.isEmpty ? nil : summary.failures.joined(separator: "\n")
        canRetry = transfers.canRetry
        resultLine = Self.resultText(for: summary)
        if summary.changedPhone { reload() }
    }

    static func resultText(for summary: FileTransfers.Summary) -> String {
        let copied = summary.copied == 1 ? "1 item" : "\(summary.copied) items"
        if summary.cancelled {
            return summary.copied > 0 ? "Stopped. \(copied) copied before that." : "Stopped. Nothing was copied."
        }
        if summary.failures.isEmpty { return "✓ Copied \(copied)" }

        let failed = summary.failures.count
        if summary.copied > 0 { return "Copied \(copied), but \(failed) couldn’t be copied" }
        return failed == 1 ? "⚠️ \(summary.failures[0])" : "⚠️ \(failed) items couldn’t be copied"
    }
}

struct PromisedFile {
    let item: PhoneItem
    let adb: ADB
    let serial: String
    let transfers: FileTransfers
}
