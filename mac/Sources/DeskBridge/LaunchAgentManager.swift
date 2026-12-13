import Foundation

/// Manages macOS login auto-start via ~/Library/LaunchAgents/com.deskbridge.macos.plist
@MainActor
final class LaunchAgentManager {
    static let label = "com.deskbridge.macos"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    /// Resolves the best executable path (/Applications/DeskBridge.app if installed, else current bundle/binary).
    static var executablePath: String {
        let appInstalled = "/Applications/DeskBridge.app/Contents/MacOS/DeskBridge"
        if FileManager.default.isExecutableFile(atPath: appInstalled) {
            return appInstalled
        }
        return Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments[0]
    }

    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Bool {
        let dir = plistURL.deletingLastPathComponent()
        if enabled {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let execPath = executablePath
            let plist: [String: Any] = [
                "Label": label,
                "ProgramArguments": [execPath, "--background"],
                "RunAtLoad": true,
                "KeepAlive": ["SuccessfulExit": false],
                "ProcessType": "Interactive"
            ]
            guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) else {
                return false
            }
            do {
                try data.write(to: plistURL, options: .atomic)
                return true
            } catch {
                return false
            }
        } else {
            try? FileManager.default.removeItem(at: plistURL)
            return true
        }
    }
}
