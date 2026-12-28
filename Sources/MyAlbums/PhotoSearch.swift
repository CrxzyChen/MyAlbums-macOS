import Foundation

/// Parse dates once per query. Only EXIF capture days participate in calendar filters.
struct PhotoSearch {
    private enum Filter {
        case text(String), favorite, anniversary, date(Int?, Int?, Int?), months(Set<Int>)
    }
    private var filters = [Filter]()
    private let today: PhotoDay
    private static let chinese = try! NSRegularExpression(
        pattern: #"^(?:(\d{4})年)?(?:(\d{1,2})月)?(?:(\d{1,2})[日号])?"#)
    private static let numeric = try! NSRegularExpression(
        pattern: #"^(\d{4})[-/](\d{1,2})(?:[-/](\d{1,2}))?$"#)
    private static let seasons = [("春天", [3,4,5]), ("夏天", [6,7,8]), ("秋天", [9,10,11]), ("冬天", [12,1,2])]

    init(_ query: String, today: PhotoDay) {
        self.today = today
        let normalized = query.folding(options: [.widthInsensitive, .caseInsensitive], locale: Locale(identifier: "zh_CN"))
        for token in normalized.split(whereSeparator: { $0.isWhitespace || "，,、".contains($0) }) {
            parse(String(token))
        }
    }

    private mutating func parse(_ value: String) {
        var token = value
        func consume(_ prefix: String) {
            token.removeFirst(prefix.count)
            if token.first == "的" { token.removeFirst() }
        }
        if token.hasPrefix("往年今日") {
            filters.append(.anniversary); consume("往年今日")
        } else if token.hasPrefix("今天") {
            filters.append(.date(today.year, today.month, today.day)); consume("今天")
        } else if let year = ["今年", "去年", "前年"].firstIndex(where: { token.hasPrefix($0) }) {
            filters.append(.date(today.year - year, nil, nil))
            consume(String(token.prefix(2)))
        }
        if token.count == 4, let year = Int(token), (1000...9999).contains(year) {
            filters.append(.date(year, nil, nil))
            return
        }
        for regex in [Self.numeric, Self.chinese] {
            guard let match = regex.firstMatch(in: token, range: NSRange(token.startIndex..., in: token)),
                  match.range.length > 0, let prefix = Range(match.range, in: token) else { continue }
            func number(_ i: Int) -> Int? { Range(match.range(at: i), in: token).flatMap { Int(token[$0]) } }
            filters.append(.date(number(1), number(2), number(3)))
            consume(String(token[prefix]))
            break
        }
        for (season, months) in Self.seasons {
            let alternate = String(season.prefix(1)) + "季"
            if token.hasPrefix(season) || token.hasPrefix(alternate) {
                filters.append(.months(Set(months)))
                consume(String(token.prefix(2)))
                break
            }
        }
        if ["收藏", "已收藏", "个人收藏", "喜欢", "favorite", "favorites"].contains(token) {
            filters.append(.favorite)
        } else if !token.isEmpty {
            filters.append(.text(token))
        }
    }

    func matches(_ photo: Photo, catalog: PhotoCatalog, library: Library) -> Bool {
        let entry = catalog.entries[photo.id]
        let date = entry?.info.day
        return filters.allSatisfy { filter in
            switch filter {
            case .favorite: return library.favorites.contains(photo.id)
            case .anniversary: return date?.isAnniversary(on: today) == true
            case .months(let months): return date.map { months.contains($0.month) } ?? false
            case .date(let year, let month, let day):
                guard let date else { return false }
                return (year == nil || year == date.year) && (month == nil || month == date.month)
                    && (day == nil || day == date.day)
            case .text(let word):
                return entry?.terms.localizedCaseInsensitiveContains(word) == true ||
                    catalog.people.byPhoto[photo.id]?.contains(where: { id in
                        catalog.people.groups[id]?.title(in: catalog.people.changes)
                            .localizedCaseInsensitiveContains(word) == true
                    }) == true ||
                    photo.id.localizedCaseInsensitiveContains(word) ||
                    library.albums.contains { $0.members.contains(photo.id) && $0.name.localizedCaseInsensitiveContains(word) }
            }
        }
    }
}
