import AppKit

extension AppState {

    func connectQuickShare() {
        quickShare.onStatus = { status in
            MainActor.assumeIsolated { AppState.shared.quickShareStatus = status }
        }
        quickShare.onRequest = { share in
            MainActor.assumeIsolated {
                let receiver = AppState.shared.quickShare
                QuickSharePrompts.shared.ask(share,
                                             answer: { receiver.answer(share.id, accept: $0) },
                                             stop: { receiver.stopTransfer(share.id) })
            }
        }
        quickShare.onProgress = { id, bytes in
            MainActor.assumeIsolated { QuickSharePrompts.shared.progress(id, bytes: bytes) }
        }
        quickShare.onFinished = { id, result in
            MainActor.assumeIsolated {
                QuickSharePrompts.shared.finished(id, result)
            }
        }
    }

    func applyQuickShare() {
        guard quickShareOn else { return quickShare.stop() }
        guard let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
            quickShareStatus = .failed("Downloads folder unavailable")
            return
        }
        quickShare.start(.init(name: QuickShareReceiver.macName(), saveFolder: downloads))
    }

    var quickShareLine: String? {
        switch quickShareStatus {
        case .off:
            return quickShareOn ? "Quick Share: starting…" : nil
        case .starting:
            return "Quick Share: starting…"
        case .on(let name):
            return "📥 Quick Share active as “\(name)”"
        case .failed(let reason):
            return "⚠️ Quick Share: \(reason)"
        }
    }
}
