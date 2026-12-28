import Foundation

/// An index budget is independent of the five-minute presentation timer.
struct IndexPlan: Equatable {
    enum Reason: Equatable {
        case interactive, idle, playback, viewing, lowPower, hot, critical, unavailable, paused

        var title: String {
            switch self {
            case .interactive: return "日常使用"
            case .idle: return "闲置加速"
            case .playback: return "相框播放中"
            case .viewing: return "观影中"
            case .lowPower: return "低电量模式"
            case .hot: return "设备降温中"
            case .critical: return "等待设备降温"
            case .unavailable: return "等待桌面恢复"
            case .paused: return "已手动暂停"
            }
        }
    }

    static let idleThreshold: TimeInterval = 60
    static let maximum = 4
    let reason: Reason
    let limit: Int
    let spacing: TimeInterval

    static func choose(idle: TimeInterval, playback: Bool = false, viewing: Bool = false,
                       available: Bool = true, paused: Bool = false,
                       thermal: ProcessInfo.ThermalState = .nominal, lowPower: Bool = false,
                       processors: Int = ProcessInfo.processInfo.activeProcessorCount) -> Self {
        if paused { return Self(reason: .paused, limit: 0, spacing: 0) }
        if !available { return Self(reason: .unavailable, limit: 0, spacing: 0) }
        if thermal == .critical { return Self(reason: .critical, limit: 0, spacing: 0) }
        if thermal == .serious { return Self(reason: .hot, limit: 1, spacing: 0.5) }
        if playback { return Self(reason: .playback, limit: 1, spacing: 0.32) }
        if viewing { return Self(reason: .viewing, limit: 1, spacing: 0.32) }
        if lowPower { return Self(reason: .lowPower, limit: 1, spacing: 0.2) }
        if idle.isFinite && idle >= idleThreshold {
            return Self(reason: .idle, limit: min(maximum, max(1, processors / 2)), spacing: 0)
        }
        return Self(reason: .interactive, limit: 1, spacing: 0.08)
    }
}

/// Rates exclude cache hits and suspended time. Keep a short rolling window
/// so the estimate adapts when a user returns to the keyboard.
struct IndexMeter {
    private(set) var processed = 0
    private(set) var elapsed: TimeInterval = 0
    private var lastChange: TimeInterval?
    private var samples: [(time: TimeInterval, count: Int)] = [(0, 0)]

    mutating func running(_ enabled: Bool, at now: TimeInterval) {
        if let start = lastChange { elapsed += max(0, now - start) }
        lastChange = enabled ? now : nil
    }

    mutating func record(at now: TimeInterval) {
        running(lastChange != nil, at: now)
        processed += 1
        if elapsed - (samples.last?.time ?? 0) >= 0.4 {
            samples.append((elapsed, processed))
            while samples.count > 2 && elapsed - samples[1].time >= 6 { samples.removeFirst() }
        }
    }

    func reading(at now: TimeInterval, active: Int, finished: Bool) -> IndexReading {
        let duration = elapsed + (lastChange.map { max(0, now - $0) } ?? 0)
        let base = finished ? (time: 0.0, count: 0) : samples[0]
        let time = duration - base.time
        let rate = time > 0 && processed > base.count ? Double(processed - base.count) / time : nil
        return IndexReading(active: active, processed: processed, seconds: duration, rate: rate)
    }
}

struct IndexReading {
    var active = 0
    var processed = 0
    var seconds: TimeInterval = 0
    var rate: Double?

    func estimate(remaining: Int, paused: Bool) -> TimeInterval? {
        guard !paused, remaining > 0, processed >= 2, seconds >= 0.5,
              let rate, rate.isFinite, rate > 0 else { return nil }
        return Double(remaining) / rate
    }
}

/// One instance per scan generation. Only the coordinator thread runs
/// consume(). Workers do independent reads, Vision requests and pixel work.
/// The condition protects all shared state, including deadline changes.
final class IndexScheduler: @unchecked Sendable {
    private struct ResultSlot { let info: PhotoInsight? }
    private let condition = NSCondition()
    private var plan: IndexPlan
    private var stopped = false
    private var active = 0
    private var started = false
    private var finished = false
    private var meter = IndexMeter()
    private var slots: [Int: ResultSlot] = [:]
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(plan: IndexPlan) { self.plan = plan }

    var reading: IndexReading {
        condition.lock()
        defer { condition.unlock() }
        return meter.reading(at: now, active: active, finished: finished)
    }

    func update(_ newPlan: IndexPlan) {
        condition.lock()
        defer { condition.unlock() }
        guard !finished, !stopped, newPlan != plan else { return }
        plan = newPlan
        if started { meter.running(plan.limit > 0 || active > 0, at: now) }
        condition.broadcast()
    }

    func cancel() {
        condition.lock()
        stopped = true
        condition.broadcast()
        condition.unlock()
    }

    private func complete(_ index: Int, _ info: PhotoInsight?) {
        condition.lock()
        active -= 1
        if !stopped {
            slots[index] = ResultSlot(info: info)
            if active == 0 && plan.limit == 0 { meter.running(false, at: now) }
        }
        condition.signal()
        condition.unlock()
    }

    func process(count: Int, cancelled: () -> Bool, onPark: () -> Void = {},
                 analyze: @escaping (Int) -> PhotoInsight?, consume: (Int, PhotoInsight?) -> Void) {
        guard count > 0, !cancelled() else { return }
        let queue = OperationQueue()
        queue.name = "local.myalbums.analysis"
        queue.maxConcurrentOperationCount = IndexPlan.maximum
        queue.qualityOfService = .utility
        var submitted = 0, next = 0
        var lastLaunch = -TimeInterval.infinity
        condition.lock()
        started = true
        meter.running(plan.limit > 0, at: now)
        while next < count && !stopped {
            if plan.limit == 0 && submitted == next {
                condition.unlock()
                if cancelled() { condition.lock(); break }
                onPark()
                condition.lock()
                while plan.limit == 0 && !stopped { condition.wait() }
                continue
            }
            if let slot = slots.removeValue(forKey: next) {
                meter.record(at: now)
                if next + 1 == count { meter.running(false, at: now); finished = true }
                condition.unlock()
                if cancelled() { condition.lock(); break }
                consume(next, slot.info)
                next += 1
                condition.lock()
                continue
            }
            let delay = lastLaunch + plan.spacing - now
            // At most eight completed or running items can wait behind a slow
            // SMB read. Lower limits take effect before the next submission.
            if submitted < count && submitted - next < 2 * IndexPlan.maximum && active < plan.limit {
                if delay > 0 {
                    _ = condition.wait(until: Date(timeIntervalSinceNow: delay))
                    continue
                }
                let index = submitted
                submitted += 1
                active += 1
                lastLaunch = now
                queue.addOperation { [self] in
                    let info = autoreleasepool { analyze(index) }
                    complete(index, info)
                }
            } else {
                condition.wait()
            }
        }
        stopped = true
        slots.removeAll()
        meter.running(false, at: now)
        condition.unlock()
        // The next generation must not add more reads while this one drains.
        queue.cancelAllOperations()
        queue.waitUntilAllOperationsAreFinished()
        // Operations cancelled before entering their body never call complete.
        condition.lock()
        active = 0
        condition.unlock()
    }
}
