// On-device integration test with generated images and a separate preferences
// suite. All events are posted to this test's own application queue.
import AppKit
import SwiftUI

@main struct TestManualPlayback {
    struct Failure: Error { let description: String }

    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        guard !Activity.locked else { print("Requires an unlocked desktop"); exit(2) }
        Task { @MainActor in
            do { try await run(app); exit(0) }
            catch { print("FAIL", error); exit(1) }
        }
        app.run()
    }

    @MainActor static func run(_ app: NSApplication) async throws {
        let suite = "MyAlbumsManual-" + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer {
            try? FileManager.default.removeItem(at: root)
            prefs.removePersistentDomain(forName: suite)
        }
        for index in 0..<4 {
            let portrait = index < 2
            let art = Scenery().frame(width: portrait ? 490 : 960, height: 680)
                .hueRotation(.degrees(Double(index) * 34))
            let image = ImageRenderer(content: art).cgImage!
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
                .write(to: root.appendingPathComponent("\(index).png"))
        }
        let sample = try Photo.scan(root)
        let names = Set(sample.map(\.id))
        var library = Library(favorites: names, source: .favorites)
        library.create("旅行", members: names)
        try library.save(to: prefs)
        let fixed = ISO8601DateFormatter().date(from: "2026-12-28T08:00:00Z")!
        let index = PhotoIndexer(url: root.appendingPathComponent(".qa/index.sqlite3")) { photo in
            let matching = photo.id == "2.png"
            return PhotoInsight(day: matching ? PhotoDay(exif: "2024:12:28") : nil,
                                labels: [matching ? "ocean" : "tree"], faceCount: 0, shape: "横图")
        }
        let album = Album(defaults: prefs, connect: { root }, localNow: { fixed },
                          detectViewing: { .none }, indexer: index)
        defer { album.stop() }
        album.seconds = 5
        album.rules.nightHours = DailyHours(start: 0, end: 0)
        album.refresh()
        func wait(_ seconds: Double) async throws {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
        func until(_ message: String, _ predicate: () -> Bool) async throws {
            for _ in 0..<150 {
                if predicate() { return }
                try await wait(0.02)
            }
            throw Failure(description: message)
        }
        func require(_ condition: Bool, _ message: String) throws {
            if !condition { throw Failure(description: message) }
        }
        func view() -> PictureView? { app.keyWindow?.contentView as? PictureView }
        func key(_ code: UInt16, _ text: String) async throws {
            guard let win = app.keyWindow,
                  let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                   context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false,
                   keyCode: code) else { throw Failure(description: "Missing key window") }
            app.postEvent(event, atStart: true)
            try await wait(0.09)
        }
        func click(x: CGFloat, y: CGFloat) async throws {
            guard let win = app.keyWindow else { throw Failure(description: "Missing click target") }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                app.postEvent(event, atStart: false)
                try await wait(0.06)
            }
        }
        func page() -> [String]? { album.manual?.page.slides.map(\.photo.id) }
        try await until("No prepared slideshow") { album.ready != nil }
        album.play()
        try await until("Missing manual controls") { view()?.overlay?.visible == true }
        try await wait(0.25)
        guard let picture = view(), let model = picture.overlay else { throw Failure(description: "No view") }
        try require(picture.brightness == 55, "Night shade missing")
        try await key(49, " ")
        let first = page()
        try require(model.controls.paused, "Space did not pause")
        let group = picture.layer?.sublayers?.first { $0.name == "stage" }?
            .sublayers?.last?.sublayers?.first { $0.name == "arrangement" }
        try require(group?.speed == 0, "Motion not paused")
        try await wait(5.12)
        album.tick(idle: 0)
        try require(first == page() && model.controls.paused, "Timer advanced while paused")
        try require(!model.visible, "Overlay was not hidden after 3 seconds")
        try await key(34, "i")
        try require(model.visible && model.controls.details?.albums.contains("旅行") == true &&
                    model.controls.details?.date.hasPrefix("文件修改于") == true, "Photo details unavailable")
        print("PASS paused through interval, motion frozen, controls hidden, I reopened details at 55%")
        try await key(124, "\u{F703}")
        try await until("No second page") { page() != first }
        let second = page()
        try await key(124, "\u{F703}")
        try await until("No third page") { page() != second }
        let third = page()
        try require(Set([first, second, third].compactMap { $0 }.flatMap { $0 }) == names, "Incomplete round")
        try await key(123, "\u{F702}")
        try await until("Did not go back") { page() == second }
        try await key(123, "\u{F702}")
        try await until("Did not reload first page") { page() == first }
        try await key(124, "\u{F703}")
        try await until("Did not restore second page") { page() == second }
        try require(model.controls.paused && model.controls.details != nil, "Navigation lost pause or info")
        print("PASS forward/back history reload and pause across single and paired pages")
        if first?.count == 2 { try await key(123, "\u{F702}") }
        else if third?.count == 2 { try await key(124, "\u{F703}") }
        try await until("Missing paired page on landscape display") { page()?.count == 2 }
        guard let pair = page() else { throw Failure(description: "Missing pair") }
        try await wait(0.25)
        try await click(x: picture.bounds.width * 0.72, y: picture.bounds.midY)
        try require(model.controls.selected == 1 && model.controls.details?.filename == pair[1], "Right photo click failed")
        try await key(3, "f")
        try require(Library.load(from: prefs).favorites == names.subtracting([pair[1]]) &&
                    page() == pair && !model.controls.favorite && model.message != nil, "F affected wrong photo")
        try await key(48, "\t")
        try require(model.controls.selected == 0 && model.controls.favorite, "Tab or left favorite incorrect")
        try await key(19, "2")
        try require(model.controls.selected == 1 && !model.controls.favorite, "2 did not select right")
        try await key(3, "f")
        try require(Library.load(from: prefs) == library, "Favorite did not persist")
        print("PASS photo click, independent favorites, undo, persisted settings and stable Favorites session")
        try await key(34, "i")
        try require(model.controls.details == nil, "Info not hidden")
        let edge = max(16, min(picture.bounds.width, picture.bounds.height) * 0.045)
        // Resume is centered even when the position counter is wider.
        let unit = min(picture.bounds.width, picture.bounds.height)
        let barBottom = edge + (picture.bounds.midX - 218 < unit * 0.27 ? unit * 0.15 : 0)
        try await click(x: picture.bounds.midX, y: barBottom + 29)
        try require(!model.controls.paused, "Transport button did not resume")
        try await wait(5.25)
        try require(page() != pair && view() != nil, "Resume did not rearm the timer")
        try await key(53, "\u{1b}")
        try require(view() == nil && album.manual == nil, "Escape did not close")
        print("PASS clickable transport, timed resume and Escape")
        try await until("Missing automatic preload") { album.ready != nil }
        // The first tick after Escape re-arms the idle policy.
        album.tick(idle: 0)
        album.tick(idle: 299)
        try require(view() == nil, "Slideshow reopened too early")
        album.tick(idle: 300)
        try await until("No automatic view") { view() != nil }
        try require(view()?.overlay == nil, "Controls leaked into automatic playback")
        try await key(3, "f")
        try require(view() == nil && Library.load(from: prefs) == library, "Idle playback intercepted F")
        print("PASS idle playback exits on first input without changing favorites")
        try await until("Did not prepare preview") { album.ready != nil }
        album.preview([sample[0]])
        try await until("No single preview") { view()?.overlay != nil }
        try require(view()?.overlay?.controls.canTurn == false, "Single preview navigation enabled")
        try await key(3, "f")
        try await key(53, "\u{1b}")
        try require(album.framePhotos.count == 3 && album.library.source == .favorites, "Source not restored")
        try require(Set(try Photo.scan(root)) == Set(sample), "Original photos changed")
        print("PASS single photo preview, restore Favorites source and unchanged originals")
        let query = PhotoSearch("往年今日 海边", today: album.catalog.today)
        let results = album.photos.filter { query.matches($0, catalog: album.catalog, library: album.library) }
        try require(results.map(\.id) == ["2.png"], "Date and content filters disagreed")
        album.preview(results)
        try await until("Smart preview unavailable") { view()?.overlay != nil }
        try require(page() == ["2.png"] && view()?.overlay?.controls.canTurn == false, "Wrong smart preview range")
        try await key(53, "\u{1b}")
        try require(album.library.source == .favorites && album.framePhotos.count == 3, "Smart preview changed source")
        album.chooseSource(.topic(.coast))
        try await until("Category preload unavailable") { album.ready?.primary.photo.id == "2.png" }
        album.chooseSource(.anniversary)
        try require(album.framePhotos.map(\.id) == ["2.png"], "Anniversary selection incorrect")
        try require(Set(try Photo.scan(root)) == Set(sample), "Index changed original files")
        print("PASS smart search playback, original source restoration, category and anniversary sources")
    }
}
