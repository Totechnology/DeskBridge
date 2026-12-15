import Foundation

enum DisplayMode: String, Codable, Sendable, CaseIterable {
    case win
    case mac

    var title: String {
        switch self {
        case .win: return "Win 模式"
        case .mac: return "Mac 模式"
        }
    }

    var shortPortLabel: String {
        switch self {
        case .win: return "DP 1.4"
        case .mac: return "HDMI 2.1"
        }
    }
}

enum FocusHost: String, Codable, Sendable {
    case mac
    case win

    var displayName: String {
        switch self {
        case .mac: return "Mac"
        case .win: return "Win"
        }
    }
}

enum SidebarSection: String, CaseIterable, Identifiable {
    case overview = "实时状态总览"
    case display = "显示器 & DDC/CI"
    case kvm = "键鼠 & 跨屏边缘"
    case sync = "剪贴板 & 文件队列"
    case watchdog = "关机回切 & 诊断日志"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.67percent"
        case .display: return "display.2"
        case .kvm: return "keyboard.badge.ellipsis"
        case .sync: return "doc.on.clipboard"
        case .watchdog: return "bolt.shield"
        }
    }
}

struct EventLogItem: Identifiable, Sendable {
    let id = UUID()
    let timestamp: String
    let tag: String
    let message: String
    let isWarning: Bool

    init(tag: String, message: String, isWarning: Bool = false) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        self.timestamp = formatter.string(from: Date())
        self.tag = tag
        self.message = message
        self.isWarning = isWarning
    }
}

struct FileTransferState: Sendable {
    var fileName: String = "拖入窗口，直达 Windows 桌面"
    var totalBytes: Int64 = 0
    var transferredBytes: Int64 = 0
    var speedMBps: Double = 0
    var isActive: Bool = false
    var direction: String = ""
    var completedText: String = "空闲"

    var succeeded: Bool?
    var progress: Double {
        guard totalBytes > 0 else { return succeeded == true ? 1 : 0 }
        return min(1.0, max(0.0, Double(transferredBytes) / Double(totalBytes)))
    }
}

struct ClipboardSnapshot: Sendable {
    var direction: String = "待命"
    var summary: String = "等待双端剪贴板同步..."
    var timestamp: String = "--:--:--"
    var isImage: Bool = false
}

enum ProtocolMsgType: UInt8, Sendable {
    case hello = 0x01
    case ping = 0x02
    case pong = 0x03
    case stateSync = 0x04
    case focusChange = 0x05
    case shutdown = 0x06
    case appExit = 0x07
    case switchModeReq = 0x08
    case layoutRequest = 0x09
    case mouseStatus = 0x0A
    case keyMapRequest = 0x0B
    case mouseMoveRel = 0x10
    case mouseButton = 0x11
    case mouseScroll = 0x12
    case keyEvent = 0x13
    case clipboardText = 0x20
    case clipboardPNG = 0x21
    case fileOffer = 0x22
    case ddcRequest = 0x30
    case ddcReport = 0x31
}

struct DDCReportPayload: Codable, Sendable {
    let success: Bool
    let beforeVCP: Int
    let afterVCP: Int
    let appliedVCP: Int
    let requestID: UInt64?
    let written: Bool?
    let message: String
}

struct StateSyncPayload: Codable, Sendable {
    let mode: String
    let lidOpen: Bool
    let focus: String
    let kvmEnabled: Bool
    let displayStatus: String
    var externalLeft: Bool?
    var macMouse: String?
    var keyMap: [Int]?
}

struct FocusChangePayload: Codable, Sendable {
    let focus: String
    let entryY: Double
}

struct HelloPayload: Codable, Sendable {
    let role: String
    let host: String
    let version: String
    var filePull: Bool? = nil
}

struct FileHeaderPayload: Codable, Sendable {
    let fileName: String
    let fileSize: Int64
}

/// Maps macOS virtual keycodes (Carbon/CGKeyCode) <-> USB HID Usage Page 0x07 codes
enum HIDKeyMap {
    static let macToHID: [UInt16: UInt16] = [
        0x00: 0x04, // A
        0x0B: 0x05, // B
        0x08: 0x06, // C
        0x02: 0x07, // D
        0x0E: 0x08, // E
        0x03: 0x09, // F
        0x05: 0x0A, // G
        0x04: 0x0B, // H
        0x22: 0x0C, // I
        0x26: 0x0D, // J
        0x28: 0x0E, // K
        0x25: 0x0F, // L
        0x2E: 0x10, // M
        0x2D: 0x11, // N
        0x1F: 0x12, // O
        0x23: 0x13, // P
        0x0C: 0x14, // Q
        0x0F: 0x15, // R
        0x01: 0x16, // S
        0x11: 0x17, // T
        0x20: 0x18, // U
        0x09: 0x19, // V
        0x0D: 0x1A, // W
        0x07: 0x1B, // X
        0x10: 0x1C, // Y
        0x06: 0x1D, // Z
        0x12: 0x1E, // 1
        0x13: 0x1F, // 2
        0x14: 0x20, // 3
        0x15: 0x21, // 4
        0x17: 0x22, // 5
        0x16: 0x23, // 6
        0x1A: 0x24, // 7
        0x1C: 0x25, // 8
        0x19: 0x26, // 9
        0x1D: 0x27, // 0
        0x24: 0x28, // Return
        0x35: 0x29, // Escape
        0x33: 0x2A, // Backspace
        0x30: 0x2B, // Tab
        0x31: 0x2C, // Space
        0x1B: 0x2D, // Minus
        0x18: 0x2E, // Equal
        0x21: 0x2F, // [
        0x1E: 0x30, // ]
        0x2A: 0x31, // Backslash
        0x29: 0x33, // ;
        0x27: 0x34, // '
        0x32: 0x35, // Grave
        0x2B: 0x36, // ,
        0x2F: 0x37, // .
        0x2C: 0x38, // /
        0x39: 0x39, // CapsLock
        0x7A: 0x3A, // F1
        0x78: 0x3B, // F2
        0x63: 0x3C, // F3
        0x76: 0x3D, // F4
        0x60: 0x3E, // F5
        0x61: 0x3F, // F6
        0x62: 0x40, // F7
        0x64: 0x41, // F8
        0x65: 0x42, // F9
        0x6D: 0x43, // F10
        0x67: 0x44, // F11
        0x6F: 0x45, // F12
        0x73: 0x4A, 0x74: 0x4B, 0x77: 0x4D, 0x79: 0x4E,
        0x75: 0x4C, // Forward Delete
        0x7C: 0x4F, // Right Arrow
        0x7B: 0x50, // Left Arrow
        0x7D: 0x51, // Down Arrow
        0x7E: 0x52, // Up Arrow
        0x3B: 0xE0, // Left Control
        0x38: 0xE1, // Left Shift
        0x3A: 0xE2, // Left Alt/Option
        0x37: 0xE3, // Left Command/Win
        0x3E: 0xE4, // Right Control
        0x3C: 0xE5, // Right Shift
        0x3D: 0xE6, // Right Alt/Option
        0x36: 0xE7  // Right Command/Win
    ]

    static let hidToMac: [UInt16: UInt16] = {
        var reversed: [UInt16: UInt16] = [:]
        for (mac, hid) in macToHID {
            reversed[hid] = mac
        }
        return reversed
    }()
}

struct ScreenDrag: Equatable {
    let external: Bool
    let offset: CGFloat
    let swap: Bool

    init(external: Bool, externalLeft: Bool, dx: CGFloat, span: CGFloat) {
        self.external = external
        let sign: CGFloat = external == externalLeft ? 1 : -1
        let distance = max(0, min(span, dx * sign))
        offset = sign * distance
        swap = span > 0 && distance >= span / 2
    }
}

/// The control message identifies a single locally queued file. A peer
/// cannot request an arbitrary path or provide a different download host.
struct FileOffer: Sendable {
    let name: String
    let size: Int64
    let ticket: Data
    let header: Data
    var frame: Data { Data([0, 0, 0, 16, ProtocolMsgType.fileOffer.rawValue]) + ticket }

    init(name: String, size: Int64) throws {
        self.name = name
        self.size = size
        ticket = withUnsafeBytes(of: UUID().uuid) { Data($0) }
        let json = try JSONEncoder().encode(FileHeaderPayload(fileName: name, fileSize: size))
        header = withUnsafeBytes(of: UInt32(json.count).bigEndian) { Data($0) } + json
    }
}
 
struct ModifierMap: Equatable, Sendable {
    static let defaults = [0,1,3,2]
    let values: [Int]
    static func valid(_ v: [Int]) -> Bool { v.count == 4 && v.sorted() == [0,1,2,3] }
    init(_ v: [Int] = defaults) { values = Self.valid(v) ? v : Self.defaults }
    func assign(_ i: Int, to j: Int) -> [Int] {
        var v = values
        if let other = v.firstIndex(of: j) { v.swapAt(i, other) }
        return v
    }
    static func bit(_ h: UInt16) -> UInt8 {
        (224...231).contains(h) ? 1 << (h & 3) : 0
    }
    func key(_ h: UInt16, inverse: Bool = false) -> UInt16 {
        guard Self.bit(h) != 0 else { return h }
        let i = Int(h & 3)
        return (h & ~3) | UInt16(inverse ? values.firstIndex(of: i)! : values[i])
    }
    func flags(_ m: UInt8, inverse: Bool = false) -> UInt8 {
        var result: UInt8 = 0
        for h in UInt16(224)...231 where m & Self.bit(h) != 0 { result |= Self.bit(key(h, inverse: inverse)) }
        return result
    }
}
