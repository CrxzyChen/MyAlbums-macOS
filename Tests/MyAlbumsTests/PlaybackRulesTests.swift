import AppKit
import IOKit.pwr_mgt
import XCTest
@testable import MyAlbums

final class PlaybackRulesTests: XCTestCase {
    func testUnrestrictedDefaultAndIndependentNightPeriod() {
        let rules = PlaybackRules()
        var gate = PlaybackGate()
        for minute in 0..<1440 {
            let status = gate.evaluate(rules, minute: minute, uptime: Double(minute) * 60, activity: .none)
            XCTAssertTrue(status.allows(.automatic))
            XCTAssertEqual(status.brightness, minute >= 22 * 60 || minute < 7 * 60 ? 55 : 100)
        }
        XCTAssertFalse(rules.scheduled)
        XCTAssertTrue(rules.protectViewing)
        XCTAssertFalse(rules.protectAllFullScreen)
    }

    func testScheduleBoundariesAndManualOverride() {
        var rules = PlaybackRules()
        rules.scheduled = true
        var gate = PlaybackGate()
        for minute in [0, 7*60 + 59, 8*60, 22*60 + 59, 23*60, 1439] {
            let status = gate.evaluate(rules, minute: minute, uptime: 1000, activity: .none)
            XCTAssertEqual(status.allows(.automatic), (480..<1380).contains(minute))
            XCTAssertTrue(status.allows(.manual))
        }
        rules.hours = DailyHours(start: 22*60 + 30, end: 6*60)
        XCTAssertEqual(rules.hours.summary, "22:30–次日 06:00")
        XCTAssertTrue(rules.hours.contains(1350))
        XCTAssertTrue(rules.hours.contains(0))
        XCTAssertTrue(rules.hours.contains(359))
        XCTAssertFalse(rules.hours.contains(360))
        XCTAssertFalse(rules.hours.contains(1349))
        rules.hours.end = rules.hours.start
        XCTAssertEqual(rules.hours.summary, "全天")
        XCTAssertTrue((0..<1440).allSatisfy(rules.hours.contains))
    }

    func testLocalTimeFollowsZoneAndDaylightSavings() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let last = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-03-08T09:59:59Z"))
        XCTAssertEqual(DailyHours.localMinute(at: last, calendar: calendar), 119)
        XCTAssertEqual(DailyHours.localMinute(at: last.addingTimeInterval(1), calendar: calendar), 180)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        XCTAssertEqual(DailyHours.localMinute(at: last, calendar: calendar), 17 * 60 + 59)
    }

    func testPlaybackWaitsFiveMinutesAfterVideoAndRechecksSchedule() {
        var gate = PlaybackGate()
        var rules = PlaybackRules()
        func check(_ seconds: Double, _ activity: ViewingActivity) -> PlaybackStatus {
            gate.evaluate(rules, minute: 23 * 60 + 30, uptime: seconds, activity: activity)
        }
        XCTAssertEqual(check(1000, .video).hold, .video)
        XCTAssertEqual(check(1200, .fullScreen).hold, .fullScreen)
        XCTAssertTrue(check(2000, .video).allows(.manual))
        XCTAssertEqual(check(2100, .none).hold, .afterViewing)
        XCTAssertEqual(check(2399.99, .none).hold, .afterViewing)
        XCTAssertNil(check(2400, .none).hold)
        XCTAssertNil(check(2500, .otherFullScreen).hold)
        rules.protectAllFullScreen = true
        XCTAssertEqual(check(2501, .otherFullScreen).hold, .fullScreen)
        rules.protectViewing = false
        XCTAssertNil(check(2502, .video).hold)
        rules.scheduled = true
        XCTAssertEqual(check(2600, .video).hold, .outsideHours)
        rules.nightMode = false
        XCTAssertEqual(check(2700, .none).brightness, 100)
    }

    func testDisplayPowerRequestsExcludeRemoteDesktopSystemSleepAndOwnProcess() {
        let display = CGRect(x: 0, y: 0, width: 1920, height: 1200)
        let window = ViewingDetector.Window(owner: 30, layer: 0, bounds: display.insetBy(dx: 200, dy: 100))
        func signal(_ name: String, pid: pid_t = 30, type: String = kIOPMAssertionTypeNoDisplaySleep,
                    reason: String = "", level: Int = 255) -> ViewingActivity {
            let item = ViewingDetector.Assertion(owner: pid, type: type, level: level, process: name, reason: reason)
            return ViewingDetector.classify(windows: [window], assertions: [item], display: display,
                                            foreground: 30, foregroundBundle: "", ownPID: 10)
        }
        XCTAssertEqual(signal("ToDesk_Service"), .none)
        XCTAssertEqual(signal("caffeinate"), .none)
        XCTAssertEqual(signal("powerd"), .none)
        XCTAssertEqual(signal("Browser", level: 0), .none)
        XCTAssertEqual(signal("Music", type: "PreventUserIdleSystemSleep"), .none)
        XCTAssertEqual(signal("Agent", pid: 33), .none)
        XCTAssertEqual(signal("MyAlbums", pid: 10, reason: "video"), .none)
        XCTAssertEqual(signal("QuickTime Player"), .video)
        XCTAssertEqual(signal("WebKit GPU", pid: 40, type: kIOPMAssertionTypePreventUserIdleDisplaySleep,
                              reason: "Video playback"), .video)
    }

    func testFullscreenDetectionIgnoresMaximizedEditorAndMyAlbums() {
        let display = CGRect(x: 0, y: 0, width: 1920, height: 1200)
        func signal(_ bundle: String, owner: pid_t = 15, front: pid_t = 15, height: Double = 1200) -> ViewingActivity {
            let window = ViewingDetector.Window(owner: owner, layer: 0,
                bounds: CGRect(x: 0, y: 0, width: 1920, height: height))
            return ViewingDetector.classify(windows: [window], assertions: [], display: display,
                                            foreground: front, foregroundBundle: bundle, ownPID: 10)
        }
        XCTAssertEqual(signal("com.apple.iWork.Keynote"), .fullScreen)
        XCTAssertEqual(signal("com.microsoft.Powerpoint"), .fullScreen)
        XCTAssertEqual(signal("com.google.Chrome"), .fullScreen)
        XCTAssertEqual(signal("com.apple.Safari", height: 1176), .none)
        XCTAssertEqual(signal("com.apple.Safari", front: 40), .none)
        XCTAssertEqual(signal("local.myalbums.frame", owner: 10, front: 10), .none)
        XCTAssertEqual(signal("com.openai.codex"), .otherFullScreen)
    }

    func testAudioFallbackOnlyChecksAVisibleForegroundPlayer() {
        let display = CGRect(x: 0, y: 0, width: 1920, height: 1200)
        let player = ViewingDetector.Window(owner: 15, layer: 0, bounds: display.insetBy(dx: 200, dy: 200))
        var queried = [pid_t]()
        func signal(_ bundle: String, pid: pid_t = 15, playing: Bool = true) -> ViewingActivity {
            ViewingDetector.classify(windows: [player], assertions: [], display: display,
                                     foreground: pid, foregroundBundle: bundle, ownPID: 10) {
                queried.append($0)
                return playing
            }
        }
        XCTAssertEqual(signal("com.apple.Music"), .none)
        XCTAssertEqual(signal("com.apple.Safari"), .none)
        XCTAssertEqual(signal("org.videolan.vlc", pid: 37), .none)
        XCTAssertTrue(queried.isEmpty)
        XCTAssertEqual(signal("org.videolan.vlc"), .video)
        XCTAssertEqual(signal("com.apple.QuickTimePlayerX", playing: false), .none)
        XCTAssertEqual(queried, [15, 15])
    }

    @MainActor func testPreferencesSurviveRelaunchWithoutChangingOriginalOptions() throws {
        let suite = "MyAlbumsRules-" + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set(10, forKey: "seconds")
        prefs.set(false, forKey: "frame.clock")
        let app = Album(defaults: prefs, detectViewing: { .none })
        app.rules.scheduled = true
        app.rules.hours = DailyHours(start: 21*60, end: 4*60)
        app.rules.nightBrightness = 40
        app.rules.protectAllFullScreen = true
        let restarted = Album(defaults: prefs)
        XCTAssertEqual(app.rules, restarted.rules)
        XCTAssertEqual(restarted.seconds, 10)
        XCTAssertFalse(restarted.options.clock)
        XCTAssertTrue(restarted.automatic)
        var bad = app.rules
        bad.nightBrightness = -30
        bad.save(to: prefs)
        XCTAssertEqual(PlaybackRules.load(from: prefs), PlaybackRules())
        bad = app.rules
        bad.hours.end = 1441
        bad.save(to: prefs)
        XCTAssertEqual(PlaybackRules.load(from: prefs), PlaybackRules())
    }

    @MainActor func testNightOverlayCoversClockAndRestoresWithoutReloading() throws {
        let view = PictureView(frame: NSRect(x: 0, y: 0, width: 960, height: 600))
        let shade = try XCTUnwrap(view.subviews.last)
        XCTAssertTrue(view.subviews.first is FrameClock)
        XCTAssertEqual(shade.frame, view.bounds)
        XCTAssertEqual(shade.alphaValue, 0)
        view.setBrightness(55, animated: false)
        XCTAssertEqual(view.brightness, 55)
        XCTAssertEqual(shade.alphaValue, 0.45, accuracy: 0.001)
        view.setBrightness(100, animated: false)
        XCTAssertEqual(shade.alphaValue, 0)
    }

    @MainActor func testDetectorAndClockAreReevaluatedDuringSession() throws {
        let suite = "MyAlbumsSession-" + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let now = Calendar.current.startOfDay(for: Date())
        var time = now.addingTimeInterval(6 * 3600)
        var signal = ViewingActivity.none
        let album = Album(defaults: prefs, localNow: { time }, detectViewing: { signal })
        XCTAssertEqual(album.playbackStatus.brightness, 55)
        time = now.addingTimeInterval(10 * 3600)
        signal = .fullScreen
        album.updatePlayback(force: true)
        XCTAssertEqual(album.playbackStatus.brightness, 100)
        XCTAssertEqual(album.playbackStatus.hold, .fullScreen)
        signal = .none
        album.updatePlayback(force: true)
        XCTAssertEqual(album.playbackStatus.hold, .afterViewing)
        album.rules.protectViewing = false
        XCTAssertNil(album.playbackStatus.hold)
    }
}
