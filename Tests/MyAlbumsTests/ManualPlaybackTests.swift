import AppKit
import ImageIO
import XCTest
@testable import MyAlbums

final class ManualPlaybackTests: XCTestCase {
    private func slide(_ name: String, date: String? = nil, modified: Date? = nil) -> Slide {
        let image = CGContext(data: nil, width: 32, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        let photo = Photo(url: URL(fileURLWithPath: "/fixture/" + name), modified: modified, size: nil, relativePath: name)
        return Slide(photo: photo, image: image, backdrop: nil, captureDay: date.flatMap(PhotoDay.init(exif:)))
    }

    func testImageIOOriginalDateSurvivesThumbnailAndOrientation() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        let props: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2020:02:29 23:58:45"]
        ]
        CGImageDestinationAddImage(file, slide("test").image, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(file))
        let photo = Photo(url: url, modified: Date(), size: 1024)
        let result = try XCTUnwrap(Slide.load(photo, longEdge: 24))
        XCTAssertEqual(result.captureDay?.text, "2020年2月29日")
        XCTAssertFalse(result.isPortrait)
        XCTAssertEqual(result.image.width, 24)
        XCTAssertNotNil(photo.decode(longEdge: 12))
    }

    func testAnniversaryAndCalendarBoundaries() throws {
        let today = try XCTUnwrap(PhotoDay(exif: "2026:01:01 00:01:00"))
        XCTAssertEqual(today.relative(to: today), "今天")
        XCTAssertEqual(PhotoDay(exif: "2025:12:31")?.relative(to: today), "昨天")
        XCTAssertEqual(PhotoDay(exif: "2025:12:29")?.relative(to: today), "3 天前")
        XCTAssertEqual(PhotoDay(exif: "2025:10:25")?.relative(to: today), "2 个月前")
        XCTAssertEqual(PhotoDay(exif: "2024:01:01")?.relative(to: today), "2 年前的今天")
        XCTAssertEqual(PhotoDay(exif: "2023:03:20")?.relative(to: today), "2 年前")
        XCTAssertNil(PhotoDay(exif: "2027:01:01")?.relative(to: today))
        for invalid in ["2023:02:29", "0000:00:00", "03:04:19", "2025-01-01", "2024:13:02", "X", ""] {
            XCTAssertNil(PhotoDay(exif: invalid))
        }
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2025-12-31T18:01:00Z"))
        XCTAssertEqual(PhotoDay(date, zone: TimeZone(identifier: "Asia/Shanghai")!), today)
    }

    func testMissingCaptureDayDoesNotInventAnniversary() throws {
        let item = slide("旅行/黄山.png", modified: Date(timeIntervalSince1970: 1_500_000_000))
        var library = Library()
        library.create("夏天", members: [item.photo.id])
        library.create("最爱", members: [item.photo.id])
        library.create("无关")
        let today = PhotoDay(Date())
        let details = PhotoDetails(item, library: library, today: today)
        XCTAssertTrue(details.date.hasPrefix("文件修改于 "))
        XCTAssertNil(details.relative)
        XCTAssertEqual(details.albums, "夏天  ·  最爱  ·  旅行")
        XCTAssertEqual(details.filename, "黄山.png")
        let unknown = PhotoDetails(slide("test.png"), library: library, today: today)
        XCTAssertEqual(unknown.date, "拍摄日期未知")
        XCTAssertEqual(unknown.albums, "MyAlbums")
    }

    func testSelectingEachPortraitKeepsDetailsAndFavoriteIndependent() throws {
        let left = slide("a.png", date: "2023:02:14")
        let right = slide("b.png", date: "2018:05:03")
        let session = ManualPlayback(FramePage(left, right))
        let library = Library(favorites: [right.photo.id])
        func state() -> ManualControls {
            session.controls(library: library, total: 2, today: PhotoDay(exif: "2026:02:14")!)
        }
        XCTAssertNil(state().details)
        XCTAssertFalse(state().canTurn)
        session.showingInfo = true
        XCTAssertEqual(state().position, "1 / 2")
        XCTAssertEqual(state().details?.relative, "3 年前的今天")
        XCTAssertFalse(state().favorite)
        session.select(1)
        XCTAssertEqual(state().position, "2 / 2")
        XCTAssertEqual(state().details?.date, "2018年5月3日")
        XCTAssertTrue(state().favorite)
        session.select(2)
        XCTAssertEqual(session.focused.photo, right.photo)
    }

    func testHistoryRetainsOrderAndDropsInvalidPartners() {
        let a = slide("a"), b = slide("b"), c = slide("c"), d = slide("d")
        let first = FramePage(a, b), second = FramePage(c), third = FramePage(d)
        let session = ManualPlayback(first)
        session.paused = true
        session.select(1)
        session.move(.next, to: second)
        XCTAssertEqual(session.selected, 0)
        session.move(.next, to: third)
        XCTAssertEqual(session.target(.previous), [c.photo])
        session.move(.previous, to: second)
        XCTAssertEqual(session.target(.previous), [a.photo, b.photo])
        XCTAssertEqual(session.target(.next), [d.photo])
        XCTAssertTrue(session.paused)
        session.filterHistory(allowing: [a.photo, c.photo, d.photo])
        XCTAssertNil(session.target(.previous))
        XCTAssertEqual(session.target(.next), [d.photo])
        session.filterHistory(allowing: [c.photo])
        XCTAssertNil(session.target(.next))
        XCTAssertNil(session.lastPage)
    }

    func testBackFromFirstThenForwardReturnsToFirst() {
        let first = FramePage(slide("one"))
        let prior = FramePage(slide("two"), slide("three"))
        let session = ManualPlayback(first)
        session.move(.previous, to: prior)
        XCTAssertEqual(session.controls(library: Library(), total: 3, today: PhotoDay(Date())).position, "2 / 3")
        XCTAssertEqual(session.target(.next), [first.primary.photo])
        session.move(.next, to: first)
        XCTAssertNil(session.target(.next))
        XCTAssertEqual(session.target(.previous), prior.slides.map(\.photo))
    }

    @MainActor func testKeyboardCommandsLeaveSystemShortcutsAlone() {
        func key(_ code: UInt16, _ text: String = "", _ modifiers: NSEvent.ModifierFlags = []) -> ManualCommand? {
            ManualCommand.key(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: 0, windowNumber: 0, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!)
        }
        XCTAssertEqual(key(123, "", .function), .previous)
        XCTAssertEqual(key(124), .next)
        XCTAssertEqual(key(49), .pause)
        XCTAssertEqual(key(48), .switchSide)
        XCTAssertEqual(key(53), .exit)
        XCTAssertEqual(key(3, "F", .shift), .favorite)
        XCTAssertEqual(key(34, "i"), .info)
        XCTAssertEqual(key(19, "2"), .select(1))
        XCTAssertNil(key(3, "f", .command))
        XCTAssertNil(key(124, "", .control))
        XCTAssertNil(key(0, "a"))
    }
}
