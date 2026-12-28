import XCTest
import AppKit
@testable import MyAlbums

final class PeopleTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var db: URL { directory.appendingPathComponent("people.sqlite3") }
    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }

    private func photo(_ id: String, _ size: Int = 100, root: String = "/root") -> Photo {
        Photo(url: URL(fileURLWithPath: root).appendingPathComponent(id),
              modified: Date(timeIntervalSinceReferenceDate: 1), size: size, relativePath: id)
    }

    private func sample(_ x: Float, _ y: Float, at: Double = 0.1, quality: Float = 0.85) -> FaceSample {
        var values = [Float](repeating: 0, count: 128)
        values[0] = x
        values[1] = y
        return FaceSample(box: CGRect(x: at, y: 0.3, width: 0.19, height: 0.3), quality: quality,
                          vector: FaceSample.normalized(values)!)
    }

    private func info(_ faces: [FaceSample]) -> PhotoInsight {
        PhotoInsight(day: PhotoDay(exif: "2025:07:14"), labels: ["ocean"],
                     faceCount: faces.count, shape: "横图", faces: faces)
    }

    private func fixture(_ p: Photo) -> PhotoInsight {
        switch p.id {
        case "a.jpg": return info([sample(1, 0, quality: 0.5)])
        case "pair.jpg": return info([sample(1, 0.1), sample(0.1, 1, at: 0.6)])
        case "b.jpg": return info([sample(0, 1)])
        default: return info([])
        }
    }

    private func scan(_ photos: [Photo], edits: PersonChanges = .init(), rebuild: Bool = false,
                      scheduler: IndexScheduler? = nil,
                      analyze: ((Photo) -> PhotoInsight?)? = nil) -> PhotoCatalog {
        var c = PhotoCatalog(changes: edits)
        c.begin(photos, today: c.today)
        let index = PhotoIndexer(url: db, analyze: analyze ?? fixture)
        index.run(photos, rebuild: rebuild, people: edits, scheduler: scheduler) { c.apply($0) }
        XCTAssertEqual(c.completed, photos.count)
        XCTAssertFalse(c.working)
        return c
    }

    func testSFaceModelLandmarksAndInvalidValues() throws {
        try FaceRecognition.verifyModel()
        let points = [CGPoint(x: 38.2946, y: 51.6963), CGPoint(x: 73.5318, y: 51.5014),
                      CGPoint(x: 56.0252, y: 71.7366), CGPoint(x: 41.5493, y: 92.3655),
                      CGPoint(x: 70.7299, y: 92.2041)]
        let source = points.map { CGPoint(x: 3 * $0.x + 12, y: 3 * $0.y + 82) }
        let fit = try XCTUnwrap(FaceRecognition.alignment(source))
        for (p, q) in zip(source, points) {
            XCTAssertEqual(p.applying(fit).x, q.x, accuracy: 0.001)
            XCTAssertEqual(p.applying(fit).y, q.y, accuracy: 0.001)
        }
        XCTAssertNil(FaceRecognition.alignment(Array(repeating: .zero, count: 5)))
        XCTAssertNil(FaceSample.normalized([0]))
        XCTAssertNil(FaceSample.normalized(Array(repeating: .nan, count: 128)))
        XCTAssertNil(FaceSample.normalized(Array(repeating: 0, count: 128)))
    }

    func testConservativeMatchingAndOnePersonPerPhoto() {
        var matcher = FaceMatcher(changes: .init())
        let a = sample(1,0), b = sample(0,1)
        matcher.seed([a,b])
        let together = matcher.assign([sample(1,0.2), sample(1,0.01, at: 0.5)])
        XCTAssertNotEqual(together[0].originalPerson, a.id)
        XCTAssertEqual(together[1].originalPerson, a.id)
        var ambiguous = FaceMatcher(changes: .init())
        ambiguous.seed([a,b])
        XCTAssertNil(ambiguous.assign([sample(1,1)]).first?.group)
        var crowded = FaceMatcher(changes: .init())
        XCTAssertEqual(Set(crowded.assign([a,sample(1,0),b]).map(\.originalPerson)).count, 3)
        var weak = FaceMatcher(changes: .init())
        weak.seed([a])
        XCTAssertNil(weak.assign([sample(0.51,0.86,quality:0.1)]).first?.group)
    }

    func testPeopleSourcesAndCombinedNameSearch() throws {
        let photos = [photo("a.jpg"),photo("b.jpg"),photo("pair.jpg"),photo("pet.jpg")]
        var c = scan(photos)
        let a = try XCTUnwrap(c.people.byPhoto["a.jpg"]?.first)
        let b = try XCTUnwrap(c.people.byPhoto["b.jpg"]?.first)
        XCTAssertNotEqual(a,b)
        XCTAssertEqual(c.people.byPhoto["pair.jpg"], [a,b])
        XCTAssertEqual(c.people.groups[a]?.cover.photo.id,"pair.jpg")
        XCTAssertEqual(c.people.groups.count,2)
        XCTAssertEqual(c.people.count,4)
        var lib = Library(hidden:["pair.jpg"],source:.person(a))
        lib.editPeople { edits in edits.name(a,"  小林\n"); edits.name(b,"安安") }
        c.updatePeople(lib.people)
        XCTAssertEqual(lib.title(.person(a)), "小林")
        XCTAssertEqual(lib.photos(in:.frame,from:photos,catalog:c).map(\.id),["a.jpg"])
        XCTAssertEqual(lib.photos(in:.person(b),from:photos,catalog:c).map(\.id),["b.jpg","pair.jpg"])
        XCTAssertTrue(lib.photos(in:.frame,from:photos).isEmpty)
        XCTAssertFalse(Shelf.people.isSource)
        XCTAssertEqual(lib.photos(in:.people,from:photos,catalog:c).count,3)
        func results(_ text:String) -> [String] {
            let query = PhotoSearch(text,today:c.today)
            return photos.filter { query.matches($0,catalog:c,library:lib) }.map(\.id)
        }
        XCTAssertEqual(results("小林 2025年夏天 海边"), ["a.jpg","pair.jpg"])
        XCTAssertEqual(results("小林 安安"), ["pair.jpg"])
        XCTAssertEqual(results("安安 合影"), ["pair.jpg"])
        XCTAssertTrue(results("小林 收藏").isEmpty)
        XCTAssertTrue(results("安安 2023年").isEmpty)
        lib.editPeople { $0.name(a,"小海") }
        c.updatePeople(lib.people)
        XCTAssertTrue(results("小林").isEmpty)
        XCTAssertEqual(results("小海"),["a.jpg","pair.jpg"])
        XCTAssertEqual(try JSONDecoder().decode(Library.self,from:JSONEncoder().encode(lib)),lib)
        let old = Data(#"{"source":{"topic":{"_0":"pets"}},"albums":[],"hidden":["x"],"favorites":["a.jpg"]}"#.utf8)
        let decoded = try JSONDecoder().decode(Library.self,from:old)
        XCTAssertEqual(decoded.source,.topic(.pets))
        XCTAssertEqual(decoded.people,PersonChanges())
        XCTAssertEqual(decoded.hidden,["x"])
    }

    func testIncrementalCorrectionsCoverRebuildAndChangingFiles() throws {
        let photos = [photo("a.jpg"),photo("pair.jpg"),photo("b.jpg")]
        let single = scan([photos[0]])
        let a = try XCTUnwrap(single.people.byPhoto["a.jpg"]?.first)
        let first = try XCTUnwrap(single.people.groups[a]?.cover.id)
        var edits = PersonChanges()
        edits.name(a,"姐姐")
        edits.covers[a] = first
        let next = scan(photos,edits:edits)
        XCTAssertEqual(next.reused,1)
        XCTAssertEqual(next.people.groups[a]?.cover.id,first)
        XCTAssertEqual(next.people.groups[a]?.count,2)
        let solo = UUID()
        let pairFace = try XCTUnwrap(next.people.groups[a]?.faces.first { $0.photo.id=="pair.jpg" })
        edits.move([pairFace.id],to:solo)
        edits.name(solo,"阿乐")
        let remounted = photos.map { photo($0.id,root:"/Photos-1") }
        let cached = scan(remounted,edits:edits) { _ in XCTFail("Expected cache hit");return nil }
        XCTAssertEqual(cached.reused,3)
        XCTAssertEqual(cached.people.groups.count,3)
        XCTAssertEqual(cached.people.groups[solo]?.cover.photo,remounted[1])
        let rebuilt = scan(remounted,edits:edits,rebuild:true)
        XCTAssertEqual(rebuilt.reused,0)
        XCTAssertEqual(rebuilt.people.groups[solo]?.cover.id,pairFace.id)
        XCTAssertEqual(rebuilt.people.groups[a]?.cover.id,first)
        XCTAssertEqual(rebuilt.people.groups[solo]?.title(in:edits),"阿乐")
        let changed = scan([photo("a.jpg",999)],edits:edits) { _ in self.info([self.sample(0,1)]) }
        XCTAssertEqual(changed.reused,0)
        XCTAssertNil(changed.people.groups[a])
        XCTAssertEqual(changed.people.groups.count,1)
        XCTAssertTrue(scan([],edits:edits).people.groups.isEmpty)
    }

    func testIgnoreRestoreMoveMergeAndSourceContinuity() throws {
        let photos = [photo("a.jpg"),photo("b.jpg"),photo("pair.jpg")]
        var c = scan(photos)
        let a = try XCTUnwrap(c.people.byPhoto["a.jpg"]?.first)
        let b = try XCTUnwrap(c.people.byPhoto["b.jpg"]?.first)
        let key = try XCTUnwrap(c.people.groups[a]?.faces.first { $0.photo.id=="pair.jpg" }?.id)
        var lib = Library(source:.person(a))
        lib.editPeople { $0.name(a,"甲");$0.name(b,"乙");$0.ignore([key]) }
        c.updatePeople(lib.people)
        XCTAssertEqual(c.people.ignored.map(\.id),[key])
        XCTAssertEqual(c.people.byPhoto["pair.jpg"],[b])
        XCTAssertEqual(c.people.groups[a]?.count,1)
        lib.editPeople { $0.ignored.remove(key) }
        c.updatePeople(lib.people)
        XCTAssertEqual(c.people.groups[a]?.count,2)
        lib.editPeople { $0.merge(a,into:b) }
        c.updatePeople(lib.people)
        XCTAssertEqual(lib.source,.person(b))
        XCTAssertEqual(lib.title(.person(b)),"乙")
        XCTAssertEqual(c.people.groups.count,1)
        XCTAssertEqual(c.people.groups[b]?.count,3)
        XCTAssertEqual(lib.photos(in:.frame,from:photos,catalog:c).count,3)
        lib.editPeople { $0.ignore(Set(c.people.groups[b]!.faces.map(\.id))) }
        c.updatePeople(lib.people)
        XCTAssertTrue(lib.photos(in:.frame,from:photos,catalog:c).isEmpty)
        XCTAssertTrue(lib.photos(in:.all,from:photos,catalog:c).count==3)
    }

    func testModelFailureKeepsTopicAndRetriesOnlyFailedPhoto() {
        let photos = [photo("a.jpg"),photo("b.jpg")]
        let first = scan(photos) { p in
            var entry = self.fixture(p)
            if p.id == "a.jpg" {entry.faces=nil;entry.faceAnalysisFailed=true}
            return entry
        }
        XCTAssertEqual(first.failed,1)
        XCTAssertEqual(first.people.failed,1)
        XCTAssertEqual(first.groups[.people]?.count,2)
        XCTAssertEqual(first.dated,2)
        let next = scan(photos)
        XCTAssertEqual(next.reused,1)
        XCTAssertEqual(next.failed,0)
        XCTAssertEqual(next.people.groups.count,2)
    }

    func testDisableRecognitionPurgesOnlyPersonDataAndNeverBroadensSource() throws {
        let photos = [photo("a.jpg"), photo("pair.jpg"), photo("b.jpg")]
        let enabled = scan(photos)
        let id = try XCTUnwrap(enabled.people.groups.keys.first)
        var library = Library(favorites: ["a.jpg"], hidden: ["b.jpg"], source: .person(id))
        library.editPeople { $0.name(id, "示例姓名") }
        library.setRecognition(false)
        XCTAssertNil(library.personChanges)
        XCTAssertFalse(library.recognizesPeople)
        XCTAssertNil(library.source)
        XCTAssertEqual(library.favorites, ["a.jpg"])
        XCTAssertEqual(library.hidden, ["b.jpg"])
        let disabled = PhotoIndexer(url: db) { _ in XCTFail("Face extraction while disabled"); return nil }
        for _ in 0..<2 {
            var c = PhotoCatalog()
            c.begin(photos, today: c.today)
            disabled.run(photos, recognizePeople: false) { c.apply($0) }
            XCTAssertFalse(c.memoryOnly)
            XCTAssertEqual(c.reused,3)
            XCTAssertTrue(c.people.groups.isEmpty)
            XCTAssertTrue(c.entries.values.allSatisfy { $0.info.faces == nil })
            XCTAssertEqual(c.groups[.people]?.count,3)
            XCTAssertEqual(c.dated,3)
            XCTAssertTrue(library.photos(in:.frame,from:photos,catalog:c).isEmpty)
        }
        library.setRecognition(true)
        XCTAssertNil(library.source)
        let fresh = scan(photos)
        XCTAssertEqual(fresh.reused,0)
        XCTAssertNil(fresh.people.groups[id])
        XCTAssertEqual(fresh.people.groups.count,2)
    }

    func testNumberRemainsStableWhenAnEarlierAlbumIsSplit() throws {
        var c = scan([photo("a.jpg"),photo("b.jpg"),photo("pair.jpg")])
        let a = try XCTUnwrap(c.people.byPhoto["a.jpg"]?.first)
        let b = try XCTUnwrap(c.people.byPhoto["b.jpg"]?.first)
        let originalB = c.people.groups[b]?.number
        let first = try XCTUnwrap(c.people.groups[a]?.faces.first?.id)
        let split = UUID()
        var edits = PersonChanges()
        edits.move([first],to:split)
        c.updatePeople(edits)
        XCTAssertEqual(c.people.groups[b]?.number, originalB)
        XCTAssertNotEqual(c.people.groups[split]?.number,originalB)
        XCTAssertEqual(c.people.groups[split]?.count,1)
    }

    @MainActor func testCroppedAvatarsStayInsideSource() {
        let image = CGSize(width:1280,height:720)
        for box in [CGRect(x:0,y:0,width:0.1,height:0.16),CGRect(x:0.91,y:0.9,width:0.09,height:0.1),
                    CGRect(x:0.15,y:0.03,width:0.65,height:0.93)] {
            let crop = PersonAvatar.cropRect(box,image:image)
            XCTAssertTrue(CGRect(origin:.zero,size:image).contains(crop))
            XCTAssertEqual(crop.width,crop.height,accuracy:1)
        }
    }

    // A1 and A2 show the same person, B1 another, AB both. The four photos
    // are local QA fixtures, deliberately excluded from the app and the repo.
    func testFourPortraitFixturesWhenProvided() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TEST_PEOPLE_FIXTURES"] != nil)
        let root = try XCTUnwrap(ProcessInfo.processInfo.environment["TEST_PEOPLE_FIXTURES"].map {
            URL(fileURLWithPath:$0,isDirectory:true)
        }, "Run with a fixture directory or skip this test").standardizedFileURL
        let photos = try Photo.scan(root).sorted { $0.id < $1.id }
        XCTAssertEqual(Set(photos.map(\.id)),["A1.jpg","A2.jpg","B1.jpg","AB.jpg"])
        let real = scan(photos, scheduler: IndexScheduler(plan: .choose(idle: 60, processors: 10)),
                        analyze: PhotoInsight.analyze)
        let noIdentity = try XCTUnwrap(PhotoInsight.analyze(photos[0], recognizePeople: false))
        XCTAssertNil(noIdentity.faces)
        XCTAssertEqual(noIdentity.faceCount,1)
        XCTAssertEqual(real.failed,0)
        XCTAssertEqual(real.people.count,5)
        XCTAssertEqual(real.people.groups.count,2)
        let a = try XCTUnwrap(real.people.byPhoto["A1.jpg"]?.first)
        let b = try XCTUnwrap(real.people.byPhoto["B1.jpg"]?.first)
        XCTAssertEqual(real.people.byPhoto["A2.jpg"],[a])
        XCTAssertNotEqual(a,b)
        XCTAssertEqual(real.people.byPhoto["AB.jpg"],[a,b])
        XCTAssertEqual(real.people.groups[a]?.count,3)
        XCTAssertEqual(real.people.groups[b]?.count,2)
        var edits = PersonChanges()
        edits.name(a,"甲")
        edits.name(b,"乙")
        let cached = scan(photos,edits:edits) { _ in XCTFail("Cache miss");return nil }
        XCTAssertEqual(cached.reused,4)
        let rebuilt = scan(photos.reversed(),edits:edits,rebuild:true,analyze:PhotoInsight.analyze)
        XCTAssertEqual(rebuilt.people.byPhoto,real.people.byPhoto)
        XCTAssertEqual(rebuilt.people.groups.count,2)
        print("People QA: 4 photos, 5 faces, 2 people, one shared photo, 4 cache hits, identities retained after rebuild")
    }
}
