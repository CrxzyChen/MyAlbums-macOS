import XCTest
import AppKit
@testable import MyAlbums

final class IndexSchedulerTests: XCTestCase {
    private let fast = IndexPlan.choose(idle: 65, processors: 10)
    private let paused = IndexPlan.choose(idle: 65, paused: true)
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var db: URL { root.appendingPathComponent("index.sqlite3") }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    private func photo(_ n: Int) -> Photo {
        Photo(url: root.appendingPathComponent("\(n).jpg"), modified: Date(timeIntervalSinceReferenceDate: 1), size: 1)
    }

    func testPrioritiesAndLimitsDoNotChangePresentationDelay() {
        XCTAssertEqual(IdlePolicy.delay, 300)
        XCTAssertEqual(IndexPlan.choose(idle: 59.9).reason, .interactive)
        XCTAssertEqual(IndexPlan.choose(idle: .infinity).limit, 1)
        XCTAssertEqual(IndexPlan.choose(idle: 60, processors: 10), fast)
        XCTAssertEqual(fast.limit, 4)
        XCTAssertEqual(IndexPlan.choose(idle: 300, processors: 4).limit, 2)
        XCTAssertEqual(IndexPlan.choose(idle: 300, processors: 1).limit, 1)
        XCTAssertEqual(IndexPlan.choose(idle: 300, playback: true).reason, .playback)
        XCTAssertEqual(IndexPlan.choose(idle: 300, viewing: true).limit, 1)
        XCTAssertEqual(IndexPlan.choose(idle: 300, lowPower: true).reason, .lowPower)
        XCTAssertGreaterThan(IndexPlan.choose(idle: 300, thermal: .serious).spacing,
                             IndexPlan.choose(idle: 0).spacing)
        XCTAssertEqual(IndexPlan.choose(idle: 300, playback: true, thermal: .critical).limit, 0)
        XCTAssertEqual(IndexPlan.choose(idle: 300, available: false).limit, 0)
        XCTAssertEqual(IndexPlan.choose(idle: 300, available: false, paused: true), paused)
    }

    func testMeterExcludesPausesAndRejectsPrematureEstimates() throws {
        var meter = IndexMeter()
        meter.running(true, at: 7)
        meter.record(at: 7.1)
        XCTAssertNil(meter.reading(at: 7.1, active: 1, finished: false).estimate(remaining: 3, paused: false))
        meter.record(at: 8)
        meter.running(false, at: 8)
        let stopped = meter.reading(at: 3000, active: 0, finished: false)
        XCTAssertEqual(stopped.seconds, 1, accuracy: 0.0001)
        XCTAssertNil(stopped.estimate(remaining: 4, paused: true))
        meter.running(true, at: 3001)
        meter.record(at: 3001.5)
        let live = meter.reading(at: 3001.5, active: 1, finished: false)
        XCTAssertEqual(try XCTUnwrap(live.rate), 2, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(live.estimate(remaining: 20, paused: false)), 10, accuracy: 0.0001)
        XCTAssertNil(live.estimate(remaining: 0, paused: false))
        for n in 1...13 { meter.record(at: 3001.5 + Double(n)) }
        let slow = meter.reading(at: 3014.5, active: 0, finished: false)
        XCTAssertEqual(try XCTUnwrap(slow.rate), 1, accuracy: 0.0001)
        XCTAssertEqual(meter.reading(at: 3014.5, active: 0, finished: true).processed, 16)
    }

    func testOutOfOrderWorkersBoundedAndResultsCommittedInOrder() {
        let scheduler = IndexScheduler(plan: fast)
        let gate = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var peak = 0, active = 0, emitted = [Int]()
        scheduler.process(count: 40, cancelled: { false }, analyze: { i in
            lock.withLock {
                active += 1
                peak = max(active, peak)
                if active == 4 { for _ in 0..<4 { gate.signal() } }
            }
            if i < 4 { XCTAssertEqual(gate.wait(timeout: .now() + 3), .success) }
            if i == 0 { Thread.sleep(forTimeInterval: 0.05) }
            lock.withLock { active -= 1 }
            return i % 5 == 0 ? nil : PhotoInsight(day: nil, labels: ["cat"], faceCount: 0, shape: "\(i)")
        }, consume: { i, value in
            emitted.append(i)
            XCTAssertEqual(value?.shape, i % 5 == 0 ? nil : "\(i)")
        })
        XCTAssertEqual(emitted, Array(0..<40))
        XCTAssertEqual(peak, 4)
        XCTAssertEqual(scheduler.reading.processed, 40)
        XCTAssertEqual(scheduler.reading.active, 0)
    }

    func testDownshiftAndParkDrainBeforeRestart() {
        let scheduler = IndexScheduler(plan: fast)
        let slow = IndexPlan(reason: .interactive, limit: 1, spacing: 0)
        let gate = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var launched = [Int](), consumed = [Int](), parked = 0
        scheduler.process(count: 12, cancelled: { false }, onPark: {
            parked += 1
            XCTAssertEqual(consumed, Array(0..<4))
            XCTAssertEqual(scheduler.reading.active, 0)
            XCTAssertEqual(lock.withLock { launched.count }, 4)
            scheduler.update(slow)
        }, analyze: { i in
            lock.withLock { launched.append(i) }
            if i == 3 {
                scheduler.update(self.paused)
                for _ in 0..<3 { gate.signal() }
            } else if i < 3 {
                XCTAssertEqual(gate.wait(timeout: .now() + 3), .success)
            } else {
                XCTAssertEqual(scheduler.reading.active, 1)
            }
            return nil
        }, consume: { i, _ in consumed.append(i) })
        XCTAssertEqual(parked, 1)
        XCTAssertEqual(consumed, Array(0..<12))
        XCTAssertEqual(lock.withLock { launched.sorted() }, consumed)
    }

    func testCancelWakesParkedCoordinatorAndDiscardsLateWork() {
        let waiting = IndexScheduler(plan: paused)
        let parked = expectation(description: "parked")
        let done = expectation(description: "cancelled")
        DispatchQueue.global().async {
            waiting.process(count: 4, cancelled: { false }, onPark: { parked.fulfill() },
                            analyze: { _ in XCTFail("started while suspended"); return nil },
                            consume: { _, _ in XCTFail("unexpected result") })
            done.fulfill()
        }
        wait(for: [parked], timeout: 3)
        waiting.cancel()
        wait(for: [done], timeout: 3)
        let busy = IndexScheduler(plan: fast)
        busy.process(count: 9, cancelled: { false }, analyze: { _ in
            busy.cancel()
            return nil
        }, consume: { _, _ in XCTFail("published after cancellation") })
        XCTAssertEqual(busy.reading.active, 0)
    }

    func testFailedItemsAndCacheHitsAreSeparateFromThroughput() {
        let photos = (0..<22).map(photo)
        var catalog = PhotoCatalog()
        catalog.begin(photos, today: catalog.today)
        let scheduler = IndexScheduler(plan: fast)
        let index = PhotoIndexer(url: db) { photo in
            guard Int(photo.url.deletingPathExtension().lastPathComponent)! < 6 else { return nil }
            return PhotoInsight(day: nil, labels: ["cat"], faceCount: 0, shape: "横图")
        }
        index.run(photos, scheduler: scheduler) { catalog.apply($0) }
        XCTAssertEqual(catalog.completed, 22)
        XCTAssertEqual(catalog.failed, 16)
        XCTAssertEqual(catalog.failedPaths, Array(photos[6..<18].map(\.id)))
        XCTAssertEqual(scheduler.reading.processed, 22)
        catalog.begin(photos, today: catalog.today)
        let retry = IndexScheduler(plan: fast)
        PhotoIndexer(url: db) { _ in PhotoInsight(day: nil, labels: ["cat"], faceCount: 0, shape: "横图") }
            .run(photos, scheduler: retry) { catalog.apply($0) }
        XCTAssertEqual(catalog.reused, 6)
        XCTAssertEqual(catalog.failed, 0)
        XCTAssertTrue(catalog.failedPaths.isEmpty)
        XCTAssertEqual(retry.reading.processed, 16)
        let cached = IndexScheduler(plan: paused)
        index.run(photos, scheduler: cached) { catalog.apply($0) }
        XCTAssertEqual(catalog.reused, 22)
        XCTAssertFalse(catalog.working)
        XCTAssertNil(cached.reading.rate)
    }

    func testRetryDuringRebuildSkipsCommittedRowsAndReplacesOldCache() {
        let photos = (0..<5).map(photo)
        let first = PhotoIndexer(url: db) { _ in
            PhotoInsight(day: nil, labels: ["cat"], faceCount: 0, shape: "横图")
        }
        first.run(photos) { _ in }
        let retry = PhotoIndexer(url: db) { _ in
            PhotoInsight(day: nil, labels: ["dog"], faceCount: 0, shape: "横图")
        }
        var partial = false
        retry.run(photos, rebuild: true, cancelled: { partial }) { update in
            if update.completed == 1 { partial = true }
        }
        XCTAssertTrue(partial)
        var catalog = PhotoCatalog()
        let changed = photos + [photo(6)]
        catalog.begin(changed, today: catalog.today)
        retry.run(changed, scheduler: IndexScheduler(plan: fast), reanalyze: Set(photos.dropFirst().map(\.id))) {
            catalog.apply($0)
        }
        XCTAssertEqual(catalog.reused, 1)
        XCTAssertEqual(catalog.entries.count, 6)
        XCTAssertTrue(catalog.entries.values.allSatisfy { $0.info.labels == ["dog"] })
    }

    func testParallelFacesUseInputOrderAndIdentitySurvivesRebuild() throws {
        let photos = (0..<8).map(photo)
        let first = UUID()
        let index = PhotoIndexer(url: db) { item in
            let i = Int(item.url.deletingPathExtension().lastPathComponent)!
            if i == 0 { Thread.sleep(forTimeInterval: 0.06) }
            var vector = Array(repeating: Float.zero, count: 128)
            vector[i % 2] = 1
            let face = FaceSample(id: i == 0 ? first : UUID(), box: CGRect(x: 0, y: 0, width: 0.2, height: 0.3),
                                  quality: 0.9, vector: vector)
            return PhotoInsight(day: nil, labels: [], faceCount: 1, shape: "横图", faces: [face])
        }
        var catalog = PhotoCatalog()
        catalog.begin(photos, today: catalog.today)
        index.run(photos, scheduler: IndexScheduler(plan: fast)) { catalog.apply($0) }
        XCTAssertEqual(catalog.people.groups.count, 2)
        XCTAssertEqual(catalog.people.groups[first]?.count, 4)
        let assignments = catalog.people.byPhoto
        var edits = PersonChanges()
        edits.name(first, "测试")
        catalog.begin(photos, today: catalog.today, rebuild: true)
        index.run(photos, rebuild: true, people: edits, scheduler: IndexScheduler(plan: fast)) { catalog.apply($0) }
        XCTAssertEqual(catalog.people.byPhoto, assignments)
        XCTAssertEqual(catalog.people.groups[first]?.title(in: edits), "测试")
    }

    @MainActor func testAlbumPauseAcrossRescanAndOfflineRecovery() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "MyAlbumsV33-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let lock = NSLock()
        var available = true, viewing = ViewingActivity.none
        let index = PhotoIndexer(url: db) { _ in PhotoInsight(day: nil, labels: ["cat"], faceCount: 0, shape: "横图") }
        let model = Album(defaults: defaults, connect: {
            guard lock.withLock({ available }) else { throw ShareError.unavailable }
            return self.root
        }, detectViewing: { viewing }, indexer: index)
        defer { model.stop() }
        func until(_ ready: () -> Bool) async throws {
            for _ in 0..<500 {
                if ready() { return }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTFail("Timed out waiting for model")
        }
        try Data([1]).write(to: photo(0).url)
        model.refresh()
        try await until { !model.scanning && !model.catalog.working }
        XCTAssertEqual(model.catalog.completed, 1)
        XCTAssertNotNil(model.lastIndexAt)
        XCTAssertNotNil(model.lastScanAt)
        model.setIndexPaused(true)
        try Data([2]).write(to: photo(1).url)
        model.refresh()
        try await until { !model.scanning && model.catalog.reused == 1 }
        XCTAssertTrue(model.analysisWaiting)
        XCTAssertEqual(model.catalog.completed, 1)
        XCTAssertEqual(model.indexReading.processed, 0)
        lock.withLock { available = false }
        model.refresh()
        try await until { !model.scanning }
        XCTAssertEqual(model.connection, .offline)
        XCTAssertFalse(model.catalog.working)
        lock.withLock { available = true }
        model.refresh()
        try await until { !model.scanning && model.catalog.reused == 1 }
        XCTAssertTrue(model.analysisWaiting)
        model.setIndexPaused(false)
        viewing = .video
        model.updatePlayback(force: true, idle: 180)
        XCTAssertEqual(model.indexPlan.limit, 1)
        try await until { !model.catalog.working }
        XCTAssertEqual(model.catalog.reused, 1)
        XCTAssertEqual(model.catalog.completed, 2)
        XCTAssertEqual(model.indexReading.processed, 1)
    }
}
