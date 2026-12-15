import Foundation
import CoreGraphics

@main
struct CoreChecks {
    static func checkEDID() {
        var edid = Data(repeating: 0, count: 256)
        edid[1...6] = Data(repeating: 255, count: 6)
        edid[126] = 1
        edid[127] = 5
        edid[128...137] = Data([2,3,10,0,0x65,3,12,0,0x20,0])
        edid[255] = 0 &- edid[128..<255].reduce(UInt8(0), &+)
        precondition(DDCController.parseEDID(edid)?.recommendedHDMIVCP == 18)
        edid[132] = 0x64
        edid[255] &+= 1
        precondition(DDCController.parseEDID(edid)?.recommendedHDMIVCP == nil)
        precondition(DDCController.parseEDID(Data([0])) == nil)
        print("PASS EDID, malformed and truncated extensions")
    }

    static func checkAutomaticDrop() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        for bad in ["", ".", "..", "/", "a\0b"] {
            precondition((try? NetworkBridge.createDesktopFile(dir: folder, fileName: bad)) == nil)
        }
        let (first, a) = try NetworkBridge.createDesktopFile(dir: folder, fileName: "../资料.txt")
        let (second, b) = try NetworkBridge.createDesktopFile(dir: folder, fileName: "资料.txt")
        try a.write(contentsOf: Data([1,2,3]))
        try a.close()
        try b.close()
        precondition(first.path == folder.appendingPathComponent("资料.txt").path)
        precondition(second.path == folder.appendingPathComponent("资料 (1).txt").path)
        precondition((try? Data(contentsOf: first)) == Data([1,2,3]))
        precondition((try? Data(contentsOf: second)) == Data())
        print("PASS automatic desktop files, simultaneous duplicates, empty files and invalid paths")
    }

    static func checkDesktopAndMouse() {
        for left in [true, false] {
            for ext in [true, false] {
                let sign: CGFloat = ext == left ? 1 : -1
                func drag(_ dx: CGFloat) -> ScreenDrag {
                    ScreenDrag(external: ext, externalLeft: left, dx: sign * dx, span: 160)
                }
                precondition(drag(-30).offset == 0 && !drag(79).swap && drag(80).swap)
                precondition(drag(300).offset == sign * 160 && drag(300).swap)
            }
        }
        print("PASS both monitors in both positions, center threshold and drag bounds")
        let main = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let ext = CGRect(x: 1512, y: 0, width: 1920, height: 1080)
        func ready(_ frame: CGRect?, open: Bool = true, mirror: Bool = false, active: Bool = true, pixels: CGSize = ext.size) -> Bool {
            DisplayLayoutManager.layoutIsReady(lidOpen: open, internalFrame: open ? main : nil,
                externalFrame: frame, active: active, mirrored: mirror, pixelSize: pixels)
        }
        precondition(!ready(ext, pixels: CGSize(width: 1, height: 1)))
        precondition(ready(ext) && !ready(nil) && !ready(ext, mirror: true))
        precondition(!ready(ext, active: false) && !ready(ext, pixels: .zero))
        precondition(!ready(ext.offsetBy(dx: 10, dy: 0)) && !ready(ext, open: false))
        precondition(ready(CGRect(origin: .zero, size: ext.size), open: false))
        let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        precondition(!ready(left))
        precondition(DisplayLayoutManager.layoutIsReady(lidOpen: true, internalFrame: main, externalFrame: left,
            active: true, mirrored: false, pixelSize: left.size, externalLeft: true))
        precondition(InputController.crosses(main, x: 0, dx: -2, left: true))
        precondition(!InputController.crosses(main, x: 0, dx: 2, left: true))
        precondition(!InputController.crosses(main, x: 1511, dx: 2, left: true))
        precondition(InputController.crosses(main, x: 1511, dx: 2, left: false))
        precondition(MouseInventory.kind(transport: "Bluetooth Low Energy", product: "Mouse", builtIn: false) == "蓝牙")
        precondition(MouseInventory.kind(transport: "USB", product: "Mouse 2.4 GHz", builtIn: false) == "2.4G 接收器")
        precondition(MouseInventory.kind(transport: "USB", product: "Wired Mouse", builtIn: false) == "有线 USB")
        precondition(MouseInventory.kind(transport: "USB", product: "Mouse", builtIn: false) == "USB · 类型未确认")
        precondition(MouseInventory.kind(transport: "Bluetooth", product: "Trackpad", builtIn: false) == nil)
        precondition(MouseInventory.kind(transport: "SPI", product: "Mouse", builtIn: true) == nil)
        precondition(NetworkBridge.acknowledged(Data([6]), sent: 0, size: 0))
        precondition(!NetworkBridge.acknowledged(nil, sent: 5, size: 5))
        precondition(!NetworkBridge.acknowledged(Data([6]), sent: 2, size: 5))
        precondition(!NetworkBridge.acknowledged(Data([7]), sent: 5, size: 5))
        print("PASS reversed desktop, bidirectional edges, mouse transport and file receipts")
        print("PASS open and closed layouts, mirror, inactive, missing signal, offset")
        var mouse = RemotePointer()
        precondition(mouse.change(0, down: true) && !mouse.change(0, down: true))
        precondition(mouse.dragging && mouse.motion.0 == .leftMouseDragged)
        precondition(mouse.change(1, down: true) && mouse.motion.0 == .rightMouseDragged)
        precondition(mouse.change(1, down: false) && mouse.motion.0 == .leftMouseDragged)
        let screens = [main, ext]
        for i in 1...200 {
            let pt = mouse.advance(from: mouse.position ?? CGPoint(x: 1500, y: 0), dx: 1, dy: 1, screens: screens)
            precondition(pt == CGPoint(x: 1500 + i, y: i) && mouse.motion.0 == .leftMouseDragged)
        }
        print("PASS 200 continuous drag samples across screens")
        let start = CGPoint(x: 1510, y: 70)
        precondition(mouse.advance(from: start, dx: 15, dy: 9, screens: screens) == CGPoint(x: 1525, y: 79))
        precondition(mouse.advance(from: start, dx: -500, dy: 1000, screens: screens) == CGPoint(x: 1010, y: 981))
        precondition(mouse.change(0, down: false) && !mouse.dragging && mouse.motion.0 == .mouseMoved)
        precondition(!mouse.change(0, down: false) && !mouse.change(5, down: true))
        precondition(mouse.change(2, down: true) && mouse.motion.0 == .otherMouseDragged)
        precondition(mouse.change(2, down: false) && !mouse.dragging)
        print("PASS drag ownership, duplicate events, button release, multi-display bounds")
    }

    static func checkWindowsFrames() throws {
        let path = ProcessInfo.processInfo.environment["DESKBRIDGE_WIRE_FIXTURE"]!
        let stream = try Data(contentsOf: URL(fileURLWithPath: path))
        for size in [1, 13, stream.count] {
            let receiver = NetworkBridge()
            var seen = [String]()
            receiver.onMouseStatus = { seen.append($0) }
            receiver.onLayoutRequest = { seen.append($0 ? "left" : "right") }
            receiver.onPeerConnected = { _, host in seen.append(host) }
            receiver.onFocusChangeFromPeer = { host, y in
                precondition(host == .mac && y == 0.25)
                seen.append("focus")
            }
            receiver.onRemoteMouseButton = { button, down in
                precondition(button == 0)
                seen.append(down ? "down" : "up")
            }
            receiver.onRemoteMouseMove = { dx, dy in
                precondition(dx == -389 && dy == 276)
                seen.append("move")
            }
            receiver.onRemoteKeyEvent = { hid, down, mods in
                precondition(hid == 4 && mods == (down ? 3 : 0))
                seen.append(down ? "keyDown" : "keyUp")
            }
            receiver.onRemoteClipboardText = { text in seen.append(text) }
            receiver.onDDCReportFromPeer = { report in
                precondition(report.requestID == 4294967297 && report.written == true && report.success)
                precondition(report.beforeVCP == 15 && report.afterVCP == 18 && report.appliedVCP == 18)
                seen.append(report.message)
            }
            for offset in stride(from: 0, to: stream.count, by: size) {
                receiver.consume(stream.subdata(in: offset..<min(stream.count, offset + size)))
            }
            precondition(seen == ["WIN-TEST", "focus", "down", "move", "up", "keyDown", "keyUp", "跨屏 🍎 测试", "HDMI", "2.4G 接收器", "left"])
        }
        print("PASS Go to Swift wire format, fragmented and combined frames, drag, keys, Unicode, 64-bit DDC ID")
    }

    @MainActor static func main() async throws {
        precondition(NetworkBridge.isTestMode)
        checkEDID()
        checkDesktopAndMouse()
        try checkAutomaticDrop()
        try checkWindowsFrames()
        let original = ModifierMap()
        precondition(original.key(226) == 227 && original.key(231) == 230)
        precondition(original.flags(6) == 10 && original.flags(9) == 5)
        precondition(original.key(224) == 224 && original.key(229) == 229)
        precondition(original.key(6) == 6)
        var count = 0
        for a in 0...3 { for b in 0...3 { for c in 0...3 { for d in 0...3 {
            let v = [a,b,c,d]
            if !ModifierMap.valid(v) { continue }
            count += 1
            let map = ModifierMap(v)
            for key in UInt16(224)...231 {
                precondition(map.key(map.key(key), inverse: true) == key)
                precondition(map.key(key) / 4 == key / 4)
                precondition(map.flags(ModifierMap.bit(key)) == ModifierMap.bit(map.key(key)))
            }
            for f in UInt8(0)...15 { precondition(map.flags(map.flags(f), inverse: true) == f) }
        }}}}
        precondition(count == 24)
        print("PASS all 24 modifier permutations, left/right and 16 flag combinations")
        let input = InputController()
        input.updateRouting(forwardToWin: false, allowEdgeCrossing: false, acceptRemote: true)
        var events: [(CGEventType,Int64,CGEventFlags)] = []
        input.keyObserver = { events.append(($0.type, $0.getIntegerValueField(.keyboardEventKeycode), $0.flags)) }
        input.injectKeyEvent(hidUsage: 226, isDown: true, modifiers: 4)
        input.injectKeyEvent(hidUsage: 225, isDown: true, modifiers: 6)
        input.injectKeyEvent(hidUsage: 6, isDown: true, modifiers: 0)
        precondition(events.count == 3 && events[0].0 == .flagsChanged && events[0].1 == 55)
        precondition(events[2].0 == .keyDown && events[2].1 == 8 && events[2].2.contains([.maskCommand, .maskShift]))
        input.mapping = ModifierMap([0,1,2,3])
        input.updateRouting(forwardToWin: false, allowEdgeCrossing: false, acceptRemote: false)
        precondition(events.count == 6 && events[3].0 == .keyUp && events[5].1 == 55 && events[5].2.isEmpty)
        input.updateRouting(forwardToWin: false, allowEdgeCrossing: false, acceptRemote: true)
        input.injectKeyEvent(hidUsage: 226, isDown: true, modifiers: 4)
        precondition(events.last?.1 == 58 && events.last?.2.contains(.maskAlternate) == true)
        input.stop()
        print("PASS native CGEvent Alt+Shift+C, held mapping, focus loss, release and remap without posting")
        let app = StateCoordinator()
        app.sendFiles([URL(fileURLWithPath: "/test")])
        precondition(app.fileTransfer.succeeded == false && !app.fileTransfer.isActive)
        let net = app.network
        func receive(_ type: UInt8, _ text: String) async throws {
            let payload = Data(text.utf8)
            var length = UInt32(payload.count).bigEndian
            let frame = Data(bytes: &length, count: 4) + Data([type]) + payload
            for byte in frame { net.consume(Data([byte])) }
            try await Task.sleep(for: .milliseconds(10))
        }
        try await receive(1, #"{"role":"win","host":"TEST","version":"1.7.0"}"#)
        precondition(app.winOnline && app.mode == .win && app.focus == .win)
        print("PASS fragmented HELLO & automatic takeover")
        try await receive(11, "\u{3}\u{1}\u{0}\u{2}")
        precondition(app.input.mapping.values == [3,1,0,2])
        try await receive(11, "\u{3}\u{1}\u{0}\u{0}")
        precondition(app.mapping.values == [3,1,0,2])
        app.changeKeys(ModifierMap.defaults)
        precondition(app.input.mapping == original)
        print("PASS Windows mapping request, malformed input and Mac reset")
        try await receive(9, "\u{1}")
        try await receive(10, "蓝牙")
        precondition(app.externalLeft && app.input.externalLeft && app.displayManager.externalLeft && app.winMouse == "蓝牙")
        try await receive(9, "\u{2}")
        try await receive(10, "bad\ninput")
        precondition(app.externalLeft && app.winMouse == "蓝牙")
        app.setLayout(externalLeft: false)
        precondition(!app.externalLeft && !app.input.externalLeft && !app.displayManager.externalLeft)
        try await receive(10, "未连接")
        precondition(app.winOnline && app.winMouse == "未连接")
        print("PASS remote layout, mouse disconnect, invalid frames, offline send and local layout")
        try await receive(5, #"{"focus":"mac","entryY":0.2}"#)
        precondition(app.focus == .mac)
        app.input.onCrossToWindows?(0.45)
        precondition(app.focus == .win)
        app.kvmEnabled = false
        try await receive(5, #"{"focus":"mac","entryY":0.5}"#)
        precondition(app.focus == .win)
        app.kvmEnabled = true
        app.handleLidChanged(false)
        try await receive(5, #"{"focus":"mac","entryY":0.5}"#)
        precondition(app.focus == .win)
        app.handleLidChanged(true)
        print("PASS both focus directions, KVM off & lid closed")
        try await receive(8, "mac")
        precondition(app.mode == .win && app.focus == .win)
        try await receive(0x31, #"{"requestID":1,"success":true,"beforeVCP":15,"afterVCP":17,"appliedVCP":17,"message":"stale"}"#)
        precondition(app.mode == .win)
        try await receive(0x31, #"{"requestID":2,"success":false,"beforeVCP":15,"afterVCP":15,"appliedVCP":17,"message":"ignored"}"#)
        precondition(app.mode == .win && app.stateBadgeText == "切换中")
        for t in 1...28 { app.simulateDisplayPoll(tick: t, ready: true) }
        precondition(app.mode == .win && app.focus == .win && app.displayStatus.contains("保留"))
        try await receive(8, "mac")
        try await receive(0x31, #"{"requestID":3,"success":true,"beforeVCP":15,"afterVCP":17,"appliedVCP":17,"message":"ok"}"#)
        for t in 1...5 {
            app.simulateDisplayPoll(tick: t, ready: t != 3)
            precondition(app.mode == .win && app.focus == .win)
        }
        app.simulateDisplayPoll(tick: 6, ready: true)
        precondition(app.mode == .mac && app.focus == .mac && app.displayStatus.isEmpty)
        try await receive(5, #"{"focus":"mac","entryY":0.1}"#)
        precondition(app.mode == .mac)
        print("PASS stale reports, DP failure rollback & verified HDMI")
        try await receive(8,"win")
        try await receive(0x31, #"{"requestID":4,"success":false,"written":true,"beforeVCP":17,"afterVCP":-1,"appliedVCP":15,"message":"unknown"}"#)
        precondition(app.mode == .win && app.displayStatus.contains("未确认"))
        try await receive(8,"mac")
        try await receive(0x31, #"{"requestID":5,"success":false,"written":false,"beforeVCP":-1,"afterVCP":-1,"appliedVCP":17,"message":"unreachable"}"#)
        for t in 1...28 { app.simulateDisplayPoll(tick: t, ready: true) }
        precondition(app.mode == .win && app.focus == .win && app.displayStatus.contains("保留"))
        print("PASS timeout without accepted DDC writes keeps Windows control")
        try await receive(8,"mac")
        try await receive(0x31, #"{"requestID":6,"success":true,"beforeVCP":15,"afterVCP":17,"appliedVCP":17,"message":"ok"}"#)
        for t in 1...28 { app.simulateDisplayPoll(tick: t, ready: false) }
        precondition(app.mode == .win && app.focus == .win && app.displayStatus.contains("未上线"))
        try await receive(8,"mac")
        try await receive(0x31, #"{"requestID":7,"success":true,"beforeVCP":15,"afterVCP":17,"appliedVCP":17,"message":"ok"}"#)
        for t in 1...28 { app.simulateDisplayPoll(tick: t, ready: t == 28) }
        precondition(app.mode == .win && app.displayStatus.contains("未稳定"))
        try await receive(8,"mac")
        try await receive(0x31, #"{"requestID":8,"success":false,"beforeVCP":15,"afterVCP":18,"appliedVCP":17,"message":"other HDMI"}"#)
        for t in 1...28 { app.simulateDisplayPoll(tick: t, ready: true, localWrite: t == 7) }
        precondition(app.mode == .win && app.displayStatus.contains("保留"))
        print("PASS missing desktop, last-tick hotplug and conflicting input retain Windows control")
        try await receive(8,"mac")
        try await receive(0x31, #"{"requestID":9,"success":false,"written":true,"beforeVCP":15,"afterVCP":-1,"appliedVCP":17,"message":"no AUX"}"#)
        for t in 1...3 { app.simulateDisplayPoll(tick: t, ready: true) }
        precondition(app.mode == .mac && app.displayStatus.contains("未读回"))
        app.handleWindowsOffline(reason:"exit",shouldFallbackMonitor:false)
        try await receive(1, #"{"role":"win","host":"TEST","version":"1.7.0"}"#)
        precondition(app.winOnline && app.mode == .mac && app.focus == .mac)
        print("PASS accepted but unreadable HDMI, manual Mac preference on reconnect")
        try await receive(8, "win")
        app.handleWindowsOffline(reason:"exit",shouldFallbackMonitor:false)
        precondition(!app.winOnline && app.winMouse == "主机离线" && app.mode == .win && app.focus == .mac)
        try await receive(1, #"{"role":"win","host":"TEST","version":"1.7.0"}"#)
        try await receive(6,"")
        precondition(!app.winOnline && app.mode == .mac && app.focus == .mac)
        print("PASS unknown source, tray exit, reconnect & shutdown")
    }
}
