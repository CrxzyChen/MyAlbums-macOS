import SwiftUI

extension LibraryView {
    var searchExamples: [String] {
        var examples = Array(album.catalog.suggestions.prefix(5))
        if examples.isEmpty { examples = album.catalog.topics.filter { $0 != .other }.prefix(4).map(\.title) }
        let names = album.catalog.people.ordered.compactMap { library.people.names[$0.id] }
        for name in names.prefix(3).reversed() where !examples.contains(name) { examples.insert(name, at: 0) }
        if !album.catalog.anniversaries.isEmpty { examples.append("往年今日") }
        if !library.favorites.isEmpty { examples.append("收藏") }
        return examples
    }

    @ViewBuilder func anniversaryBadge(_ photo: Photo) -> some View {
        if shelf == .anniversary, let day = album.catalog.entries[photo.id]?.info.day {
            Text("\(album.catalog.today.year - day.year) 年前 · \(String(day.year))")
                .font(.callout.weight(.medium)).lineLimit(1).minimumScaleFactor(0.68)
                .foregroundStyle(.white).padding(.horizontal, 11).padding(.vertical, 7)
                .albumGlass().environment(\.colorScheme, .dark).allowsHitTesting(false)
        }
    }

    var categoryGallery: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles").foregroundStyle(.indigo)
                    Text("按照片内容自动整理，同一张照片可以出现在多个分类中。")
                        .foregroundStyle(.secondary)
                }
                let topics = album.catalog.topics
                if topics.count == 1, let topic = topics.first {
                    topicButton(topic, wide: true)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 215, maximum: 420), spacing: 15)], spacing: 15) {
                        ForEach(topics) { topic in topicButton(topic, wide: false) }
                    }
                }
                if !searchExamples.isEmpty {
                    Text("试试搜索").font(.title3.weight(.semibold)).padding(.top, 5)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 9) {
                            ForEach(searchExamples, id: \.self) { term in
                                Button { query = term } label: {
                                    Label(term, systemImage: "magnifyingglass")
                                        .padding(.horizontal, 12).frame(height: 32).contentShape(Capsule())
                                }.buttonStyle(.plain).albumGlass(interactive: true)
                            }
                        }.padding(3)
                    }
                }
                Text("按 ⌘F 搜索，可用空格组合条件，例如“去年夏天 海边”。")
                    .font(.callout).foregroundStyle(.secondary)
            }.padding(19)
        }
    }

    @ViewBuilder private func topicButton(_ topic: PhotoTopic, wide: Bool) -> some View {
        if let group = album.catalog.groups[topic], !group.isEmpty {
            Button { navigate(.topic(topic)) } label: {
                TopicCover(topic: topic, photos: Array(group.prefix(wide ? 3 : 1)), count: group.count, wide: wide)
            }.buttonStyle(.plain)
                .accessibilityLabel("\(topic.title)，\(group.count) 张照片")
                .contextMenu { shelfActions(.topic(topic)) }
        }
    }
}

private struct TopicCover: View {
    let topic: PhotoTopic
    let photos: [Photo]
    let count: Int
    let wide: Bool
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Color.clear.aspectRatio(wide ? 2.4 : 1.42, contentMode: .fit)
            .overlay {
                HStack(spacing: 2) {
                    ForEach(photos) { photo in PhotoArtwork(photo: photo, edge: 860) }
                }
                    .scaleEffect(hovering && !reduceMotion ? 1.035 : 1)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: hovering)
            }
            .overlay {
                LinearGradient(stops: [.init(color: .black.opacity(0.03), location: 0),
                                       .init(color: .clear, location: 0.36),
                                       .init(color: .black.opacity(0.74), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                HStack(alignment: .center, spacing: 9) {
                    Image(systemName: topic.symbol).font(.system(size: 17, weight: .medium))
                    Text(topic.title).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    Text("\(count)").font(.callout.weight(.medium)).monospacedDigit().foregroundStyle(.white.opacity(0.88))
                }.foregroundStyle(.white).padding(15)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .onHover { hovering = $0 }
    }
}
