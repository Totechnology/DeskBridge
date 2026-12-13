import Foundation
import IOKit

/// Monitors MacBook lid (clamshell) open/closed state in real time via IOKit IOPMrootDomain.
@MainActor
final class LidMonitor {
    private var timer: Timer?
    private(set) var isLidOpen: Bool = true
    var onLidStateChanged: ((Bool) -> Void)?

    func start() {
        isLidOpen = Self.readLidOpenState()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.poll()
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func poll() {
        let current = Self.readLidOpenState()
        if current != isLidOpen {
            isLidOpen = current
            onLidStateChanged?(current)
        }
    }

    static func readLidOpenState() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return true }
        defer { IOObjectRelease(service) }

        guard let prop = IORegistryEntryCreateCFProperty(
            service,
            "AppleClamshellState" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() as? Bool else {
            return true
        }
        // AppleClamshellState == true means lid is CLOSED
        return !prop
    }
}
