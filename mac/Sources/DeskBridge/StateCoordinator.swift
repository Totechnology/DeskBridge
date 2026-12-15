import Foundation
import SwiftUI

/// Central 4-state coordinator & telemetry store for DeskBridge macOS v1.7.0.
@MainActor
final class StateCoordinator: ObservableObject {
    private static let dpDefaultsKey = "DeskBridge.dpVCP"
    private static let hdmiDefaultsKey = "DeskBridge.hdmiVCP"
    private static let hdmiOverriddenKey = "DeskBridge.hdmiUserOverridden"

    // Core 4-State Properties
    @Published private(set) var externalLeft = false
    @Published private(set) var macMouse = "检测中"
    @Published private(set) var winMouse = "主机离线"
    @Published private(set) var transferNotice: FileTransferState?
    private var hideNotice: Task<Void, Never>?
    private var mousePoll: Task<Void, Never>?
    private var pendingFiles = [URL]()
    private var sending = false
    @Published private(set) var mapping = ModifierMap()
    func changeKeys(_ values: [Int]) {
        guard ModifierMap.valid(values) else { return }
        mapping = ModifierMap(values)
        input.mapping = mapping
        if !NetworkBridge.isTestMode { UserDefaults.standard.set(values, forKey: "DeskBridge.keys") }
        syncStateToWindows()
    }

    func setLayout(externalLeft left: Bool) {
        if left != externalLeft {
            externalLeft = left
            displayManager.externalLeft = left
            input.externalLeft = left
            stableSince = nil
            if !NetworkBridge.isTestMode {
                UserDefaults.standard.set(left, forKey: "DeskBridge.externalLeft")
                if (pendingMode ?? mode) == .mac && lidOpen {
                    prepareHDMI()
                    for delay in [0.45, 1.1, 2.0] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                            guard let self, self.externalLeft == left, self.lidOpen,
                                  (self.pendingMode ?? self.mode) == .mac else { return }
                            if !self.refreshLayout().layoutReady { self.prepareHDMI() }
                        }
                    }
                }
            }
            addLog("KVM", left ? "外接屏已排在左侧" : "外接屏已排在右侧")
        }
        syncStateToWindows()
    }

    @Published var mode: DisplayMode = .mac
    @Published var lidOpen: Bool = true
    @Published var winOnline: Bool = false
    @Published var focus: FocusHost = .mac

    // Live Hardware & Network Telemetry
    @Published var monitorModelName: String = "外接显示器"
    @Published var winHostName: String = "未连接"
    @Published var winIP: String = "--"
    @Published var rttMs: Double = 0.0
    @Published var lastDDCLatencyMs: Int = 0
    @Published var lastDDCBackend: String = "IOAVService"
    @Published var externalResolution: String = "外接显示器"
    @Published var isHDMIIsolated: Bool = false
    @Published var accessibilityGranted: Bool = false
    @Published var autoFallbackEnabled: Bool = true
    @Published var autoTakeoverOnWinBoot: Bool = true
    @Published var launchAtLoginEnabled: Bool = false
    @Published var clipboardSyncEnabled: Bool = true
    @Published var kvmEnabled: Bool = true {
        didSet {
            if !kvmEnabled { focus = mode == .win ? .win : .mac }
            applyInputRouting()
            syncStateToWindows()
        }
    }
    @Published private(set) var displayStatus = ""
    private var pendingInput: UInt8?
    private var pendingMode: DisplayMode?
    private var localWriteAccepted = false
    private var peerWriteAccepted = false
    private var peerConfirmed = false
    private var lastPeerSource: Int?
    private var stableSince: TimeInterval?
    private var reconcileWork: DispatchWorkItem?
    private var keepMac = false
    private var missingLinkPort: String?
    private var externalOnline = false
    @Published private(set) var macLayoutReady = false
    #if HEADLESS_TEST
    func simulateDisplayPoll(tick: Int, ready: Bool, localWrite: Bool = false) {
        guard pendingMode == .mac, let code = pendingInput else { return }
        macLayoutReady = ready
        if localWrite { localWriteAccepted = true }
        checkMacSwitch(tick: tick, generation: switchGeneration, code: code, now: Double(tick) * 0.5)
    }
    #endif

    // User-configurable DDC/CI VCP 0x60 input codes (persisted + EDID auto-detected)
    @Published var dpInputCode: UInt8 = 15 {
        didSet {
            UserDefaults.standard.set(Int(dpInputCode), forKey: Self.dpDefaultsKey)
        }
    }
    @Published var hdmiInputCode: UInt8 = 17 {
        didSet {
            UserDefaults.standard.set(Int(hdmiInputCode), forKey: Self.hdmiDefaultsKey)
            if !suppressOverrideFlag {
                UserDefaults.standard.set(true, forKey: Self.hdmiOverriddenKey)
            }
        }
    }

    private var suppressOverrideFlag: Bool = false
    private var switchGeneration: UInt64 = 0

    // Live Clipboard, File Transfer, and Event Log
    @Published var clipboard: ClipboardSnapshot = ClipboardSnapshot()
    @Published var fileTransfer: FileTransferState = FileTransferState()
    @Published var logs: [EventLogItem] = []

    // Subsystems
    let ddc = DDCController()
    let lidMonitor = LidMonitor()
    let displayManager = DisplayLayoutManager()
    let network = NetworkBridge()
    let input = InputController()
    let clipboardMgr = ClipboardManager()

    init() {
        if NetworkBridge.isTestMode {
            wireSubsystems()
            #if !HEADLESS_TEST
            network.start()
            #endif
            return
        }
        externalLeft = UserDefaults.standard.bool(forKey: "DeskBridge.externalLeft")
        displayManager.externalLeft = externalLeft
        input.externalLeft = externalLeft
        if !NetworkBridge.isTestMode, let saved = UserDefaults.standard.array(forKey: "DeskBridge.keys") as? [Int] {
            mapping = ModifierMap(saved)
            input.mapping = mapping
        }
        lidOpen = LidMonitor.readLidOpenState()
        accessibilityGranted = InputController.hasAccessibilityPermission()

        let dispInfo = displayManager.inspectDisplays(lidOpen: lidOpen)
        externalOnline = dispInfo.onlineExternalID != nil
        macLayoutReady = dispInfo.layoutReady
        if !macLayoutReady { displayStatus = "Mac 外接桌面未就绪" }
        keepMac = UserDefaults.standard.bool(forKey: "DeskBridge.keepMac")
        externalResolution = dispInfo.externalResolution
        isHDMIIsolated = dispInfo.externalHidden

        // Load saved VCP codes and run instant EDID HDMI port auto-detection
        suppressOverrideFlag = true
        let savedDP = UserDefaults.standard.integer(forKey: Self.dpDefaultsKey)
        if (1...30).contains(savedDP) {
            dpInputCode = UInt8(savedDP)
        }
        let savedHDMI = UserDefaults.standard.integer(forKey: Self.hdmiDefaultsKey)
        if (1...30).contains(savedHDMI) {
            hdmiInputCode = UInt8(savedHDMI)
        }
        let edid = ddc.detectMonitorEDID()
        monitorModelName = edid.modelName
        if let recVCP = edid.recommendedHDMIVCP,
           !UserDefaults.standard.bool(forKey: Self.hdmiOverriddenKey) {
            hdmiInputCode = recVCP
        }
        suppressOverrideFlag = false

        if !LaunchAgentManager.isEnabled {
            _ = LaunchAgentManager.setEnabled(true)
        }
        launchAtLoginEnabled = LaunchAgentManager.isEnabled

        if let port = edid.detectedHDMIPort {
            addLog("SYS", "DeskBridge v1.7.0 已启动 · 识别显示器 \(edid.modelName) 接入 HDMI \(port) (VCP 0x\(String(format: "%02X", hdmiInputCode)))")
        } else {
            addLog("SYS", "DeskBridge v1.7.0 已启动 · 常驻后台 · 开机自启：\(launchAtLoginEnabled ? "已开启" : "未开启")")
        }

        addLog("MAC", dispInfo.diagnostics)
        wireSubsystems()
        startServices()
        mousePoll = Task { [weak self] in
            while !Task.isCancelled {
                let current = await Task.detached(priority: .utility) { MouseInventory.read() }.value
                guard let self else { return }
                if self.macMouse != current {
                    self.macMouse = current
                    self.syncStateToWindows()
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
        if lidOpen && externalOnline && !macLayoutReady && !isHDMIIsolated && !keepMac {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.switchGeneration == 0, self.lidOpen, self.mode == .mac,
                      !self.refreshLayout().layoutReady else { return }
                self.prepareHDMI()
            }
        }
        if keepMac && !macLayoutReady {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self, self.switchGeneration == 0, !self.winOnline else { return }
                self.switchMode(.mac, reason: "恢复上次的 Mac 布局")
            }
        }
    }

    func autoDetectHDMIPort() {
        let edid = ddc.detectMonitorEDID()
        monitorModelName = edid.modelName
        if let rec = edid.recommendedHDMIVCP, let port = edid.detectedHDMIPort {
            suppressOverrideFlag = true
            UserDefaults.standard.set(false, forKey: Self.hdmiOverriddenKey)
            hdmiInputCode = rec
            suppressOverrideFlag = false
            addLog("DDC", "EDID 自动识别：\(edid.modelName) 接入 HDMI \(port) -> VCP \(rec) (0x\(String(format: "%02X", rec)))")
        } else {
            addLog("DDC", "未能从 EDID 解析具体 HDMI 端口号，保持当前 VCP \(hdmiInputCode)", isWarning: true)
        }
    }

    private func wireSubsystems() {
        displayManager.onDisplayReconfigured = { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                guard !NetworkBridge.isTestMode else { return }
                self.reconcileWork?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    let wasOnline = self.externalOnline
                    let wasReady = self.macLayoutReady
                    let info = self.refreshLayout()
                    if self.pendingMode != nil { return }
                    if self.keepMac, info.onlineExternalID != nil,
                       !wasOnline || (!wasReady && info.layoutReady && self.missingLinkPort != nil) {
                        self.missingLinkPort = nil
                        self.switchMode(.mac, reason: "检测到 HDMI 重新连接", automatic: true)
                        return
                    }
                    if self.mode == .mac {
                        if !info.layoutReady {
                            self.displayStatus = "Mac 外接桌面未就绪"
                            if info.onlineExternalID != nil { self.prepareHDMI() }
                        } else if self.displayStatus == "Mac 外接桌面未就绪" {
                            self.displayStatus = "扩展布局就绪，输入源待确认"
                        }
                    } else if !self.keepMac && self.lidOpen && !info.externalHidden && info.onlineExternalID != nil {
                        _ = self.displayManager.isolateExternalHDMI()
                    }
                }
                self.reconcileWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
            }
        }

        lidMonitor.onLidStateChanged = { [weak self] isOpen in
            self?.handleLidChanged(isOpen)
        }

        network.onLog = { [weak self] tag, msg, warn in
            DispatchQueue.main.async {
                self?.addLog(tag, msg, isWarning: warn)
            }
        }

        network.onMouseStatus = { [weak self] status in
            DispatchQueue.main.async {
                guard let self, self.winOnline else { return }
                self.winMouse = status
            }
        }
        network.onKeyMap = { [weak self] values in
            DispatchQueue.main.async { self?.changeKeys(values) }
        }
        network.onLayoutRequest = { [weak self] left in
            DispatchQueue.main.async {
                guard let self, self.winOnline else { return }
                self.setLayout(externalLeft: left)
            }
        }
        network.onPeerConnected = { [weak self] ip, host in
            DispatchQueue.main.async {
                guard let self else { return }
                let wasOffline = !self.winOnline
                self.winOnline = true
                self.winIP = ip
                self.winHostName = host
                if wasOffline {
                    self.winMouse = "等待设备信息"
                    self.addLog("LAN", "Windows 主机上线：\(host) (\(ip) · 2.5GbE)")
                    if self.keepMac {
                        self.switchMode(.mac, reason: "重连后保持手动选择的 Mac 模式")
                    } else if self.autoTakeoverOnWinBoot {
                        self.switchMode(.win, reason: "Windows 启动自动接管外接屏", automatic: true)
                    } else {
                        self.applyInputRouting()
                        self.syncStateToWindows()
                    }
                } else {
                    self.syncStateToWindows()
                }
            }
        }

        network.onPeerDisconnected = { [weak self] reason in
            DispatchQueue.main.async {
                self?.handleWindowsOffline(reason: reason, shouldFallbackMonitor: true)
            }
        }

        network.onShutdownSignal = { [weak self] reason in
            DispatchQueue.main.async {
                self?.setMacPreference(false)
                self?.handleWindowsOffline(reason: reason, shouldFallbackMonitor: true)
            }
        }

        network.onPeerGracefulExit = { [weak self] reason in
            DispatchQueue.main.async {
                // User manually clicked "Exit" on Windows tray icon while still using Windows -> do NOT hijack monitor
                self?.handleWindowsOffline(reason: reason, shouldFallbackMonitor: false)
            }
        }

        network.onSwitchModeRequested = { [weak self] target in
            DispatchQueue.main.async {
                self?.switchMode(target, reason: "Windows 主控台请求切换")
            }
        }

        network.onDDCReportFromPeer = { [weak self] report in
            DispatchQueue.main.async { self?.receiveReport(report) }
        }

        network.onRTTMeasured = { [weak self] rtt in
            DispatchQueue.main.async {
                self?.rttMs = rtt
            }
        }

        network.onFocusChangeFromPeer = { [weak self] target, entryY in
            DispatchQueue.main.async {
                guard let self, target == .mac, self.lidOpen, self.kvmEnabled, self.winOnline,
                      self.mode == .win, self.focus == .win else { return }
                self.focus = .mac
                self.applyInputRouting()
                if !NetworkBridge.isTestMode { self.input.warpCursorToSharedEdge(normalizedY: entryY) }
                self.syncStateToWindows()
                self.addLog("KVM", "键鼠已跨入 Mac 内屏")
            }
        }

        // Use the same serial queue for ownership, warp and injection. A packet
        // queued before a local edge crossing is checked again when delivered.
        network.onRemoteMouseMove = { [weak self] dx, dy in
            DispatchQueue.main.async { self?.input.injectMouseMove(dx: dx, dy: dy) }
        }
        network.onRemoteMouseButton = { [weak self] btn, down in
            DispatchQueue.main.async { self?.input.injectMouseButton(button: btn, isDown: down) }
        }
        network.onRemoteMouseScroll = { [weak self] dx, dy in
            DispatchQueue.main.async { self?.input.injectMouseScroll(dx: dx, dy: dy) }
        }
        network.onRemoteKeyEvent = { [weak self] hid, down, mods in
            DispatchQueue.main.async { self?.input.injectKeyEvent(hidUsage: hid, isDown: down, modifiers: mods) }
        }

        network.onRemoteClipboardText = { [weak self] text in
            DispatchQueue.main.async {
                guard let self, self.clipboardSyncEnabled else { return }
                self.clipboardMgr.applyRemoteText(text)
                let preview = text.replacingOccurrences(of: "\n", with: " ").prefix(42)
                self.clipboard = ClipboardSnapshot(
                    direction: "Win → Mac",
                    summary: "文本 · \(preview)",
                    timestamp: Self.timeNow(),
                    isImage: false
                )
            }
        }

        network.onRemoteClipboardPNG = { [weak self] png in
            DispatchQueue.main.async {
                guard let self, self.clipboardSyncEnabled else { return }
                self.clipboardMgr.applyRemotePNG(png)
                let kb = png.count / 1024
                self.clipboard = ClipboardSnapshot(
                    direction: "Win → Mac",
                    summary: "PNG 图片 · \(kb) KB",
                    timestamp: Self.timeNow(),
                    isImage: true
                )
            }
        }

        network.onFileTransferProgress = { [weak self] ft in
            DispatchQueue.main.async {
                guard let self else { return }
                self.showTransfer(ft)
                if ft.direction == "Mac → Win" && !ft.isActive {
                    self.sending = false
                    self.sendNextFile()
                }
            }
        }

        input.onCrossToWindows = { [weak self] entryY in
            MainActor.assumeIsolated {
                guard let self, self.mode == .win, self.lidOpen, self.winOnline, self.kvmEnabled, self.focus == .mac else { return }
                self.focus = .win
                self.applyInputRouting()
                self.network.sendFocusChange(.win, entryY: entryY)
                self.addLog("KVM", "鼠标跨入 Windows 外接屏，键盘已跟随")
            }
        }
        input.onForwardMouseMove = { [weak self] dx, dy in
            self?.network.sendMouseMove(dx: dx, dy: dy)
        }
        input.onForwardMouseButton = { [weak self] btn, down in
            self?.network.sendMouseButton(button: btn, isDown: down)
        }
        input.onForwardMouseScroll = { [weak self] dx, dy in
            self?.network.sendMouseScroll(dx: dx, dy: dy)
        }
        input.onForwardKey = { [weak self] hid, down, mods in
            self?.network.sendKeyEvent(hidUsage: hid, isDown: down, modifiers: mods)
        }
        input.onGlobalHotkey = { [weak self] action in
            DispatchQueue.main.async {
                guard let self else { return }
                if action == "toggle_mode" {
                    self.switchMode(self.mode == .win ? .mac : .win)
                } else if action == "force_mac" {
                    self.switchMode(.mac)
                }
            }
        }

        clipboardMgr.onLocalTextCopied = { [weak self] text in
            guard let self, self.clipboardSyncEnabled, self.winOnline else { return }
            self.network.sendClipboardText(text)
            let preview = text.replacingOccurrences(of: "\n", with: " ").prefix(42)
            self.clipboard = ClipboardSnapshot(
                direction: "Mac → Win",
                summary: "文本 · \(preview)",
                timestamp: Self.timeNow(),
                isImage: false
            )
        }

        clipboardMgr.onLocalPNGCopied = { [weak self] png in
            guard let self, self.clipboardSyncEnabled, self.winOnline else { return }
            self.network.sendClipboardPNG(png)
            let kb = png.count / 1024
            self.clipboard = ClipboardSnapshot(
                direction: "Mac → Win",
                summary: "PNG 图片 · \(kb) KB",
                timestamp: Self.timeNow(),
                isImage: true
            )
        }
    }

    private func startServices() {
        lidMonitor.start()
        network.start()
        clipboardMgr.start()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.input.stop() }
        }
        if input.start() {
            addLog("KVM", "辅助功能已授权，跨屏与全局快捷键就绪")
        } else {
            accessibilityGranted = false
            addLog("KVM", "尚未授予辅助功能权限（点击顶部提示授权以启用跨屏键鼠）", isWarning: true)
        }
    }

    // MARK: - Mode Switching & 4-State Matrix Enforcement

    private func setMacPreference(_ value: Bool) {
        keepMac = value
        if !NetworkBridge.isTestMode { UserDefaults.standard.set(value, forKey: "DeskBridge.keepMac") }
    }

    func switchMode(_ target: DisplayMode, reason: String = "手动切换", automatic: Bool = false) {
        if target == .win && !winOnline {
            addLog("MODE", "Windows 未在线，已自动保持 Mac 模式", isWarning: true)
            return
        }

        if !automatic { setMacPreference(target == .mac) }
        switchGeneration &+= 1
        let gen = switchGeneration
        ddc.cancelPending()
        pendingMode = target
        localWriteAccepted = false
        peerWriteAccepted = false
        peerConfirmed = false
        lastPeerSource = nil
        stableSince = nil
        let code = target == .win ? dpInputCode : hdmiInputCode
        pendingInput = code
        displayStatus = target == .mac ? "正在恢复 Mac 外接桌面" : "正在切换 DP"
        addLog("DDC", "#\(gen) \(reason) · \(displayStatus) · VCP \(code)")
        if target == .win || !winOnline { commitMode(target) }
        syncStateToWindows()

        if target == .win {
            network.sendDDCRequest(vcp: 0x60, value: code, requestID: gen)
            writeLocal(code, generation: gen)
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                guard let self, self.switchGeneration == gen, self.pendingMode == .win else { return }
                self.finishSwitch(.win, status: "未读回 DP 输入源，请核对屏幕")
            }
            return
        }

        if !NetworkBridge.isTestMode {
            displayManager.wakeSystemDisplay()
            prepareHDMI()
        }
        if !winOnline { writeLocal(code, generation: gen) }
        // An input readback may precede hotplug by several seconds. Do not
        // cancel recovery until WindowServer exposes a usable, stable desktop.
        #if !HEADLESS_TEST
        for tick in 1...28 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(tick) * 0.5) { [weak self] in
                guard let self, self.switchGeneration == gen, self.pendingMode == .mac else { return }
                self.checkMacSwitch(tick: tick, generation: gen, code: code, now: ProcessInfo.processInfo.systemUptime)
            }
        }
        #endif
    }

    @discardableResult
    private func refreshLayout() -> DisplayLayoutManager.DisplaySummary {
        let info = displayManager.inspectDisplays(lidOpen: lidOpen)
        externalOnline = info.onlineExternalID != nil
        macLayoutReady = info.layoutReady
        isHDMIIsolated = info.externalHidden
        externalResolution = info.externalResolution
        return info
    }

    private func prepareHDMI() {
        guard !NetworkBridge.isTestMode else { return }
        let msg = displayManager.activateExternalHDMI(lidOpen: lidOpen)
        let info = refreshLayout()
        if !info.layoutReady, let link = DisplayLayoutManager.videoLink() {
            missingLinkPort = link.rate == "No Link" ? link.port : nil
            addLog("MAC", "\(link.port) · \(link.rate)")
        } else { missingLinkPort = nil }
        addLog("MAC", "\(msg) · \(info.diagnostics)")
    }

    private func checkMacSwitch(tick: Int, generation: UInt64, code: UInt8, now: TimeInterval) {
        if !NetworkBridge.isTestMode { refreshLayout() }
        let conflictingInput = lastPeerSource.map { $0 > 0 && $0 != Int(code) } ?? false
        if macLayoutReady {
            if stableSince == nil { stableSince = now }
            if now - (stableSince ?? now) >= 0.8, peerConfirmed || peerWriteAccepted || (localWriteAccepted && !conflictingInput) {
                finishSwitch(.mac, status: peerConfirmed ? "" : "布局就绪，输入源未读回")
                return
            }
        } else {
            stableSince = nil
            if tick == 6 && !NetworkBridge.isTestMode && lidOpen {
                addLog("MAC", displayManager.recoverSession(lidOpen: lidOpen))
            }
            if tick == 13 && !NetworkBridge.isTestMode && lidOpen && displayManager.inspectDisplays().onlineExternalID == nil {
                addLog("MAC", displayManager.restoreOfflineSlot())
            }
            if [2, 9, 18].contains(tick), !NetworkBridge.isTestMode {
                addLog("MAC", displayManager.reprobe())
            }
            if [1, 3, 5, 7, 11, 14, 16, 20, 23, 26].contains(tick) { prepareHDMI() }
        }
        // Reassert HDMI after link training if the monitor fell back to DP.
        if winOnline && (tick == 1 || ([10, 19].contains(tick) && (!peerConfirmed || !macLayoutReady))) {
            network.sendDDCRequest(vcp: 0x60, value: code, requestID: generation)
        }
        if tick == 6 && !localWriteAccepted && (!peerConfirmed || !macLayoutReady) {
            writeLocal(code, generation: generation)
        }
        guard tick == 28 else { return }
        if !macLayoutReady {
            let status = missingLinkPort.map { "\($0) 视频链路未建立" } ?? (peerConfirmed ? "已选 HDMI，Mac 外屏未上线" : "Mac 外屏未就绪，请检查 HDMI")
            finishSwitch(winOnline ? .win : .mac, status: status, restoreFocus: true, preserveLayout: true)
        } else if now - (stableSince ?? now) < 0.8 {
            finishSwitch(winOnline ? .win : .mac, status: "外屏布局尚未稳定，请重试", restoreFocus: true, preserveLayout: true)
        } else if winOnline && (conflictingInput || (!peerConfirmed && !peerWriteAccepted && !localWriteAccepted)) {
            finishSwitch(.win, status: "切源未确认，保留 Win 控制", restoreFocus: true)
        } else {
            finishSwitch(.mac, status: peerConfirmed ? "" : "布局就绪，输入源未读回")
        }
    }

    private func writeLocal(_ code: UInt8, generation: UInt64) {
        guard !NetworkBridge.isTestMode else { return }
        ddc.setInputSourceAsync(vcpValue: code) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.switchGeneration == generation, self.pendingMode != nil else { return }
                self.localWriteAccepted = self.localWriteAccepted || result.success
                self.lastDDCLatencyMs = result.elapsedMs
                self.lastDDCBackend = result.backend
                self.addLog("DDC", result.detail, isWarning: !result.success)
            }
        }
    }

    private func receiveReport(_ report: DDCReportPayload) {
        guard report.requestID == switchGeneration, let target = pendingMode,
              let code = pendingInput, report.appliedVCP == Int(code) else { return }
        addLog("DDC", "#\(switchGeneration) \(report.beforeVCP) → \(report.afterVCP) · \(report.message)", isWarning: !report.success)
        if target == .mac {
            lastPeerSource = report.afterVCP
            peerConfirmed = report.success && report.afterVCP == Int(code)
            peerWriteAccepted = report.written == true && report.afterVCP < 0
            if report.afterVCP > 0 && !peerConfirmed { localWriteAccepted = false }
            displayStatus = peerConfirmed ? "HDMI 已选，正在验证桌面" : "正在重试 HDMI"
            syncStateToWindows()
            return
        }
        if report.success && report.afterVCP == Int(code) {
            finishSwitch(target, status: "")
        } else if report.afterVCP == Int(target == .mac ? dpInputCode : hdmiInputCode) {
            finishSwitch(target == .mac ? .win : .mac, status: "切换失败，仍在\(target == .mac ? "DP" : "HDMI")", restoreFocus: true)
        } else if report.afterVCP > 0 {
            finishSwitch(mode, status: "输入源不匹配，当前 VCP \(report.afterVCP)", restoreFocus: true)
        } else if report.written == true {
            finishSwitch(target, status: "已写入，输入源未确认")
        } else {
            writeLocal(code, generation: switchGeneration)
        }
    }

    private func commitMode(_ target: DisplayMode) {
        mode = target
        focus = target == .win ? .win : .mac
        applyInputRouting()
    }

    private func finishSwitch(_ target: DisplayMode, status: String, restoreFocus: Bool = false, preserveLayout: Bool = false) {
        pendingInput = nil
        pendingMode = nil
        ddc.cancelPending()
        displayStatus = status
        if mode != target || restoreFocus { commitMode(target) }
        if !status.isEmpty { addLog("DDC", status, isWarning: true) }
        syncStateToWindows()
        if target == .mac && macLayoutReady { addLog("MAC", "外接桌面已验证 · \(externalResolution)") }
        if !NetworkBridge.isTestMode && !preserveLayout && target == .win {
            applyDisplayLayoutForCurrentState()
        }
    }

    func handleLidChanged(_ isOpen: Bool) {
        if lidOpen != isOpen { stableSince = nil }
        lidOpen = isOpen
        if !isOpen {
            focus = (mode == .win) ? .win : .mac
        }
        addLog("LID", isOpen ? "检测到 MacBook 开盖，按「\(mode.title)」调整布局" : "检测到 MacBook 合盖，切换合盖策略")
        applyDisplayLayoutForCurrentState()
        applyInputRouting()
        syncStateToWindows()
    }

    func handleWindowsOffline(reason: String, shouldFallbackMonitor: Bool) {
        let wasOnline = winOnline
        winOnline = false
        winMouse = "主机离线"
        winIP = "--"
        pendingFiles.removeAll()
        rttMs = 0

        guard wasOnline else { return }
        addLog("GUARD", "Windows 已离线（\(reason)）", isWarning: true)

        let requestedMac = pendingMode == .mac
        switchGeneration &+= 1
        ddc.cancelPending()
        pendingInput = nil
        pendingMode = nil
        displayStatus = ""
        focus = .mac
        applyInputRouting()
        if requestedMac || (shouldFallbackMonitor && autoFallbackEnabled && mode == .win) {
            switchMode(.mac, reason: "Windows 离线回切", automatic: true)
        }
    }

    private func applyDisplayLayoutForCurrentState() {
        guard !NetworkBridge.isTestMode else { return }
        switch (pendingMode ?? mode, lidOpen) {
        case (.win, true):
            let msg = displayManager.isolateExternalHDMI()
            isHDMIIsolated = displayManager.isExternalIsolated
            addLog("MAC", msg)
        case (.win, false):
            isHDMIIsolated = false
        case (.mac, true):
            let msg = displayManager.activateExternalHDMI(lidOpen: true)
            isHDMIIsolated = displayManager.isExternalIsolated
            addLog("MAC", msg)
        case (.mac, false):
            let msg = displayManager.activateExternalHDMI(lidOpen: false)
            isHDMIIsolated = displayManager.isExternalIsolated
            addLog("MAC", msg)
        }
        refreshLayout()
    }

    private func applyInputRouting() {
        guard !NetworkBridge.isTestMode else { return }
        let canCross = kvmEnabled && accessibilityGranted && winOnline && mode == .win && lidOpen
        let forwardMacToWin = kvmEnabled && accessibilityGranted && winOnline && mode == .win && focus == .win
        input.updateRouting(
            forwardToWin: forwardMacToWin,
            allowEdgeCrossing: canCross,
            acceptRemote: kvmEnabled && accessibilityGranted && winOnline && focus == .mac
        )
    }

    func syncStateToWindows() {
        guard winOnline else { return }
        network.sendStateSync(mode: mode, lidOpen: lidOpen, focus: focus, kvmEnabled: kvmEnabled && (accessibilityGranted || NetworkBridge.isTestMode), displayStatus: displayStatus, externalLeft: externalLeft, macMouse: macMouse, keyMap: mapping.values)
    }

    func showTransfer(_ state: FileTransferState) {
        fileTransfer = state
        transferNotice = state
        hideNotice?.cancel()
        if !state.isActive {
            hideNotice = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { self?.transferNotice = nil }
            }
        }
    }

    func sendFiles(_ urls: [URL]) {
        guard winOnline, winIP != "--" else {
            showTransfer(FileTransferState(fileName: "Windows 离线", completedText: "请先连接另一台电脑", succeeded: false))
            return
        }
        guard !urls.isEmpty else {
            showTransfer(FileTransferState(fileName: "无法读取文件", completedText: "请拖入本地文件", succeeded: false))
            return
        }
        pendingFiles.append(contentsOf: urls)
        sendNextFile()
    }

    private func sendNextFile() {
        guard !sending, !pendingFiles.isEmpty, winOnline else { return }
        sending = true
        let url = pendingFiles.removeFirst()
        showTransfer(FileTransferState(fileName: url.lastPathComponent, isActive: true,
                                       direction: "Mac → Win", completedText: "正在发送"))
        network.sendFile(url: url, targetIP: winIP)
    }

    func requestAccessibility() {
        InputController.requestAccessibilityPermission()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            self.accessibilityGranted = InputController.hasAccessibilityPermission()
            if self.accessibilityGranted {
                self.accessibilityGranted = self.input.start()
                self.applyInputRouting()
                self.syncStateToWindows()
                self.addLog("KVM", self.accessibilityGranted ? "跨屏键鼠已激活" : "无法启用键鼠监听，请检查辅助功能权限", isWarning: !self.accessibilityGranted)
            }
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        if LaunchAgentManager.setEnabled(enabled) {
            launchAtLoginEnabled = LaunchAgentManager.isEnabled
            addLog("SYS", launchAtLoginEnabled ? "已启用 macOS 开机自启动 (LaunchAgent)" : "已关闭 macOS 开机自启动")
        }
    }

    func testDDC(vcpValue: UInt8, label: String) {
        // Keep desktop layout and KVM consistent with a manual source test.
        if vcpValue == hdmiInputCode || winOnline {
            switchMode(vcpValue == hdmiInputCode ? .mac : .win, reason: "手动测试 " + label)
        } else {
            addLog("DDC", "Windows 未在线，无法验证 DP 输入源", isWarning: true)
        }
    }

    // MARK: - Simplified Menu Bar Label (#5) & Computed Telemetry

    /// Ultra-clean 3-letter menu bar tag ("Win" / "Mac") so notched MacBook menu bars stay uncluttered.
    var menuBarLabel: String {
        mode == .win ? "Win" : "Mac"
    }

    var heroTitle: String {
        if !displayStatus.isEmpty { return displayStatus }
        if mode == .mac && !macLayoutReady { return "Mac 外接桌面未就绪" }
        switch (mode, lidOpen) {
        case (.win, true): return "当前运行态：Win 模式 · DP 1.4 正在输出"
        case (.win, false): return "当前运行态：Win 模式 · DP 1.4 独占输出"
        case (.mac, true): return winOnline ? "当前运行态：Mac 模式 · HDMI 双屏扩展" : "Mac 模式 · HDMI 双屏扩展（Win 未开机）"
        case (.mac, false): return "当前运行态：Mac 模式 · HDMI 唯一主屏"
        }
    }

    var stateBadgeText: String {
        if pendingMode != nil { return "切换中" }
        if mode == .mac && !macLayoutReady { return "等待外屏" }
        switch (mode, lidOpen) {
        case (.win, true): return "开盖 · 双屏跨边协同"
        case (.win, false): return "合盖 · 边缘锁定"
        case (.mac, true): return "开盖 · 原生双屏"
        case (.mac, false): return "合盖 · 主屏模式"
        }
    }

    var heroDescription: String {
        if pendingMode == .mac { return "正在检测外接显示器并解除镜像。只有系统确认桌面可用后才会完成切换。" }
        if mode == .mac && !macLayoutReady || keepMac && !macLayoutReady {
            if missingLinkPort == "USB-C" { return "Mac 已识别显示器，但 USB-C 转接端没有视频信号。请重新连接 Mac 端转接线，再点击「切换至 Mac 模式」。" }
            return "请检查 HDMI 连接，重新插拔后点击「切换至 Mac 模式」重试。"
        }
        if !displayStatus.isEmpty { return "请核对屏幕实际输入源，可再次点击目标模式重试。" }
        switch (mode, lidOpen) {
        case (.win, true):
            return "外接屏由 Windows 通过 DP 1.4 驱动；MacBook 内屏独立运行，HDMI 镜像待命，窗口保留在内屏。"
        case (.win, false):
            return "MacBook 已合盖，桌面仅保留 Windows 外接屏。鼠标锁定在 Windows 屏内，跨屏已暂停；Win 关机时自动免掀盖切回 Mac。"
        case (.mac, true):
            return "外接屏通过 HDMI 显示 macOS，与内屏组成原生扩展桌面；Win 在线时共用键鼠、剪贴板与桌面快传照常可用。"
        case (.mac, false):
            return "MacBook 合盖下，外接显示器通过 HDMI 成为 Mac 唯一的活动主显示器。"
        }
    }

    var focusDisplayText: String {
        if focus == .win { return "Windows 外接屏" }
        return lidOpen ? "MacBook 内屏" : "Mac 外接主屏"
    }

    func addLog(_ tag: String, _ message: String, isWarning: Bool = false) {
        if !NetworkBridge.isTestMode && ["MAC", "DDC", "LID", "GUARD"].contains(tag) {
            DisplayLog.append("[\(Self.timeNow())] \(tag) \(message)")
        }
        logs.insert(EventLogItem(tag: tag, message: message, isWarning: isWarning), at: 0)
        if logs.count > 40 {
            logs.removeLast(logs.count - 40)
        }
    }

    private static func timeNow() -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: Date())
    }
}

private enum DisplayLog {
    static let queue = DispatchQueue(label: "com.deskbridge.displaylog")
    static func append(_ text: String) {
        queue.async {
            let fm = FileManager.default
            let dir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DeskBridge")
            let file = dir.appendingPathComponent("display.log")
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                var data = (try? Data(contentsOf: file)) ?? Data()
                if data.count > 512 * 1024 { data = Data() }
                data.append(Data((text + "\n").utf8))
                try data.write(to: file, options: .atomic)
            } catch { NSLog("DeskBridge display log: %@", error.localizedDescription) }
        }
    }
}
