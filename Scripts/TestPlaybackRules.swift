// On-device integration test. Only the test model sees a simulated time and
// idle counter. Its single photo is generated locally, in a temporary folder.
import SwiftUI
import IOKit.pwr_mgt

@main
struct TestPlaybackRules {
    struct Failure: Error { let description: String }

    static func simulateVideo() throws {
        var token = IOPMAssertionID(0)
        let code = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn), "MyAlbums test video playback" as CFString, &token)
        guard code == kIOReturnSuccess else { throw Failure(description: "Could not create a test assertion") }
        defer { IOPMAssertionRelease(token) }
        Thread.sleep(forTimeInterval: 2.0)
    }

    @MainActor static func main() throws {
        if CommandLine.arguments.contains("--video-fixture") { try simulateVideo(); return }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        guard !Activity.locked else { throw Failure(description: "Requires an unlocked desktop") }
        Task { @MainActor in
            do { try await run(app); exit(0) }
            catch { print("FAIL", error); exit(1) }
        }
        app.run()
    }

    @MainActor static func run(_ app: NSApplication) async throws {
        let suite = "MyAlbumsTiming-" + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer {
            try? FileManager.default.removeItem(at: root)
            prefs.removePersistentDomain(forName: suite)
        }
        let image = ImageRenderer(content: Scenery().frame(width: 1440, height: 900)).cgImage!
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
            .write(to: root.appendingPathComponent("scenery.png"))
        let base = Calendar.current.startOfDay(for: Date())
        var minute = 479
        var signal = ViewingActivity.none
        let album = Album(defaults: prefs, connect: { root },
                          localNow: { base.addingTimeInterval(Double(minute * 60)) },
                          detectViewing: { signal })
        defer { album.stop() }
        album.rules.scheduled = true
        album.refresh()
        func ready() async throws {
            for _ in 0..<200 {
                if album.ready != nil { return }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            throw Failure(description: "No preloaded frame")
        }
        func visible() -> PictureView? {
            app.windows.first { $0.isVisible && $0.contentView is PictureView }?.contentView as? PictureView
        }
        try await ready()
        album.tick(idle: 600)
        guard visible() == nil else { throw Failure(description: "Started before the allowed interval") }
        minute = 480
        album.tick(idle: 299)
        guard visible() == nil else { throw Failure(description: "Started before five minutes") }
        album.tick(idle: 300)
        guard let view = visible(), view.brightness == 100 else { throw Failure(description: "No daytime page") }
        print("PASS scheduled start after idle threshold")
        try await Task.sleep(nanoseconds: 350_000_000)
        minute = 1320
        album.tick(idle: 301)
        guard visible() === view, view.brightness == 55 else { throw Failure(description: "No live night transition") }
        try await Task.sleep(nanoseconds: 1_350_000_000)
        guard let shade = view.subviews.last, abs(shade.alphaValue - 0.45) < 0.01 else {
            throw Failure(description: "Night overlay didn't settle at 55%")
        }
        print("PASS same single photo dimmed at 22:00")
        minute = 1380
        album.tick(idle: 302)
        guard visible() == nil else { throw Failure(description: "Still presenting after hours") }
        print("PASS automatic playback closed on time")
        try await ready()
        album.play()
        signal = .video
        album.updatePlayback(force: true)
        guard visible()?.brightness == 55 else { throw Failure(description: "Explicit playback was blocked") }
        try await Task.sleep(nanoseconds: 250_000_000)
        album.stop()
        print("PASS manual night playback works outside the allowed period")

        // A separate process holds a real, short-lived display assertion.
        // The main test process must not count its own windows or assertions.
        minute = 600
        signal = .none
        album.rules.protectViewing = false
        album.rules.protectViewing = true
        album.tick(idle: 0)
        try await ready()
        album.tick(idle: 300)
        guard visible()?.brightness == 100 else { throw Failure(description: "No second automatic session") }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["--video-fixture"]
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        for _ in 0..<25 {
            try await Task.sleep(nanoseconds: 50_000_000)
            signal = ViewingDetector.current()
            if signal == .video { break }
        }
        guard signal == .video else { throw Failure(description: "Video assertion not detected") }
        album.updatePlayback(force: true)
        guard visible() == nil, album.playbackStatus.hold == .video else {
            throw Failure(description: "Automatic session did not yield to video")
        }
        print("PASS real display assertion stopped the automatic session")
        while child.isRunning { try await Task.sleep(nanoseconds: 100_000_000) }
        signal = ViewingDetector.current()
        album.updatePlayback(force: true)
        guard album.playbackStatus.hold == .afterViewing else {
            throw Failure(description: "Grace period did not start")
        }
        print("PASS movie exit starts a fresh five-minute wait")
    }
}
