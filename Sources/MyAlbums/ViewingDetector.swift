import AppKit
import CoreAudio
import IOKit.pwr_mgt

/// Never captures the screen or sound, inspects window titles, reads URLs
/// or keeps an activity history.
enum ViewingDetector {
    struct Window {
        let owner: pid_t
        let layer: Int
        let bounds: CGRect
    }

    struct Assertion {
        let owner: pid_t
        let type: String
        let level: Int
        let process: String
        let reason: String

        var preventsDisplaySleep: Bool {
            level > 0 && (type == kIOPMAssertionTypePreventUserIdleDisplaySleep ||
                          type == kIOPMAssertionTypeNoDisplaySleep)
        }

        var isUtility: Bool {
            let name = process.lowercased()
            return name.hasPrefix("todesk") || name.hasPrefix("teamviewer") ||
                name.hasPrefix("anydesk") || name.hasPrefix("amphetamine") ||
                ["powerd", "caffeinate", "screensharingd", "ardagent", "windowserver"].contains(name)
        }

        // WebKit and Chromium may own the display assertion in a helper
        // process that has no window. A system-sleep-only audio assertion
        // must not count as video.
        var indicatesVideo: Bool {
            let text = reason.lowercased()
            return ["video", "movie", "avplayer", "com.apple.coremedia.iq", "media playback", "presentation",
                    "slideshow", "视频播放", "幻灯片"].contains { text.contains($0) }
        }
    }

    // Full-screen editing and remote desktop windows are common on a Mac
    // mini. Limit this fallback to players, slide viewers and browsers unless
    // the user explicitly asks to protect every full-screen app.
    static func isPlayer(_ identifier: String) -> Bool {
        let app = identifier.lowercased()
        let players = ["com.apple.quicktimeplayerx", "com.apple.tv", "org.videolan.vlc",
                       "com.colliderli.iina", "io.mpv", "org.mpv", "com.tencent.tenvideo",
                       "com.bilibili", "com.iqiyi", "com.elgato.eyetv", "com.firecore.infuse"]
        return players.contains { app == $0 || app.hasPrefix($0 + ".") }
    }

    static func presentsMedia(_ identifier: String) -> Bool {
        let app = identifier.lowercased()
        let common = ["com.apple.keynote", "com.apple.iwork.keynote", "com.microsoft.powerpoint",
                      "com.kingsoft.wpsoffice", "org.libreoffice.script", "com.apple.preview",
                      "com.adobe.reader", "com.adobe.acrobat", "com.apple.photos",
                      "com.apple.safari", "com.google.chrome",
                      "org.mozilla.firefox", "com.microsoft.edgemac", "com.brave.browser",
                      "org.chromium.chromium", "company.thebrowser.browser", "com.vivaldi.vivaldi",
                      "com.operasoftware.opera"]
        return isPlayer(app) || common.contains { app == $0 || app.hasPrefix($0 + ".") }
    }

    static func classify(windows: [Window], assertions: [Assertion], display: CGRect,
                         foreground: pid_t?, foregroundBundle: String, ownPID: pid_t,
                         outputActive: (pid_t) -> Bool = { _ in false }) -> ViewingActivity {
        let visible = windows.filter {
            $0.owner != ownPID && $0.layer >= 0 && $0.bounds.width >= 80 && $0.bounds.height >= 60
        }
        let main = display.insetBy(dx: 2, dy: 2)
        let fullScreen = visible.contains(where: {
            $0.owner == foreground && !main.isEmpty && $0.bounds.contains(main)
        })
        if fullScreen && presentsMedia(foregroundBundle) { return .fullScreen }
        for item in assertions where item.owner != ownPID && item.preventsDisplaySleep && !item.isUtility {
            if item.indicatesVideo || visible.contains(where: { $0.owner == item.owner && $0.layer == 0 }) {
                return .video
            }
        }
        if let foreground, isPlayer(foregroundBundle),
           visible.contains(where: { $0.owner == foreground }), outputActive(foreground) {
            return .video
        }
        return fullScreen ? .otherFullScreen : .none
    }

    // Query one Boolean for a known foreground player. Do not create a tap,
    // open a device, or treat music playing in an unrelated app as a movie.
    static func hasAudioOutput(_ owner: pid_t) -> Bool {
        guard #available(macOS 14.2, *) else { return false }
        var pid = owner
        var process = AudioObjectID(kAudioObjectUnknown)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                         UInt32(MemoryLayout<pid_t>.size), &pid, &size, &process) == noErr,
              process != kAudioObjectUnknown else { return false }
        address.mSelector = kAudioProcessPropertyIsRunningOutput
        var running: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &running) == noErr && running != 0
    }

    static func current() -> ViewingActivity {
        let foreground = NSWorkspace.shared.frontmostApplication
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        let windows: [Window] = (list as? [[String: Any]] ?? []).compactMap { row in
            guard let owner = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let layer = row[kCGWindowLayer as String] as? Int,
                  (row[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let rect = row[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: rect) else { return nil }
            return Window(owner: owner, layer: layer, bounds: bounds)
        }
        var values: Unmanaged<CFDictionary>?
        var assertions: [Assertion] = []
        if IOPMCopyAssertionsByProcess(&values) == kIOReturnSuccess,
           let table = values?.takeRetainedValue() as? [NSNumber: [[String: Any]]] {
            for (pid, rows) in table {
                for row in rows {
                    guard let type = row[kIOPMAssertionTypeKey] as? String else { continue }
                    assertions.append(Assertion(owner: pid.int32Value, type: type,
                        level: row[kIOPMAssertionLevelKey] as? Int ?? 0,
                        process: row["Process Name"] as? String ?? "",
                        reason: row[kIOPMAssertionNameKey] as? String ?? ""))
                }
            }
        }
        return classify(windows: windows, assertions: assertions, display: CGDisplayBounds(CGMainDisplayID()),
                        foreground: foreground?.processIdentifier, foregroundBundle: foreground?.bundleIdentifier ?? "",
                        ownPID: getpid(), outputActive: hasAudioOutput)
    }
}
