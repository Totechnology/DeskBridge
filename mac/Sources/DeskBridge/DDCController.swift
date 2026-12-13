import Foundation
import IOKit
import Darwin

/// Apple Silicon DDC/CI controller via IOAVService (I2C over HDMI/DP) + instant cached EDID port auto-detection.
final class DDCController: @unchecked Sendable {
    struct SwitchResult: Sendable {
        let success: Bool
        let elapsedMs: Int
        let backend: String
        let detail: String
    }

    struct MonitorEDIDInfo: Sendable {
        let modelName: String
        let detectedHDMIPort: Int?      // 1 = HDMI 1, 2 = HDMI 2, etc. (from CEA-861 VSDB physical address)
        let recommendedHDMIVCP: UInt8?  // 17 (0x11) for HDMI 1, 18 (0x12) for HDMI 2, etc.
    }

    // Dynamic function pointers for Apple Silicon IOAVService private IOKit APIs
    private typealias IOAVServiceCreateFn = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias IOAVServiceCreateWithServiceFn = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias IOAVServiceWriteI2CFn = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutablePointer<UInt8>, UInt32) -> IOReturn
    private typealias IOAVServiceCopyEDIDFn = @convention(c) (CFTypeRef, UnsafeMutablePointer<Unmanaged<CFData>?>) -> IOReturn

    private let ioavCreate: IOAVServiceCreateFn?
    private let ioavCreateWithService: IOAVServiceCreateWithServiceFn?
    private let ioavWriteI2C: IOAVServiceWriteI2CFn?
    private let ioavCopyEDID: IOAVServiceCopyEDIDFn?
    private let i2cQueue = DispatchQueue(label: "com.deskbridge.ddc.i2c", qos: .userInitiated)

    init() {
        let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
        if let handle {
            ioavCreate = dlsym(handle, "IOAVServiceCreate").map { unsafeBitCast($0, to: IOAVServiceCreateFn.self) }
            ioavCreateWithService = dlsym(handle, "IOAVServiceCreateWithService").map { unsafeBitCast($0, to: IOAVServiceCreateWithServiceFn.self) }
            ioavWriteI2C = dlsym(handle, "IOAVServiceWriteI2C").map { unsafeBitCast($0, to: IOAVServiceWriteI2CFn.self) }
            ioavCopyEDID = dlsym(handle, "IOAVServiceCopyEDID").map { unsafeBitCast($0, to: IOAVServiceCopyEDIDFn.self) }
        } else {
            ioavCreate = nil
            ioavCreateWithService = nil
            ioavWriteI2C = nil
            ioavCopyEDID = nil
        }
    }

    // IOAVServiceCopyEDID may fail while DP is selected. The registry still
    // holds the last EDID for the connected display on Apple Silicon.
    func detectMonitorEDID() -> MonitorEDIDInfo {
        var fallback = MonitorEDIDInfo(modelName: "外接显示器", detectedHDMIPort: nil, recommendedHDMIVCP: nil)
        if let copy = ioavCopyEDID {
            for service in discoverAVServices() {
                var ref: Unmanaged<CFData>?
                guard copy(service, &ref) == KERN_SUCCESS, let data = ref?.takeRetainedValue(),
                      let parsed = Self.parseEDID(data as Data) else { continue }
                if parsed.detectedHDMIPort != nil { return parsed }
                fallback = parsed
            }
        }
        var iterator: io_iterator_t = 0
        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOPortTransportStateDisplayPort"), &iterator) == KERN_SUCCESS {
            defer { IOObjectRelease(iterator) }
            while case let node = IOIteratorNext(iterator), node != 0 {
                defer { IOObjectRelease(node) }
                if let data = IORegistryEntryCreateCFProperty(node, "EDID" as CFString, nil, 0)?.takeRetainedValue() as? Data,
                   let parsed = Self.parseEDID(data) {
                    if parsed.detectedHDMIPort != nil { return parsed }
                    fallback = parsed
                }
            }
        }
        return fallback
    }

    static func parseEDID(_ data: Data) -> MonitorEDIDInfo? {
        let bytes = Array(data)
        guard bytes.count >= 128, bytes.prefix(8).elementsEqual([0,255,255,255,255,255,255,0]),
              bytes.prefix(128).reduce(UInt8(0), &+) == 0 else { return nil }
        var name = "外接显示器"
        for off in [54,72,90,108] where bytes[off...off+3].elementsEqual([0,0,0,0xfc]) {
            if let text = String(bytes: bytes[off+5..<off+18], encoding: .ascii)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { name = text }
        }
        // Only accept a direct HDMI physical address in a CTA vendor block.
        for index in 0..<min(Int(bytes[126]), bytes.count / 128 - 1) {
            let base = (1 + index) * 128
            guard bytes[base] == 2, bytes[base..<base+128].reduce(UInt8(0), &+) == 0 else { continue }
            let end = base + min(127, Int(bytes[base+2]))
            var i = base + 4
            while i < end {
                let size = Int(bytes[i] & 31)
                guard i + size < end else { break }
                if bytes[i] >> 5 == 3, size >= 5, bytes[i+1...i+3].elementsEqual([3,12,0]),
                   bytes[i+4] & 15 == 0, bytes[i+5] == 0 {
                    let port = Int(bytes[i+4] >> 4)
                    if (1...4).contains(port) {
                        return MonitorEDIDInfo(modelName: name, detectedHDMIPort: port, recommendedHDMIVCP: UInt8(16+port))
                    }
                }
                i += size + 1
            }
        }
        return MonitorEDIDInfo(modelName: name, detectedHDMIPort: nil, recommendedHDMIVCP: nil)
    }

    private let workLock = NSLock()
    private var workID: UInt64 = 0
    func cancelPending() {
        workLock.withLock { workID &+= 1 }
    }

    /// Asynchronous non-blocking DDC switch so inactive-port I2C timeouts NEVER block @MainActor.
    func setInputSourceAsync(vcpValue: UInt8, completion: @escaping @Sendable (SwitchResult) -> Void) {
        let ticket = workLock.withLock { workID }
        i2cQueue.async { [weak self] in
            guard let self, self.workLock.withLock({ self.workID == ticket }) else { return }
            let res = self.setInputSource(vcpValue: vcpValue)
            completion(res)
        }
    }

    /// Writes VCP 0x60 (Input Source Select) to the external monitor.
    /// Typical values: DP1 = 15 (0x0F), DP2 = 16 (0x10), HDMI1 = 17 (0x11), HDMI2 = 18 (0x12).
    func setInputSource(vcpValue: UInt8) -> SwitchResult {
        let start = CFAbsoluteTimeGetCurrent()

        // 1. Try native Apple Silicon IOAVService I2C first
        if let writeFn = ioavWriteI2C {
            let services = discoverAVServices()
            if !services.isEmpty {
                var anySucceeded = false
                for service in services {
                    if writeVCP(service: service, writeFn: writeFn, vcpCode: 0x60, value: UInt16(vcpValue)) {
                        anySucceeded = true
                    }
                }
                if anySucceeded {
                    let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
                    return SwitchResult(
                        success: true,
                        elapsedMs: max(1, ms),
                        backend: "IOAVService",
                        detail: String(format: "VCP 0x60 -> 0x%02X (%d)", vcpValue, vcpValue)
                    )
                }
            }
        }

        // 2. Fallback to `m1ddc` CLI if installed via Homebrew
        if let m1ddcPath = findM1DDC() {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: m1ddcPath)
            proc.arguments = ["set", "input", "\(vcpValue)"]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            do {
                try proc.run()
                proc.waitUntilExit()
                let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
                if proc.terminationStatus == 0 {
                    return SwitchResult(
                        success: true,
                        elapsedMs: max(1, ms),
                        backend: "m1ddc",
                        detail: String(format: "m1ddc set input %d", vcpValue)
                    )
                }
            } catch {
                // Fall through to failure report
            }
        }

        let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
        return SwitchResult(
            success: false,
            elapsedMs: max(1, ms),
            backend: "IOAVService",
            detail: "Mac HDMI 未响应，请检查显示器的 DDC/CI 开关"
        )
    }

    private func discoverAVServices() -> [CFTypeRef] {
        var result: [CFTypeRef] = []

        var iterator: io_iterator_t = 0
        if let matching = IOServiceMatching("DCPAVServiceProxy") {
            let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
            if kr == KERN_SUCCESS {
                defer { IOObjectRelease(iterator) }
                while true {
                    let service = IOIteratorNext(iterator)
                    if service == 0 { break }
                    defer { IOObjectRelease(service) }

                    if let locationRef = IORegistryEntryCreateCFProperty(service, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String,
                       locationRef == "Embedded" {
                        continue
                    }

                    if let createWith = ioavCreateWithService,
                       let av = createWith(kCFAllocatorDefault, service)?.takeRetainedValue() {
                        result.append(av)
                    }
                }
            }
        }

        if result.isEmpty, let createDefault = ioavCreate, let av = createDefault(kCFAllocatorDefault)?.takeRetainedValue() {
            result.append(av)
        }

        return result
    }

    private func writeVCP(service: CFTypeRef, writeFn: IOAVServiceWriteI2CFn, vcpCode: UInt8, value: UInt16) -> Bool {
        let highByte = UInt8((value >> 8) & 0xFF)
        let lowByte = UInt8(value & 0xFF)
        var packet: [UInt8] = [0x84, 0x03, vcpCode, highByte, lowByte, 0x00]
        var checksum: UInt8 = 0x6E ^ 0x51
        for i in 0..<5 {
            checksum ^= packet[i]
        }
        packet[5] = checksum

        // Single attempt if first call returns NotResponding (avoids doubling 9s timeout on inactive HDMI)
        let kr1 = packet.withUnsafeMutableBufferPointer { buf -> IOReturn in
            guard let base = buf.baseAddress else { return kIOReturnBadArgument }
            return writeFn(service, 0x37, 0x51, base, UInt32(buf.count))
        }
        if kr1 != KERN_SUCCESS {
            return false
        }
        return true
    }

    private func findM1DDC() -> String? {
        let candidates = ["/opt/homebrew/bin/m1ddc", "/usr/local/bin/m1ddc"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
