import Foundation
import IOKit.hid

// Only enumerate HID metadata. Do not open or seize input devices.
enum MouseInventory {
    static func kind(transport: String, product: String, builtIn: Bool) -> String? {
        let bus = transport.lowercased()
        let name = product.lowercased()
        guard !builtIn, !["trackpad", "touchpad", "touch pad", "触控板", "virtual", "digitizer", "keyboard", "触摸板"].contains(where: name.contains),
              !["spi", "i2c", "virtual"].contains(bus) else { return nil }
        if bus.contains("bluetooth") || bus == "ble" { return "蓝牙" }
        if name.contains("2.4g") || name.contains("2.4 g") || name.contains("unifying") || name.contains("logi bolt") {
            return "2.4G 接收器"
        }
        if ["receiver", "dongle", "接收器", "wireless", "无线"].contains(where: name.contains) {
            return "无线接收器"
        }
        if bus == "usb" {
            if name.contains("wired") || name.contains("有线") || name.contains("cable") { return "有线 USB" }
            return "USB · 类型未确认"
        }
        return "连接方式未知"
    }

    static func read() -> String {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, ["DeviceUsagePage": 1, "DeviceUsage": 2] as CFDictionary)
        guard let snapshot = IOHIDManagerCopyDevices(manager) else { return "未连接" }
        guard let devices = snapshot as? Set<IOHIDDevice> else { return "检测失败" }
        var kinds = Set<String>()
        for d in devices {
            func get(_ key: String) -> Any? { IOHIDDeviceGetProperty(d, key as CFString) }
            guard IOHIDDeviceConformsTo(d, 1, 2), !IOHIDDeviceConformsTo(d, 13, 5),
                  !IOHIDDeviceConformsTo(d, 1, 5), !IOHIDDeviceConformsTo(d, 1, 4),
                  (get("VirtualHIDevice") as? Bool) != true else { continue }
            if let label = kind(transport: get("Transport") as? String ?? "",
                                product: get("Product") as? String ?? "",
                                builtIn: get("Built-In") as? Bool ?? false) { kinds.insert(label) }
        }
        return kinds.isEmpty ? "未连接" : kinds.sorted().joined(separator: " / ")
    }
}
