import AppKit

enum ManualCommand: Equatable {
    case previous, next, pause, favorite, info, select(Int), switchSide, exit

    static func key(_ event: NSEvent) -> ManualCommand? {
        guard event.type == .keyDown,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return nil }
        switch event.keyCode {
        case 53: return .exit
        case 123: return .previous
        case 124: return .next
        case 49: return .pause
        case 48: return .switchSide
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "f": return .favorite
            case "i": return .info
            case "1": return .select(0)
            case "2": return .select(1)
            default: return nil
            }
        }
    }
}

struct ManualControls: Equatable {
    let paused: Bool
    let canTurn: Bool
    var position: String
    let paired: Bool
    let selected: Int
    let favorite: Bool
    let details: PhotoDetails?
    let loading: Bool
    var atBeginning = false
    var atEnd = false
}

/// Keep the exact pairing and left/right order when going back. Only the
/// current and last visited pages retain pixels. Older pages are decoded
/// on the image queue if revisited, never on the main thread.
final class ManualPlayback {
    enum Direction { case previous, next }
    typealias Record = [Photo]

    private(set) var page: FramePage
    private(set) var selected = 0
    private(set) var lastPage: FramePage?
    private var past: [Record] = []
    private var future: [Record] = []
    private var offset = 0
    var paused = false
    var showingInfo = false
    var pending: Direction?
    var timedTurn = false
    var readingHistory = false
    var remaining: TimeInterval = 0
    var focused: Slide { page.slides[selected] }
    var paired: Bool { page.companion != nil }

    init(_ page: FramePage) { self.page = page }

    func select(_ index: Int) {
        if page.slides.indices.contains(index) { selected = index }
    }

    func target(_ direction: Direction) -> Record? {
        direction == .previous ? past.last : future.last
    }

    func forgetTarget(_ direction: Direction) {
        if direction == .previous { _ = past.popLast() } else { _ = future.popLast() }
    }

    func move(_ direction: Direction, to next: FramePage) {
        let record = page.slides.map(\.photo)
        forgetTarget(direction)
        if direction == .previous {
            future.append(record)
            if future.count > 256 { future.removeFirst() }
            offset -= next.slides.count
        } else {
            past.append(record)
            if past.count > 256 { past.removeFirst() }
            offset += record.count
        }
        lastPage = page
        page = next
        selected = 0
        pending = nil
    }

    func filterHistory(allowing allowed: Set<Photo>) {
        past.removeAll { !$0.allSatisfy(allowed.contains) }
        future.removeAll { !$0.allSatisfy(allowed.contains) }
        if let lastPage, !lastPage.photos.isSubset(of: allowed) { self.lastPage = nil }
    }

    func controls(library: Library, total: Int, today: PhotoDay) -> ManualControls {
        let count = max(total, page.slides.count)
        let position = ((offset + selected) % count + count) % count + 1
        return ManualControls(paused: paused, canTurn: total > page.slides.count,
            position: "\(position) / \(count)", paired: paired, selected: selected,
            favorite: library.favorites.contains(focused.photo.id),
            details: showingInfo ? PhotoDetails(focused, library: library, today: today) : nil,
            loading: pending != nil)
    }
}
