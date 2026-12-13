import Foundation
import CoreGraphics
import IOKit.pwr_mgt
import IOKit
import Darwin

/// Keep HDMI live without exposing a second desktop while Windows owns the monitor.
final class DisplayLayoutManager: @unchecked Sendable {
    struct DisplaySummary: Sendable {
        let internalID: CGDirectDisplayID?
        let externalIDs: [CGDirectDisplayID]
        let onlineExternalID: CGDirectDisplayID?
        let externalHidden: Bool
        let externalResolution: String
        let layoutReady: Bool
        let diagnostics: String
    }

    private typealias CGSConfigureDisplayEnabledFn = @convention(c) (CGDisplayConfigRef?, CGDirectDisplayID, Bool) -> CGError
    private typealias CGSGetDisplayListFn = @convention(c) (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>) -> CGError

    private let cgsConfigureEnabled: CGSConfigureDisplayEnabledFn?
    private let cgsGetDisplayList: CGSGetDisplayListFn?

    private typealias DetectFn = @convention(c) () -> Int32
    private let detect: DetectFn?
    var externalLeft = false
    private var preferredExternal: CGDirectDisplayID?
    private var lastRequest: TimeInterval = 0
    private var wakeAssertionID: IOPMAssertionID = 0
    private(set) var isExternalIsolated: Bool = false
    var onDisplayReconfigured: (@Sendable () -> Void)?

    init() {
        let slHandle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        let cgHandle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY)

        detect = slHandle.flatMap { dlsym($0, "SLSDetectDisplays") ?? dlsym($0, "CGSDetectDisplays") }
            .map { unsafeBitCast($0, to: DetectFn.self) }

        if let slHandle, let sym = dlsym(slHandle, "CGSGetDisplayList") {
            cgsGetDisplayList = unsafeBitCast(sym, to: CGSGetDisplayListFn.self)
        } else {
            cgsGetDisplayList = nil
        }

        if let slHandle, let sym = dlsym(slHandle, "CGSConfigureDisplayEnabled") {
            cgsConfigureEnabled = unsafeBitCast(sym, to: CGSConfigureDisplayEnabledFn.self)
        } else if let cgHandle, let sym = dlsym(cgHandle, "CGSConfigureDisplayEnabled") {
            cgsConfigureEnabled = unsafeBitCast(sym, to: CGSConfigureDisplayEnabledFn.self)
        } else {
            cgsConfigureEnabled = nil
        }

        _ = inspectDisplays()
        registerReconfigurationCallback()
    }

    private func registerReconfigurationCallback() {
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        CGDisplayRegisterReconfigurationCallback({ _, flags, userInfo in
            guard let userInfo else { return }
            if !flags.contains(.beginConfigurationFlag) {
                let mgr = Unmanaged<DisplayLayoutManager>.fromOpaque(userInfo).takeUnretainedValue()
                mgr.onDisplayReconfigured?()
            }
        }, refcon)
    }

    static func layoutIsReady(lidOpen: Bool, internalFrame: CGRect?, externalFrame: CGRect?,
                              active: Bool, mirrored: Bool, pixelSize: CGSize, externalLeft: Bool = false) -> Bool {
        guard active, !mirrored, let ext = externalFrame,
              min(pixelSize.width, pixelSize.height, ext.width, ext.height) >= 200 else { return false }
        if !lidOpen { return ext.origin == .zero }
        guard let main = internalFrame, main.width >= 200, main.height >= 200 else { return false }
        return main.origin == .zero && (externalLeft ? ext.maxX == main.minX : ext.minX == main.maxX) && ext.minY == main.minY
    }

    func inspectDisplays(lidOpen: Bool = true) -> DisplaySummary {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var n: UInt32 = 0
        _ = CGGetOnlineDisplayList(32, &ids, &n)
        let online = Set(ids.prefix(Int(n))).subtracting([0])
        var slots = online
        if let list = cgsGetDisplayList, list(32, &ids, &n) == .success {
            slots.formUnion(ids.prefix(Int(n)).filter { $0 != 0 })
        }
        let builtIn = slots.first { CGDisplayIsBuiltin($0) != 0 }
        let internalFrame = builtIn.flatMap { CGDisplayIsActive($0) != 0 ? CGDisplayBounds($0) : nil }
        let candidates = slots.filter {
            CGDisplayIsBuiltin($0) == 0 && CGDisplayModelNumber($0) != 0x76697274
        }.sorted()
        let physical = candidates.filter { CGDisplayVendorNumber($0) != 0 }
        let ext = physical.first { $0 == preferredExternal && online.contains($0) } ??
                  physical.first { online.contains($0) && CGDisplayIsActive($0) != 0 } ??
                  physical.first { online.contains($0) }
        let displayMode = ext.flatMap { CGDisplayCopyDisplayMode($0) }
        let pixels = CGSize(width: displayMode?.pixelWidth ?? 0, height: displayMode?.pixelHeight ?? 0)
        let mirrored = ext.map { CGDisplayIsInMirrorSet($0) != 0 } ?? false
        let active = ext.map { CGDisplayIsActive($0) != 0 && CGDisplayIsAsleep($0) == 0 } ?? false
        let ready = Self.layoutIsReady(lidOpen: lidOpen, internalFrame: internalFrame,
            externalFrame: ext.map { CGDisplayBounds($0) }, active: active, mirrored: mirrored, pixelSize: pixels, externalLeft: externalLeft)
        if ready { preferredExternal = ext }
        var resolution = "等待视频信号"
        if let mode = displayMode, min(mode.pixelWidth, mode.pixelHeight) >= 200 {
            let hz = Int(mode.refreshRate.rounded())
            resolution = "\(mode.pixelWidth)×\(mode.pixelHeight)" + (hz > 0 ? " \(hz)Hz" : "")
        }
        let detail = candidates.map { id in
            let m = CGDisplayCopyDisplayMode(id)
            return "#\(id) vendor=\(CGDisplayVendorNumber(id)) online=\(CGDisplayIsOnline(id)) active=\(CGDisplayIsActive(id)) mirror=\(CGDisplayIsInMirrorSet(id)) \(m?.pixelWidth ?? 0)×\(m?.pixelHeight ?? 0)"
        }.joined(separator: " / ")
        isExternalIsolated = mirrored
        return DisplaySummary(internalID: builtIn, externalIDs: physical, onlineExternalID: ext,
            externalHidden: mirrored, externalResolution: resolution, layoutReady: ready,
            diagnostics: detail.isEmpty ? "未枚举到外屏" : detail)
    }

    func reprobe() -> String {
        wakeSystemDisplay()
        guard let detect else { return "当前系统不支持主动检测显示器" }
        return "重新检测显示器，返回 \(detect())"
    }

    // Older releases committed a disabled external display for this login
    // session. Reapply the user's saved display preferences once, only for
    // a single offline external slot with a healthy open built-in display.
    func recoverSession(lidOpen: Bool) -> String {
        let info = inspectDisplays(lidOpen: lidOpen)
        guard lidOpen, let main = info.internalID, CGDisplayIsActive(main) != 0,
              info.externalIDs.count == 1, info.onlineExternalID == nil,
              let id = info.externalIDs.first, CGDisplayIsOnline(id) == 0,
              CGDisplayIsBuiltin(id) == 0 else { return "跳过会话恢复，保留现有布局" }
        CGRestorePermanentDisplayConfiguration()
        return "重新载入本机已保存的显示布局"
    }

    // A dock can still advertise EDID with HPD high and no video link.
    // Report this separately from the monitor's VCP input selection.
    static func videoLink() -> (port: String, rate: String)? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOPortTransportStateDisplayPort"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        while case let node = IOIteratorNext(iterator), node != 0 {
            defer { IOObjectRelease(node) }
            func property(_ key: String) -> String? {
                IORegistryEntryCreateCFProperty(node, key as CFString, nil, 0)?.takeRetainedValue() as? String
            }
            guard property("HPD_StateDescription") == "High", property("ProductName") != nil,
                  let port = property("ParentBuiltInPortTypeDescription"),
                  let rate = property("LinkRateDescription") else { continue }
            return (port, rate)
        }
        return nil
    }

    // Some WindowServer builds accept a disabled ID only in a transaction
    // created and committed entirely through the same SkyLight interface.
    func restoreOfflineSlot() -> String {
        let info = inspectDisplays()
        guard info.onlineExternalID == nil, info.externalIDs.count == 1,
              let id = info.externalIDs.first, CGDisplayIsBuiltin(id) == 0,
              CGDisplayIsOnline(id) == 0, let enable = cgsConfigureEnabled else { return "无需恢复离线显示器" }
        typealias Begin = @convention(c) (UnsafeMutablePointer<CGDisplayConfigRef?>) -> CGError
        typealias Commit = @convention(c) (CGDisplayConfigRef, UInt32) -> CGError
        typealias Cancel = @convention(c) (CGDisplayConfigRef) -> CGError
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY) else { return "无法载入显示服务" }
        defer { dlclose(handle) }
        guard let start = dlsym(handle, "SLSBeginDisplayConfiguration"),
              let finish = dlsym(handle, "SLSCompleteDisplayConfiguration"),
              let abort = dlsym(handle, "SLSCancelDisplayConfiguration") else { return "无法载入显示事务" }
        var transaction: CGDisplayConfigRef?
        guard unsafeBitCast(start, to: Begin.self)(&transaction) == .success,
              let config = transaction else { return "无法创建显示事务" }
        let result = enable(config, id, true)
        guard result == .success else {
            _ = unsafeBitCast(abort, to: Cancel.self)(config)
            return "恢复离线屏 #\(id) 失败 \(result.rawValue)"
        }
        let commit = unsafeBitCast(finish, to: Commit.self)(config, CGConfigureOption.forSession.rawValue)
        return "恢复离线屏 #\(id) 返回 \(commit.rawValue)"
    }

    private func enableOffline(_ id: CGDirectDisplayID) -> String {
        guard let enable = cgsConfigureEnabled else { return "系统不支持恢复停用的显示器" }
        var transaction: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&transaction) == .success, let config = transaction else { return "无法创建显示事务" }
        let result = enable(config, id, true)
        guard result == .success else {
            CGCancelDisplayConfiguration(config)
            return "启用 #\(id) 失败 \(result.rawValue)"
        }
        let commit = CGCompleteDisplayConfiguration(config, .forSession)
        return "提交启用 #\(id) 返回 \(commit.rawValue)"
    }

    func isolateExternalHDMI() -> String {
        let info = inspectDisplays()
        guard let ext = info.onlineExternalID, let internalID = info.internalID,
              CGDisplayIsActive(internalID) != 0 else { return "等待外接屏或内屏上线" }
        if CGDisplayMirrorsDisplay(ext) == internalID { return "HDMI 已保持内屏镜像" }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let cfg = config else { return "无法配置 HDMI 镜像" }
        guard CGConfigureDisplayMirrorOfDisplay(cfg, ext, internalID) == .success else {
            CGCancelDisplayConfiguration(cfg)
            return "系统未接受 HDMI 镜像，保留原布局"
        }
        let result = CGCompleteDisplayConfiguration(cfg, .forSession)
        isExternalIsolated = result == .success
        return isExternalIsolated ? "HDMI 镜像待命，保留视频信号并收起扩展桌面" : "镜像提交失败，保留原布局"
    }

    func activateExternalHDMI(lidOpen: Bool) -> String {
        let info = inspectDisplays(lidOpen: lidOpen)
        if info.layoutReady { return "HDMI 桌面就绪 · \(info.externalResolution)" }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastRequest > 0.32 else { return "正在等待系统提交布局" }
        lastRequest = now

        guard let ext = info.onlineExternalID else {
            guard let id = info.externalIDs.first(where: { $0 == preferredExternal }) ?? info.externalIDs.first else {
                return "等待系统识别外屏"
            }
            return enableOffline(id)
        }

        // End mirroring before measuring the internal display. Its width can
        // change as soon as it leaves the mirror group.
        if info.externalHidden {
            let secondary = CGDisplayMirrorsDisplay(ext) != 0 ? ext : (info.internalID ?? ext)
            let status = configure { CGConfigureDisplayMirrorOfDisplay($0, secondary, kCGNullDirectDisplay) }
            return "解除镜像，返回 \(status.rawValue)"
        }
        let current = CGDisplayCopyDisplayMode(ext)
        if CGDisplayIsActive(ext) == 0 || (current?.pixelWidth ?? 0) < 200 || (current?.pixelHeight ?? 0) < 200 {
            let modes = CGDisplayCopyAllDisplayModes(ext, nil) as? [CGDisplayMode] ?? []
            let usable = modes.filter { $0.isUsableForDesktopGUI() && $0.width >= 640 && $0.height >= 480 }
            let safe = usable.first { $0.width == 1920 && $0.height == 1080 && abs($0.refreshRate - 60) < 2 }
                ?? usable.first { abs($0.refreshRate - 60) < 2 } ?? usable.first
            let status = configure { cfg in
                if let enable = self.cgsConfigureEnabled {
                    let err = enable(cfg, ext, true)
                    guard err == .success else { return err }
                }
                guard let safe else { return self.cgsConfigureEnabled == nil ? .failure : .success }
                return CGConfigureDisplayWithDisplayMode(cfg, ext, safe, nil)
            }
            return "恢复外屏视频模式（可用 \(usable.count) 个），返回 \(status.rawValue)"
        }
        let status = configure { cfg in
            var x: Int32 = 0
            if lidOpen {
                guard let builtIn = info.internalID, CGDisplayIsActive(builtIn) != 0 else { return .failure }
                let err = CGConfigureDisplayOrigin(cfg, builtIn, 0, 0)
                guard err == .success else { return err }
                x = externalLeft ? -Int32(CGDisplayBounds(ext).width) : Int32(CGDisplayBounds(builtIn).width)
            }
            return CGConfigureDisplayOrigin(cfg, ext, x, 0)
        }
        return "排列外接桌面，返回 \(status.rawValue)"
    }

    private func configure(_ changes: (CGDisplayConfigRef) -> CGError) -> CGError {
        var transaction: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&transaction) == .success, let config = transaction else { return .failure }
        let result = changes(config)
        guard result == .success else { CGCancelDisplayConfiguration(config); return result }
        return CGCompleteDisplayConfiguration(config, .forSession)
    }

    func wakeSystemDisplay() {
        var assertionID: IOPMAssertionID = 0
        let reason = "DeskBridge Wake External HDMI" as CFString
        let res = IOPMAssertionDeclareUserActivity(reason, kIOPMUserActiveLocal, &assertionID)
        if res == kIOReturnSuccess {
            if wakeAssertionID != 0 {
                IOPMAssertionRelease(wakeAssertionID)
            }
            wakeAssertionID = assertionID
        }
    }
}
