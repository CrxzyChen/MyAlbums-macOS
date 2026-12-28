import Foundation
import SQLite3

struct IndexedPhoto {
    let photo: Photo
    let info: PhotoInsight
    let topics: [PhotoTopic]
    let terms: String
    init(_ photo: Photo, _ info: PhotoInsight) {
        self.photo = photo
        self.info = info
        self.topics = info.topics
        self.terms = info.searchTerms
    }
}

private extension Photo {
    // A remount can change the absolute URL. Invalidate only the changed files,
    // or everything when the format/analysis revision changes.
    func indexVersion(_ recognizePeople: Bool = true, legacy: Bool = false) -> String? {
        guard let size, let modified else { return nil }
        let revision = (recognizePeople ? 2 : 1) + (legacy ? 0 : 2)
        return "\(revision)/\(size)/\(modified.timeIntervalSinceReferenceDate.bitPattern)"
    }
}

// The connection and all statements live on the single background indexing queue.
private final class PhotoIndexStore {
    private var db: OpaquePointer?
    private enum StoreError: Error { case sqlite }
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK
        else { throw StoreError.sqlite }
        sqlite3_busy_timeout(db, 1500)
        try exec("PRAGMA journal_mode=WAL")
        try exec("PRAGMA synchronous=NORMAL")
        try exec("""
            CREATE TABLE IF NOT EXISTS photo_index (
                path TEXT PRIMARY KEY NOT NULL, version TEXT NOT NULL, analysis BLOB NOT NULL
            ) WITHOUT ROWID
            """)
    }

    deinit { sqlite3_close(db) }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw StoreError.sqlite }
    }

    private func statement(_ sql: String, _ body: (OpaquePointer) throws -> Void) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw StoreError.sqlite }
        defer { sqlite3_finalize(stmt) }
        try body(stmt)
    }

    private func transaction(_ body: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE")
        do { try body(); try exec("COMMIT") }
        catch { try? exec("ROLLBACK"); throw error }
    }

    func removePeople() throws {
        // Preserve EXIF, object labels and basic person counts when opting out.
        // Keep quality and dates, marking each revision as recognition disabled.
        try exec("PRAGMA secure_delete=ON")
        try transaction {
            try exec("""
                UPDATE photo_index SET
                    analysis = CAST(json_remove(CAST(analysis AS TEXT), '$.faces', '$.faceAnalysisFailed') AS BLOB),
                    version = (CASE WHEN version LIKE '4/%' THEN '3/' ELSE '1/' END) || substr(version, 3)
                    WHERE version LIKE '2/%' OR version LIKE '4/%'
                """)
        }
        try exec("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    func cached(for photos: [String: Photo], recognizePeople: Bool, legacy: inout [String: IndexedPhoto],
                cancelled: () -> Bool) throws -> [String: IndexedPhoto] {
        var reuse = [String: IndexedPhoto]()
        var obsolete = [String]()
        let decoder = JSONDecoder()
        try statement("SELECT path, version, analysis FROM photo_index") { row in
            while !cancelled() {
                let status = sqlite3_step(row)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw StoreError.sqlite }
                let id = String(cString: sqlite3_column_text(row, 0))
                let stored = String(cString: sqlite3_column_text(row, 1))
                guard let photo = photos[id], let version = photo.indexVersion(recognizePeople),
                      version == stored || photo.indexVersion(recognizePeople, legacy: true) == stored,
                      let bytes = sqlite3_column_blob(row, 2),
                      let info = try? decoder.decode(PhotoInsight.self, from:
                        Data(bytes: bytes, count: Int(sqlite3_column_bytes(row, 2)))), !info.needsRetry,
                      recognizePeople || info.faces == nil
                else { obsolete.append(id); continue }
                if version == stored { reuse[id] = IndexedPhoto(photo, info) }
                else { legacy[id] = IndexedPhoto(photo, info) }
            }
        }
        // Only a successful scan supplies a snapshot. A disconnected NAS is never
        // represented as an empty directory.
        if !obsolete.isEmpty, !cancelled() {
            try transaction {
                try statement("DELETE FROM photo_index WHERE path = ?") { stmt in
                    for id in obsolete {
                        guard sqlite3_bind_text(stmt, 1, id, -1, transient) == SQLITE_OK,
                              sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite }
                        sqlite3_reset(stmt)
                    }
                }
            }
        }
        return reuse
    }

    func save(_ entries: [IndexedPhoto], recognizePeople: Bool) throws {
        guard !entries.isEmpty else { return }
        let encoder = JSONEncoder()
        try transaction {
            try statement("INSERT OR REPLACE INTO photo_index (path,version,analysis) VALUES (?,?,?)") { stmt in
                for entry in entries {
                    guard !entry.info.needsRetry, let version = entry.photo.indexVersion(recognizePeople) else { continue }
                    let data = try encoder.encode(entry.info)
                    let result = data.withUnsafeBytes { ptr in
                        sqlite3_bind_blob(stmt, 3, ptr.baseAddress, Int32(ptr.count), transient)
                    }
                    guard result == SQLITE_OK, sqlite3_bind_text(stmt, 1, entry.photo.id, -1, transient) == SQLITE_OK,
                          sqlite3_bind_text(stmt, 2, version, -1, transient) == SQLITE_OK,
                          sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite }
                    sqlite3_reset(stmt)
                }
            }
        }
    }
}

struct IndexUpdate {
    var entries: [IndexedPhoto] = []
    var failedPaths: [String] = []
    var completed = 0
    var failed = 0
    var reused = 0
    var memoryOnly = false
    var finished = false
}

struct PhotoIndexer {
    let url: URL
    var analyze: (Photo) -> PhotoInsight? = PhotoInsight.analyze

    static var local: PhotoIndexer {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return PhotoIndexer(url: root.appendingPathComponent("local.myalbums.frame/PhotoIndex.sqlite3"))
    }

    func run(_ photos: [Photo], rebuild: Bool = false, people: PersonChanges = .init(), recognizePeople: Bool = true,
             scheduler: IndexScheduler? = nil, reanalyze: Set<String> = [], cancelled: () -> Bool = { false },
             publish: (IndexUpdate) -> Void) {
        var db: PhotoIndexStore?
        var cached: [String: IndexedPhoto] = [:]
        var legacy: [String: IndexedPhoto] = [:]
        let valid = Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard !cancelled() else { return }
        do {
            let store = try PhotoIndexStore(url: url)
            if !recognizePeople { try store.removePeople() }
            cached = try store.cached(for: valid, recognizePeople: recognizePeople, legacy: &legacy, cancelled: cancelled)
            db = store
        } catch { db = nil }
        guard !cancelled() else { return }
        // Replace rows only when new results are ready. Retain the face IDs of
        // unchanged originals so rebuilding does not lose names or corrections.
        var previous: [String: IndexedPhoto] = [:]
        if rebuild {
            previous = cached.merging(legacy) { current, _ in current }
            cached.removeAll()
            legacy.removeAll()
        } else {
            // An interrupted full rebuild can resume after a changed scan.
            // Reuse rows already refreshed, retaining old face IDs for the rest.
            for id in reanalyze {
                previous[id] = cached.removeValue(forKey: id) ?? legacy.removeValue(forKey: id)
            }
        }
        var matcher = FaceMatcher(changes: people)
        for photo in photos {
            if cancelled() { return }
            if !rebuild, let faces = (cached[photo.id] ?? legacy[photo.id])?.info.faces { matcher.seed(faces) }
        }
        var update = IndexUpdate(entries: photos.compactMap { cached[$0.id] }, completed: cached.count, reused: cached.count,
                                 memoryOnly: db == nil, finished: cached.count == photos.count)
        publish(update)
        if update.finished { return }
        update.entries = []
        let pending = photos.filter { cached[$0.id] == nil }
        let upgrades = legacy
        func analyzeAt(_ index: Int) -> PhotoInsight? {
            let photo = pending[index]
            // Reuse Vision labels and edited face IDs when upgrading V3.1 rows.
            if var old = upgrades[photo.id]?.info {
                guard let image = photo.readImage(longEdge: 1280, includeDate: true) else { return nil }
                old.quality = PhotoQuality.measure(image.image)
                old.captureSecond = image.second
                return old
            }
            return recognizePeople ? analyze(photo) : PhotoInsight.analyze(photo, recognizePeople: false)
        }
        var last = ProcessInfo.processInfo.systemUptime
        var published = update.completed
        func flush() {
            guard published != update.completed, !cancelled() else { return }
            do { try db?.save(update.entries, recognizePeople: recognizePeople) }
            catch { db = nil; update.memoryOnly = true }
            publish(update)
            published = update.completed
            update.entries = []
            update.failedPaths = []
            last = ProcessInfo.processInfo.systemUptime
        }
        // SQLite and face matching always see the same path order, regardless
        // of NAS read latency or the current worker limit.
        func accept(_ index: Int, _ result: PhotoInsight?) {
            guard !cancelled() else { return }
            let photo = pending[index]
            var info = result
            if upgrades[photo.id] == nil, let faces = info?.faces, !faces.isEmpty {
                info?.faces = matcher.assign(faces, replacing: previous[photo.id]?.info.faces ?? [])
            }
            if let info { update.entries.append(IndexedPhoto(photo, info)) }
            if info == nil || info?.needsRetry == true {
                update.failed += 1
                if update.failed <= 12 { update.failedPaths.append(photo.id) }
            }
            update.completed += 1
            update.finished = update.completed == photos.count
            let now = ProcessInfo.processInfo.systemUptime
            if update.finished || index == 0 || update.completed - published >= 64 || now - last >= 0.5 {
                flush()
            }
        }
        if let scheduler {
            scheduler.process(count: pending.count, cancelled: cancelled, onPark: flush,
                              analyze: analyzeAt, consume: accept)
        } else {
            for index in pending.indices {
                guard !cancelled() else { return }
                accept(index, autoreleasepool { analyzeAt(index) })
            }
        }
    }
}

// Main-thread projection for the current successful NAS scan. Progress updates
// are deltas, so adding one result never requires decoding the index again.
struct PhotoCatalog {
    var memories = MemoryBook()
    private(set) var people = PeopleCatalog()
    private(set) var entries: [String: IndexedPhoto] = [:]
    private(set) var groups: [PhotoTopic: [Photo]] = [:]
    private(set) var anniversaries = Set<String>()
    private var examples = Set<String>()
    private var years = Set<Int>()
    var suggestions: [String] {
        let labels = examples.sorted().prefix(3)
        let dates = years.sorted(by: >).prefix(2).map { "\($0)年" }
        return Array(labels) + dates + topics.filter { $0 != .other }.map(\.title)
    }
    private(set) var dated = 0
    private(set) var today: PhotoDay
    private(set) var total = 0
    private(set) var completed = 0
    private(set) var failed = 0
    private(set) var failedPaths: [String] = []
    private(set) var reused = 0
    private(set) var memoryOnly = false
    private(set) var working = false
    var topics: [PhotoTopic] { PhotoTopic.allCases.filter { groups[$0]?.isEmpty == false } }

    init(today: PhotoDay = PhotoDay(Date()), changes: PersonChanges = .init()) {
        self.today = today
        people = PeopleCatalog(changes: changes)
    }

    mutating func updatePeople(_ changes: PersonChanges) {
        guard changes != people.changes else { return }
        people = PeopleCatalog(changes: changes, retaining: people)
        for id in entries.keys.sorted() {
            if let entry = entries[id] { people.add(entry) }
        }
    }

    mutating func begin(_ photos: [Photo], today: PhotoDay, rebuild: Bool = false) {
        let previous = entries
        let book = memories
        let stable = PeopleCatalog(changes: people.changes, retaining: people)
        self = PhotoCatalog(today: today)
        people = stable
        total = photos.count
        working = true
        // Keep valid results visible when the NAS gains or loses photos.
        if !rebuild {
            for photo in photos.sorted(by: { $0.id < $1.id }) {
                if let entry = previous[photo.id], entry.photo == photo, !entry.info.needsRetry,
                   photo.indexVersion() != nil { add(entry) }
            }
            // Keep previous stories usable while additions wait for analysis.
            // Never retain a story referencing a removed or replaced original.
            memories.stories = book.stories.filter { story in
                story.photos.allSatisfy { entries[$0.id] != nil }
            }
            memories.highlights = book.highlights.filter { entries[$0.id] != nil }
        }
    }

    private mutating func add(_ entry: IndexedPhoto) {
        let id = entry.photo.id
        guard entries[id] == nil else { return }
        entries[id] = entry
        people.add(entry)
        if entry.info.faceCount > 1 { examples.insert("合影") }
        if entry.info.labels.contains(where: { ["cat", "kitten", "adult_cat"].contains($0) }) { examples.insert("猫咪") }
        if entry.info.labels.contains(where: { ["dog", "puppy", "canine"].contains($0) }) { examples.insert("狗狗") }
        if let shape = entry.info.shape.split(separator: " ").first { examples.insert(String(shape)) }
        if let date = entry.info.day {
            dated += 1
            years.insert(date.year)
            if date.isAnniversary(on: today) { anniversaries.insert(id) }
        }
        for topic in entry.topics { groups[topic, default: []].append(entry.photo) }
    }

    mutating func apply(_ update: IndexUpdate) {
        for entry in update.entries { add(entry) }
        completed = update.completed
        failed = update.failed
        failedPaths.append(contentsOf: update.failedPaths)
        reused = update.reused
        memoryOnly = update.memoryOnly
        working = !update.finished
    }

    mutating func pause() { working = false }

    mutating func changeDay(to day: PhotoDay) {
        guard day != today else { return }
        today = day
        anniversaries = Set(entries.compactMap { id, entry in
            entry.info.day?.isAnniversary(on: day) == true ? id : nil
        })
    }
}
