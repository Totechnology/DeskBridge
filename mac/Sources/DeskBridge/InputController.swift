import Foundation
import CoreGraphics
import ApplicationServices
import AppKit
import Darwin

/// A mouse-down owns subsequent motion until its matching up. Keep the
/// commanded position because posted events can lag behind the incoming FIFO.
struct RemotePointer {
    private(set) var held: [UInt8] = []
    var position: CGPoint?
    var dragging: Bool { !held.isEmpty }
    var motion: (CGEventType, CGMouseButton) {
        switch held.last {
        case 0: return (.leftMouseDragged, .left)
        case 1: return (.rightMouseDragged, .right)
        case 2: return (.otherMouseDragged, .center)
        default: return (.mouseMoved, .left)
        }
    }
    mutating func change(_ button: UInt8, down: Bool) -> Bool {
        guard button <= 2, held.contains(button) != down else { return false }
        if down { held.append(button) } else { held.removeAll { $0 == button } }
        return true
    }
    mutating func advance(from current: CGPoint, dx: Int32, dy: Int32, screens: [CGRect]) -> CGPoint? {
        let proposed = CGPoint(x: current.x + CGFloat(dx), y: current.y + CGFloat(dy))
        // Avoid dead space under a shorter display in an extended layout.
        let candidates = screens.filter { !$0.isEmpty }.map { rect in
            CGPoint(x: min(rect.maxX - 1, max(rect.minX, proposed.x)),
                    y: min(rect.maxY - 1, max(rect.minY, proposed.y)))
        }
        func distance(_ p: CGPoint) -> CGFloat { hypot(p.x - proposed.x, p.y - proposed.y) }
        position = candidates.min { distance($0) < distance($1) }
        return position
    }
}

/// Handles macOS KVM input capture (CGEventTap) and remote input injection (CGEvent).
/// Routing and remote injection run on the main run loop alongside the event tap.
final class InputController: @unchecked Sendable {
    private static let injectedEventMagic: Int64 = 0x4442_5247 // "DBRG"

    // SkyLight private symbols for background cursor hiding
    private typealias CGSDefaultConnectionFn = @convention(c) () -> UInt32
    private typealias CGSSetConnectionPropertyFn = @convention(c) (UInt32, UInt32, CFString, CFTypeRef) -> CGError

    var externalLeft = false
    static func crosses(_ bounds: CGRect, x: CGFloat, dx: Int64, left: Bool) -> Bool {
        left ? dx < 0 && x <= bounds.minX + 1 : dx > 0 && x >= bounds.maxX - 2
    }
    private var pointer = RemotePointer()
    private lazy var remoteSource = CGEventSource(stateID: .privateState)
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    private let lock = NSLock()
    private var forwardToWin: Bool = false
    private var allowEdgeCrossing: Bool = false
    private var acceptRemote = false
    private var cursorHidden: Bool = false
    private var lastTransitionTime: CFAbsoluteTime = 0

    var onCrossToWindows: ((Double) -> Void)?
    var onForwardMouseMove: ((Int32, Int32) -> Void)?
    var onForwardMouseButton: ((UInt8, Bool) -> Void)?
    var onForwardMouseScroll: ((Int32, Int32) -> Void)?
    var onForwardKey: ((UInt16, Bool, UInt8) -> Void)?
    var onGlobalHotkey: ((String) -> Void)?

    init() {
        if !NetworkBridge.isTestMode { enableBackgroundCursorControl() }
    }

    private func enableBackgroundCursorControl() {
        guard let sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let connSym = dlsym(sl, "_CGSDefaultConnection"),
              let setPropSym = dlsym(sl, "CGSSetConnectionProperty") else {
            return
        }
        let getConn = unsafeBitCast(connSym, to: CGSDefaultConnectionFn.self)
        let setProp = unsafeBitCast(setPropSym, to: CGSSetConnectionPropertyFn.self)
        let cid = getConn()
        _ = setProp(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }

    static func hasAccessibilityPermission() -> Bool {
        AXIsProcessTrusted()
    }

    static func requestAccessibilityPermission() {
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    private static func parkPoint() -> CGPoint {
        let b = CGDisplayBounds(CGMainDisplayID())
        return CGPoint(x: b.maxX - 6, y: b.midY)
    }

    var mapping = ModifierMap()
    private var incoming = Set<UInt16>()
    private var outgoing = Set<UInt16>()
    private var receiveMap = ModifierMap()
    private var sendMap = ModifierMap()
    private var remoteFlags: CGEventFlags = []
    private func releaseKeys() {
        for h in incoming.sorted() { injectKeyEvent(hidUsage: h, isDown: false, modifiers: 0) }
        incoming.removeAll()
        remoteFlags = []
        for h in outgoing.sorted() { onForwardKey?(sendMap.key(h, inverse: true), false, 0) }
        outgoing.removeAll()
    }

    func updateRouting(forwardToWin: Bool, allowEdgeCrossing: Bool, acceptRemote: Bool) {
        let forwardToWin = forwardToWin && eventTap != nil
        if (self.forwardToWin && !forwardToWin) || (self.acceptRemote && (!acceptRemote || forwardToWin)) { releaseKeys() }
        if self.acceptRemote && (!acceptRemote || forwardToWin) {
            for button in pointer.held { injectMouseButton(button: button, isDown: false) }
            pointer = RemotePointer()
        }
        lock.lock()
        let wasForwarding = self.forwardToWin
        self.forwardToWin = forwardToWin
        self.allowEdgeCrossing = allowEdgeCrossing
        self.acceptRemote = acceptRemote && !forwardToWin
        let needHide = forwardToWin && !cursorHidden
        let needShow = !forwardToWin && cursorHidden
        if needHide { cursorHidden = true }
        if needShow { cursorHidden = false }
        if forwardToWin != wasForwarding {
            lastTransitionTime = CFAbsoluteTimeGetCurrent()
        }
        lock.unlock()

        if forwardToWin && !wasForwarding {
            let pt = Self.parkPoint()
            CGAssociateMouseAndMouseCursorPosition(0)
            CGWarpMouseCursorPosition(pt)
        } else if !forwardToWin && wasForwarding {
            CGAssociateMouseAndMouseCursorPosition(1)
        }

        if needHide {
            CGDisplayHideCursor(CGMainDisplayID())
        } else if needShow {
            CGDisplayShowCursor(CGMainDisplayID())
        }
    }

    @discardableResult
    func start() -> Bool {
        guard Self.hasAccessibilityPermission() else { return false }
        guard eventTap == nil else { return true }

        let types: [CGEventType] = [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
            .otherMouseDown, .otherMouseUp, .scrollWheel, .keyDown, .keyUp, .flagsChanged
        ]
        var mask: CGEventMask = 0
        for t in types {
            mask |= (CGEventMask(1) << t.rawValue)
        }

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        func createTap(_ location: CGEventTapLocation) -> CFMachPort? {
            CGEvent.tapCreate(
            tap: location,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let ctrl = Unmanaged<InputController>.fromOpaque(refcon).takeUnretainedValue()
                return ctrl.handleTapEvent(type: type, event: event)
            },
            userInfo: refcon
            )
        }
        guard let tap = createTap(.cghidEventTap) ?? createTap(.cgSessionEventTap) else { return false }

        eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        updateRouting(forwardToWin: false, allowEdgeCrossing: false, acceptRemote: false)
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            eventTap = nil
        }
    }

    private func handleTapEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
            if forwardToWin { CGAssociateMouseAndMouseCursorPosition(0) }
            return Unmanaged.passUnretained(event)
        }

        // Ignore synthetic events injected by ourselves from Windows peripherals!
        if event.getIntegerValueField(.eventSourceUserData) == Self.injectedEventMagic {
            let release = type == .leftMouseUp || type == .rightMouseUp || type == .otherMouseUp || type == .keyUp || type == .flagsChanged
            return (acceptRemote || release) ? Unmanaged.passUnretained(event) : nil
        }

        // Global Hotkeys: Cmd+Shift+S (toggle mode), Cmd+Shift+M (force Mac)
        if type == .keyDown {
            let flags = event.flags
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            if flags.contains([.maskCommand, .maskShift]) {
                if keyCode == 0x01 { // S
                    onGlobalHotkey?("toggle_mode")
                    return nil
                } else if keyCode == 0x2E { // M
                    onGlobalHotkey?("force_mac")
                    return nil
                }
            }
        }

        lock.lock()
        let forwarding = forwardToWin
        let canCross = allowEdgeCrossing
        let sinceTransition = CFAbsoluteTimeGetCurrent() - lastTransitionTime
        lock.unlock()

        // Currently controlling Windows: forward deltas & strictly lock Mac hardware cursor in place!
        if forwarding {
            switch type {
            case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
                let dx = Int32(event.getIntegerValueField(.mouseEventDeltaX))
                let dy = Int32(event.getIntegerValueField(.mouseEventDeltaY))
                if dx != 0 || dy != 0 {
                    onForwardMouseMove?(dx, dy)
                }
                // Re-enforce cursor park & disassociation if WindowServer drifted it
                let park = Self.parkPoint()
                let loc = event.location
                if abs(loc.x - park.x) > 3 || abs(loc.y - park.y) > 3 {
                    CGAssociateMouseAndMouseCursorPosition(0)
                    CGWarpMouseCursorPosition(park)
                }
                return nil
            case .leftMouseDown:
                onForwardMouseButton?(0, true)
                return nil
            case .leftMouseUp:
                onForwardMouseButton?(0, false)
                return nil
            case .rightMouseDown:
                onForwardMouseButton?(1, true)
                return nil
            case .rightMouseUp:
                onForwardMouseButton?(1, false)
                return nil
            case .otherMouseDown:
                onForwardMouseButton?(2, true)
                return nil
            case .otherMouseUp:
                onForwardMouseButton?(2, false)
                return nil
            case .scrollWheel:
                let dy = Int32(event.getIntegerValueField(.scrollWheelEventDeltaAxis1))
                let dx = Int32(event.getIntegerValueField(.scrollWheelEventDeltaAxis2))
                onForwardMouseScroll?(dx, dy)
                return nil
            case .keyDown, .keyUp, .flagsChanged:
                let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
                if let hid = HIDKeyMap.macToHID[keyCode] {
                    let mods = encodeModifiers(event.flags)
                    let bit = ModifierMap.bit(hid)
                    if type == .flagsChanged && bit == 0 { return Unmanaged.passUnretained(event) }
                    let down = type == .flagsChanged ? (mods & bit != 0 && !outgoing.contains(hid)) : type == .keyDown
                    if outgoing.isEmpty { sendMap = mapping }
                    if down { outgoing.insert(hid) } else { outgoing.remove(hid) }
                    onForwardKey?(sendMap.key(hid, inverse: true), down, sendMap.flags(mods, inverse: true))
                }
                return nil
            default:
                return nil
            }
        }

        if type == .mouseMoved && !pointer.dragging { pointer.position = nil }
        // Controlling Mac: detect right-edge crossing onto Windows external monitor
        if canCross, !pointer.dragging, sinceTransition > 0.14, type == .mouseMoved {
            let loc = event.location
            let dx = event.getIntegerValueField(.mouseEventDeltaX)
            let mainBounds = CGDisplayBounds(CGMainDisplayID())
            if Self.crosses(mainBounds, x: loc.x, dx: dx, left: externalLeft) {
                let normalizedY = min(1.0, max(0.0, Double((loc.y - mainBounds.minY) / max(1, mainBounds.height))))
                // Synchronously engage forwarding & lock Mac cursor immediately so zero trailing frames leak on Mac!
                onCrossToWindows?(normalizedY)
                return nil
            }
        }

        return Unmanaged.passUnretained(event)
    }

    // MARK: - Inject Remote Windows Input into macOS

    func warpCursorToSharedEdge(normalizedY: Double) {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        let pt = CGPoint(x: externalLeft ? bounds.minX + 10 : bounds.maxX - 10, y: bounds.minY + CGFloat(min(1, max(0, normalizedY))) * max(0, bounds.height - 1))
        CGAssociateMouseAndMouseCursorPosition(1)
        CGWarpMouseCursorPosition(pt)
        pointer.position = pt
    }

    func injectMouseMove(dx: Int32, dy: Int32) {
        lock.lock()
        let forwarding = forwardToWin
        let canCross = allowEdgeCrossing
        let sinceTransition = CFAbsoluteTimeGetCurrent() - lastTransitionTime
        lock.unlock()

        // STRICT ISOLATION: Never move Mac cursor while focus is on Windows!
        guard acceptRemote && !forwarding else { return }

        let current = pointer.position ?? CGEvent(source: nil)?.location ?? .zero
        let main = CGDisplayBounds(CGMainDisplayID())
        let screens = canCross ? [main] : NSScreen.screens.compactMap { screen -> CGRect? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return CGDisplayBounds(number.uint32Value)
        }
        guard let target = pointer.advance(from: current, dx: dx, dy: dy, screens: screens) else { return }
        if canCross && !pointer.dragging && sinceTransition > 0.14 && Self.crosses(main, x: target.x, dx: Int64(dx), left: externalLeft) {
            onCrossToWindows?(Double((target.y - main.minY) / max(1, main.height)))
            return
        }

        let (type, button) = pointer.motion
        // Posting the drag itself moves the cursor. Warping before each drag
        // skips AppKit's intermediate tracking positions.
        postMouse(type, button, at: target, dx: Int64(target.x - current.x), dy: Int64(target.y - current.y))
    }

    private func postMouse(_ type: CGEventType, _ button: CGMouseButton, at point: CGPoint,
                           dx: Int64 = 0, dy: Int64 = 0) {
        guard let ev = CGEvent(mouseEventSource: remoteSource, mouseType: type,
                               mouseCursorPosition: point, mouseButton: button) else { return }
        ev.setIntegerValueField(.eventSourceUserData, value: Self.injectedEventMagic)
        ev.flags.formUnion(remoteFlags)
        ev.setIntegerValueField(.mouseEventDeltaX, value: dx)
        ev.setIntegerValueField(.mouseEventDeltaY, value: dy)
        if type != .mouseMoved { ev.setIntegerValueField(.mouseEventClickState, value: 1) }
        ev.post(tap: .cghidEventTap)
    }

    func injectMouseButton(button: UInt8, isDown: Bool) {
        guard acceptRemote, !forwardToWin, pointer.change(button, down: isDown) else { return }
        let current = pointer.position ?? CGEvent(source: nil)?.location ?? .zero
        pointer.position = current
        switch button {
        case 1: postMouse(isDown ? .rightMouseDown : .rightMouseUp, .right, at: current)
        case 2: postMouse(isDown ? .otherMouseDown : .otherMouseUp, .center, at: current)
        default: postMouse(isDown ? .leftMouseDown : .leftMouseUp, .left, at: current)
        }
    }

    func injectMouseScroll(dx: Int32, dy: Int32) {
        lock.lock()
        let forwarding = forwardToWin
        lock.unlock()
        guard acceptRemote && !forwarding else { return }

        if let ev = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) {
            ev.setIntegerValueField(.eventSourceUserData, value: Self.injectedEventMagic)
            ev.flags.formUnion(remoteFlags)
            ev.post(tap: .cghidEventTap)
        }
    }

    #if HEADLESS_TEST
    var keyObserver: ((CGEvent) -> Void)?
    #endif
    func injectKeyEvent(hidUsage: UInt16, isDown: Bool, modifiers: UInt8) {
        lock.lock()
        let forwarding = forwardToWin
        lock.unlock()
        guard acceptRemote && !forwarding else { return }

        if incoming.isEmpty { receiveMap = mapping }
        let mapped = receiveMap.key(hidUsage)
        guard let macCode = HIDKeyMap.hidToMac[mapped] else { return }
        if isDown { incoming.insert(hidUsage) } else { incoming.remove(hidUsage) }
        let held = incoming.reduce(UInt8(0)) { $0 | ModifierMap.bit($1) }
        let modifiers = receiveMap.flags(held | (modifiers & ~ModifierMap.bit(hidUsage)))
        if let ev = CGEvent(keyboardEventSource: nil, virtualKey: macCode, keyDown: isDown) {
            ev.setIntegerValueField(.eventSourceUserData, value: Self.injectedEventMagic)
            var flags: CGEventFlags = []
            if modifiers & 0x01 != 0 { flags.insert(.maskControl) }
            if modifiers & 0x02 != 0 { flags.insert(.maskShift) }
            if modifiers & 0x04 != 0 { flags.insert(.maskAlternate) }
            if modifiers & 0x08 != 0 { flags.insert(.maskCommand) }
            if ModifierMap.bit(mapped) != 0 { ev.type = .flagsChanged }
            remoteFlags = flags
            ev.flags = flags
            #if HEADLESS_TEST
            keyObserver?(ev)
            #else
            ev.post(tap: .cghidEventTap)
            #endif
        }
    }

    private func encodeModifiers(_ flags: CGEventFlags) -> UInt8 {
        var m: UInt8 = 0
        if flags.contains(.maskControl) { m |= 0x01 }
        if flags.contains(.maskShift) { m |= 0x02 }
        if flags.contains(.maskAlternate) { m |= 0x04 }
        if flags.contains(.maskCommand) { m |= 0x08 }
        return m
    }
}
