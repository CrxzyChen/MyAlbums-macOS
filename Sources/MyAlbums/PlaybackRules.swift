import Foundation

/// Wall-clock minutes, not elapsed time since midnight. Re-evaluating these
/// against local calendar components also handles sleep and time-zone changes.
struct DailyHours: Codable, Equatable {
    var start: Int
    var end: Int

    var valid: Bool { (0..<1440).contains(start) && (0..<1440).contains(end) }
    var crossesMidnight: Bool { start > end }

    func contains(_ minute: Int) -> Bool {
        if start == end { return true }
        return crossesMidnight ? minute >= start || minute < end : minute >= start && minute < end
    }

    static func clock(_ minute: Int) -> String {
        String(format: "%02d:%02d", minute / 60, minute % 60)
    }

    var summary: String {
        if start == end { return "全天" }
        return Self.clock(start) + "–" + (crossesMidnight ? "次日 " : "") + Self.clock(end)
    }

    static func localMinute(at date: Date, calendar: Calendar = .autoupdatingCurrent) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }
}

struct PlaybackRules: Equatable, Codable {
    var scheduled = false
    var hours = DailyHours(start: 8 * 60, end: 23 * 60)
    var protectViewing = true
    var protectAllFullScreen = false
    var nightMode = true
    var nightHours = DailyHours(start: 22 * 60, end: 7 * 60)
    var nightBrightness = 55

    static let storageKey = "myalbums.playbackRules.v1"
    static let brightnessRange = 20...90
    static func load(from defaults: UserDefaults) -> PlaybackRules {
        guard let data = defaults.data(forKey: storageKey),
              let rules = try? JSONDecoder().decode(Self.self, from: data),
              rules.hours.valid, rules.nightHours.valid,
              brightnessRange.contains(rules.nightBrightness) else { return Self() }
        return rules
    }

    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.storageKey) }
    }

    func brightness(at minute: Int) -> Int {
        nightMode && nightHours.contains(minute) ? nightBrightness : 100
    }
}

enum ViewingActivity: Equatable {
    case none, video, fullScreen, otherFullScreen
}

enum PlaybackMode {
    case manual, automatic
}

struct PlaybackStatus: Equatable {
    enum Hold: String { case outsideHours, video, fullScreen, afterViewing }
    var hold: Hold?
    var brightness: Int

    func allows(_ mode: PlaybackMode) -> Bool { mode == .manual || hold == nil }
}

/// Only an automatic session yields to the daily schedule or another app.
/// A movie ending does not count as five minutes of actual desktop idleness.
struct PlaybackGate {
    private var wasViewing = false
    private var resumeAt: TimeInterval = 0

    mutating func evaluate(_ rules: PlaybackRules, minute: Int, uptime: TimeInterval,
                           activity: ViewingActivity) -> PlaybackStatus {
        let watching = rules.protectViewing && activity != .none &&
            (activity != .otherFullScreen || rules.protectAllFullScreen)
        if !rules.protectViewing { resumeAt = 0 }
        else if wasViewing && !watching { resumeAt = uptime + IdlePolicy.delay }
        wasViewing = watching
        var hold: PlaybackStatus.Hold?
        if rules.scheduled && !rules.hours.contains(minute) { hold = .outsideHours }
        else if watching { hold = activity == .video ? .video : .fullScreen }
        else if uptime < resumeAt { hold = .afterViewing }
        return PlaybackStatus(hold: hold, brightness: rules.brightness(at: minute))
    }
}
