import AppKit
import QuartzCore
import SwiftUI

private final class NightShade: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class PictureView: NSView {
    private let stage = CALayer()
    private let clock = FrameClock()
    private let shade = NightShade()
    private(set) var overlay: ManualOverlayModel?
    private weak var arrangement: CALayer?
    private(set) var brightness = 100
    private var pageIndex = 0
    private var titleView: NSHostingView<StoryTitleView>?
    private(set) var storyCaption: StoryCaption?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        stage.name = "stage"
        stage.frame = bounds
        stage.masksToBounds = true
        stage.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer?.addSublayer(stage)
        let unit = min(bounds.width, bounds.height) * 0.058
        clock.frame = NSRect(x: bounds.maxX - 6 * unit, y: 0, width: 6 * unit, height: 5 * unit)
        clock.autoresizingMask = [.minXMargin, .maxYMargin]
        clock.isHidden = true
        addSubview(clock)
        // A neutral foreground shade dims the clock and photo together.
        // This never changes display hardware or the user's desktop.
        shade.frame = bounds
        shade.autoresizingMask = [.width, .height]
        shade.wantsLayer = true
        shade.layer?.backgroundColor = NSColor.black.cgColor
        shade.alphaValue = 0
        addSubview(shade)
    }

    required init?(coder: NSCoder) { nil }

    func updateClock(_ now: Date = Date()) {
        clock.update(now)
    }

    func installOverlay(_ model: ManualOverlayModel) {
        overlay = model
        let host = NSHostingView(rootView: ManualOverlay(model: model))
        host.sizingOptions = []
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host, positioned: .below, relativeTo: shade)
        model.selectPhoto = { [weak self, weak model] x in
            guard let self, let pair = self.arrangement, let slots = pair.sublayers,
                  slots.count == 2 else { return }
            // Two portrait photos can have different widths. Use the moving
            // gutter rather than assuming the join is at the display center.
            let join = (slots[0].frame.maxX + slots[1].frame.minX) / 2
            let live = pair.presentation() ?? pair
            let divider = live.convert(CGPoint(x: join, y: pair.bounds.midY), to: live.superlayer)
            model?.command(.select(x < divider.x ? 0 : 1))
        }
    }

    func setPaused(_ paused: Bool) {
        guard let group = arrangement, (group.speed == 0) != paused else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if paused {
            let local = group.convertTime(CACurrentMediaTime(), from: nil)
            group.speed = 0
            group.timeOffset = local
        } else {
            let held = group.timeOffset
            group.speed = 1
            group.timeOffset = 0
            group.beginTime = 0
            group.beginTime = group.convertTime(CACurrentMediaTime(), from: nil) - held
        }
        CATransaction.commit()
    }

    func setBrightness(_ percent: Int, animated: Bool) {
        let target = min(100, max(20, percent))
        guard target != brightness else { return }
        brightness = target
        let darkness = 1 - CGFloat(target) / 100
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 1.2
                shade.animator().alphaValue = darkness
            }
        } else {
            shade.alphaValue = darkness
        }
    }

    func show(_ page: FramePage, options: FrameOptions, duration: TimeInterval, animated: Bool,
              navigating: Bool = false,
              caption: StoryCaption? = nil,
              reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let previous = stage.sublayers?.last
        let surface = CALayer()
        surface.frame = stage.bounds
        surface.backgroundColor = NSColor.black.cgColor
        let slides = page.slides
        for (index, slide) in slides.enumerated() {
            let background = CALayer()
            background.frame = surface.bounds
            background.contentsGravity = .resizeAspectFill
            background.masksToBounds = true
            background.contents = slide.backdrop
            if index == 1 {
                let blend = CAGradientLayer()
                blend.frame = background.bounds
                blend.startPoint = CGPoint(x: 0.26, y: 0.5)
                blend.endPoint = CGPoint(x: 0.74, y: 0.5)
                blend.colors = [NSColor.clear.cgColor, NSColor.black.cgColor]
                background.mask = blend
            }
            surface.addSublayer(background)
        }
        let shade = CALayer()
        shade.frame = surface.bounds
        shade.backgroundColor = NSColor.black.withAlphaComponent(0.54).cgColor
        surface.addSublayer(shade)
        let arrangement = CALayer()
        self.arrangement = arrangement
        arrangement.name = "arrangement"
        arrangement.frame = surface.bounds
        let ratios = slides.map { CGFloat($0.image.width) / CGFloat($0.image.height) }
        for (slide, rect) in zip(slides, FrameGeometry.slots(aspects: ratios, in: arrangement.bounds)) {
            let photo = CALayer()
            photo.frame = rect
            photo.contentsGravity = .resizeAspect
            photo.minificationFilter = .trilinear
            photo.contents = slide.image
            arrangement.addSublayer(photo)
        }
        surface.addSublayer(arrangement)
        if options.motion && !reduceMotion {
            animate(arrangement, duration: duration)
        }
        stage.addSublayer(surface)
        if let previous, animated && !reduceMotion {
            // Overlay the new opaque page, keeping the outgoing motion alive
            // until the dissolve completes. The clock stays above both.
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = navigating ? 0.2 : min(1.05, duration * 0.16)
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            // The movement repeats indefinitely, so a completion block on
            // the entire transaction could keep old images alive forever.
            DispatchQueue.main.asyncAfter(deadline: .now() + fade.duration) { [weak previous] in
                previous?.removeFromSuperlayer()
            }
            surface.add(fade, forKey: "dissolve")
        } else {
            previous?.removeFromSuperlayer()
        }
        clock.isHidden = !options.clock
        titleView?.removeFromSuperview()
        titleView = nil
        storyCaption = caption
        if let caption {
            let host = NSHostingView(rootView: StoryTitleView(caption: caption))
            host.sizingOptions = []
            host.frame = bounds
            host.autoresizingMask = [.width, .height]
            addSubview(host, positioned: .below, relativeTo: clock)
            titleView = host
        }
        updateClock()
        pageIndex += 1
        CATransaction.commit()
    }

    private func animate(_ arrangement: CALayer, duration: TimeInterval) {
        let full = arrangement.bounds
        let pose = FrameGeometry.insetPose(in: full, mirrored: (pageIndex / 2).isMultiple(of: 2))
        let scale = pose.width / full.width
        let offset = CATransform3DMakeTranslation(pose.midX - full.midX, pose.midY - full.midY, 0)
        let inset = CATransform3DScale(offset, scale, scale, 1)
        let zoomIn = pageIndex.isMultiple(of: 2)
        let movement = CABasicAnimation(keyPath: "transform")
        movement.fromValue = NSValue(caTransform3D: zoomIn ? inset : CATransform3DIdentity)
        movement.toValue = NSValue(caTransform3D: zoomIn ? CATransform3DIdentity : inset)
        movement.duration = max(5, duration)
        movement.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        movement.autoreverses = true
        movement.repeatCount = .infinity
        arrangement.add(movement, forKey: "photoMotion")
    }
}

// A background menu-bar app cannot reliably activate itself. A nonactivating
// panel can take keyboard focus without activating over the previous app.
private final class FrameWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class Presentation {
    var onDismiss: (() -> Void)?
    var onCommand: ((ManualCommand) -> Void)?
    private var window: FrameWindow?
    private var monitor: Any?
    private var activityTimer: Timer?
    private var previousApp: NSRunningApplication?
    private weak var previousWindow: NSWindow?
    private var cursorHidden = false
    private var hideAt: TimeInterval = 0
    private var clearMessageAt: TimeInterval = 0
    private var view: PictureView? { window?.contentView as? PictureView }
    var visible: Bool { window != nil }

    private func hideCursor(_ hidden: Bool) {
        guard hidden != cursorHidden else { return }
        if hidden { NSCursor.hide() } else { NSCursor.unhide() }
        cursorHidden = hidden
    }

    private func reveal() {
        guard let overlay = view?.overlay else { return }
        hideAt = ProcessInfo.processInfo.systemUptime + 3
        if !overlay.visible { overlay.visible = true }
        hideCursor(false)
    }

    func notify(_ message: String) {
        reveal()
        view?.overlay?.message = message
        clearMessageAt = ProcessInfo.processInfo.systemUptime + 1.7
    }

    func updateControls(_ state: ManualControls) {
        guard let view, let overlay = view.overlay else { return }
        if state != overlay.controls { overlay.controls = state }
        view.setPaused(state.paused)
    }

    private func handleInput(_ event: NSEvent) -> NSEvent? {
        guard let window else { return event }
        if event.type == .mouseMoved && event.deltaX == 0 && event.deltaY == 0 { return event }
        guard view?.overlay != nil else {
            dismiss()
            return nil
        }
        guard event.window == window || (event.window == nil && window.isKeyWindow) else { return event }
        reveal()
        if event.type == .keyDown, let command = ManualCommand.key(event) {
            if !event.isARepeat || command == .previous || command == .next { onCommand?(command) }
            return nil
        }
        return event
    }

    func updateBrightness(_ brightness: Int) {
        (window?.contentView as? PictureView)?.setBrightness(brightness, animated: true)
    }

    func show(_ page: FramePage, options: FrameOptions, duration: TimeInterval, brightness: Int = 100,
              manual: ManualControls? = nil, navigating: Bool = false, caption: StoryCaption? = nil) {
        if let view = window?.contentView as? PictureView {
            view.setBrightness(brightness, animated: true)
            view.show(page, options: options, duration: duration, animated: true, navigating: navigating, caption: caption)
            if let manual {
                view.overlay?.message = nil
                updateControls(manual)
            }
            return
        }
        guard let screen = NSScreen.screens.first else { return }
        previousApp = NSWorkspace.shared.frontmostApplication
        if manual != nil, let browser = NSApp.keyWindow ?? NSApp.mainWindow,
           browser.styleMask.contains(.titled), browser.isVisible {
            previousWindow = browser
        }
        let frame = screen.frame
        // A nonactivating panel relinquishes the app's activation on close.
        // Only borrow focus when showing from the background. A show opened
        // from the active browser should stay in its normal key-window chain.
        let style: NSWindow.StyleMask = previousWindow != nil && NSApp.isActive ?
            [.borderless] : [.borderless, .nonactivatingPanel]
        let win = FrameWindow(contentRect: frame, styleMask: style, backing: .buffered,
                              defer: false, screen: screen)
        win.isReleasedWhenClosed = false
        win.backgroundColor = .black
        win.isOpaque = true
        win.hasShadow = false
        win.acceptsMouseMovedEvents = true
        win.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        win.animationBehavior = .none
        win.sharingType = .none
        let view = PictureView(frame: NSRect(origin: .zero, size: frame.size))
        view.setBrightness(brightness, animated: false)
        view.show(page, options: options, duration: duration, animated: false, caption: caption)
        if let manual {
            let overlay = ManualOverlayModel(manual)
            overlay.command = { [weak self, weak overlay] command in
                guard let self, let overlay, self.view?.overlay === overlay else { return }
                self.reveal()
                self.onCommand?(command)
            }
            view.installOverlay(overlay)
            view.setPaused(manual.paused)
        }
        win.contentView = view
        window = win
        win.hidesOnDeactivate = false
        win.makeKeyAndOrderFront(nil)
        if manual != nil { reveal() } else { hideCursor(true) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [
            .keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .scrollWheel, .magnify, .swipe, .rotate
        ]) { [weak self] event in
            guard let self else { return event }
            return self.handleInput(event)
        }

        // Remote desktop input and a second display may send events to a
        // different app. A falling idle counter covers those cases as well.
        var previous = Activity.idle
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self, weak view] _ in
            guard let self, let view else { return }
            if Activity.locked { self.dismiss(restoreFocus: false); return }
            if let overlay = view.overlay {
                let now = ProcessInfo.processInfo.systemUptime
                if overlay.message != nil && now >= self.clearMessageAt { overlay.message = nil }
                if overlay.visible && now >= self.hideAt && NSEvent.pressedMouseButtons == 0 {
                    overlay.visible = false
                    self.hideCursor(true)
                }
            } else {
                let now = Activity.idle
                if now < previous { self.dismiss(); return }
                previous = now
            }
            view.updateClock()
        }
        RunLoop.main.add(timer, forMode: .common)
        activityTimer = timer
    }

    func dismiss(restoreFocus: Bool = true) {
        guard let current = window else { return }
        window = nil
        activityTimer?.invalidate()
        activityTimer = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        hideCursor(false)
        let restore = restoreFocus && NSApp.isActive && !Activity.locked
        current.orderOut(nil)
        current.close()
        if restoreFocus, !Activity.locked, let browser = previousWindow, browser.isVisible, !browser.isMiniaturized {
            NSApp.activate()
            browser.makeKeyAndOrderFront(nil)
        } else if restore, let previousApp, previousApp != NSRunningApplication.current, !previousApp.isTerminated {
            previousApp.activate(options: [])
        }
        previousWindow = nil
        previousApp = nil
        onDismiss?()
    }
}
