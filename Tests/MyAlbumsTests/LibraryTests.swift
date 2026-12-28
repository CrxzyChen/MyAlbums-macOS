import XCTest
import SwiftUI
@testable import MyAlbums

final class LibraryTests: XCTestCase {
    private let fixtures = ["root.jpg", "春天/house.jpg", "冬天/house.jpg", "春天/3月/pic.png"].map {
        Photo(url: URL(fileURLWithPath: "/Volumes/Photos/MyAlbums/" + $0), modified: nil, size: 1, relativePath: $0)
    }

    func testVirtualAlbumsDoNotMovePhotos() throws {
        var lib = Library()
        let a = try XCTUnwrap(lib.create("  周末  ", members: [fixtures[0].id, fixtures[1].id]))
        let b = try XCTUnwrap(lib.create("旅行", members: [fixtures[0].id]))
        XCTAssertNil(lib.create("周末"))
        XCTAssertNil(lib.create("  "))
        XCTAssertNil(lib.create(String(repeating: "A", count: 61)))
        lib.rename(a, to: "旅行")
        XCTAssertEqual(lib.title(.album(a)), "周末")
        lib.rename(a, to: "周末散步")
        XCTAssertEqual(lib.title(.album(a)), "周末散步")
        lib.include([fixtures[0].id], in: a, add: false)
        XCTAssertEqual(lib.photos(in: .album(a), from: fixtures), [fixtures[1]])
        XCTAssertEqual(lib.photos(in: .album(b), from: fixtures), [fixtures[0]])
        XCTAssertEqual(lib.photos(in: .all, from: fixtures), fixtures)
        XCTAssertEqual(lib.photos(in: .folder("春天"), from: fixtures),[fixtures[1], fixtures[3]])
        XCTAssertEqual(lib.photos(in: .folder("春"), from: fixtures),[])
    }

    func testFrameDoesNotFallBackToAll() throws {
        var lib = Library()
        XCTAssertEqual(lib.photos(in: .frame, from: fixtures).count, 4)
        lib.source = .favorites
        XCTAssertEqual(lib.photos(in: .frame, from: fixtures), [])
        lib.favorites = [fixtures[0].id, fixtures[3].id]
        lib.hidden.insert(fixtures[0].id)
        XCTAssertEqual(lib.photos(in: .frame, from: fixtures), [fixtures[3]])
        XCTAssertEqual(lib.photos(in: .favorites, from: fixtures).count, 2)
        lib.source = .folder("missing")
        XCTAssertTrue(lib.photos(in: .frame, from: fixtures).isEmpty)
        let id = try XCTUnwrap(lib.create("私选", members: [fixtures[1].id]))
        lib.source = .album(id)
        XCTAssertEqual(lib.photos(in: .frame, from: fixtures), [fixtures[1]])
        lib.delete(id)
        XCTAssertNil(lib.source)
        XCTAssertTrue(lib.photos(in: .frame, from: fixtures).isEmpty)
        lib.source = .all
        XCTAssertEqual(lib.photos(in: .frame, from: fixtures), Array(fixtures.dropFirst()))
    }

    func testPersistenceAcrossRemountAndInvalidData() throws {
        let suite = "MyAlbumsUnit-" + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        var lib = Library()
        let album = try XCTUnwrap(lib.create("家人", members: [fixtures[1].id]))
        lib.source = .album(album)
        lib.hidden.insert(fixtures[0].id)
        lib.favorites.insert(fixtures[2].id)
        try lib.save(to: prefs)
        let read = Library.load(from: prefs)
        XCTAssertEqual(read, lib)
        let relocated = fixtures.map {
            Photo(url: URL(fileURLWithPath: "/Volumes/Photos-1/MyAlbums/" + $0.id), modified: Date(), size: 99, relativePath: $0.id)
        }
        XCTAssertEqual(read.photos(in: .frame, from: relocated),[relocated[1]])
        prefs.set(Data("invalid".utf8), forKey: Library.storageKey)
        XCTAssertEqual(Library.load(from: prefs).photos(in: .frame, from: fixtures), [])
        prefs.set("invalid", forKey: Library.storageKey)
        XCTAssertNil(Library.load(from: prefs).source)
    }

    @MainActor func testSourceChangeInvalidatesPreloadAndHandlesDeletedAlbum() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sub = root.appendingPathComponent("相机")
        let suite = "MyAlbumsUnit-" + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            prefs.removePersistentDomain(forName: suite)
        }
        let art = try XCTUnwrap(ImageRenderer(content: Scenery().frame(width: 320, height: 200)).cgImage)
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage: art).representation(using:.png,properties:[:]))
        try data.write(to:root.appendingPathComponent("one.png"))
        try data.write(to:sub.appendingPathComponent("two.png"))
        let model = Album(defaults:prefs, connect:{root})
        model.refresh()
        for _ in 0..<200 where model.ready == nil { try await Task.sleep(nanoseconds: 15_000_000) }
        XCTAssertNotNil(model.ready)
        XCTAssertEqual(model.folders, ["相机"])
        XCTAssertEqual(model.shelfCounts[.all], 2)
        model.chooseSource(.favorites)
        XCTAssertTrue(model.framePhotos.isEmpty)
        XCTAssertNil(model.ready)
        model.edit { $0.favorites.insert("相机/two.png") }
        for _ in 0..<200 where model.ready == nil { try await Task.sleep(nanoseconds: 15_000_000) }
        XCTAssertEqual(model.ready?.primary.photo.id, "相机/two.png")
        model.edit { $0.hidden.insert("相机/two.png") }
        XCTAssertNil(model.ready)
        XCTAssertEqual(model.shelfCounts[.frame], 0)
        XCTAssertEqual(model.shelfCounts[.hidden], 1)
        model.edit { lib in
            if let id = lib.create("选集", members:["one.png"]) { lib.source = .album(id) }
        }
        let id = try XCTUnwrap(model.library.albums.first?.id)
        model.edit { $0.delete(id) }
        try await Task.sleep(nanoseconds: 180_000_000)
        XCTAssertNil(model.ready)
        XCTAssertNil(model.library.source)
        XCTAssertEqual(try Photo.scan(root).count, 2)
        XCTAssertEqual(Library.load(from:prefs), model.library)
    }

    @MainActor func testCancelledPreviewRestoresOnlyChosenSource() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "MyAlbumsPreview-" + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer {
            try? FileManager.default.removeItem(at: root)
            prefs.removePersistentDomain(forName: suite)
        }
        let art = try XCTUnwrap(ImageRenderer(content: Scenery().frame(width: 200, height: 140)).cgImage)
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage: art).representation(using: .png, properties: [:]))
        for name in ["frame.png", "preview.png", "private.png"] {
            try data.write(to: root.appendingPathComponent(name))
        }
        let saved = Library(favorites: ["frame.png"], hidden: ["private.png"], source: .favorites)
        try saved.save(to: prefs)
        let model = Album(defaults: prefs, connect: { root })
        model.refresh()
        for _ in 0..<200 where model.ready == nil { try await Task.sleep(nanoseconds: 15_000_000) }
        XCTAssertEqual(model.ready?.primary.photo.id, "frame.png")
        let excluded = try XCTUnwrap(model.photos.first { $0.id == "private.png" })
        let preview = try XCTUnwrap(model.photos.first { $0.id == "preview.png" })
        model.preview([excluded])
        XCTAssertFalse(model.startingPreview)
        XCTAssertEqual(model.ready?.primary.photo.id, "frame.png")
        model.preview([preview, excluded])
        XCTAssertTrue(model.startingPreview)
        XCTAssertNil(model.ready)
        model.cancelPreview()
        for _ in 0..<200 where model.ready == nil { try await Task.sleep(nanoseconds: 15_000_000) }
        XCTAssertFalse(model.startingPreview)
        XCTAssertEqual(model.ready?.primary.photo.id, "frame.png")
        XCTAssertEqual(model.framePhotos.map(\.id), ["frame.png"])
        XCTAssertEqual(Library.load(from: prefs), saved)
    }

    /// Exercise the real, already mounted share without writing to it, changing
    /// the user's picks, starting the idle timer or showing a photograph.
    @MainActor func testReadOnlyMountedLibrary() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TEST_ALBUM_READ_ONLY"] == "1")
        let root = try XCTUnwrap(Share.mountedRoot()).appendingPathComponent(Share.folder, isDirectory: true)
        let suite = "MyAlbumsReadOnly-" + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let model = Album(defaults: prefs, connect: { root })
        model.refresh()
        for _ in 0..<600 where model.scanning { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(model.connection, .online)
        let sample = Array(model.photos.prefix(8))
        guard sample.count >= 2 else { return XCTFail("Need at least two readable photos") }
        XCTAssertEqual(Set(model.photos.map(\.id)).count, model.count)
        var pages = FrameSequence()
        pages.update(sample, pairPortraits: true)
        var seen = Set<Photo>()
        var portraits = 0
        var pairs = 0
        for _ in 0..<sample.count {
            let photo = try XCTUnwrap(pages.request(visible: []))
            XCTAssertFalse(photo.id.hasPrefix("/"))
            XCTAssertNotNil(photo.decode(longEdge: 600))
            let slide = try XCTUnwrap(Slide.load(photo, longEdge: 2800))
            if slide.isPortrait { portraits += 1 }
            pages.finish(photo, slide: slide)
            while let page = pages.ready {
                XCTAssertTrue(seen.isDisjoint(with: page.photos))
                seen.formUnion(page.photos)
                if let second = page.companion {
                    XCTAssertTrue(page.primary.isPortrait && second.isPortrait)
                    pairs += 1
                }
                pages.didPresent()
            }
        }
        XCTAssertEqual(seen.count, sample.count)
        XCTAssertEqual(pairs, portraits / 2)
        print("Mounted layout portraits=\(portraits) pairs=\(pairs) singlePages=\(seen.count - pairs * 2)")
        model.edit { library in
            if let id = library.create("临时验证", members: Set(sample.prefix(2).map(\.id))) {
                library.source = .album(id)
            }
        }
        XCTAssertEqual(model.framePhotos.count, 2)
        model.edit { $0.hidden.insert(sample[0].id) }
        XCTAssertEqual(model.framePhotos.count, 1)
        for _ in 0..<300 where model.ready == nil { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(model.ready?.primary.photo.id == sample[1].id)
        XCTAssertEqual(Library.load(from: prefs).photos(in: .frame, from: model.photos).count, 1)
        print("Mounted library total=\(model.count) decoded=\(sample.count) selected=2 eligible=\(model.framePhotos.count)")
    }
}
