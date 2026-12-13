import SwiftUI

/// Keep each device's identity fixed while its position changes.
struct ScreenArrangement: View {
    let externalLeft: Bool
    let lidOpen: Bool
    let windows: Bool
    let online: Bool
    let ready: Bool
    let resolution: String
    let setLeft: (Bool) -> Void

    @GestureState private var drag: ScreenDrag?
    @State private var hover: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var swapping: Bool { drag?.swap == true }
    private var motion: Animation? { reduced ? nil : .spring(duration: 0.28, bounce: 0.15) }
    private var hint: String {
        if swapping { return "松开交换位置" }
        if drag != nil { return "拖过中线即可互换" }
        return "按住任一显示器，左右拖动"
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("屏幕排列").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button { setLeft(!externalLeft) } label: {
                    Label("互换", systemImage: "arrow.left.arrow.right")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.10), in: Capsule())
                }.buttonStyle(.plain).help("互换左右屏幕")
            }
            VStack(spacing: 2) {
                GeometryReader { proxy in
                    let span = min(224, (proxy.size.width + 26) / 2)
                    let width = min(176, max(70, span - 42))
                    let center = proxy.size.width / 2
                    ZStack {
                        Image(systemName: swapping ? "checkmark.circle.fill" : "arrow.left.arrow.right")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(swapping ? Color.green : Color.secondary)
                            .opacity(drag == nil || swapping ? 1 : 0.25)
                            .position(x: center, y: 49)
                        ForEach([false, true], id: \.self) { external in
                            let left = external == externalLeft
                            let active = drag?.external == external
                            let shift = active ? (drag?.offset ?? 0) : (swapping ? (left ? span : -span) : 0)
                            monitor(external, width: width, lifted: active, highlighted: hover == external)
                                .contentShape(Rectangle())
                                .onHover { over in
                                    if over { hover = external } else if hover == external { hover = nil }
                                }
                                .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("screenRow"))
                                    .updating($drag) { value, state, transaction in
                                        transaction.animation = nil
                                        state = ScreenDrag(external: external, externalLeft: externalLeft,
                                                           dx: value.translation.width, span: span)
                                    }
                                    .onEnded { value in
                                        let end = ScreenDrag(external: external, externalLeft: externalLeft,
                                                             dx: value.translation.width, span: span)
                                        if end.swap { setLeft(!externalLeft) }
                                    })
                                .accessibilityElement(children: .combine)
                                .accessibilityValue(left ? "左侧" : "右侧")
                                .accessibilityHint("左右拖动或按下互换位置")
                                .accessibilityAction { setLeft(!externalLeft) }
                                .help("拖到另一侧，松开交换位置")
                                .position(x: center + (left ? -span : span) / 2 + shift, y: active ? 50 : 56)
                                .zIndex(active ? 2 : 1)
                                .animation(active ? nil : motion, value: swapping)
                        }
                    }
                    .coordinateSpace(name: "screenRow")
                    .animation(motion, value: externalLeft)
                    .animation(motion, value: drag == nil)
                }
                .frame(height: 110)
                Label(hint, systemImage: drag == nil ? "hand.draw.fill" : "hand.point.up.left.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(swapping ? Color.green : Color.accentColor)
                    .padding(.bottom, 9)
            }
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 11))
            HStack(spacing: 5) {
                Image(systemName: online ? "link" : "link.badge.plus")
                Text(online ? "两端同步" : "连接后同步")
                Spacer()
                Text(!lidOpen ? "合盖 · 暂停跨屏" : (windows ? "键鼠跨屏" : (ready ? resolution : "等待外屏")))
                    .lineLimit(1)
            }.font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.1)))
    }

    private func monitor(_ external: Bool, width: CGFloat, lifted: Bool, highlighted: Bool) -> some View {
        let hue: Color = external ? .cyan : .indigo
        let title = external ? (windows ? "Windows" : "Mac 外屏") : "MacBook"
        let subtitle = external ? (windows ? "外接屏 · DP" : "外接屏 · HDMI") : (lidOpen ? "内置屏" : "已合盖")
        let bright = lifted || highlighted
        let shell = Color(red: 0.18, green: 0.21, blue: 0.28)
        return VStack(spacing: 0) {
            ZStack {
                RoundedRectangle(cornerRadius: 7).fill(shell)
                RoundedRectangle(cornerRadius: 4)
                    .fill(LinearGradient(colors: external ? [Color(red: 0.05, green: 0.26, blue: 0.46), Color(red: 0.07, green: 0.48, blue: 0.58)] : [Color(red: 0.23, green: 0.18, blue: 0.48), Color(red: 0.38, green: 0.36, blue: 0.76)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .padding(3)
                VStack(spacing: 3) {
                    HStack(spacing: 3) {
                        ForEach(0..<4, id: \.self) { _ in Circle().frame(width: 3, height: 3) }
                    }.opacity(0.65).padding(.bottom, 2)
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Text(subtitle).font(.system(size: 10)).opacity(0.88)
                }.foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 6)
            }
            .frame(width: external ? width : width * 0.89, height: external ? 72 : 65)
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(bright ? hue : .clear, lineWidth: 2))
            if external {
                Rectangle().fill(shell).frame(width: 9, height: 9)
                Capsule().fill(shell).frame(width: width * 0.38, height: 4)
            } else {
                Capsule().fill(Color.gray).frame(width: width, height: 6)
                    .overlay(Capsule().fill(shell).frame(width: width * 0.23, height: 2), alignment: .top)
            }
        }
        .frame(width: width, height: 87, alignment: .bottom)
        .opacity(!external && !lidOpen && !lifted ? 0.72 : 1)
        .shadow(color: (bright ? hue : .black).opacity(lifted ? 0.35 : 0.13), radius: lifted ? 9 : 3, y: lifted ? 7 : 2)
        .scaleEffect(lifted ? 1.04 : (highlighted ? 1.015 : 1))
        .animation(motion, value: highlighted)
    }
}
