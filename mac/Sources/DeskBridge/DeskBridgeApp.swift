import SwiftUI
import AppKit

final class DeskBridgeAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Stay resident in the menu bar; if launched with --background (from LaunchAgent), stay unobtrusive
        let isBackground = ProcessInfo.processInfo.arguments.contains("--background")
        if isBackground {
            NSApp.setActivationPolicy(.accessory)
            for win in NSApp.windows {
                win.close()
            }
        } else {
            NSApp.setActivationPolicy(.regular)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Never quit when user closes the Mission Control window; keep running in Menu Bar!
        NSApp.setActivationPolicy(.accessory)
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NSApp.setActivationPolicy(.regular)
        return true
    }
}

@main
struct DeskBridgeApp: App {
    @NSApplicationDelegateAdaptor(DeskBridgeAppDelegate.self) private var appDelegate
    @StateObject private var coordinator = StateCoordinator()

    var body: some Scene {
        Window("DeskBridge 1.7.0 — 硬件主控台", id: "main-console") {
            MissionControlView(coordinator: coordinator)
                .frame(minWidth: 960, minHeight: 680)
        }
        .defaultSize(width: 1080, height: 740)

        MenuBarExtra {
            MenuBarPopoverView(coordinator: coordinator)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: coordinator.mode == .win ? "display" : "laptopcomputer")
                Text(coordinator.menuBarLabel)
            }
        }
        .menuBarExtraStyle(.window)
    }
}
