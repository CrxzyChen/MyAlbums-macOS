import SwiftUI
import AppKit

/// Limit simultaneous SMB reads, coalesce identical requests and cancel
/// queued thumbnails as soon as their cells leave the screen.
@MainActor
final class LibraryImages {
    static let shared = LibraryImages()
    private let cache = NSCache<NSString, CGImage>()
    private let queue = OperationQueue()
    private struct Load {
        let operation: BlockOperation
        var listeners: [UUID: (CGImage?) -> Void]
    }
    private var loading: [String: Load] = [:]

    init() {
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        cache.totalCostLimit = 96 * 1024 * 1024
        cache.countLimit = 240
    }

    func request(_ photo: Photo, edge: Int, show: @escaping (CGImage?) -> Void) -> () -> Void {
        let key = "\(edge)|\(photo.size ?? 0)|\(photo.modified?.timeIntervalSince1970 ?? 0)|\(photo.url.path)"
        if let value = cache.object(forKey: key as NSString) {
            show(value)
            return {}
        }
        let token = UUID()
        if loading[key] != nil {
            loading[key]?.listeners[token] = show
        } else {
            let operation = BlockOperation()
            operation.queuePriority = edge > 800 ? .veryHigh : .normal
            operation.addExecutionBlock { [weak operation, weak self] in
                guard operation?.isCancelled == false else { return }
                let image = autoreleasepool { photo.decode(longEdge: edge) }
                DispatchQueue.main.async { [weak operation, weak self] in
                    guard let self, let operation, !operation.isCancelled,
                          self.loading[key]?.operation === operation else { return }
                    let callbacks = self.loading.removeValue(forKey: key)?.listeners
                    if let image {
                        self.cache.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height)
                    }
                    callbacks?.values.forEach { $0(image) }
                }
            }
            loading[key] = Load(operation: operation, listeners: [token: show])
            queue.addOperation(operation)
        }
        return { [weak self] in
            guard let self else { return }
            self.loading[key]?.listeners.removeValue(forKey: token)
            if self.loading[key]?.listeners.isEmpty == true {
                self.loading.removeValue(forKey: key)?.operation.cancel()
            }
        }
    }

    func clear() { cache.removeAllObjects() }
}

struct PhotoArtwork: View {
    let photo: Photo
    let edge: Int
    var large = false
    @State private var image: CGImage?
    @State private var failed = false
    @State private var cancel: (() -> Void)?

    var body: some View {
        GeometryReader { area in
            ZStack {
                if let image {
                    let picture = Image(decorative: image, scale: 1).resizable()
                    if large {
                        picture.scaledToFill().frame(width: area.size.width, height: area.size.height)
                            .clipped().scaleEffect(1.12).blur(radius: 38, opaque: true).overlay(.black.opacity(0.49))
                        picture.scaledToFit().frame(width: area.size.width, height: area.size.height)
                    } else {
                        picture.scaledToFill().frame(width: area.size.width, height: area.size.height)
                    }
                } else if failed {
                    Button(action: load) { Label("重试", systemImage: "arrow.clockwise") }
                        .buttonStyle(.plain).foregroundStyle(large ? Color.white : Color.secondary)
                } else if large {
                    ProgressView().controlSize(.small).colorScheme(.dark)
                } else {
                    Image(systemName: "photo").foregroundStyle(.tertiary)
                }
            }
            .frame(width: area.size.width, height: area.size.height)
            .clipped()
            .background(large ? Color(hex: 0x1b2120) : Color.primary.opacity(0.06))
        }
        .onAppear(perform: load)
        .onChange(of: photo) { _, _ in load() }
        .onChange(of: edge) { _, _ in load() }
        .onDisappear { cancel?(); cancel = nil; image = nil }
        .accessibilityLabel(photo.url.lastPathComponent)
    }

    private func load() {
        cancel?()
        image = nil
        failed = false
        cancel = LibraryImages.shared.request(photo, edge: edge) { value in
            image = value
            failed = value == nil
        }
    }
}
