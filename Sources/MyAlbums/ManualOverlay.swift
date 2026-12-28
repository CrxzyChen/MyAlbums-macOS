import SwiftUI

/// One HUD per manual session. It owns no images or network resources.
final class ManualOverlayModel: ObservableObject {
    @Published var controls: ManualControls
    @Published var visible = true
    @Published var message: String?
    var command: (ManualCommand) -> Void = { _ in }
    var selectPhoto: (CGFloat) -> Void = { _ in }

    init(_ controls: ManualControls) { self.controls = controls }
}

struct ManualOverlay: View {
    @ObservedObject var model: ManualOverlayModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var state: ManualControls { model.controls }
    private let highlight = Color(red: 0.45, green: 0.80, blue: 1)

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let unit = min(size.width, size.height)
            let edge = max(16, unit * 0.045)
            let narrow = size.width < 980
            let barBottom = edge + (size.width / 2 - 218 < unit * 0.27 ? unit * 0.15 : 0)
            let reserve = (state.paired ? 120.0 : 78.0) + (model.message == nil ? 0 : 42)
            ZStack(alignment: .bottom) {
                Color.clear.contentShape(Rectangle()).onTapGesture { point in
                    if state.paired { model.selectPhoto(point.x) }
                }
                if let details = state.details {
                    information(details, unit: unit)
                        .frame(width: narrow ? max(180, size.width - edge - unit * 0.29) : size.width / 2 - 232 - edge,
                               alignment: .leading)
                        .padding(.leading, edge)
                        .padding(.bottom, narrow && model.visible ? barBottom + reserve : edge)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .allowsHitTesting(false)
                }
                VStack(spacing: 10) {
                    if let message = model.message {
                        Text(message).font(.system(size: 13, weight: .medium))
                            .padding(.vertical, 8).padding(.horizontal, 15).albumGlass()
                            .accessibilityLabel(message)
                    }
                    if state.paired { selection }
                    transport
                }
                .padding(.bottom, barBottom)
                .opacity(model.visible ? 1 : 0)
                .allowsHitTesting(model.visible)
                .accessibilityHidden(!model.visible)
            }
            .foregroundStyle(.white)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: model.visible)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: state.details != nil)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: model.message)
        }
        .environment(\.colorScheme, .dark)
    }

    private var selection: some View {
        HStack(spacing: 2) {
            ForEach(0..<2, id: \.self) { index in
                let name = index == 0 ? "左图" : "右图"
                let selected = state.selected == index
                Button { model.command(.select(index)) } label: {
                    Text(name).font(.system(size: 12, weight: .semibold))
                        .frame(width: 53, height: 26)
                        .foregroundStyle(selected ? Color(white: 0.10) : .white)
                        .background(selected ? .white : .clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain).accessibilityLabel("选择" + name)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help("选择\(name)（\(index + 1)），Tab 切换左右")
            }
        }
        .padding(3).albumGlass()
    }

    private var divider: some View {
        Rectangle().fill(.white.opacity(0.2)).frame(width: 1, height: 18).padding(.horizontal, 3)
    }

    private var transport: some View {
        let side = state.paired ? (state.selected == 0 ? "左图" : "右图") : ""
        let wing: CGFloat = state.position.count > 7 ? 136 : 106
        return HStack(spacing: 6) {
            HStack(spacing: 6) {
                Text(state.loading ? "读取中" : state.position)
                    .monospacedDigit().font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.84))
                    .lineLimit(1).minimumScaleFactor(0.75).frame(maxWidth: .infinity)
                icon(state.favorite ? "heart.fill" : "heart", side + (state.favorite ? "取消收藏" : "加入个人收藏"),
                     "F", .favorite, color: state.favorite ? .pink : .white)
                divider
            }.frame(width: wing)
            icon("backward.end.fill", "上一屏", "←", .previous, enabled: state.canTurn && !state.atBeginning && !state.loading)
            icon(state.paused ? "play.fill" : "pause.fill", state.paused ? "继续播放" : "暂停播放",
                 "空格", .pause, prominent: true)
            icon(state.atEnd ? "checkmark" : "forward.end.fill", state.atEnd ? "结束回忆" : "下一屏",
                 "→", .next, enabled: (state.canTurn || state.atEnd) && !state.loading)
            HStack(spacing: 6) {
                divider
                icon(state.details == nil ? "info.circle" : "info.circle.fill",
                     state.details == nil ? "显示照片信息" : "隐藏照片信息", "I", .info,
                     color: state.details == nil ? .white : highlight)
                Spacer(minLength: 0)
                icon("xmark", "退出全屏", "Esc", .exit)
            }.frame(width: wing)
        }
        .padding(.vertical, 8).padding(.horizontal, 13)
        .albumGlass()
    }

    private func icon(_ symbol: String, _ title: String, _ key: String, _ command: ManualCommand,
                      color: Color = .white, prominent: Bool = false, enabled: Bool = true) -> some View {
        Button { model.command(command) } label: {
            Image(systemName: symbol)
                .font(.system(size: command == .exit ? 14 : prominent ? 17 : 18, weight: .medium))
                .foregroundStyle(prominent ? Color(white: 0.12) : color)
                .frame(width: prominent ? 42 : 36, height: prominent ? 42 : 36)
                .contentShape(Circle())
        }
        .buttonStyle(TransportStyle(prominent: prominent)).disabled(!enabled).opacity(enabled ? 1 : 0.3)
        .help("\(title)（\(key)）").accessibilityLabel(title)
    }

    private func information(_ details: PhotoDetails, unit: CGFloat) -> some View {
        let scale = min(1.55, max(1, unit / 880))
        return VStack(alignment: .leading, spacing: 6 * scale) {
            HStack(spacing: 7) {
                if state.paired {
                    Text(state.selected == 0 ? "左图" : "右图").foregroundStyle(highlight)
                }
                if let relative = details.relative { Text(relative) }
            }
            .font(.system(size: 14 * scale, weight: .medium))
            Text(details.date).font(.system(size: 23 * scale, weight: .medium))
                .lineLimit(1).minimumScaleFactor(0.64)
            HStack(spacing: 6) {
                Image(systemName: "folder")
                Text(details.albums).truncationMode(.tail).layoutPriority(1)
                Text("·")
                Text(details.filename).truncationMode(.middle)
            }
            .lineLimit(1).font(.system(size: 13 * scale)).foregroundStyle(.white.opacity(0.88))
        }
        .shadow(color: .black.opacity(0.9), radius: 4, y: 1)
        .background(alignment: .leading) {
            RadialGradient(colors: [.black.opacity(0.6), .clear], center: .center,
                           startRadius: 10, endRadius: 340 * scale)
                .frame(width: 680 * scale, height: 680 * scale)
                .offset(x: -270 * scale)
        }
    }
}

private struct TransportStyle: ButtonStyle {
    let prominent: Bool
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.white.opacity(prominent ? (configuration.isPressed ? 0.75 : 1) :
                                       configuration.isPressed ? 0.24 : hovered ? 0.14 : 0), in: Circle())
            .onHover { hovered = $0 }
    }
}
