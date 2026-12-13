import SwiftUI
import UniformTypeIdentifiers

struct TransferOverlay: ViewModifier {
    @ObservedObject var coordinator: StateCoordinator
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    func body(content: Content) -> some View {
        content.contentShape(Rectangle())
            .onDrop(of: [.fileURL], isTargeted: $hovering) { items in
                for item in items {
                    item.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { object, _ in
                        let url = (object as? URL) ?? (object as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                            ?? (object as? String).flatMap { URL(string: $0) }
                        Task { @MainActor in coordinator.sendFiles(url.map { [$0] } ?? []) }
                    }
                }
                return !items.isEmpty
            }
            .overlay {
                if hovering {
                    let color: Color = coordinator.winOnline ? .accentColor : .orange
                    ZStack {
                        RoundedRectangle(cornerRadius: 18).fill(.regularMaterial)
                        RoundedRectangle(cornerRadius: 18).strokeBorder(color, style: StrokeStyle(lineWidth: 2.5, dash: [9,6]))
                        VStack(spacing: 14) {
                            Image(systemName: coordinator.winOnline ? "tray.and.arrow.down.fill" : "wifi.slash")
                                .font(.system(size: 46)).foregroundStyle(color)
                                .symbolEffect(.pulse, options: .repeating, isActive: !reduced)
                            Text(coordinator.winOnline ? "松开发送到 Windows 桌面" : "Windows 未连接").font(.headline)
                            Text(coordinator.winOnline ? "自动保存，无需对方操作" : "连接后再拖入文件").foregroundStyle(.secondary)
                        }
                    }.padding(12).allowsHitTesting(false).transition(.scale(scale: 0.96).combined(with: .opacity))
                }
            }
            .overlay(alignment: .bottom) {
                if let ft = coordinator.transferNotice, !hovering {
                    let color: Color = ft.isActive ? .accentColor : (ft.succeeded == true ? .green : .orange)
                    HStack(spacing: 12) {
                        Image(systemName: ft.isActive ? "paperplane.circle.fill" : (ft.succeeded == true ? "checkmark.circle.fill" : "exclamationmark.circle.fill"))
                            .font(.system(size: 30)).foregroundStyle(color)
                            .contentTransition(.symbolEffect(.replace))
                            .symbolEffect(.bounce, options: .nonRepeating, value: ft.succeeded)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(ft.fileName).lineLimit(1).truncationMode(.middle).font(.headline)
                            Text(ft.completedText).font(.callout).foregroundStyle(color)
                            if ft.isActive { ProgressView(value: ft.progress).tint(color) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.padding(14).frame(maxWidth: 370)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15))
                    .overlay(RoundedRectangle(cornerRadius: 15).stroke(color.opacity(0.55)))
                    .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
                    .padding(18).allowsHitTesting(false)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(reduced ? nil : .spring(duration: 0.32), value: hovering)
            .animation(reduced ? nil : .spring(duration: 0.38), value: coordinator.transferNotice != nil)
            .animation(reduced ? nil : .easeInOut(duration: 0.2), value: coordinator.transferNotice?.succeeded)
    }
}
