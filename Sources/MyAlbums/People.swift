import Accelerate
import Foundation

/// Small, user-authored changes live with the other library preferences. Geometry
/// and model features stay in the private photo index. Names are never inferred.
struct PersonChanges: Codable, Equatable {
    var names = [UUID: String]()
    var merged = [UUID: UUID]()
    var assignments = [UUID: UUID]()
    var covers = [UUID: UUID]()
    var ignored = Set<UUID>()

    func resolve(_ id: UUID) -> UUID {
        var current = id
        var seen = Set<UUID>()
        while let next = merged[current], seen.insert(current).inserted { current = next }
        return current
    }

    func person(for sample: FaceSample) -> UUID? {
        guard !ignored.contains(sample.id) else { return nil }
        return resolve(assignments[sample.id] ?? sample.originalPerson)
    }

    mutating func name(_ id: UUID, _ draft: String) {
        let clean = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count <= 40 else { return }
        names[resolve(id)] = clean.isEmpty ? nil : clean
    }

    mutating func merge(_ from: UUID, into to: UUID) {
        let old = resolve(from), new = resolve(to)
        guard old != new else { return }
        if names[new] == nil { names[new] = names[old] }
        if covers[new] == nil { covers[new] = covers[old] }
        names[old] = nil
        covers[old] = nil
        merged[old] = new
    }

    mutating func move(_ faces: Set<UUID>, to destination: UUID) {
        let target = resolve(destination)
        for face in faces { assignments[face] = target }
        ignored.subtract(faces)
        covers = covers.filter { !faces.contains($0.value) || $0.key == target }
    }

    mutating func ignore(_ faces: Set<UUID>) {
        ignored.formUnion(faces)
        covers = covers.filter { !faces.contains($0.value) }
    }
}

/// A newly indexed photo is compared with previous portraits, never with
/// itself. Existing assignments stay pinned across rescans and restarts.
struct FaceMatcher {
    private struct Prototype {
        var sum: [Float]
        var center: [Float]

        mutating func add(_ vector: [Float]) {
            sum = vDSP.add(sum, vector)
            center = FaceSample.normalized(sum) ?? center
        }
    }
    private var references = [UUID: Prototype]()
    let changes: PersonChanges
    init(changes: PersonChanges) { self.changes = changes }

    mutating func seed(_ faces: [FaceSample]) {
        for sample in faces {
            guard let id = changes.person(for: sample), sample.vector.count == 128 else { continue }
            if references[id] != nil {
                references[id]?.add(sample.vector)
            } else {
                references[id] = Prototype(sum: sample.vector, center: sample.vector)
            }
        }
    }

    mutating func assign(_ input: [FaceSample], replacing old: [FaceSample] = []) -> [FaceSample] {
        guard !input.isEmpty else { return [] }
        var output = input
        var taken = Set<UUID>()
        var reused = Set<UUID>()
        // A rebuild may change Vision's observation order. Match the same
        // region and appearance before reusing a user-edited identity.
        for i in output.indices {
            let face = output[i]
            guard face.vector.count == 128 else { continue }
            if let match = old.filter({ other in
                guard !reused.contains(other.id), other.vector.count == 128 else { return false }
                let overlap = face.box.intersection(other.box)
                let area = max(face.box.width * face.box.height, other.box.width * other.box.height)
                return !overlap.isNull && overlap.width * overlap.height > 0.55 * area &&
                    vDSP.dot(other.vector, face.vector) > 0.65
            }).max(by: { vDSP.dot($0.vector, face.vector) < vDSP.dot($1.vector, face.vector) }) {
                output[i].id = match.id
                output[i].group = match.group
                reused.insert(match.id)
                if let id = changes.person(for: match) { taken.insert(id) }
            }
        }
        var proposals = [(index: Int, person: UUID, score: Float)]()
        for (i, face) in output.enumerated() where !reused.contains(face.id) && face.vector.count == 128 {
            var best: (UUID, Float)?
            var second: Float = -1
            for (id, profile) in references {
                let similarity = vDSP.dot(profile.center, face.vector)
                if similarity > best?.1 ?? -1 {
                    second = best?.1 ?? -1
                    best = (id, similarity)
                } else { second = max(second, similarity) }
            }
            // Prefer an extra unnamed album over an uncertain identification.
            let threshold: Float = face.quality < 0.30 ? 0.56 : 0.48
            if let (id, score) = best, score >= threshold, score - second >= 0.045 {
                proposals.append((i, id, score))
            }
        }
        for proposal in proposals.sorted(by: { $0.score > $1.score }) {
            if taken.insert(proposal.person).inserted { output[proposal.index].group = proposal.person }
        }
        seed(output)
        return output
    }
}

struct FacePortrait: Identifiable {
    let id: UUID
    let photo: Photo
    let box: CGRect
    let quality: Float
    init(_ sample: FaceSample, photo: Photo) {
        id = sample.id
        self.photo = photo
        box = sample.box
        quality = sample.quality
    }
}

struct PersonAlbum: Identifiable {
    let id: UUID
    let number: Int
    var cover: FacePortrait
    var faces = [FacePortrait]()
    var photoIDs = Set<String>()
    var count: Int { photoIDs.count }

    func title(in edits: PersonChanges) -> String {
        edits.names[id] ?? "人物 \(number)"
    }
}

struct PeopleCatalog {
    let changes: PersonChanges
    private var numbers: [UUID: Int]
    private(set) var groups = [UUID: PersonAlbum]()
    private(set) var byPhoto = [String: Set<UUID>]()
    private(set) var ignored = [FacePortrait]()
    private(set) var count = 0
    private(set) var failed = 0

    init(changes: PersonChanges = .init(), retaining prior: PeopleCatalog? = nil) {
        self.changes = changes
        numbers = prior?.numbers ?? [:]
    }

    var ordered: [PersonAlbum] {
        groups.values.sorted {
            let lhs = changes.names[$0.id], rhs = changes.names[$1.id]
            if (lhs == nil) != (rhs == nil) { return lhs != nil }
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.number < $1.number
        }
    }

    mutating func add(_ entry: IndexedPhoto) {
        if entry.info.faceAnalysisFailed == true { failed += 1 }
        for sample in entry.info.faces ?? [] {
            let portrait = FacePortrait(sample, photo: entry.photo)
            guard let id = changes.person(for: sample) else {
                ignored.append(portrait)
                continue
            }
            if groups[id] == nil {
                let number = numbers[id] ?? (numbers.count + 1)
                numbers[id] = number
                groups[id] = PersonAlbum(id: id, number: number, cover: portrait)
            }
            if let previous = groups[id]?.cover {
                let pinned = changes.covers[id]
                if pinned == sample.id || (pinned != previous.id && sample.quality > previous.quality) {
                    groups[id]?.cover = portrait
                }
            }
            groups[id]?.faces.append(portrait)
            groups[id]?.photoIDs.insert(entry.photo.id)
            byPhoto[entry.photo.id, default: []].insert(id)
            count += 1
        }
    }
}
