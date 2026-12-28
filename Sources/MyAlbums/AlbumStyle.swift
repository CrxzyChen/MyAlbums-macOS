import SwiftUI

// Let the system composite glass only for controls that float above content.
// The library's sidebar, toolbar and search field use their native materials.
private struct AlbumGlass<S: Shape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var shape: S
    var interactive: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(Color(nsColor: .controlBackgroundColor), in: shape)
                .overlay(shape.stroke(.primary.opacity(0.18), lineWidth: 1).allowsHitTesting(false))
        } else if #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(interactive), in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
                .overlay(shape.stroke(.white.opacity(0.16), lineWidth: 0.8).allowsHitTesting(false))
                .shadow(color: .black.opacity(0.13), radius: 7, y: 2)
        }
    }
}

extension View {
    func albumGlass<S: Shape>(in shape: S = Capsule(), interactive: Bool = false) -> some View {
        modifier(AlbumGlass(shape: shape, interactive: interactive))
    }

    func settingsSurface(radius: CGFloat = 16) -> some View {
        let outline = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(Color(nsColor: .controlBackgroundColor).opacity(0.64), in: outline)
            .overlay(outline.strokeBorder(.primary.opacity(0.06), lineWidth: 0.7).allowsHitTesting(false))
    }
}
