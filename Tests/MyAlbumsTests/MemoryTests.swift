import AppKit
import ImageIO
import SQLite3
import XCTest
@testable import MyAlbums

final class MemoryTests: XCTestCase {
    private func quality(_ n: Int, focus: Double = 32, mean: Double = 128) -> PhotoQuality {
        PhotoQuality(focus: focus, luminance: mean, contrast: 53, clipping: 0.05,
                     horizontal: UInt64(n) &* 0x9E3779B97F4A7C15, vertical: UInt64(n) &* 0xBEA225F9EB34556D,
                     aspect: 1.5, red: 4, blue: 1)
    }
    private func entry(_ n: Int, _ date: String? = nil, labels: [String] = ["cat"],
                       quality q: PhotoQuality? = nil, faces: [FaceSample] = []) -> IndexedPhoto {
        let p = Photo(url: URL(fileURLWithPath: "/fixtures/\(n).jpg"), modified: Date(timeIntervalSince1970: Double(n)), size: 1234)
        return IndexedPhoto(p, PhotoInsight(day: date.flatMap(PhotoDay.init(exif:)), labels: labels,
            faceCount: faces.count, shape: "横图", faces: faces, quality: q ?? quality(n),
            captureSecond: date.flatMap(PhotoDay.secondOfDay)))
    }
    private func catalog(_ entries: [IndexedPhoto], _ library: Library = Library()) -> PhotoCatalog {
        var c = PhotoCatalog(today: PhotoDay(exif: "2026:12:28")!, changes: library.people)
        c.begin(entries.map(\.photo), today: c.today)
        c.apply(IndexUpdate(entries: entries, completed: entries.count, finished: true))
        c.memories = MemoryBook.generate(c, library: library)
        return c
    }
    private func pattern(solid: Bool = false) -> CGImage {
        let ctx = CGContext(data: nil, width: 144, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(gray: 0.78, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 144, height: 200))
        if !solid {
            ctx.setFillColor(gray: 0.18, alpha: 1)
            for x in stride(from: 0, to: 144, by: 12) {
                ctx.fill(CGRect(x: x, y: 5, width: 5, height: 80 + x / 2))
            }
        }
        return ctx.makeImage()!
    }

    func testPendingAdditionsKeepPlayableStoriesWhileRemovedPhotosAreDropped() throws {
        let originals = [entry(1), entry(2), entry(3)]
        var data = catalog(originals)
        let book = data.memories
        XCTAssertFalse(book.stories.isEmpty)
        let photos = originals.map(\.photo) + [entry(4).photo]
        data.begin(photos, today: data.today)
        XCTAssertEqual(data.memories.stories, book.stories)
        XCTAssertEqual(data.memories.highlights, book.highlights)
        let removed = try XCTUnwrap(book.stories.first?.cover)
        data.begin(photos.filter { $0 != removed }, today: data.today)
        XCTAssertFalse(data.memories.stories.contains { $0.photos.contains(removed) })
        XCTAssertFalse(data.memories.highlights.contains(removed))
    }

    func testSignalQualityAndConservativeSimilarity() throws {
        let clear = try XCTUnwrap(PhotoQuality.measure(pattern()))
        let flat = try XCTUnwrap(PhotoQuality.measure(pattern(solid: true)))
        XCTAssertTrue(clear.usable)
        XCTAssertFalse(flat.usable)
        XCTAssertGreaterThan(clear.score, flat.score)
        XCTAssertTrue(clear.resembles(try XCTUnwrap(PhotoQuality.measure(pattern()))))
        XCTAssertFalse(quality(1).resembles(quality(2)))
        XCTAssertFalse(quality(1, mean: 5).usable)
        XCTAssertFalse(quality(1, mean: 250).usable)
    }

    func testHighlightsExcludeHiddenDocumentsAndBadFramesAndKeepStrongestDuplicate() throws {
        let a = quality(1, focus: 12)
        let near = PhotoQuality(focus: 40, luminance: 128, contrast: 53, clipping: 0.05,
                                horizontal: a.horizontal ^ 7, vertical: a.vertical ^ 3,
                                aspect: a.aspect, red: a.red, blue: a.blue)
        let rows = [entry(1, quality: a), entry(2, quality: near), entry(3, quality: quality(3, focus: 1)),
                    entry(4, quality: quality(4, mean: 249)), entry(5, labels: ["screenshot"]), entry(6), entry(7)]
        let library = Library(hidden: ["6.jpg"])
        let c = catalog(rows, library)
        XCTAssertEqual(c.memories.similar, 1)
        XCTAssertEqual(c.memories.skippedQuality, 2)
        XCTAssertEqual(c.memories.highlights.map(\.id), ["2.jpg", "7.jpg"])
        let pet = try XCTUnwrap(c.memories.stories.first)
        XCTAssertEqual(pet.id, "topic:pets")
        XCTAssertEqual(pet.photos, c.memories.highlights)
        XCTAssertTrue(pet.photos.contains(pet.cover))
        XCTAssertEqual(catalog(rows.reversed(), library).memories.stories, c.memories.stories)
        XCTAssertEqual(library.photos(in: .all, from: rows.map(\.photo), catalog: c).count, 7)
    }

    func testChronologyUsesCameraTimeAndUndatedPhotosNeverInventDates() throws {
        let rows = [entry(1), entry(2, "2025:08:08 22:30:21"), entry(3, "2024:10:11 12:00:00"),
                    entry(4, "2025:08:08 05:00:00")]
        let c = catalog(rows)
        let pet = try XCTUnwrap(c.memories.stories.first)
        XCTAssertEqual(pet.photos.map(\.id), ["3.jpg", "4.jpg", "2.jpg", "1.jpg"])
        XCTAssertEqual(pet.dates, "2024年10月 – 2025年8月")
        XCTAssertEqual(PhotoDay.secondOfDay("2024:02:29 23:59:59"), 86399)
        XCTAssertNil(PhotoDay.secondOfDay("2024:02:29 24:00:00"))
        XCTAssertNil(PhotoDay.secondOfDay("2024:02:29"))
        let undated = catalog([entry(1, labels: []), entry(2, labels: [])]).memories
        XCTAssertEqual(undated.stories.map(\.id), ["collection"])
        XCTAssertEqual(undated.stories.first?.dates, "")
        XCTAssertTrue(catalog([entry(1)]).memories.stories.isEmpty)
        XCTAssertTrue(catalog([]).memories.highlights.isEmpty)
        XCTAssertTrue(MemoryBook.generate(c, library: Library(), cancelled: { true }).stories.isEmpty)
    }

    func testThemesRespectIdentityAndDisableRecognitionPurgesPersonMemories() throws {
        let id = UUID()
        func face() -> FaceSample {
            FaceSample(group: id, box: CGRect(x: 0.12, y: 0.1, width: 0.2, height: 0.25),
                       quality: 0.8, vector: Array(repeating: 0.01, count: 128))
        }
        var lib = Library()
        lib.editPeople { $0.name(id, "小林") }
        let rows = [entry(1, "2024:02:01", faces: [face()]), entry(2, "2025:05:06", faces: [face()]), entry(3)]
        let c = catalog(rows, lib)
        let key = "person:" + id.uuidString
        let memory = try XCTUnwrap(c.memories.stories.first { $0.id == key })
        XCTAssertEqual(memory.title, "和小林在一起")
        XCTAssertEqual(memory.photos.map(\.id), ["1.jpg","2.jpg"])
        lib.source = .memory(key)
        lib.editMemories { $0.titles[key] = "和小林旅行"; $0.favorites.insert(key) }
        lib.setRecognition(false)
        XCTAssertNil(lib.source)
        XCTAssertTrue(lib.memories.titles.isEmpty && lib.memories.favorites.isEmpty)
        XCTAssertFalse(catalog(rows, lib).memories.stories.contains { $0.id == key })
    }

    func testDateThemesDiversityAndLimits() {
        var rows = (1...31).map { entry($0, "2024:07:06", labels: []) }
        rows.append(entry(32, "2025:07:05", labels: []))
        rows.append(entry(33, "2025:07:04", labels: []))
        rows.append(entry(34, "2026:11:11", labels: []))
        var lib = Library()
        lib.editMemories { $0.favorites.formUnion(["weekends", "season:2", "year:2024"]) }
        let book = catalog(rows, lib).memories
        XCTAssertTrue(book.stories.contains { $0.id == "weekends" })
        XCTAssertTrue(book.stories.contains { $0.title == "那些年的夏天" })
        XCTAssertTrue(book.stories.contains { $0.id == "year:2024" })
        XCTAssertTrue(book.stories.allSatisfy { $0.photos.count <= 24 })
        XCTAssertEqual(book.highlights.count, 17)
        XCTAssertTrue(Set(["32.jpg","33.jpg","34.jpg"]).isSubset(of: Set(book.highlights.map(\.id))))
    }

    func testEditingAndRemovingMemoryDoesNotBroadenTheFrame() throws {
        let rows = [entry(1), entry(2), entry(3), entry(4, labels: ["beach"])]
        let c = catalog(rows)
        let key = "topic:pets", photos = rows.map(\.photo)
        var lib = Library(source: .memory(key))
        lib.editMemories { $0.titles[key] = "毛孩子"; $0.favorites.insert(key) }
        XCTAssertEqual(try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(lib)), lib)
        XCTAssertEqual(c.memories.visible(lib.memories).first?.name(lib.memories), "毛孩子")
        XCTAssertTrue(lib.photos(in: .frame, from: photos).isEmpty)
        XCTAssertEqual(lib.photos(in: .frame, from: photos, catalog: c).count, 3)
        XCTAssertEqual(lib.photos(in: .frame, from: Array(photos[1...]), catalog: c).count, 2)
        lib.hidden.insert("2.jpg")
        XCTAssertEqual(lib.photos(in: .frame, from: photos, catalog: c).map(\.id), ["1.jpg","3.jpg"])
        lib.editMemories { $0.hidden.insert(key) }
        XCTAssertNil(lib.source)
        XCTAssertTrue(lib.photos(in: .frame, from: photos, catalog: c).isEmpty)
        XCTAssertTrue(c.memories.visible(lib.memories).isEmpty)
        lib.editMemories { $0.hidden.remove(key) }
        XCTAssertNil(lib.source)
        XCTAssertEqual(c.memories.visible(lib.memories).count, 1)
        XCTAssertFalse(Shelf.memories.isSource)
        XCTAssertTrue(Shelf.highlights.isSource)
        let legacy = Data(#"{"source":{"all":{}},"albums":[],"hidden":["a"],"favorites":["b"]}"#.utf8)
        let old = try JSONDecoder().decode(Library.self, from: legacy)
        XCTAssertEqual(old.source, .all)
        XCTAssertEqual(old.memories, MemoryEdits())
    }

    func testStoryDeckResetsOrderIgnoresBrokenFilesAndNeverPairs() throws {
        let rows = [entry(1), entry(2), entry(3), entry(4)]
        let photos = rows.map(\.photo)
        var seq = FrameSequence()
        let image = pattern()
        seq.update(photos, pairPortraits: true)
        _ = seq.request(visible: [])
        seq.update(photos, pairPortraits: true, sequential: true)
        var showing = Set<Photo>()
        for expected in photos + [photos[0], photos[2], photos[3]] {
            let next = try XCTUnwrap(seq.request(visible: showing))
            XCTAssertEqual(next, expected)
            if next == photos[1] { seq.finish(next, slide: nil); continue }
            seq.finish(next, slide: Slide(photo: next, image: image, backdrop: nil))
            XCTAssertNil(seq.ready?.companion)
            XCTAssertEqual(seq.ready?.primary.photo, expected)
            showing = [expected]
            seq.didPresent()
        }
        XCTAssertEqual(seq.storyPhotos, [photos[0], photos[2], photos[3]])
        seq.update(photos.reversed(), pairPortraits: true, sequential: true)
        XCTAssertEqual(seq.request(visible: []), photos.last)
        seq.update(photos, pairPortraits: true)
        XCTAssertNil(seq.storyPhotos)
    }

    func testUnavailableStoryRetriesInOriginalOrderAfterReconnect() throws {
        let photos = [entry(1).photo, entry(2).photo]
        var sequence = FrameSequence()
        sequence.update(photos, pairPortraits: true, sequential: true)
        for p in photos {
            XCTAssertEqual(sequence.request(visible: []), p)
            sequence.finish(p, slide: nil)
        }
        XCTAssertNil(sequence.request(visible: []))
        sequence.retryFailures()
        XCTAssertEqual(sequence.storyPhotos, photos)
        XCTAssertEqual(sequence.request(visible: []), photos.first)
    }

    func testMergedPersonRetainsMemoryEditsAndSource() {
        let a = UUID(), b = UUID()
        let old = "person:" + a.uuidString, new = "person:" + b.uuidString
        var library = Library(source: .memory(old))
        library.editMemories { $0.titles[old] = "一起去看海"; $0.favorites.insert(old) }
        library.editPeople { $0.merge(a, into: b) }
        XCTAssertEqual(library.source, .memory(new))
        XCTAssertEqual(library.memories.titles, [new:"一起去看海"])
        XCTAssertEqual(library.memories.favorites, [new])
        library.setRecognition(false)
        XCTAssertNil(library.source)
        XCTAssertTrue(library.memories.titles.isEmpty)
    }

    func testLegacyIndexUpgradePreservesEditedFacesAndAddsQuality() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("frame.jpg")
        let file = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        let props = [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2024:07:01 15:03:21"]]
        CGImageDestinationAddImage(file, pattern(), props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(file))
        let photo = try XCTUnwrap(Photo.scan(root).first)
        let db = root.appendingPathComponent("legacy.sqlite3")
        let face = FaceSample(box: .zero, quality: 0.8, vector: [1] + Array(repeating: 0, count: 127))
        let index = PhotoIndexer(url: db) { _ in
            PhotoInsight(day: PhotoDay(exif: "2024:07:01"), labels: ["people"], faceCount: 1, shape: "竖图", faces: [face])
        }
        index.run([photo]) { _ in }
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(db.path, &handle), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(handle, "UPDATE photo_index SET version = '2/' || substr(version,3)", nil,nil,nil), SQLITE_OK)
        sqlite3_close(handle)
        let upgrade = PhotoIndexer(url: db) { _ in XCTFail("Should not reclassify V3.1 images"); return nil }
        var result = IndexUpdate()
        upgrade.run([photo]) { result = $0 }
        let info = try XCTUnwrap(result.entries.first?.info)
        XCTAssertEqual(info.faces?.first?.id, face.id)
        XCTAssertEqual(info.captureSecond, 54201)
        XCTAssertEqual(info.quality?.usable, true)
        upgrade.run([photo]) { result = $0 }
        XCTAssertEqual(result.reused, 1)
        upgrade.run([photo], recognizePeople: false) { result = $0 }
        XCTAssertNil(result.entries.first?.info.faces)
        XCTAssertEqual(result.entries.first?.info.quality, info.quality)
    }
}
