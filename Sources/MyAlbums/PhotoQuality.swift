import Foundation
import CoreGraphics

/// A fixed-size, orientation-corrected sample keeps edge energy comparable
/// across different camera resolutions. No thumbnail pixels go into SQLite.
struct PhotoQuality: Codable, Equatable {
    let focus: Double
    let luminance: Double
    let contrast: Double
    let clipping: Double
    let horizontal: UInt64
    let vertical: UInt64
    let aspect: Double
    let red: Double
    let blue: Double

    var usable: Bool {
        focus >= 3.5 && contrast >= 9 && luminance > 15 && luminance < 241 && clipping < 0.70
    }

    var score: Double {
        let detail = min(1, log1p(focus / 4) / log(11))
        let exposure = max(0, 1 - abs(luminance - 128) / 128 - clipping * 0.65)
        return 0.51 * detail + 0.31 * exposure + 0.18 * min(1, contrast / 55)
    }

    func resembles(_ other: Self) -> Bool {
        abs(aspect - other.aspect) <= 0.045 * aspect &&
        abs(luminance - other.luminance) <= 24 && abs(red - other.red) <= 18 && abs(blue - other.blue) <= 18 &&
        (horizontal ^ other.horizontal).nonzeroBitCount + (vertical ^ other.vertical).nonzeroBitCount <= 10
    }

    static func measure(_ image: CGImage) -> Self? {
        let side = 144
        let count = side * side
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                      CGBitmapInfo.byteOrder32Big.rawValue),
              let data = ctx.data else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        defer { withExtendedLifetime(ctx) {} }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var gray = [Int](repeating: 0, count: count)
        var cells = [Int](repeating: 0, count: 81)
        var sum = 0, squares = 0, clipped = 0, red = 0, blue = 0
        for i in 0..<count {
            let r = Int(bytes[i * 4]), g = Int(bytes[i * 4 + 1]), b = Int(bytes[i * 4 + 2])
            let v = (54 * r + 183 * g + 19 * b) >> 8
            gray[i] = v
            sum += v
            squares += v * v
            red += r - v
            blue += b - v
            if v < 7 || v > 248 { clipped += 1 }
            cells[i / (side * 16) * 9 + (i % side) / 16] += v
        }
        var energy = 0
        for y in 1..<(side - 1) {
            for x in 1..<(side - 1) {
                let i = y * side + x
                let neighbors = gray[i - 1] + gray[i + 1] + gray[i - side] + gray[i + side]
                let edge = min(100, abs(4 * gray[i] - neighbors))
                energy += edge * edge
            }
        }
        var h: UInt64 = 0, v: UInt64 = 0
        for y in 0..<8 {
            for x in 0..<8 {
                let i = y * 9 + x
                h = (h << 1) | (cells[i] > cells[i + 1] ? 1 : 0)
                v = (v << 1) | (cells[i] > cells[i + 9] ? 1 : 0)
            }
        }
        let n = Double(count), mean = Double(sum) / n
        return Self(focus: sqrt(Double(energy) / Double((side - 2) * (side - 2))),
                    luminance: mean, contrast: sqrt(max(0, Double(squares) / n - mean * mean)),
                    clipping: Double(clipped) / n, horizontal: h, vertical: v,
                    aspect: Double(image.width) / Double(image.height), red: Double(red) / n, blue: Double(blue) / n)
    }
}
