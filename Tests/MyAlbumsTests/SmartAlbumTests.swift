import XCTest
import AppKit
import ImageIO
@testable import MyAlbums

final class SmartAlbumTests: XCTestCase {
    private let today = PhotoDay(exif: "2026:12:28")!
    private let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var db: URL { temp.appendingPathComponent("index.sqlite3") }
    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: temp.path) { try FileManager.default.removeItem(at: temp) }
    }
    private func photo(_ id: String, root: String = "/Original", size: Int = 100, version: Double = 1) -> Photo {
        Photo(url: URL(fileURLWithPath: root).appendingPathComponent(id),
              modified: Date(timeIntervalSinceReferenceDate: version), size: size, relativePath: id)
    }
    private func insight(_ date: String? = nil, _ labels: [String] = [], faces: Int = 0) -> PhotoInsight {
        PhotoInsight(day: date.flatMap(PhotoDay.init(exif:)), labels: labels, faceCount: faces, shape: "横图 横版")
    }

    private func catalog(_ entries: [IndexedPhoto]) -> PhotoCatalog {
        var c = PhotoCatalog(today: today)
        c.begin(entries.map(\.photo), today: today)
        c.apply(IndexUpdate(entries: entries, completed: entries.count, finished: true))
        return c
    }

    func testSQLiteReuseAfterRemountChangesRemovalAndRebuild() {
        var calls = [String]()
        let index = PhotoIndexer(url: db) { photo in
            calls.append(photo.id)
            return self.insight("2022:12:28", ["ocean", "beach"], faces: 2)
        }
        let first = photo("旅行/海边’s.jpg"), second = photo("家'庭/小熊🧸.jpg")
        func run(_ photos: [Photo], rebuild: Bool = false) -> PhotoCatalog {
            calls = []
            var c = PhotoCatalog(today: today)
            c.begin(photos, today: today)
            index.run(photos, rebuild: rebuild) { c.apply($0) }
            XCTAssertFalse(c.memoryOnly)
            XCTAssertFalse(c.working)
            XCTAssertEqual(c.completed, photos.count)
            XCTAssertEqual(c.failed, 0)
            XCTAssertEqual(c.anniversaries.count, photos.count)
            return c
        }
        XCTAssertEqual(run([first, second]).reused, 0)
        XCTAssertEqual(calls, [first.id, second.id])
        let relocated = photo(first.id, root: "/remounted")
        let fresh = run([relocated, second])
        XCTAssertEqual(fresh.reused, 2)
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(fresh.entries[first.id]?.photo.url, relocated.url)
        XCTAssertEqual(fresh.entries[first.id]?.info.faceCount, 2)
        XCTAssertEqual(fresh.groups[.coast]?.count, 2)
        XCTAssertEqual(run([photo(first.id, size: 999), second]).reused, 1)
        XCTAssertEqual(calls, [first.id])
        XCTAssertEqual(run([photo(first.id, size: 999, version: 2)]).reused, 0)
        XCTAssertEqual(run([second]).reused, 0, "Removed files must be purged")
        XCTAssertEqual(run([second], rebuild: true).reused, 0)
        XCTAssertEqual(run([]).completed, 0)
        XCTAssertEqual(run([second]).reused, 0)
    }

    func testPartialAnalysisIsRetriedWithoutLosingDatesOrGoodFiles() {
        let photos = [photo("ok.jpg"), photo("bad.jpg"), photo("vision.jpg")]
        var index = PhotoIndexer(url: db) { photo in
            if photo.id == "bad.jpg" { return nil }
            var entry = self.insight("2022:12:28")
            entry.incomplete = photo.id == "vision.jpg"
            return entry
        }
        var c = PhotoCatalog(today: today)
        c.begin(photos, today: today)
        index.run(photos) { c.apply($0) }
        XCTAssertEqual(c.failed, 2)
        XCTAssertEqual(c.dated, 2)
        XCTAssertEqual(c.anniversaries.count, 2)
        XCTAssertEqual(c.groups[.other]?.count, 1)
        var retried = [String]()
        index.analyze = { photo in retried.append(photo.id); return self.insight(nil, ["tree"]) }
        c.begin(photos, today: today)
        index.run(photos) { c.apply($0) }
        XCTAssertEqual(retried, ["bad.jpg", "vision.jpg"])
        XCTAssertEqual(c.dated, 1)
        XCTAssertEqual(c.groups[.plants]?.count, 2)
        XCTAssertEqual(c.failed, 0)
        XCTAssertEqual(c.entries.count, 3)
    }

    func testUnavailableDatabaseFallsBackToMemoryAndCancelDiscardsInFlightResult() throws {
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let index = PhotoIndexer(url: temp) { _ in self.insight("2019:12:28") }
        var update = IndexUpdate()
        index.run([photo("item.jpg")]) { update = $0 }
        XCTAssertTrue(update.memoryOnly)
        XCTAssertTrue(update.finished)
        XCTAssertEqual(update.entries.count, 1)
        var cancelled = false, received = [IndexedPhoto]()
        let worker = PhotoIndexer(url: db) { _ in cancelled = true; return self.insight() }
        worker.run([photo("item.jpg")], cancelled: { cancelled }) { received += $0.entries }
        XCTAssertTrue(received.isEmpty)
    }

    func testDateRequiresExactEarlierCaptureDayIncludingLeapDay() {
        let dates = ["2023:12:28", "2026:12:28", "2027:12:28", "2023:12:27", "invalid", "2024:02:29"]
        let entries = dates.map { IndexedPhoto(photo($0), insight($0)) }
        var c = catalog(entries)
        XCTAssertEqual(c.anniversaries, ["2023:12:28"])
        XCTAssertEqual(c.dated, 5)
        c.changeDay(to: PhotoDay(exif: "2026:12:27")!)
        XCTAssertEqual(c.anniversaries, ["2023:12:27"])
        c.changeDay(to: PhotoDay(exif: "2028:02:28")!)
        XCTAssertTrue(c.anniversaries.isEmpty)
        c.changeDay(to: PhotoDay(exif: "2028:02:29")!)
        XCTAssertEqual(c.anniversaries, ["2024:02:29"])
        c.changeDay(to: PhotoDay(exif: "2028:03:01")!)
        XCTAssertTrue(c.anniversaries.isEmpty)
    }

    func testSmartSearchComposesChineseDatesSynonymsAndLocalGroups() {
        let a = photo("旅行/IMG_A.jpg"), b = photo("家/冬天.jpg"), other = photo("无日期.jpg")
        let c = catalog([IndexedPhoto(a, insight("2025:07:03", ["ocean", "sunset_sunrise"], faces: 2)),
                         IndexedPhoto(b, insight("2021:12:28", ["cat", "animal"])),
                         IndexedPhoto(other, insight())])
        var lib = Library(favorites: [a.id])
        lib.create("夏日周末", members: [a.id])
        func results(_ query: String) -> [String] {
            let q = PhotoSearch(query, today: today)
            return [a,b,other].filter { q.matches($0, catalog: c, library: lib) }.map(\.id)
        }
        for query in ["去年夏天的海边 收藏", "海滩 合影", "2025年7月3日 落日", "2025-07-03 人像",
                      "夏日周末 人物 旅行", "７月 横版", "IMG_a", "OCEAN", "风景 日出", "2025/07", "去年7月海边"] {
            XCTAssertEqual(results(query), [a.id], query)
        }
        XCTAssertEqual(results("往年今日 猫咪"), [b.id])
        XCTAssertEqual(results("宠物"), [b.id])
        XCTAssertTrue(results("狗").isEmpty)
        XCTAssertTrue(results("今年").isEmpty)
        XCTAssertTrue(results("2025年12月").isEmpty)
        XCTAssertTrue(results("宠物 收藏").isEmpty)
        XCTAssertEqual(results("未分类"), [other.id])
        XCTAssertEqual(results("  "), [a.id, b.id, other.id])
        XCTAssertEqual(PhotoTopic.topics(labels: ["hotdog"], faces: 0), [.food])
    }

    func testSmartSourcesAreScopedPersistAndRespectExclusions() throws {
        let a = photo("a"), b = photo("b"), d = photo("d")
        let photos = [a,b,d]
        let c = catalog([IndexedPhoto(a,insight("2024:12:28", ["beach"])),
                         IndexedPhoto(b,insight("2022:12:28", ["building"])),
                         IndexedPhoto(d,insight(nil, ["ocean"]))])
        var lib = Library(hidden: [a.id], source: .anniversary)
        XCTAssertEqual(lib.photos(in: .frame, from: photos, catalog: c), [b])
        XCTAssertEqual(lib.photos(in: .frame, from: photos), [])
        lib.source = .topic(.coast)
        XCTAssertEqual(lib.photos(in: .frame, from: photos, catalog: c), [d])
        XCTAssertEqual(try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(lib)), lib)
        XCTAssertFalse(Shelf.topics.isSource)
        lib.source = .topic(.pets)
        XCTAssertEqual(lib.photos(in: .frame, from: photos, catalog: c), [])
        let old = Data(#"{"source":{"all":{}},"favorites":["d"],"albums":[],"hidden":["a"]}"#.utf8)
        let legacy = try JSONDecoder().decode(Library.self, from: old)
        XCTAssertEqual(legacy.source, .all)
        XCTAssertEqual(legacy.photos(in: .frame, from: photos, catalog: c), [b,d])
    }

    // Read only an already mounted source. Never persist personal labels to test logs.
    func testMountedSmartIndex() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TEST_ALBUM_READ_ONLY"] == "1")
        let folder = try XCTUnwrap(Share.mountedRoot()).appendingPathComponent(Share.folder, isDirectory: true)
        let sample = Array(try Photo.scan(folder).prefix(8))
        XCTAssertFalse(sample.isEmpty)
        let index = PhotoIndexer(url: db)
        var c = PhotoCatalog(today: today)
        c.begin(sample, today: today)
        index.run(sample) { c.apply($0) }
        XCTAssertEqual(c.failed, 0)
        XCTAssertEqual(c.completed, sample.count)
        XCTAssertFalse(c.memoryOnly)
        XCTAssertEqual(c.entries.count, sample.count)
        XCTAssertFalse(c.topics.isEmpty)
        for topic in c.topics {
            let search = PhotoSearch(topic.title, today: today)
            let group = try XCTUnwrap(c.groups[topic])
            XCTAssertTrue(group.allSatisfy { search.matches($0, catalog: c, library: Library()) })
        }
        let reloaded = PhotoIndexer(url: db) { _ in XCTFail("Unchanged file was re-read"); return nil }
        var again = PhotoCatalog(today: today)
        again.begin(sample, today: today)
        reloaded.run(sample) { again.apply($0) }
        XCTAssertEqual(again.reused, sample.count)
        XCTAssertEqual(again.anniversaries, c.anniversaries)
        XCTAssertEqual(again.topics, c.topics)
        print("Mounted smart index decoded=\(c.completed) dated=\(c.dated) categories=\(c.topics.count) cached=\(again.reused) anniversaries=\(c.anniversaries.count)")
    }

    @MainActor func testLiveIndexAcrossMidnightOfflineRecoveryAndChangedSelection() async throws {
        let root = temp.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "MyAlbumsLiveSmart-" + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let pixels = try XCTUnwrap(CGContext(data: nil, width: 256, height: 150, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        pixels.setFillColor(NSColor.systemBlue.cgColor)
        pixels.fill(CGRect(x: 0, y: 0, width: 256, height: 150))
        let image = try XCTUnwrap(pixels.makeImage())
        func write(_ name: String, _ date: String) throws {
            let url = root.appendingPathComponent(name)
            let jpeg = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
            let meta: [CFString: Any] = [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: date]]
            CGImageDestinationAddImage(jpeg, image, meta as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(jpeg))
        }
        try write("first.jpg", "2024:12:28 23:59:59")
        try write("second.jpg", "2022:12:29 00:00:01")
        try Library(source: .anniversary).save(to: prefs)
        var time = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 23, minute: 59)))
        let available = NSLock()
        var online = true
        let model = Album(defaults: prefs, connect: {
            guard available.withLock({ online }) else { throw ShareError.unavailable }
            return root
        }, localNow: { time }, detectViewing: { .none }, indexer: PhotoIndexer(url: db))
        defer { model.stop() }
        func refresh() async throws {
            model.refresh()
            for _ in 0..<500 where model.scanning || model.catalog.working {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            XCTAssertFalse(model.scanning || model.catalog.working)
        }
        try await refresh()
        XCTAssertEqual(model.catalog.dated, 2)
        XCTAssertEqual(model.framePhotos.map(\.id), ["first.jpg"])
        for _ in 0..<200 where model.ready == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(model.ready?.primary.photo.id, "first.jpg")
        time.addTimeInterval(120)
        model.tick(idle: 0)
        XCTAssertEqual(model.framePhotos.map(\.id), ["second.jpg"])
        XCTAssertNotEqual(model.ready?.primary.photo.id, "first.jpg")
        model.edit { $0.hidden.insert("second.jpg") }
        XCTAssertTrue(model.framePhotos.isEmpty)
        available.withLock { online = false }
        try await refresh()
        XCTAssertEqual(model.connection, .offline)
        XCTAssertEqual(model.catalog.dated, 2)
        available.withLock { online = true }
        try await refresh()
        XCTAssertEqual(model.catalog.reused, 2)
        XCTAssertTrue(model.framePhotos.isEmpty)
        model.edit { $0.hidden.remove("second.jpg") }
        XCTAssertEqual(model.framePhotos.map(\.id), ["second.jpg"])
        try FileManager.default.removeItem(at: root.appendingPathComponent("second.jpg"))
        try await refresh()
        XCTAssertEqual(model.catalog.entries.count, 1)
        XCTAssertTrue(model.framePhotos.isEmpty)
        XCTAssertEqual(model.library.source, .anniversary)
        XCTAssertTrue(model.catalog.anniversaries.isEmpty)
        try write("third.jpg", "2018:12:29 10:15:12")
        try await refresh()
        XCTAssertEqual(model.catalog.reused, 1)
        XCTAssertEqual(model.framePhotos.map(\.id), ["third.jpg"])
        model.startIndexing(rebuild: true)
        for _ in 0..<400 where model.catalog.working { try await Task.sleep(nanoseconds: 15_000_000) }
        XCTAssertEqual(model.catalog.reused, 0)
        XCTAssertEqual(model.catalog.completed, 2)
        XCTAssertEqual(model.framePhotos.map(\.id), ["third.jpg"])
        XCTAssertEqual(try Photo.scan(root).count, 2)
    }
}
