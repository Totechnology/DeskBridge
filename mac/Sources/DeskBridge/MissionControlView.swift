import SwiftUI
import UniformTypeIdentifiers
import AppKit

struct MissionControlView: View {
    @ObservedObject var coordinator: StateCoordinator
    @State private var selectedSection: SidebarSection = .overview

    private var modeAccent: Color {
        coordinator.mode == .win
            ? Color(red: 0.22, green: 0.74, blue: 0.97)
            : Color(red: 0.51, green: 0.55, blue: 0.97)
    }

    var body: some View {
        NavigationSplitView {
            sidebarView
                .navigationSplitViewColumnWidth(min: 220, ideal: 245, max: 280)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !coordinator.accessibilityGranted {
                        accessibilityBanner
                    }

                    switch selectedSection {
                    case .overview:
                        overviewContent
                    case .display:
                        displaySettingsContent
                    case .kvm:
                        kvmSettingsContent
                    case .sync:
                        syncSettingsContent
                    case .watchdog:
                        watchdogLogContent
                    }
                }
                .padding(20)
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .toolbar {
                ToolbarItemGroup(placement: .automatic) {
                    topPill(
                        text: coordinator.mode == .win ? "外接屏: DP 1.4" : "外接屏: HDMI 2.1",
                        color: modeAccent
                    )
                    topPill(
                        text: coordinator.winOnline ? String(format: "2.5GbE · %.2fms", coordinator.rttMs) : "2.5GbE · Win 离线",
                        color: coordinator.winOnline ? .green : .orange
                    )
                    topPill(
                        text: coordinator.lidOpen ? "屏盖: 开盖" : "屏盖: 合盖",
                        color: .secondary
                    )
                }
            }
        }
        .modifier(TransferOverlay(coordinator: coordinator))
    }

    // MARK: - Sidebar

    private var sidebarView: some View {
        VStack(alignment: .leading, spacing: 14) {
            List(SidebarSection.allCases, selection: $selectedSection) { section in
                Label(section.rawValue, systemImage: section.symbol)
                    .tag(section)
            }
            .listStyle(.sidebar)

            Divider()
                .padding(.horizontal, 12)

            VStack(alignment: .leading, spacing: 8) {
                Text("节点在线状态")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)

                hostCard(
                    name: "MacBook (本机主控)",
                    status: "运行中",
                    statusColor: .green,
                    line1: "HDMI 2.1 · \(coordinator.lidOpen ? "开盖" : "合盖")",
                    line2: "鼠标 · " + coordinator.macMouse
                )

                hostCard(
                    name: coordinator.winOnline ? coordinator.winHostName : "Windows 主机",
                    status: coordinator.winOnline ? "在线" : "离线",
                    statusColor: coordinator.winOnline ? .green : .orange,
                    line1: "\(coordinator.winIP) · DP 1.4",
                    line2: "鼠标 · " + coordinator.winMouse
                )
            }
            .padding(.horizontal, 12)

            VStack(spacing: 4) {
                HStack {
                    Text("切换显示模式")
                    Spacer()
                    Text("⌘⇧S").font(.system(size: 11, design: .monospaced))
                }
                HStack {
                    Text("强制回切 Mac")
                    Spacer()
                    Text("⌘⇧M").font(.system(size: 11, design: .monospaced))
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(10)
            .background(Color.primary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
    }

    private func hostCard(name: String, status: String, statusColor: Color, line1: String, line2: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(name)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                HStack(spacing: 4) {
                    Circle().fill(statusColor).frame(width: 6, height: 6)
                    Text(status)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(statusColor)
                }
            }
            Text(line1)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
            Text(line2)
                .font(.system(size: 11))
                .foregroundStyle(.primary.opacity(0.85))
                .lineLimit(1)
        }
        .padding(9)
        .background(Color.primary.opacity(0.04))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.1), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 9))
    }

    // MARK: - Accessibility Banner

    private var accessibilityBanner: some View {
        HStack {
            Image(systemName: "exclamationmark.shield.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("需要授予「辅助功能」权限以启用键鼠跨屏和全局快捷键")
                    .font(.system(size: 12, weight: .semibold))
                Text("系统设置 → 隐私与安全性 → 辅助功能 → 勾选 DeskBridge")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("立即授权") {
                coordinator.requestAccessibility()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(12)
        .background(Color.orange.opacity(0.12))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.orange.opacity(0.35), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Overview Content (Pro Mission Control)

    private var overviewContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            heroStatusBanner

            // Mode Switch Control Strip
            HStack(spacing: 10) {
                Button {
                    coordinator.switchMode(.win, reason: "主控台切换")
                } label: {
                    HStack {
                        Image(systemName: "pc")
                        Text("切换至 Win 模式 (DP 1.4)")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .tint(coordinator.mode == .win ? .blue : .gray.opacity(0.35))
                .disabled(!coordinator.winOnline)

                Button {
                    coordinator.switchMode(.mac, reason: "主控台切换")
                } label: {
                    HStack {
                        Image(systemName: "laptopcomputer")
                        Text("切换至 Mac 模式 (HDMI 2.1)")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .tint(coordinator.mode == .mac ? .indigo : .gray.opacity(0.35))
            }

            // Middle: Desk Topology + Physical Peripherals
            HStack(alignment: .center, spacing: 14) {
                topologyCard
                    .frame(maxWidth: .infinity)
                peripheralRoutingCard
                    .frame(width: 310)
            }

            // Bottom: Clipboard & 2.5G File Transfer + Live Event Log
            HStack(alignment: .top, spacing: 14) {
                clipboardAndFileCard
                    .frame(maxWidth: .infinity)
                liveEventLogCard
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var heroStatusBanner: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(coordinator.winOnline ? modeAccent : .orange)
                            .frame(width: 10, height: 10)
                        Text(coordinator.heroTitle)
                            .font(.system(size: 16, weight: .bold))
                        Text(coordinator.stateBadgeText)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(modeAccent.opacity(0.18))
                            .foregroundStyle(modeAccent)
                            .clipShape(Capsule())
                    }
                    Text(coordinator.heroDescription)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("当前键鼠输入焦点")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text(coordinator.focusDisplayText)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(coordinator.focus == .win ? Color(red: 0.22, green: 0.74, blue: 0.97) : Color(red: 0.51, green: 0.55, blue: 0.97))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.1), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            Divider()

            HStack(spacing: 10) {
                telemetryTile(
                    title: "显示器信号源 (DDC)",
                    value: coordinator.mode == .win
                        ? String(format: "DP 1.4 (VCP 0x%02X)", coordinator.dpInputCode)
                        : String(format: "HDMI 2.1 (VCP 0x%02X)", coordinator.hdmiInputCode)
                )
                telemetryTile(
                    title: "Mac HDMI 桌面",
                    value: coordinator.isHDMIIsolated ? "已收起扩展桌面" : (coordinator.macLayoutReady ? "已激活显示" : "等待外屏"),
                    accent: .green
                )
                telemetryTile(
                    title: "2.5G 链路 & 心跳",
                    value: coordinator.winOnline ? String(format: "2.5GbE · %.2f ms", coordinator.rttMs) : "等待 Win 上线"
                )
                telemetryTile(
                    title: "关机自动回切守护",
                    value: coordinator.autoFallbackEnabled ? "监听中 · 随时切 HDMI" : "已关闭",
                    accent: coordinator.autoFallbackEnabled ? .green : .secondary
                )
            }
        }
        .padding(16)
        .background(modeAccent.opacity(0.08))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(modeAccent.opacity(0.35), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private func telemetryTile(title: String, value: String, accent: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(accent)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.08), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Desk Topology Card

    private var topologyCard: some View {
        ScreenArrangement(externalLeft: coordinator.externalLeft,
                          lidOpen: coordinator.lidOpen,
                          windows: coordinator.mode == .win,
                          online: coordinator.winOnline,
                          ready: coordinator.macLayoutReady,
                          resolution: coordinator.externalResolution) { left in
            coordinator.setLayout(externalLeft: left)
        }
    }

    // MARK: - Physical Peripherals Routing Card

    private var peripheralRoutingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("鼠标连接")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(coordinator.winOnline && coordinator.kvmEnabled && coordinator.accessibilityGranted ? "焦点 · " + coordinator.focus.displayName : "独立控制")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background((coordinator.winOnline ? Color.green : Color.secondary).opacity(0.15))
                    .foregroundStyle(coordinator.winOnline ? .green : .secondary)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }

            peripheralRow(name: "Mac", detail: "本机", target: coordinator.macMouse, active: coordinator.macMouse != "未连接")
            peripheralRow(name: "Windows", detail: coordinator.winOnline ? "在线" : "离线", target: coordinator.winMouse,
                          active: coordinator.winOnline && coordinator.winMouse != "未连接")
            Text("接收器在线不代表鼠标已开机。无法区分有线与无线时会标为未确认。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.1), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func peripheralRow(name: String, detail: String, target: String, active: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 12, weight: .medium))
                Text(detail).font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Spacer()
            Text(target)
                .font(.system(size: 11, design: .monospaced))
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(active ? modeAccent.opacity(0.15) : Color.primary.opacity(0.06))
                .foregroundStyle(active ? modeAccent : .secondary)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .padding(8)
        .background(Color.primary.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Clipboard & 2.5G File Transfer Card

    private var clipboardAndFileCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("双向剪贴板 & 2.5G 文件快传")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("选择文件发送") {
                    pickAndSendFile()
                }
                .controlSize(.small)
                .disabled(!coordinator.winOnline)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("共享剪贴板 (\(coordinator.clipboard.direction))")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(coordinator.clipboard.timestamp)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Text(coordinator.clipboard.summary)
                    .font(.system(size: 11, design: .monospaced))
                    .lineLimit(1)
            }
            .padding(9)
            .background(Color.primary.opacity(0.03))
            .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(coordinator.fileTransfer.fileName)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                    Spacer()
                    Text(coordinator.fileTransfer.completedText)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(modeAccent)
                }
                ProgressView(value: coordinator.fileTransfer.progress)
                    .tint(modeAccent)
            }
            .padding(10)
            .background(modeAccent.opacity(0.05))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(modeAccent.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [5,3])))
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.1), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Live Event Log Card

    private var liveEventLogCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("实时状态变更日志")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("共 \(coordinator.logs.count) 条")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(coordinator.logs.prefix(6)) { item in
                    HStack(alignment: .top, spacing: 6) {
                        Text(item.timestamp)
                            .foregroundStyle(.secondary)
                        Text(item.tag)
                            .padding(.horizontal, 4)
                            .background(Color.primary.opacity(0.08))
                            .foregroundStyle(item.isWarning ? .orange : modeAccent)
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                        Text(item.message)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                    }
                    .font(.system(size: 11, design: .monospaced))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Color.primary.opacity(0.03))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.1), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Secondary Settings Views

    private var displaySettingsContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            topologyCard
            Text("显示器与 DDC/CI 输入源映射")
                .font(.title3.bold())
            Text("当前检测显示器：\(coordinator.monitorModelName)。标准 MCCS VCP 0x60 数值：DP1 = 15 (0x0F)，DP2 = 16 (0x10)，HDMI1 = 17 (0x11)，HDMI2 = 18 (0x12)。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Windows 输入源 (DP 1.4)").font(.headline)
                    Stepper("VCP 数值: \(coordinator.dpInputCode) (0x\(String(format: "%02X", coordinator.dpInputCode)))", value: $coordinator.dpInputCode, in: 1...30)
                    HStack(spacing: 6) {
                        Button("DP1 (15)") { coordinator.dpInputCode = 15 }.controlSize(.small)
                        Button("DP2 (16)") { coordinator.dpInputCode = 16 }.controlSize(.small)
                        Button("测试切至 DP") {
                            coordinator.testDDC(vcpValue: coordinator.dpInputCode, label: "DP 1.4")
                        }.controlSize(.small)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 8) {
                    Text("MacBook 输入源 (HDMI 2.1)").font(.headline)
                    Stepper("VCP 数值: \(coordinator.hdmiInputCode) (0x\(String(format: "%02X", coordinator.hdmiInputCode)))", value: $coordinator.hdmiInputCode, in: 1...30)
                    HStack(spacing: 6) {
                        Button("HDMI1 (17)") { coordinator.hdmiInputCode = 17 }.controlSize(.small)
                        Button("HDMI2 (18)") { coordinator.hdmiInputCode = 18 }.controlSize(.small)
                        Button("EDID 自动识别") { coordinator.autoDetectHDMIPort() }.controlSize(.small)
                        Button("测试切至 HDMI") {
                            coordinator.testDDC(vcpValue: coordinator.hdmiInputCode, label: "HDMI 2.1")
                        }.controlSize(.small)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private var kvmSettingsContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("键鼠共享与跨屏边缘")
                .font(.title3.bold())
            topologyCard
            peripheralRoutingCard
            GroupBox {
                VStack(spacing: 10) {
                    HStack {
                        Text("键盘映射").font(.headline)
                        Spacer()
                        Button("恢复默认") { coordinator.changeKeys(ModifierMap.defaults) }
                    }
                    ForEach(0..<4, id: \.self) { i in
                        HStack {
                            Text(["Ctrl", "Shift", "Alt", "Win"][i]).frame(width: 68, alignment: .leading)
                            Image(systemName: "arrow.left.arrow.right").foregroundStyle(.secondary)
                            Picker("对应键", selection: Binding(get: { coordinator.mapping.values[i] },
                                set: { coordinator.changeKeys(coordinator.mapping.assign(i, to: $0)) })) {
                                ForEach(0..<4, id: \.self) { j in
                                    Text(["⌃ Control", "⇧ Shift", "⌥ Option", "⌘ Command"][j]).tag(j)
                                }
                            }.labelsHidden().frame(width: 158)
                            Spacer()
                        }
                    }
                    Text("跨屏双向生效，左右键沿用同一组设置。选中已占用的键会自动互换。")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(8)
            }
            Toggle("启用局域网键鼠共享", isOn: $coordinator.kvmEnabled)
            HStack {
                Text("辅助功能权限状态：")
                Text(coordinator.accessibilityGranted ? "已授权 ✓" : "未授权")
                    .foregroundStyle(coordinator.accessibilityGranted ? .green : .orange)
                Spacer()
                Button("检查 / 请求授权") {
                    coordinator.requestAccessibility()
                }
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }

    private var syncSettingsContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("双向剪贴板 & 2.5G 文件快传")
                .font(.title3.bold())
            Toggle("启用双向剪贴板同步（文本，任意显示模式下可用）", isOn: $coordinator.clipboardSyncEnabled)
            clipboardAndFileCard
        }
    }

    private var watchdogLogContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("开机自启、接管策略 & 完整诊断日志")
                .font(.title3.bold())
            Toggle("macOS 开机自启动并常驻菜单栏后台 (LaunchAgent)", isOn: Binding(
                get: { coordinator.launchAtLoginEnabled },
                set: { coordinator.setLaunchAtLogin($0) }
            ))
            Toggle("Windows 启动上线时，自动抢回外接显示器并切至 Win 模式 (DP 1.4)", isOn: $coordinator.autoTakeoverOnWinBoot)
            Toggle("Windows 关机或心跳断开时，自动切回 Mac HDMI（合盖状态下免掀盖直显）", isOn: $coordinator.autoFallbackEnabled)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(coordinator.logs) { item in
                    HStack(alignment: .top, spacing: 8) {
                        Text(item.timestamp).foregroundStyle(.secondary)
                        Text(item.tag).foregroundStyle(item.isWarning ? .orange : modeAccent)
                        Text(item.message)
                    }
                    .font(.system(size: 11, design: .monospaced))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }

    private func topPill(text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14))
            .foregroundStyle(color)
            .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func pickAndSendFile() {
        let panel = NSOpenPanel()
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK {
            coordinator.sendFiles(panel.urls)
        }
    }
}
