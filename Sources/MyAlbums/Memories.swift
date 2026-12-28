import Foundation

/// Edits are keyed by the theme, never by a changing cover or a row number.
struct MemoryEdits: Codable, Equatable {
    var titles: [String: String] = [:]
    var favorites: Set<String> = []
    var hidden: Set<String> = []

    mutating func removePeople() {
        titles = titles.filter { !$0.key.hasPrefix("person:") }
        favorites = favorites.filter { !$0.hasPrefix("person:") }
        hidden = hidden.filter { !$0.hasPrefix("person:") }
    }
}

struct PhotoMemory: Identifiable, Equatable {
    let id: String
    let title: String
    let symbol: String
    let theme: String
    let photos: [Photo]
    let cover: Photo
    let dates: String

    func name(_ edits: MemoryEdits) -> String { edits.titles[id] ?? title }
    var subtitle: String { [dates, "\(photos.count) 张照片"].filter { !$0.isEmpty }.joined(separator: " · ") }
}

struct MemoryBook {
    var stories: [PhotoMemory] = []
    var highlights: [Photo] = []
    var skippedQuality = 0
    var similar = 0

    func visible(_ edits: MemoryEdits) -> [PhotoMemory] {
        let available = stories.filter { !edits.hidden.contains($0.id) }
        return available.filter { edits.favorites.contains($0.id) } + available.filter { !edits.favorites.contains($0.id) }
    }

    static func dateRange(_ photos: [Photo], catalog: PhotoCatalog) -> String {
        let days = photos.compactMap { catalog.entries[$0.id]?.info.day }
        guard let a = days.min(), let b = days.max() else { return "" }
        if a == b { return a.text }
        if a.year != b.year { return "\(a.year)年\(a.month)月 – \(b.year)年\(b.month)月" }
        if a.month != b.month { return "\(a.year)年\(a.month)月 – \(b.month)月" }
        return "\(a.text) – \(b.day)日"
    }

    static func generate(_ catalog: PhotoCatalog, library: Library,
                         cancelled: () -> Bool = { false }) -> Self {
        var book = Self()
        var ranked = [Candidate]()
        for entry in catalog.entries.values {
            if cancelled() { return Self() }
            guard !library.hidden.contains(entry.photo.id), !entry.topics.contains(.documents),
                  let quality = entry.info.quality else { continue }
            guard quality.usable else { book.skippedQuality += 1; continue }
            let favorite = library.favorites.contains(entry.photo.id)
            ranked.append(Candidate(entry: entry, quality: quality, score: quality.score + (favorite ? 0.08 : 0)))
        }
        ranked.sort { $0.score == $1.score ? $0.id < $1.id : $0.score > $1.score }
        var seen = SimilarityIndex()
        var picks = [Candidate]()
        for item in ranked {
            if cancelled() { return Self() }
            if seen.insert(item.quality) { picks.append(item) }
            else { book.similar += 1 }
        }
        guard !picks.isEmpty else { return book }
        book.highlights = choose(picks, limit: min(60, max(3, (picks.count + 1) / 2)))
        guard picks.count >= 2 else { return book }

        // Populate groups in quality order once. Do not infer location, family
        // relationships or capture dates from file modification timestamps.
        var topics = [PhotoTopic: [Candidate]](), people = [UUID: [Candidate]]()
        var days = [PhotoDay: [Candidate]](), years = [Int: [Candidate]]()
        var seasons = [Int: [Candidate]](), weekends = [Candidate](), together = [Candidate]()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var weekendDays = Set<PhotoDay>()
        for item in picks {
            if cancelled() { return Self() }
            for topic in item.entry.topics { topics[topic, default: []].append(item) }
            if library.recognizesPeople {
                for person in catalog.people.byPhoto[item.id] ?? [] { people[person, default: []].append(item) }
            }
            if item.entry.info.faceCount >= 2 { together.append(item) }
            guard let day = item.day, day <= catalog.today else { continue }
            if days[day] == nil, let date = calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day)),
               [1, 7].contains(calendar.component(.weekday, from: date)) { weekendDays.insert(day) }
            days[day, default: []].append(item)
            if weekendDays.contains(day) { weekends.append(item) }
            years[day.year, default: []].append(item)
            seasons[day.month % 12 / 3, default: []].append(item)
        }

        var groups = [Group]()
        func offer(_ id: String, _ title: String, _ theme: String, _ symbol: String,
                   _ items: [Candidate], minimum: Int = 2) {
            guard items.count >= minimum else { return }
            groups.append(Group(id: id, title: title, theme: theme, symbol: symbol, items: items))
        }
        for person in catalog.people.ordered where people[person.id] != nil {
            let name = library.people.names[person.id]
            offer("person:" + person.id.uuidString, name.map { "和\($0)在一起" } ?? "人物 \(person.number) 的时光",
                  "人物回忆", "person.fill", people[person.id] ?? [], minimum: name == nil ? 3 : 2)
        }
        offer("together", "相聚的时刻", "合影", "person.2.fill", together, minimum: 3)
        let titles: [(PhotoTopic, String)] = [
            (.pets, "毛孩子的日常"), (.celebration, "值得庆祝的日子"), (.coast, "海边时光"),
            (.sunset, "日出与日落"), (.scenery, "山水之间"), (.plants, "花与绿意"),
            (.food, "餐桌上的记忆"), (.city, "城市漫步"), (.animals, "遇见小动物"),
            (.sport, "动起来的日子"), (.transport, "在路上"), (.people, "镜头里的人")
        ]
        for (topic, title) in titles {
            offer("topic:" + topic.rawValue, title, topic.title, topic.symbol, topics[topic] ?? [])
        }
        for d in days.keys.sorted(by: >) {
            offer("day:\(d.year)-\(d.month)-\(d.day)", d.text, "这一天", "calendar", days[d] ?? [], minimum: 3)
        }
        if weekendDays.count > 1 { offer("weekends", "周末时光", "周末", "sun.max.fill", weekends, minimum: 3) }
        for (i, season) in ["冬天", "春天", "夏天", "秋天"].enumerated() {
            let members = seasons[i] ?? []
            if Set(members.compactMap { $0.day?.year }).count > 1 {
                offer("season:\(i)", "那些年的" + season, "四季", "leaf.fill", members, minimum: 3)
            }
        }
        for year in years.keys.sorted(by: >) {
            offer("year:\(year)", "\(year) 年的精彩瞬间", "年度回顾", "calendar", years[year] ?? [], minimum: 3)
        }
        if groups.isEmpty { offer("collection", "光影拾记", "精选回忆", "sparkles", picks) }

        // Prefer a specific theme over several cards containing the same shots.
        // Previously saved or selected stories must not disappear behind the cap.
        var pinned = library.memories.favorites.union(library.memories.titles.keys)
        if case .memory(let key) = library.source { pinned.insert(key) }
        var sets = [Set<String>]()
        var covers = Set<String>()
        for group in groups {
            if cancelled() { return Self() }
            let keep = pinned.contains(group.id)
            if !keep && sets.count >= 36 { continue }
            let photos = choose(group.items, limit: 24)
            let ids = Set(photos.map(\.id))
            if !keep && sets.contains(where: { other in
                ids.intersection(other).count * 5 >= max(ids.count, other.count) * 4
            }) { continue }
            guard let first = photos.first else { continue }
            let available = group.items.filter { ids.contains($0.id) && !covers.contains($0.id) }
            let cover = available.first { $0.quality.aspect >= 1.15 }?.entry.photo
                ?? available.first?.entry.photo ?? group.items.first?.entry.photo ?? first
            covers.insert(cover.id)
            book.stories.append(PhotoMemory(id: group.id, title: group.title, symbol: group.symbol,
                                            theme: group.theme, photos: photos, cover: cover,
                                            dates: dateRange(photos, catalog: catalog)))
            sets.append(ids)
        }
        return book
    }

    private struct Group {
        let id: String, title: String, theme: String, symbol: String
        let items: [Candidate]
    }

    private struct Candidate {
        let entry: IndexedPhoto
        let quality: PhotoQuality
        let score: Double
        var id: String { entry.photo.id }
        var day: PhotoDay? { entry.info.day }
    }

    /// Take the best frame from different days before filling a story with
    /// a burst. Undated photos come last, with a stable path tie-breaker.
    private static func choose(_ ranked: [Candidate], limit: Int) -> [Photo] {
        var seen = Set<PhotoDay?>()
        var selected = [Candidate](), rest = [Candidate]()
        for item in ranked {
            if seen.insert(item.day).inserted { selected.append(item) }
            else if rest.count < limit { rest.append(item) }
            if selected.count == limit { break }
        }
        selected.append(contentsOf: rest.prefix(limit - selected.count))
        return selected.sorted { a, b in
            if a.day != b.day {
                guard let lhs = a.day else { return false }
                guard let rhs = b.day else { return true }
                return lhs < rhs
            }
            let left = a.entry.info.captureSecond ?? 86400, right = b.entry.info.captureSecond ?? 86400
            return left == right ? a.id < b.id : left < right
        }.map(\.entry.photo)
    }
}

/// Probe small bands of the two 64-bit gradients. Ten differing bits must
/// leave at least one of eleven bands intact. Bound hot buckets for flat scenes.
private struct SimilarityIndex {
    private var buckets = [Int: [Int]]()
    private var accepted = [PhotoQuality]()

    mutating func insert(_ q: PhotoQuality) -> Bool {
        var keys = [Int]()
        for i in 0..<11 {
            let bits = i < 6 ? (q.horizontal >> (i * 10)) & 1023 : (q.vertical >> ((i - 6) * 12)) & 4095
            let key = (i << 12) | Int(bits)
            if let matches = buckets[key], matches.suffix(48).contains(where: { q.resembles(accepted[$0]) }) {
                return false
            }
            keys.append(key)
        }
        for key in keys { buckets[key, default: []].append(accepted.count) }
        accepted.append(q)
        return true
    }
}
