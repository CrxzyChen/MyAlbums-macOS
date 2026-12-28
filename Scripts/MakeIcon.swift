import SwiftUI
import AppKit

@main
struct MakeIcon {
    @MainActor static func main() throws {
        let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let shape = RoundedRectangle(cornerRadius: 184, style: .continuous)
        let content = ZStack {
            shape.fill(LinearGradient(colors: [Color(hex: 0xfffcf3), Color(hex: 0xdce3dd)],
                                      startPoint: .top, endPoint: .bottom))
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.26), radius: 18, y: 16)
            Scenery().frame(width: 1050, height: 716).offset(x: -70)
                .frame(width: 716, height: 716)
                .clipShape(RoundedRectangle(cornerRadius: 135, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 135, style: .continuous).stroke(.black.opacity(0.08), lineWidth: 3))
        }.frame(width: 1024, height: 1024)
        for base in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let renderer = ImageRenderer(content: content)
                renderer.scale = CGFloat(base * scale) / 1024
                let rep = NSBitmapImageRep(cgImage: renderer.cgImage!)
                let suffix = scale == 2 ? "@2x" : ""
                let name = "icon_\(base)x\(base)\(suffix).png"
                try rep.representation(using: .png, properties: [:])!.write(to: destination.appendingPathComponent(name))
            }
        }
    }
}
