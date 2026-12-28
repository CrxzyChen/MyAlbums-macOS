import Foundation

struct FrameOptions: Equatable {
    var smartLayout = true
    var motion = true
    var clock = true

    static func load(from defaults: UserDefaults) -> Self {
        Self(smartLayout: defaults.object(forKey: "frame.smartLayout") as? Bool ?? true,
             motion: defaults.object(forKey: "frame.motion") as? Bool ?? true,
             clock: defaults.object(forKey: "frame.clock") as? Bool ?? true)
    }

    func save(to defaults: UserDefaults) {
        defaults.set(smartLayout, forKey: "frame.smartLayout")
        defaults.set(motion, forKey: "frame.motion")
        defaults.set(clock, forKey: "frame.clock")
    }

    func canPair(on screen: CGSize) -> Bool { smartLayout && screen.width > screen.height }
}

struct FramePage {
    let primary: Slide
    let companion: Slide?
    var slides: [Slide] { [primary, companion].compactMap { $0 } }
    var photos: Set<Photo> { Set(slides.map(\.photo)) }

    init(_ primary: Slide, _ companion: Slide? = nil) {
        self.primary = primary
        self.companion = companion
    }
}

/// Pair already oriented, successfully decoded portraits in the current
/// shuffle. Hold at most one portrait while landscapes play immediately.
/// No extra pass over the SMB directory or unselected files is needed.
struct FrameSequence {
    private var deck = PhotoDeck()
    private var pairing = false
    private var waiting: Slide?
    private var requested: Photo?
    private(set) var ready: FramePage?

    var photos: Set<Photo> { deck.photos }
    var playableCount: Int { deck.playableCount }
    var storyPhotos: [Photo]? { deck.orderedPlayable }

    mutating func retryFailures() {
        if let order = deck.order, playableCount == 0 {
            // A transient SMB failure before the opener must not permanently
            // strand an idle story with an empty deck.
            deck.update(order, sequential: true)
        } else { deck.retryFailures() }
    }

    mutating func update(_ photos: [Photo], pairPortraits: Bool, newSelection: Bool = false, sequential: Bool = false) {
        let pairPortraits = pairPortraits && !sequential
        let order = sequential ? photos : nil
        guard Set(photos) != deck.photos || pairing != pairPortraits || deck.order != order else { return }
        // A preloaded partner can become ineligible independently of the first
        // photo. Invalidate both slots and re-deal the surviving photos.
        if newSelection || pairing != pairPortraits || deck.order != order {
            // A newly chosen album starts with *all* its members, including
            // portraits already seen in a different album's shuffle.
            deck = PhotoDeck()
        } else {
            if let requested { deck.putBack(requested) }
            if let waiting { deck.putBack(waiting.photo) }
            for slide in ready?.slides.reversed() ?? [] { deck.putBack(slide.photo) }
        }
        requested = nil
        waiting = nil
        ready = nil
        pairing = pairPortraits
        deck.update(photos, sequential: sequential)
    }

    mutating func request(visible: Set<Photo>) -> Photo? {
        guard ready == nil, requested == nil, playableCount > 0 else { return nil }
        if playableCount == visible.count, visible.isSubset(of: photos) { return nil }
        requested = deck.next(avoiding: visible)
        return requested
    }

    mutating func finish(_ photo: Photo, slide: Slide?) {
        guard requested == photo else { return }
        requested = nil
        if let slide {
            if !pairing || !slide.isPortrait {
                ready = FramePage(slide)
            } else if let first = waiting {
                ready = FramePage(first, slide)
                waiting = nil
            } else {
                waiting = slide
            }
        } else {
            deck.reject(photo)
        }
        flushLastPortrait()
    }

    mutating func didPresent() {
        ready = nil
        flushLastPortrait()
    }

    private mutating func flushLastPortrait() {
        if ready == nil, !deck.hasRemaining, let waiting {
            ready = FramePage(waiting)
            self.waiting = nil
        }
    }
}

/// The two images have a common height and a single narrow gutter. Any
/// surplus space stays outside the pair, including for very tall phone shots.
enum FrameGeometry {
    static func slots(aspects: [CGFloat], in bounds: CGRect) -> [CGRect] {
        guard !bounds.isEmpty, (1...2).contains(aspects.count),
              aspects.allSatisfy({ $0.isFinite && $0 > 0 }) else { return [] }
        let gap = aspects.count == 2 ? min(bounds.width, bounds.height) * 0.009 : 0
        let combined = aspects.reduce(0, +)
        let height = min(bounds.height, (bounds.width - gap) / combined)
        var x = bounds.midX - (combined * height + gap) / 2
        return aspects.map { aspect in
            let rect = CGRect(x: x, y: bounds.midY - height / 2, width: height * aspect, height: height)
            x = rect.maxX + gap
            return rect
        }
    }

    // Gently move the whole arrangement together. Both endpoints fit; linear
    // interpolation between them also preserves every edge of each image.
    static func insetPose(in bounds: CGRect, mirrored: Bool) -> CGRect {
        let sign: CGFloat = mirrored ? -1 : 1
        return bounds.insetBy(dx: bounds.width * 0.022, dy: bounds.height * 0.022)
            .offsetBy(dx: sign * bounds.width * 0.009, dy: -sign * bounds.height * 0.006)
    }
}
