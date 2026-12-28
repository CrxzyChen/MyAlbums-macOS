import AppKit

struct IdlePolicy {
    static let delay: TimeInterval = 300
    var enabled = true
    var sleeping = false
    var sessionInactive = false
    var screenLocked = false
    var systemSaverRunning = false
    var panelOpen = false
    var waitingForInput = false

    var canPresent: Bool {
        !sleeping && !sessionInactive && !screenLocked && !systemSaverRunning && !panelOpen
    }

    mutating func shouldPlay(idle: TimeInterval, hasPhotos: Bool) -> Bool {
        if idle < Self.delay { waitingForInput = false }
        return enabled && canPresent && !waitingForInput && hasPhotos && idle.isFinite && idle >= Self.delay
    }
}

enum Activity {
    static var idle: TimeInterval {
        // kCGAnyInputEventType: elapsed time only. No input event tap or key logging.
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: UInt32.max)!)
    }

    static var locked: Bool {
        guard let state = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
        return state["CGSSessionScreenIsLocked"] as? Bool == true ||
            state[kCGSessionOnConsoleKey as String] as? Bool == false ||
            CGDisplayIsAsleep(CGMainDisplayID()) != 0
    }
}
