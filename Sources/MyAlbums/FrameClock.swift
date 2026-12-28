import AppKit

/// The clock is a sibling of the animated photos, so it never zooms or fades
/// with them. Redraw once per minute even when there's only one page.
final class FrameClock: NSView {
    private var minute: Int?
    private(set) var timeText = ""
    private(set) var dateText = ""

    override var isOpaque: Bool { false }

    static func text(at date: Date, in zone: TimeZone = .autoupdatingCurrent) -> (time: String, day: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = "HH:mm"
        let time = formatter.string(from: date)
        formatter.dateFormat = "M月d日  EEEE"
        return (time, formatter.string(from: date))
    }

    func update(_ date: Date = Date()) {
        let value = Int(date.timeIntervalSince1970 / 60)
        guard !isHidden, minute != value else { return }
        minute = value
        (timeText, dateText) = Self.text(at: date)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let unit = bounds.height / 5
        // A localized shadow leaves the rest of the photograph untouched.
        let center = NSPoint(x: bounds.maxX - 1.5 * unit, y: 0.9 * unit)
        NSGradient(starting: NSColor.black.withAlphaComponent(0.54), ending: .clear)?
            .draw(fromCenter: center, radius: 0, toCenter: center, radius: 4.05 * unit, options: [])
        let shadow = NSShadow()
        shadow.shadowBlurRadius = unit * 0.09
        shadow.shadowOffset = NSSize(width: 0, height: -unit * 0.024)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.65)
        func line(_ value: String, font: NSFont, base: CGFloat, spacing: CGFloat) {
            let text = NSAttributedString(string: value, attributes: [
                .font: font, .kern: spacing, .foregroundColor: NSColor.white, .shadow: shadow
            ])
            let x = bounds.maxX - unit * 0.87 - text.size().width
            text.draw(at: NSPoint(x: x.rounded(), y: (base * unit).rounded()))
        }
        line(timeText, font: .monospacedDigitSystemFont(ofSize: unit, weight: .light),
             base: 1.17, spacing: -unit * 0.028)
        line(dateText, font: .systemFont(ofSize: unit * 0.31, weight: .medium),
             base: 0.75, spacing: unit * 0.012)
    }
}
