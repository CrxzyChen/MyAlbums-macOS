import AppKit
import ImageIO
import CoreImage

struct Photo: Hashable, Identifiable {
    let url: URL
    let modified: Date?
    let size: Int?
    var relativePath = ""
    var id: String { relativePath.isEmpty ? url.lastPathComponent : relativePath }
    var folderName: String? {
        guard let slash = id.firstIndex(of: "/") else { return nil }
        return String(id[..<slash])
    }

    static let formats: Set<String> = ["jpg", "jpeg", "jpe", "heic", "heif", "png", "tif", "tiff", "webp", "avif", "gif", "bmp"]

    static func scan(_ folder: URL) throws -> [Photo] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]
        var failure: Error?
        guard let entries = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { url, error in
                if url.standardizedFileURL == folder.standardizedFileURL { failure = error }
                return true
            }
        ) else { throw ShareError.unavailable }
        var photos: [Photo] = []
        for case let file as URL in entries {
            if file.lastPathComponent == "@eaDir" { entries.skipDescendants(); continue }
            guard formats.contains(file.pathExtension.lowercased()),
                  let values = try? file.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true, values.isSymbolicLink != true, values.fileSize != 0 else { continue }
            // The enumerator can return a canonical path (e.g. /private/var
            // for /var). Count from the leaf so mount aliases never leak in.
            let relative = file.pathComponents.suffix(entries.level).joined(separator: "/")
            photos.append(Photo(url: file, modified: values.contentModificationDate, size: values.fileSize,
                                relativePath: relative))
        }
        if let failure { throw failure }
        return photos
    }

    func decode(longEdge: Int) -> CGImage? {
        readImage(longEdge: longEdge, includeDate: false)?.image
    }

    // Read the date from the same ImageIO source used by the full-screen
    // decoder. Opening the info panel should never start a second SMB read.
    func readImage(longEdge: Int, includeDate: Bool) -> (image: CGImage, day: PhotoDay?, second: Int?)? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longEdge,
            kCGImageSourceShouldCacheImmediately: true
        ]
        let config = [kCGImageSourceShouldCache: false] as CFDictionary
        let source: CGImageSource?
        // Sequentially read ordinary JPEGs instead of faulting remote pages
        // in random order. Leave unusually large files to ImageIO.
        if let size, size <= 32 * 1024 * 1024, let bytes = try? Data(contentsOf: url) {
            source = CGImageSourceCreateWithData(bytes as CFData, config)
        } else {
            source = CGImageSourceCreateWithURL(url as CFURL, config)
        }
        guard let source, let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        var day: PhotoDay?, second: Int?
        if includeDate,
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let original = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            day = PhotoDay(exif: original)
            if day != nil { second = PhotoDay.secondOfDay(original) }
        }
        return (image, day, second)
    }
}

/// Keep the unplayed part of a shuffled round across directory refreshes.
struct PhotoDeck {
    private(set) var photos: Set<Photo> = []
    private(set) var order: [Photo]?
    var orderedPlayable: [Photo]? { order?.filter { !failed.contains($0) } }
    private var remaining: [Photo] = []
    private var failed: Set<Photo> = []
    private var previous: Photo?

    var playableCount: Int { photos.count - failed.count }
    var hasRemaining: Bool { !remaining.isEmpty }

    mutating func update(_ incoming: [Photo], sequential: Bool = false) {
        let current = Set(incoming)
        if sequential {
            order = incoming
            photos = current
            remaining = incoming.reversed()
            failed.removeAll()
            return
        }
        order = nil
        let additions = current.subtracting(photos)
        remaining.removeAll { !current.contains($0) }
        remaining.append(contentsOf: additions.shuffled())
        failed.formIntersection(current)
        photos = current
    }

    mutating func reject(_ p: Photo) {
        if photos.contains(p) { failed.insert(p) }
    }

    mutating func retryFailures() {
        if order != nil { return } // Retry at the start of a new story, never mid-chapter.
        remaining.append(contentsOf: failed.shuffled())
        failed.removeAll()
    }

    // Return unused, already-drawn cards before changing a selection or layout.
    mutating func putBack(_ photo: Photo) {
        if photos.contains(photo), !failed.contains(photo), !remaining.contains(photo) {
            remaining.append(photo)
        }
    }

    mutating func next(avoiding visible: Set<Photo> = []) -> Photo? {
        if remaining.isEmpty {
            if let order {
                remaining = order.reversed().filter { !failed.contains($0) }
                return remaining.popLast()
            }
            let available = photos.subtracting(failed)
            let last = visible.isEmpty ? Set([previous].compactMap { $0 }) : visible
            // popLast() should prefer photos outside the preceding page.
            remaining = available.intersection(last).shuffled() + available.subtracting(last).shuffled()
        }
        guard let item = remaining.popLast() else { return nil }
        previous = item
        return item
    }
}

struct Slide {
    let photo: Photo
    let image: CGImage
    let backdrop: CGImage?
    var captureDay: PhotoDay?
    var isPortrait: Bool { image.width < image.height }
    private static let renderer = CIContext(options: [.cacheIntermediates: false])

    static func load(_ photo: Photo, longEdge: Int) -> Slide? {
        autoreleasepool {
            guard let (image, day, _) = photo.readImage(longEdge: longEdge, includeDate: true) else { return nil }
            // A tiny softened copy fills only the unused edges. The foreground
            // retains the complete photo, including the top of portrait shots.
            let scale = 192.0 / CGFloat(max(image.width, image.height))
            let small = CIImage(cgImage: image).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let softened = small.clampedToExtent().applyingGaussianBlur(sigma: 10)
            return Slide(photo: photo, image: image,
                         backdrop: renderer.createCGImage(softened, from: small.extent.integral), captureDay: day)
        }
    }
}
