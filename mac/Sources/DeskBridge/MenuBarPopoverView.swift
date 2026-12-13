import SwiftUI
import UniformTypeIdentifiers

struct MenuBarPopoverView: View {
    @ObservedObject var coordinator: StateCoordinator
    @Environment(\.openWindow) private var openWindow


    private var accentColor: Color {
        coordinator.mode == .win ? Color(red: 0.22, green: 0.74, blue: 0.97) : Color(red: 0.51, green: 0.55, blue: 0.97)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 1. Live Status Hero Banner
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Circle()
                        .fill(coordinator.winOnline ? accentColor : .orange)
                        .frame(width: 8, height: 8)
                    Text(coordinator.displayStatus.isEmpty ? coordinator.mode.title + " · " + coordinator.mode.shortPortLabel : coordinator.displayStatus)
                        .font(.system(size: 13, weight: .bold))
                    Spacer()
                    Text(coordinator.winOnline ? String(format: "%.2f ms", coordinator.rttMs) : "Win 离线")
                        .font(.system(size: 11, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                Text("屏盖：\(coordinator.lidOpen ? "开盖" : "合盖") · 焦点：\(coordinator.focusDisplayText)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .background(accentColor.opacity(0.1))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(accentColor.opacity(0.35), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10))

            // 2. Mode Switcher
            HStack(spacing: 6) {
                modeButton(target: .win, subtitle: "DP 1.4")
                modeButton(target: .mac, subtitle: "HDMI 2.1")
            }
            .padding(4)
            .background(Color.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            // 3. Explicit Status Rows
            VStack(spacing: 0) {
                statusRow(title: "Mac 鼠标", value: coordinator.macMouse)
                statusRow(title: "Windows 鼠标", value: coordinator.winMouse)
                statusRow(title: "屏幕布局", value: layoutSummary)
                Divider()
                statusRow(
                    title: "外设焦点",
                    value: coordinator.winOnline && coordinator.kvmEnabled && coordinator.accessibilityGranted ? coordinator.focus.displayName : "独立控制",
                    valueColor: accentColor
                )
                Divider()
                statusRow(
                    title: "HDMI 桌面",
                    value: coordinator.isHDMIIsolated ? "已收起扩展桌面" : (coordinator.macLayoutReady ? "已激活显示" : "等待外屏"),
                    valueColor: .green
                )
                Divider()
                statusRow(
                    title: "关机自动回切",
                    value: coordinator.autoFallbackEnabled ? (coordinator.winOnline ? "守护中（心跳正常）" : "已触发回切") : "已暂停",
                    valueColor: coordinator.autoFallbackEnabled ? .green : .secondary
                )
            }
            .background(Color.primary.opacity(0.04))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.1), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            // 4. 2.5G File Dropzone & Clipboard Preview
            VStack(spacing: 4) {
                Text(coordinator.fileTransfer.isActive ? "传输中：\(coordinator.fileTransfer.fileName) (\(coordinator.fileTransfer.completedText))" : "拖入文件，自动保存到 Windows 桌面")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(accentColor)
                    .lineLimit(1)
                Text("剪贴板：\(coordinator.clipboard.summary)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(10)
            .background(accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))

            // 5. Footer Actions
            HStack {
                Text("Win: \(coordinator.winIP)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("打开主控台 ↗") {
                    NSApp.setActivationPolicy(.regular)
                    openWindow(id: "main-console")
                    NSApp.activate(ignoringOtherApps: true)
                }
                .buttonStyle(.link)
                .font(.system(size: 11, weight: .medium))

                Button("退出") {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.leading, 8)
            }
        }
        .padding(14)
        .frame(width: 380)
        .modifier(TransferOverlay(coordinator: coordinator))
    }

    private func modeButton(target: DisplayMode, subtitle: String) -> some View {
        let isActive = coordinator.mode == target
        let disabled = (target == .win && !coordinator.winOnline)
        return Button {
            coordinator.switchMode(target, reason: "菜单栏切换")
        } label: {
            VStack(spacing: 2) {
                Text(target.title)
                    .font(.system(size: 12, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 10, design: .monospaced))
                    .opacity(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(isActive ? (target == .win ? Color.blue : Color.indigo) : Color.clear)
            .foregroundStyle(isActive ? Color.white : (disabled ? Color.secondary.opacity(0.45) : Color.primary))
            .clipShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func statusRow(title: String, value: String, valueColor: Color = .primary) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(valueColor)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private var layoutSummary: String {
        if coordinator.mode == .mac && !coordinator.macLayoutReady { return "等待外屏" }
        switch (coordinator.mode, coordinator.lidOpen) {
        case (.win, true): return coordinator.externalLeft ? "Win 外接屏 ⇄ Mac 内屏" : "Mac 内屏 ⇄ Win 外接屏"
        case (.win, false): return "Mac 合盖 ✕ Win 独占屏"
        case (.mac, true): return coordinator.externalLeft ? "Mac 扩展屏 ⇄ Mac 内屏" : "Mac 内屏 ⇄ Mac 扩展屏"
        case (.mac, false): return "Mac 合盖 → 外接唯一主屏"
        }
    }

}
