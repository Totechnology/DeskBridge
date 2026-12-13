import Foundation
import AppKit

/// Bidirectional macOS clipboard watcher and applier (UTF-8 text & PNG images).
@MainActor
final class ClipboardManager {
    private var timer: Timer?
    private var lastChangeCount = 0
    private var lastAppliedHash: Int = 0

    var onLocalTextCopied: ((String) -> Void)?
    var onLocalPNGCopied: ((Data) -> Void)?

    func start() {
        lastChangeCount = NSPasteboard.general.changeCount
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkLocalPasteboard()
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func checkLocalPasteboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChangeCount else { return }
        lastChangeCount = pb.changeCount

        if let text = pb.string(forType: .string), !text.isEmpty {
            let h = text.hashValue
            guard h != lastAppliedHash else { return }
            lastAppliedHash = h
            onLocalTextCopied?(text)
        } else if let png = pb.data(forType: .png), !png.isEmpty {
            let h = png.hashValue
            guard h != lastAppliedHash else { return }
            lastAppliedHash = h
            onLocalPNGCopied?(png)
        } else if let tiff = pb.data(forType: .tiff),
                  let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) {
            let h = png.hashValue
            guard h != lastAppliedHash else { return }
            lastAppliedHash = h
            onLocalPNGCopied?(png)
        }
    }

    func applyRemoteText(_ text: String) {
        lastAppliedHash = text.hashValue
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        lastChangeCount = pb.changeCount
    }

    func applyRemotePNG(_ data: Data) {
        lastAppliedHash = data.hashValue
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(data, forType: .png)
        lastChangeCount = pb.changeCount
    }
}
