import XCTest
import SwiftUI
import ImageIO
@testable import MyAlbums

final class FrameTests: XCTestCase {
    func testIdleThresholdAndInterruptions() {
        var state = IdlePolicy()
        XCTAssertFalse(state.shouldPlay(idle: 299.999, hasPhotos: true))
        XCTAssertTrue(state.shouldPlay(idle: 300, hasPhotos: true))
        XCTAssertTrue(state.shouldPlay(idle: 3600, hasPhotos: true))
        XCTAssertFalse(state.shouldPlay(idle: .infinity, hasPhotos: true))
        XCTAssertFalse(state.shouldPlay(idle: 301, hasPhotos: false))
        state.enabled = false
        XCTAssertFalse(state.shouldPlay(idle: 301, hasPhotos: true))
        state.enabled = true
        for key in [\IdlePolicy.screenLocked, \.sessionInactive, \.panelOpen, \.sleeping, \.systemSaverRunning] {
            state[keyPath: key] = true
            XCTAssertFalse(state.shouldPlay(idle: 301, hasPhotos: true))
            state[keyPath: key] = false
        }
        state.waitingForInput = true
        XCTAssertFalse(state.shouldPlay(idle: 302, hasPhotos: true))
        XCTAssertFalse(state.shouldPlay(idle: 0.1, hasPhotos: true))
        XCTAssertTrue(state.shouldPlay(idle: 300, hasPhotos: true))
    }

    func testMountIdentity() {
        let settings = ShareSettings(host: "nas.example.com", user: "album-user", volume: "Photos", folder: "MyAlbums")
        XCTAssertTrue(settings.matches("//album-user@nas.example.com/Photos"))
        XCTAssertTrue(settings.matches("//WORKGROUP;album-user@NAS.example.com:445/Photos"))
        XCTAssertFalse(settings.matches("//album-user@other.example.com/Photos"))
        XCTAssertFalse(settings.matches("//guest@nas.example.com/Photos"))
        XCTAssertFalse(settings.matches("//album-user@nas.example.com/other"))
        XCTAssertFalse(settings.matches("//album-user@nas.example.com:1445/Photos"))
    }

    func testLocalShareSettings() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertNil(ShareSettings.load(from: file))
        let example = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Share.example.json")
        let settings = try XCTUnwrap(ShareSettings.load(from: example))
        XCTAssertEqual(settings.url?.absoluteString, "smb://nas.example.com/Photos")
        XCTAssertEqual(settings.folder, "MyAlbums")
        try Data("{}".utf8).write(to: file)
        XCTAssertNil(ShareSettings.load(from: file))
        for value in ["", ".", "..", "../Private", "/Photos", "a/b", "a\\b"] {
            XCTAssertNil(ShareSettings(host: settings.host, user: settings.user, volume: "Photos", folder: value).url)
        }
        XCTAssertNil(ShareSettings(host: "bad@nas.example.com", user: "demo", volume: "Photos", folder: "Album").url)
        let local = ShareSettings(host: "192.0.2.10", user: "demo", volume: "My Photos", folder: "Album")
        XCTAssertEqual(local.url?.absoluteString, "smb://192.0.2.10/My%20Photos")
        XCTAssertTrue(local.matches("//demo@192.0.2.10/My%20Photos"))
    }

    func testShuffleRefreshAndBadImages() throws {
        let photos = (0..<20).map { Photo(url: URL(fileURLWithPath: "/\($0).jpg"), modified: nil, size: nil) }
        var deck = PhotoDeck()
        XCTAssertNil(deck.next())
        deck.update(photos)
        let invalid = try XCTUnwrap(deck.next())
        deck.reject(invalid)
        var last: Photo?
        for _ in 0..<10 {
            var current = Set<Photo>()
            for _ in 0..<19 {
                deck.update(photos.shuffled())
                let p = try XCTUnwrap(deck.next())
                XCTAssertNotEqual(last, p)
                XCTAssertNotEqual(invalid, p)
                XCTAssertTrue(current.insert(p).inserted)
                last = p
            }
        }
        deck.update([invalid])
        XCTAssertNil(deck.next())
        deck.retryFailures()
        XCTAssertEqual(deck.next(), invalid)
        deck.update([])
        XCTAssertNil(deck.next())
    }

    private func folder(under parent: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let url = parent.appendingPathComponent("MyAlbums-Test-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    @MainActor
    private func sample(at directory: URL, name: String = "sample.PNG", portrait: Bool = false) throws -> URL {
        let file = directory.appendingPathComponent(name)
        let art = Scenery().frame(width: portrait ? 360 : 720, height: portrait ? 640 : 400)
        let cgImage = try XCTUnwrap(ImageRenderer(content: art).cgImage)
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]))
        try png.write(to: file, options: [.withoutOverwriting])
        return file
    }

    @MainActor
    func testScanAndDecode() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = try folder(under: root)
        let photo = try sample(at: nested)
        _ = try sample(at: root, name: ".secret.png")
        try Data().write(to: root.appendingPathComponent("upload.heic"))
        try Data("broken".utf8).write(to: root.appendingPathComponent("bad.jpg"))
        try Data("test".utf8).write(to: root.appendingPathComponent("notes.txt"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.png"), withDestinationURL: photo)
        let scans = try Photo.scan(root)
        XCTAssertEqual(scans.count, 2)
        let valid = try XCTUnwrap(scans.first { $0.url.lastPathComponent == photo.lastPathComponent })
        let image = try XCTUnwrap(Slide.load(valid, longEdge: 360))
        XCTAssertEqual(image.image.width, 360)
        XCTAssertEqual(image.image.height, 200)
        XCTAssertNotNil(image.backdrop)
        let invalid = try XCTUnwrap(scans.first { $0.url.pathExtension == "jpg" })
        XCTAssertNil(Slide.load(invalid, longEdge: 360))
    }

    @MainActor
    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTFail("Timed out waiting for the catalog")
    }

    @MainActor
    func testEmptyAddDisconnectRemove() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var offline = false
        let album = Album(connect: {
            if offline { throw ShareError.unavailable }
            return folder
        })
        album.refresh()
        try await waitFor { !album.scanning }
        XCTAssertEqual(album.connection, .online)
        XCTAssertEqual(album.count, 0)
        XCTAssertNil(album.ready)
        let image = try sample(at: folder)
        album.refresh()
        try await waitFor { album.ready != nil }
        XCTAssertEqual(album.count, 1)
        offline = true
        album.refresh()
        try await waitFor { !album.scanning }
        XCTAssertEqual(album.connection, .offline)
        XCTAssertNil(album.albumURL)
        try FileManager.default.removeItem(at: image)
        offline = false
        album.refresh()
        try await waitFor { !album.scanning }
        XCTAssertEqual(album.count, 0)
        XCTAssertNil(album.ready)
        XCTAssertEqual(album.connection, .online)
    }

    @MainActor
    func testPermissionErrorIsDifferentFromEmptyAlbum() async throws {
        let album = Album(connect: { throw CocoaError(.fileReadNoPermission) })
        album.refresh()
        try await waitFor { !album.scanning }
        XCTAssertEqual(album.connection, .denied)
        XCTAssertNil(album.ready)
    }

    @MainActor
    func testIncompleteUploadBecomesPlayable() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("new.png")
        try Data("incomplete".utf8).write(to: target)
        let album = Album(connect: { root })
        album.refresh()
        try await waitFor { album.noReadablePhotos }
        XCTAssertNil(album.ready)
        try FileManager.default.removeItem(at: target)
        _ = try sample(at: root, name: "new.png", portrait: true)
        album.refresh()
        try await waitFor { album.ready != nil }
        XCTAssertFalse(album.noReadablePhotos)
        XCTAssertEqual(album.ready?.primary.image.height, 640)
    }

    /// Opt in manually on the configured Mac. All generated files belong
    /// to a fresh test directory, never to the user's photo collection.
    @MainActor
    func testRealSMBFolder() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TEST_ALBUM_SMB"] == "1")
        let root = try Share.connect()
        let test = try folder(under: root)
        defer { try? FileManager.default.removeItem(at: test) }
        _ = try sample(at: test, name: "wide.png")
        _ = try sample(at: test, name: "tall.png", portrait: true)
        let matches = try Photo.scan(root).filter { $0.url.deletingLastPathComponent().lastPathComponent == test.lastPathComponent }
        XCTAssertEqual(matches.count, 2)
        XCTAssertEqual(matches.compactMap { Slide.load($0, longEdge: 1024) }.count, 2)
    }
}
