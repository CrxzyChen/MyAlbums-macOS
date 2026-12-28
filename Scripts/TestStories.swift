// Window integration test. Only the app's built-in vector scenery and an
// isolated library are used. No external keyboard or mouse events are sent.
import SwiftUI
import AppKit

@main struct TestStories {
    struct Failure: Error { let reason: String }

    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        guard !Activity.locked else { print("Please run on an unlocked desktop"); exit(2) }
        Task { @MainActor in
            do { try await run(app); exit(0) }
            catch { print("FAIL", error); exit(1) }
        }
        app.run()
    }

    @MainActor static func run(_ app: NSApplication) async throws {
        let suite = "MyAlbumsStories-" + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer {
            try? FileManager.default.removeItem(at: root)
            preferences.removePersistentDomain(forName: suite)
        }
        func check(_ value: Bool, _ reason: String) throws {
            if !value { throw Failure(reason: reason) }
        }
        func until(_ reason: String, _ condition: () -> Bool) async throws {
            for _ in 0..<320 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(25))
            }
            throw Failure(reason: reason)
        }
        for i in 0..<5 {
            let scene = Scenery().frame(width: i.isMultiple(of: 2) ? 1100 : 450, height: 680)
                .hueRotation(.degrees(Double(i) * 37))
            let picture = ImageRenderer(content: scene).cgImage!
            try NSBitmapImageRep(cgImage: picture).representation(using: .png, properties: [:])!
                .write(to: root.appendingPathComponent("\(i).png"))
        }
        let index = PhotoIndexer(url: root.appendingPathComponent(".test/index.sqlite3")) { p in
            let i = Int(p.id.prefix(1))!
            let quality = PhotoQuality(focus: 30, luminance: 130, contrast: 61, clipping: 0.02,
                horizontal: UInt64(i) &* 0x9E3779B97F4A7C15, vertical: 0, aspect: 1.6, red: 0, blue: 0)
            return PhotoInsight(day: PhotoDay(exif: "2025:06:0\(5-i)"), labels: [i == 4 ? "food" : "mountain"],
                                faceCount: 0, shape: "横图", quality: quality)
        }
        let library = Library(favorites: ["4.png"], hidden: ["0.png"], source: .favorites)
        try library.save(to: preferences)
        var viewing = ViewingActivity.none
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let night = calendar.date(from: DateComponents(year: 2026, month: 9, day: 1, hour: 23))!
        let model = Album(defaults: preferences, connect: { root }, localNow: { night },
                          detectViewing: { viewing }, indexer: index)
        defer { model.stop() }
        model.seconds = 5
        model.refresh()
        func view() -> PictureView? { app.windows.compactMap { $0.contentView as? PictureView }.first { $0.window?.isVisible == true } }
        func send(_ command: ManualCommand) throws {
            guard let overlay = view()?.overlay else { throw Failure(reason: "No manual controls") }
            overlay.command(command)
        }
        func current() -> String? { model.manual?.focused.photo.id }
        try await until("No memory") { !model.stories.isEmpty && model.ready != nil }
        let story = model.stories.first { $0.id == "topic:scenery" }!
        try check(story.photos.map(\.id) == ["3.png","2.png","1.png"], "Wrong chronological order or leaked hidden image")
        model.preview(story.photos, storyTitle: story.title)
        try await until("Missing title") { view()?.storyCaption?.number == 1 }
        try check(model.indexPlan.limit <= 1, "Manual playback did not throttle indexing")
        try check(view()?.storyCaption?.title == story.title && view()?.brightness == 55, "Cover / night shade")
        try check(current() == "3.png" && view()?.overlay?.controls.atBeginning == true, "Wrong opening")
        try send(.pause)
        try send(.previous)
        try check(current() == "3.png" && model.manual?.paused == true, "Previous wrapped or did not pause")
        try send(.favorite)
        try send(.info)
        try send(.next)
        try await until("Failed to step forward") { current() == "2.png" }
        try check(view()?.storyCaption?.subtitle == "2025年6月3日" && model.manual?.showingInfo == true, "Date / info")
        try send(.previous)
        try await until("Failed to go back") { current() == "3.png" }
        try send(.next)
        try await until("History") { current() == "2.png" }
        try send(.pause)
        try await until("Timed transition") { current() == "1.png" }
        try check(view()?.overlay?.controls.atEnd == true, "Final controls")
        try await until("Story did not finish") { view() == nil && model.ready != nil }
        try check(model.story == nil && model.library.source == .favorites &&
                  Set(model.framePhotos.map(\.id)) == ["3.png","4.png"], "One-off preview overwrote the source")
        print("PASS title, chronology, night mode, pause, history, favorite, timed transition, completion and source restoration")
        model.chooseSource(.memory(story.id))
        try await until("No story preloaded") { model.ready?.primary.photo.id == "3.png" && model.story != nil }
        model.tick(idle: 299)
        try check(view() == nil, "Automatic show started early")
        if !ProcessInfo.processInfo.isLowPowerModeEnabled && ProcessInfo.processInfo.thermalState == .nominal {
            try check(model.indexPlan.reason == .idle, "Idle indexing did not accelerate before the show")
        }
        model.tick(idle: 301)
        try await until("No automatic story") { view()?.storyCaption?.number == 1 }
        try check(model.indexPlan.limit <= 1, "Automatic playback did not throttle indexing")
        try check(view()?.overlay == nil, "Automatic show has manual controls")
        try await until("No automatic advance") { view()?.storyCaption?.number == 2 }
        viewing = .video
        model.updatePlayback(force: true)
        try check(view() == nil, "Viewing protection did not end automatic story")
        try check(model.indexPlan.limit <= 1, "Video playback did not throttle indexing")
        try await until("Idle restart did not reset to first") { model.ready?.primary.photo.id == "3.png" }
        model.edit { $0.editMemories { $0.hidden.insert(story.id) } }
        try check(model.library.source == nil && model.framePhotos.isEmpty && model.ready == nil, "Hidden source broadened")
        print("PASS simulated 299/301s idle boundary, automatic chapter, video interruption, hidden source")
    }
}
