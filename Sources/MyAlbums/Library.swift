import Foundation

/// A path relative to MyAlbums identifies the same photo even when Finder
/// remounts the SMB volume under a different name, e.g. "Photos-1".
enum Shelf: Codable, Hashable {
    case all, favorites, folder(String), album(UUID), frame, hidden
    case anniversary, topics, topic(PhotoTopic)
    case people, person(UUID)
    case memories, highlights, memory(String)

    var isStory: Bool {
        if case .memory = self { return true }
        return false
    }

    var usesMemories: Bool { self == .memories || self == .highlights || isStory }
    var identifiesPerson: Bool {
        if case .person = self { return true }
        if case .memory(let key) = self { return key.hasPrefix("person:") }
        return false
    }

    var usesIndex: Bool {
        switch self {
        case .anniversary, .topics, .topic, .people, .person, .memories, .highlights, .memory: return true
        default: return false
        }
    }

    var isSource: Bool {
        switch self {
        case .frame, .hidden, .topics, .people, .memories: return false
        default: return true
        }
    }
}

struct LocalAlbum: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var members: Set<String>
}

struct Library: Codable, Equatable {
    var favorites: Set<String> = []
    var hidden: Set<String> = []
    var albums: [LocalAlbum] = []
    var source: Shelf? = .all
    // Optional so that existing V2 and V3.0 libraries decode unchanged.
    var personChanges: PersonChanges?
    var recognitionDisabled: Bool?
    var memoryEdits: MemoryEdits?
    var memories: MemoryEdits { memoryEdits ?? MemoryEdits() }
    var people: PersonChanges { personChanges ?? PersonChanges() }
    var recognizesPeople: Bool { recognitionDisabled != true }

    mutating func setRecognition(_ enabled: Bool) {
        recognitionDisabled = enabled ? nil : true
        if !enabled {
            personChanges = nil
            if source?.identifiesPerson == true { source = nil }
            memoryEdits?.removePeople()
        }
    }

    mutating func editMemories(_ change: (inout MemoryEdits) -> Void) {
        var edits = memories
        change(&edits)
        if case .memory(let key) = source, edits.hidden.contains(key) { source = nil }
        memoryEdits = edits
    }

    mutating func editPeople(_ change: (inout PersonChanges) -> Void) {
        var edits = people
        change(&edits)
        if case .person(let id) = source { source = .person(edits.resolve(id)) }
        for id in edits.merged.keys where people.resolve(id) != edits.resolve(id) {
            let old = "person:" + id.uuidString, new = "person:" + edits.resolve(id).uuidString
            if var memories = memoryEdits {
                let name = memories.titles.removeValue(forKey: old)
                if memories.titles[new] == nil { memories.titles[new] = name }
                if memories.favorites.remove(old) != nil { memories.favorites.insert(new) }
                if memories.hidden.remove(old) != nil { memories.hidden.insert(new) }
                memoryEdits = memories
            }
            if source == .memory(old) { source = .memory(new) }
        }
        if case .memory(let key) = source, memories.hidden.contains(key) { source = nil }
        personChanges = edits
    }

    func title(_ shelf: Shelf) -> String {
        switch shelf {
        case .all: return "全部照片"
        case .favorites: return "个人收藏"
        case .frame: return "相框播放"
        case .hidden: return "不在相框显示"
        case .anniversary: return "往年今日"
        case .topics: return "内容分类"
        case .people: return "人物相册"
        case .memories: return "回忆"
        case .highlights: return "精选照片"
        case .memory(let key): return memories.titles[key] ?? "回忆暂不可用"
        case .person(let id): return people.names[people.resolve(id)] ?? "未命名人物"
        case .topic(let topic): return topic.title
        case .folder(let path): return path
        case .album(let id): return albums.first { $0.id == id }?.name ?? "相册已移除"
        }
    }

    var sourceName: String { source.map(title) ?? "未选择相册" }

    func photos(in shelf: Shelf, from photos: [Photo], catalog: PhotoCatalog? = nil) -> [Photo] {
        switch shelf {
        case .all: return photos
        case .topics: return photos
        case .memories, .memory, .highlights:
            guard let book = catalog?.memories else { return [] }
            let allowed = Set(photos)
            let picks: [Photo]
            switch shelf {
            case .highlights: picks = book.highlights
            case .memory(let key):
                guard !memories.hidden.contains(key) else { return [] }
                picks = book.stories.first { $0.id == key }?.photos ?? []
            default:
                let members = Set(book.visible(memories).flatMap(\.photos))
                picks = photos.filter { members.contains($0) }
            }
            return picks.filter { allowed.contains($0) && !hidden.contains($0.id) }
        case .people: return photos.filter { catalog?.people.byPhoto[$0.id]?.isEmpty == false }
        case .person(let id):
            guard let members = catalog?.people.groups[people.resolve(id)]?.photoIDs else { return [] }
            return photos.filter { members.contains($0.id) }
        case .topic(let topic):
            return photos.filter { catalog?.entries[$0.id]?.topics.contains(topic) == true }
        case .anniversary:
            return photos.filter { catalog?.anniversaries.contains($0.id) == true }
        case .favorites: return photos.filter { favorites.contains($0.id) }
        case .folder(let path): return photos.filter { $0.id.hasPrefix(path + "/") }
        case .album(let id):
            guard let members = albums.first(where: { $0.id == id })?.members else { return [] }
            return photos.filter { members.contains($0.id) }
        case .hidden: return photos.filter { hidden.contains($0.id) }
        case .frame:
            // Empty, missing and deleted sources stay empty. Never silently
            // broaden a user's selection to the entire network share.
            guard let source, source.isSource else { return [] }
            return self.photos(in: source, from: photos, catalog: catalog).filter { !hidden.contains($0.id) }
        }
    }

    func validName(_ draft: String, except id: UUID? = nil) -> String? {
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 60,
              !albums.contains(where: { $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else { return nil }
        return name
    }

    @discardableResult mutating func create(_ draft: String, members: Set<String> = []) -> UUID? {
        guard let name = validName(draft) else { return nil }
        let id = UUID()
        albums.append(LocalAlbum(id: id, name: name, members: members))
        return id
    }

    mutating func rename(_ id: UUID, to draft: String) {
        guard let name = validName(draft, except: id),
              let index = albums.firstIndex(where: { $0.id == id }) else { return }
        albums[index].name = name
    }

    mutating func delete(_ id: UUID) {
        albums.removeAll { $0.id == id }
        if source == .album(id) { source = nil }
    }

    mutating func include(_ keys: Set<String>, in id: UUID, add: Bool = true) {
        guard let index = albums.firstIndex(where: { $0.id == id }) else { return }
        if add { albums[index].members.formUnion(keys) }
        else { albums[index].members.subtract(keys) }
    }

    static let storageKey = "myalbums.library.v1"
    static func load(from defaults: UserDefaults) -> Library {
        guard let stored = defaults.object(forKey: storageKey) else { return Library() }
        // A damaged index must not expose every photo on the next idle timer.
        guard let data = stored as? Data else { return Library(source: nil) }
        return (try? JSONDecoder().decode(Library.self, from: data)) ?? Library(source: nil)
    }

    func save(to defaults: UserDefaults) throws {
        defaults.set(try JSONEncoder().encode(self), forKey: Self.storageKey)
    }
}

enum PhotoOrder: String, CaseIterable, Identifiable {
    case newest = "最近修改"
    case oldest = "最早修改"
    case name = "文件名称"
    var id: String { rawValue }

    func ordered(_ photos: [Photo]) -> [Photo] {
        photos.sorted {
            if self != .name && $0.modified != $1.modified {
                let a = $0.modified ?? .distantPast, b = $1.modified ?? .distantPast
                return self == .newest ? a > b : a < b
            }
            let comparison = $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent)
            return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
        }
    }
}
