// Manual on-device smoke test. Run while unlocked, with no screen sharing.
// It displays only the built-in vector scenery for a couple of seconds.
// The simulated Escape is delivered solely to this test app's NSApplication.
import AppKit
import SwiftUI

@main
struct TestPresentation {
    @MainActor static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        guard !Activity.locked, let screen = NSScreen.screens.first else {
            print("A visible, unlocked display is required.")
            exit(2)
        }
        let frame = Presentation()
        let file = Photo(url: URL(fileURLWithPath: "/generated"), modified: nil, size: nil)
        let landscape = ImageRenderer(content: Scenery().frame(width: 1440, height: 900)).cgImage!
        let portrait = ImageRenderer(content: Scenery().frame(width: 600, height: 900)).cgImage!
        let second = ImageRenderer(content: Scenery().frame(width: 520, height: 900).hueRotation(.degrees(45))).cgImage!
        let partner = Photo(url: URL(fileURLWithPath: "/partner"), modified: nil, size: nil)
        let first = FramePage(Slide(photo: file, image: portrait, backdrop: landscape),
                              Slide(photo: partner, image: second, backdrop: portrait))
        var initialTransform: CATransform3D?
        func arrangement(_ view: PictureView) -> CALayer? {
            let stage = view.layer?.sublayers?.first { $0.name == "stage" }
            return stage?.sublayers?.last?.sublayers?.first { $0.name == "arrangement" }
        }
        func fail(_ message: String) -> Never {
            frame.onDismiss = nil
            frame.dismiss()
            print("FAIL — " + message)
            exit(1)
        }
        var sentEscape = false
        frame.onDismiss = {
            if !sentEscape { print("Dismissed before test input. Check for physical input."); exit(2) }
            print("PASS — the presentation closed on the local Escape event.")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { exit(0) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            frame.show(first, options: FrameOptions(), duration: 5)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard let view = application.keyWindow?.contentView as? PictureView,
                  let group = arrangement(view), group.sublayers?.count == 2,
                  let clock = view.subviews.first as? FrameClock, !clock.isHidden,
                  !clock.timeText.isEmpty, !clock.dateText.isEmpty else {
                fail("Missing portrait pair or clock")
            }
            initialTransform = group.presentation()?.transform
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            print("Application active:", application.isActive, "screen:", screen.frame, "idle:", Activity.idle)
            for window in application.windows where window.contentView is PictureView {
                print("Window:", window.frame, "visible:", window.isVisible, "key:", window.isKeyWindow, "level:", window.level.rawValue)
            }
            guard let win = application.windows.first(where: { $0.contentView is PictureView }),
                  win.frame == screen.frame, win.isVisible, win.isKeyWindow else {
                print("FAIL — missing full-screen key window.")
                frame.onDismiss = nil; frame.dismiss(); exit(1)
            }
            print("PASS — key window covers \(win.frame.width) × \(win.frame.height) points.")
            guard let view = win.contentView as? PictureView, let group = arrangement(view) else {
                fail("No photo layers")
            }
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                guard let start = initialTransform, let now = group.presentation()?.transform,
                      start.m11 != now.m11, start.m41 != now.m41 else { fail("No scale or pan movement") }
                print("PASS — paired photos moved and scaled together, with a separate clock.")
            }
            frame.show(FramePage(Slide(photo: file, image: landscape, backdrop: nil)),
                       options: FrameOptions(motion: false, clock: false), duration: 5)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.25) {
            guard frame.visible, let win = application.keyWindow,
                  let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                     context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                     isARepeat: false, keyCode: 53) else { exit(1) }
            guard let view = win.contentView as? PictureView, let group = arrangement(view),
                  group.sublayers?.count == 1, group.animation(forKey: "photoMotion") == nil,
                  group.superlayer?.superlayer?.sublayers?.count == 1,
                  view.subviews.first?.isHidden == true else { fail("Old page, motion or clock still present") }
            print("PASS — single landscape, motion and clock off, outgoing frame released.")
            sentEscape = true
            application.postEvent(event, atStart: true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            frame.onDismiss = nil
            frame.dismiss()
            print("FAIL — input did not dismiss the presentation.")
            exit(1)
        }
        application.run()
    }
}
