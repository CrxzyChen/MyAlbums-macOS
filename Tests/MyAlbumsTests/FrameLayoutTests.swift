import AppKit
import ImageIO
import XCTest
@testable import MyAlbums

final class FrameLayoutTests: XCTestCase {
    private func makePhoto(_ number: Int) -> Photo {
        Photo(url: URL(fileURLWithPath: "/fixture/\(number).jpg"), modified: nil, size: nil)
    }

    private func makeSlide(_ photo: Photo, portrait: Bool) -> Slide {
        let context = CGContext(data: nil, width: portrait ? 36 : 64, height: portrait ? 64 : 36,
                                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return Slide(photo: photo, image: context.makeImage()!, backdrop: nil)
    }

    private func loadPage(_ queue: inout FrameSequence, visible: Set<Photo> = [],
                          portraits: Set<Photo>, broken: Set<Photo> = []) throws -> FramePage {
        for _ in 0...queue.photos.count where queue.ready == nil {
            let candidate = try XCTUnwrap(queue.request(visible: visible))
            let slide = broken.contains(candidate) ? nil : makeSlide(candidate, portrait: portraits.contains(candidate))
            queue.finish(candidate, slide: slide)
        }
        return try XCTUnwrap(queue.ready)
    }

    func testEveryPhotoOncePerRoundWithMixedOrientationsAndFailures() throws {
        let all = (0..<10).map(makePhoto)
        let portraits = Set(all.prefix(5))
        let broken = Set(all.suffix(2))
        var queue = FrameSequence()
        var previous = Set<Photo>()
        for _ in 0..<20 {
            queue.update(all.shuffled(), pairPortraits: true)
            var seen = Set<Photo>()
            var pairs = 0
            for _ in 0..<6 {
                let page = try loadPage(&queue, visible: previous, portraits: portraits, broken: broken)
                XCTAssertTrue(seen.isDisjoint(with: page.photos))
                XCTAssertTrue(previous.isDisjoint(with: page.photos))
                if let companion = page.companion {
                    XCTAssertTrue(page.primary.isPortrait && companion.isPortrait)
                    XCTAssertNotEqual(page.primary.photo, companion.photo)
                    pairs += 1
                }
                seen.formUnion(page.photos)
                previous = page.photos
                queue.didPresent()
                queue.update(all.shuffled(), pairPortraits: true)
            }
            XCTAssertEqual(pairs, 2)
            XCTAssertEqual(seen, Set(all).subtracting(broken))
        }
    }

    func testPairOnlyStaysOnScreenAndSinglePortraitNeverPairsWithItself() throws {
        let photos = [makePhoto(1), makePhoto(2)]
        var queue = FrameSequence()
        queue.update(photos, pairPortraits: true)
        let page = try loadPage(&queue, portraits: Set(photos))
        XCTAssertEqual(page.photos, Set(photos))
        queue.didPresent()
        XCTAssertNil(queue.request(visible: page.photos))
        queue.update([photos[0]], pairPortraits: true)
        let single = try loadPage(&queue, portraits: Set(photos))
        XCTAssertNil(single.companion)
        XCTAssertEqual(single.primary.photo, photos[0])
        queue.didPresent()
        XCTAssertNil(queue.request(visible: single.photos))
    }

    func testChangingLayoutOrRemovingAPartnerInvalidatesPreparedPair() throws {
        let photos = [makePhoto(1), makePhoto(2)]
        let portraits = Set(photos)
        var queue = FrameSequence()
        queue.update(photos, pairPortraits: true)
        _ = try loadPage(&queue, portraits: portraits)
        queue.update(photos, pairPortraits: false)
        XCTAssertNil(queue.ready)
        XCTAssertNil(try loadPage(&queue, portraits: portraits).companion)
        queue.update(photos, pairPortraits: true)
        let pair = try loadPage(&queue, portraits: portraits)
        XCTAssertNotNil(pair.companion)
        queue.update([pair.primary.photo], pairPortraits: true)
        XCTAssertNil(queue.ready)
        let single = try loadPage(&queue, portraits: portraits)
        XCTAssertEqual(single.photos, [pair.primary.photo])
    }

    func testExcludedDeferredAndInFlightPhotosNeverLeakIntoNewSource() throws {
        let photos = [makePhoto(1), makePhoto(2)]
        var queue = FrameSequence()
        queue.update(photos, pairPortraits: true)
        let held = try XCTUnwrap(queue.request(visible: []))
        queue.finish(held, slide: makeSlide(held, portrait: true))
        XCTAssertNil(queue.ready)
        let old = try XCTUnwrap(queue.request(visible: []))
        let fresh = makePhoto(3)
        queue.update([fresh], pairPortraits: true)
        queue.finish(old, slide: makeSlide(old, portrait: true))
        XCTAssertNil(queue.ready)
        XCTAssertEqual(try loadPage(&queue, portraits: [fresh]).photos, [fresh])
        queue.update([], pairPortraits: true)
        XCTAssertNil(queue.ready)
        XCTAssertNil(queue.request(visible: []))
    }

    func testFreshSelectionCanPairPreviouslyShownPortraits() throws {
        let all = (0..<4).map(makePhoto)
        var queue = FrameSequence()
        queue.update(all, pairPortraits: true)
        let shown = try loadPage(&queue, portraits: Set(all))
        queue.didPresent()
        let other = try XCTUnwrap(Set(all).subtracting(shown.photos).first)
        let chosen = [shown.primary.photo, other]
        queue.update(chosen, pairPortraits: true, newSelection: true)
        let result = try loadPage(&queue, portraits: Set(chosen))
        XCTAssertEqual(result.photos, Set(chosen))
    }

    @MainActor func testReduceMotionDisablesZoomAndTransitionsButKeepsClock() throws {
        let view = PictureView(frame: CGRect(x: 0, y: 0, width: 960, height: 600))
        let page = FramePage(makeSlide(makePhoto(1), portrait: false))
        for _ in 0..<2 {
            view.show(page, options: FrameOptions(), duration: 15, animated: true, reduceMotion: true)
        }
        let stage = try XCTUnwrap(view.layer?.sublayers?.first { $0.name == "stage" })
        XCTAssertEqual(stage.sublayers?.count, 1)
        let surface = try XCTUnwrap(stage.sublayers?.first)
        let pictures = try XCTUnwrap(surface.sublayers?.first { $0.name == "arrangement" })
        XCTAssertNil(surface.animation(forKey: "dissolve"))
        XCTAssertNil(pictures.animation(forKey: "photoMotion"))
        XCTAssertEqual(view.subviews.first?.isHidden, false)
    }

    func testPhoneOrientationIsAppliedBeforePairing() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        let photo = Photo(url: url, modified: nil, size: nil)
        let horizontal = makeSlide(photo, portrait: false)
        let target = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(target, horizontal.image, [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(target))
        let upright = try XCTUnwrap(Slide.load(photo, longEdge: 128))
        XCTAssertTrue(upright.isPortrait)
    }

    func testGeometryPreservesAspectAndFitsMotionOnWideAndTallScreens() {
        for bounds in [CGRect(x: 0, y: 0, width: 1920, height: 1200),
                       CGRect(x: 0, y: 0, width: 1080, height: 1920)] {
            XCTAssertEqual(FrameOptions().canPair(on: bounds.size), bounds.width > bounds.height)
            for ratios: [CGFloat] in [[2.2], [1], [0.45], [0.45, 0.54], [0.88, 0.95]] {
                let slots = FrameGeometry.slots(aspects: ratios, in: bounds)
                XCTAssertEqual(slots.count, ratios.count)
                for (rect, ratio) in zip(slots, ratios) {
                    XCTAssertTrue(bounds.insetBy(dx: -0.001, dy: -0.001).contains(rect))
                    XCTAssertEqual(rect.width / rect.height, ratio, accuracy: 0.0001)
                }
                if slots.count == 2 {
                    XCTAssertLessThan(slots[0].maxX, slots[1].minX)
                    XCTAssertEqual(slots[0].height, slots[1].height)
                    XCTAssertEqual(slots[0].minX, bounds.width - slots[1].maxX, accuracy: 0.001)
                }
            }
            for mirrored in [true, false] {
                let pose = FrameGeometry.insetPose(in: bounds, mirrored: mirrored)
                XCTAssertTrue(bounds.contains(pose))
                XCTAssertLessThan(pose.width, bounds.width)
                XCTAssertNotEqual(pose.midX, bounds.midX)
            }
        }
    }

    @MainActor func testMinuteAndDateRollover() throws {
        let china = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        let start = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-27T15:59:59Z"))
        let before = FrameClock.text(at: start, in: china)
        let after = FrameClock.text(at: start.addingTimeInterval(1), in: china)
        XCTAssertEqual(before.time, "23:59")
        XCTAssertEqual(before.day, "12月27日  星期日")
        XCTAssertEqual(after.time, "00:00")
        XCTAssertEqual(after.day, "12月28日  星期一")
        let view = FrameClock(frame: .zero)
        view.update(start)
        let text = view.timeText
        view.update(start.addingTimeInterval(1))
        XCTAssertNotEqual(view.timeText, text)
    }

    @MainActor func testFrameSettingsPersistIndependently() throws {
        let suite = "MyAlbumsStyle-" + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set(30, forKey: "seconds")
        prefs.set(false, forKey: "automatic")
        let album = Album(defaults: prefs, connect: { throw ShareError.unavailable })
        XCTAssertEqual(album.options, FrameOptions())
        album.options.smartLayout = false
        album.options.clock = false
        let relaunched = Album(defaults: prefs)
        XCTAssertEqual(relaunched.options, FrameOptions(smartLayout: false, motion: true, clock: false))
        XCTAssertEqual(relaunched.seconds, 30)
        XCTAssertFalse(relaunched.automatic)
        relaunched.options.motion = false
        XCTAssertFalse(FrameOptions.load(from: prefs).motion)
    }
}
