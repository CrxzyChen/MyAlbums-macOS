import SwiftUI
import AppKit

/// Freeze the selected range for the whole manual show, even if a favorite
/// changes its rank while the slide is on screen.
struct StoryPlayback {
    let title: String
    let photos: [Photo]
    let dates: String
    private let days: [String: PhotoDay]

    init(title: String, photos: [Photo], catalog: PhotoCatalog) {
        self.title = title
        var used = Set<String>()
        self.photos = photos.filter { used.insert($0.id).inserted }
        self.dates = MemoryBook.dateRange(photos, catalog: catalog)
        self.days = Dictionary(uniqueKeysWithValues: self.photos.compactMap { photo in
            catalog.entries[photo.id]?.info.day.map { (photo.id, $0) }
        })
    }

    func caption(for slide: Slide, order: [Photo]) -> StoryCaption? {
        guard let index = order.firstIndex(of: slide.photo) else { return nil }
        let day = slide.captureDay ?? days[slide.photo.id]
        return StoryCaption(title: title, subtitle: index == 0 ? dates : day?.text ?? "",
                            number: index + 1, total: order.count)
    }
}

struct StoryCaption: Equatable {
    let title: String
    let subtitle: String
    let number: Int
    let total: Int
}

/// Kept below the manual controls and the night shade. Recreate the view
/// for each slide so an earlier fade can never dismiss a later chapter.
struct StoryTitleView: View {
    let caption: StoryCaption
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = true
    private var opening: Bool { caption.number == 1 }

    var body: some View {
        GeometryReader { geometry in
            let unit = min(geometry.size.width, geometry.size.height)
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [.black.opacity(opening ? 0.54 : 0.42), .clear],
                               startPoint: .top, endPoint: UnitPoint(x: 0.5, y: opening ? 0.55 : 0.27))
                VStack(alignment: .leading, spacing: unit * 0.012) {
                    HStack(spacing: 9) {
                        Image(systemName: "memories")
                        Text(opening ? "回忆" : caption.title).lineLimit(1)
                        Text("·")
                        Text("\(caption.number) / \(caption.total)").monospacedDigit()
                    }
                    .font(.system(size: max(14, unit * 0.018), weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    if opening {
                        Text(caption.title)
                            .font(.system(size: unit * 0.063, weight: .bold, design: .rounded))
                            .lineLimit(2).minimumScaleFactor(0.52)
                    }
                    if !caption.subtitle.isEmpty {
                        Text(caption.subtitle).font(.system(size: unit * (opening ? 0.024 : 0.029), weight: .medium))
                    }
                }
                .frame(maxWidth: geometry.size.width * 0.78, alignment: .leading)
                .padding(unit * (opening ? 0.07 : 0.048))
                .foregroundStyle(.white).shadow(color: .black.opacity(0.4), radius: 9, y: 2)
            }
        }
        .opacity(visible ? 1 : 0)
        .accessibilityHidden(!visible)
        .task {
            do { try await Task.sleep(for: .seconds(opening ? 3.6 : 2.4)) } catch { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.7)) { visible = false }
        }
        .allowsHitTesting(false)
    }
}
