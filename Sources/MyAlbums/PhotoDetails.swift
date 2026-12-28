import Foundation

/// EXIF DateTimeOriginal is a camera-local wall time. Preserve the photographed
/// calendar day even if the Mac is later used in another time zone.
struct PhotoDay: Hashable, Codable, Comparable {
    let year: Int
    let month: Int
    let day: Int

    static func < (a: Self, b: Self) -> Bool {
        (a.year, a.month, a.day) < (b.year, b.month, b.day)
    }

    static func secondOfDay(_ exif: String) -> Int? {
        let parts = exif.dropFirst(10).split(separator: " ")
        guard let time = parts.first else { return nil }
        let values = time.split(separator: ":", omittingEmptySubsequences: false)
        guard values.map(\.count) == [2, 2, 2], values.allSatisfy({ $0.allSatisfy(\.isNumber) }),
              let h = Int(values[0]), h < 24, let m = Int(values[1]), m < 60,
              let s = Int(values[2]), s < 60 else { return nil }
        return (h * 60 + m) * 60 + s
    }

    init?(exif: String) {
        let date = exif.prefix(10)
        let parts = date.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.map(\.count) == [4, 2, 2],
              parts.allSatisfy({ $0.allSatisfy(\.isNumber) }),
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              year > 0, (1...12).contains(month), (1...31).contains(day) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard DateComponents(year: year, month: month, day: day).isValidDate(in: calendar) else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    init(_ date: Date, zone: TimeZone = .autoupdatingCurrent) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        year = calendar.component(.year, from: date)
        month = calendar.component(.month, from: date)
        day = calendar.component(.day, from: date)
    }

    var text: String { "\(year)年\(month)月\(day)日" }

    func isAnniversary(on today: PhotoDay) -> Bool {
        year < today.year && month == today.month && day == today.day
    }

    func relative(to today: PhotoDay) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        func date(_ day: PhotoDay) -> Date? {
            calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day))
        }
        guard let start = date(self), let end = date(today), start <= end else { return nil }
        let delta = calendar.dateComponents([.year, .month, .day], from: start, to: end)
        if let years = delta.year, years > 0 {
            return "\(years) 年前" + (month == today.month && day == today.day ? "的今天" : "")
        }
        if let months = delta.month, months > 0 { return "\(months) 个月前" }
        switch delta.day ?? 0 {
        case 0: return "今天"
        case 1: return "昨天"
        case let days: return "\(days) 天前"
        }
    }
}

struct PhotoDetails: Equatable {
    let date: String
    let relative: String?
    let albums: String
    let filename: String

    init(_ slide: Slide, library: Library, today: PhotoDay) {
        let photo = slide.photo
        if let day = slide.captureDay {
            date = day.text
            relative = day.relative(to: today)
        } else if let modified = photo.modified {
            date = "文件修改于 " + PhotoDay(modified).text
            relative = nil
        } else {
            date = "拍摄日期未知"
            relative = nil
        }
        let names = library.albums.filter { $0.members.contains(photo.id) }.map(\.name)
        let folder = photo.folderName ?? "MyAlbums"
        albums = (names + [folder]).joined(separator: "  ·  ")
        filename = photo.url.lastPathComponent
    }
}
