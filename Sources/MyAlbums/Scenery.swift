import SwiftUI

/// Vector artwork for the empty album and application icon. It never becomes
/// part of the slideshow or of the network folder.
struct Scenery: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * w, y: y * h) }
            let sky = Gradient(colors: [Color(hex: 0x437285), Color(hex: 0xe9b993), Color(hex: 0xffcd92)])
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .linearGradient(sky, startPoint: .zero, endPoint: point(0, 0.68)))
            let center = point(0.69, 0.365)
            let sun = h * 0.135
            context.fill(Path(ellipseIn: CGRect(x: center.x-sun, y: center.y-sun, width: sun*2, height: sun*2)),
                         with: .color(Color(hex: 0xffe8b4)))
            func ridge(_ pairs: [(Double, Double)], _ color: UInt32) {
                var path = Path()
                path.move(to: point(0, 1))
                for pair in pairs { path.addLine(to: point(pair.0, pair.1)) }
                path.addLine(to: point(1, 1))
                path.closeSubpath()
                context.fill(path, with: .color(Color(hex: color)))
            }
            ridge([(0,0.34),(0.11,0.41),(0.18,0.39),(0.29,0.49),(0.36,0.46),(0.44,0.51),
                   (0.54,0.48),(0.64,0.55),(0.78,0.42),(0.88,0.48),(1,0.30)], 0x938e88)
            ridge([(0,0.45),(0.08,0.39),(0.21,0.53),(0.34,0.5),(0.44,0.57),(0.56,0.59),
                   (0.69,0.56),(0.81,0.47),(0.87,0.48),(1,0.39)], 0x536f71)
            let water = CGRect(x: 0, y: h * 0.61, width: w, height: h * 0.39)
            context.fill(Path(water), with: .linearGradient(Gradient(colors: [Color(hex: 0xc8b399), Color(hex: 0x437784)]),
                                                            startPoint: point(0,0.61), endPoint: point(0,1)))
            for index in 0..<38 {
                let a = Double(index)
                let offset = sin(a * 3.78) * 0.041
                let width = (0.04 + 0.052 * abs(cos(a * 15.5))) * w
                context.fill(Path(CGRect(x: w * (0.69 + offset) - width / 2, y: h * (0.614 + 0.009 * a),
                                         width: width, height: 0.004 * h)), with: .color(Color(hex: 0xffe3aa).opacity(0.55)))
            }
            ridge([(0,0.36),(0.07,0.46),(0.15,0.53),(0.2,0.59),(0.32,0.63),(0.42,0.68),
                   (0,0.68),(0,1),(1,1)], 0x2c5255)
            ridge([(0,0.59),(0.09,0.63),(0.21,0.71),(0.37,0.76),(0.52,0.89),
                   (0.66,0.96),(0.77,0.84),(0.87,0.79),(1,0.66)], 0x163c40)
            ridge([(0,1),(1,1),(1,0.48),(0.95,0.54),(0.91,0.55),(0.86,0.62),
                   (0.78,0.65),(1,0.66)], 0x254d50)
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16) / 255, green: Double((hex >> 8) & 255) / 255,
                  blue: Double(hex & 255) / 255)
    }
}
