import SwiftUI

extension LibraryView {
    var memoriesGallery: some View {
        let book = album.catalog.memories
        let stories = album.stories
        let hidden = book.stories.filter { library.memories.hidden.contains($0.id) }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if let first = stories.first {
                    memoryCard(first, featured: true)
                } else if album.analysisWaiting {
                    ContentUnavailableView("照片分析已暂停", systemImage: "pause.circle",
                        description: Text("恢复分析后会继续整理回忆。")).frame(minHeight: 224)
                } else if album.catalog.working || album.preparingMemories {
                    ProgressView("正在整理回忆…").frame(maxWidth: .infinity, minHeight: 248)
                } else {
                    ContentUnavailableView {
                        Label(hidden.isEmpty ? "等待更多照片" : "回忆已隐藏", systemImage: "memories")
                    } description: {
                        Text(hidden.isEmpty ? "放入至少两张清晰、内容有区别的照片，就可以在这里回顾它们。" :
                                "从下方的“已隐藏的回忆”中可以恢复。")
                    }.frame(minHeight: 224)
                }
                if stories.count == 2 && !book.highlights.isEmpty {
                    HStack(alignment: .top, spacing: 16) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("更多回忆").font(.title2.bold()).frame(height: 24)
                            memoryCard(stories[1], featured: false)
                        }.frame(maxWidth: .infinity)
                        VStack(alignment: .leading, spacing: 12) {
                            highlightsTitle.frame(height: 24)
                            HStack(spacing: 5) {
                                if let first = book.highlights.first { highlightButton(first) }
                                if book.highlights.count > 1 {
                                    VStack(spacing: 5) {
                                        ForEach(book.highlights.dropFirst().prefix(2)) { highlightButton($0) }
                                    }
                                }
                            }
                            .frame(height: 204)
                            .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                        }.frame(maxWidth: .infinity)
                    }
                } else if stories.count > 1 {
                    Text("更多回忆").font(.title2.bold()).padding(.bottom, -7)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 266), spacing: 16)], spacing: 16) {
                        ForEach(stories.dropFirst()) { memoryCard($0, featured: false) }
                    }
                }
                if stories.count != 2 && !book.highlights.isEmpty {
                    highlightsTitle.padding(.bottom, -8)
                    HStack(spacing: 10) {
                        ForEach(book.highlights.prefix(5)) { photo in
                            highlightButton(photo).clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        }
                    }.frame(height: 154)
                }
                if !hidden.isEmpty {
                    Menu {
                        ForEach(hidden) { item in
                            Button("恢复“\(item.name(library.memories))”") {
                                album.edit { $0.editMemories { $0.hidden.remove(item.id) } }
                            }
                        }
                    } label: {
                        Label("已隐藏的回忆（\(hidden.count)）", systemImage: "eye.slash")
                    }.fixedSize()
                }
            }.padding(.horizontal, 21).padding(.top, 14).padding(.bottom, 24)
        }
    }

    private var highlightsTitle: some View {
        HStack {
            Text("精选照片").font(.title2.bold())
            selectionInfo
            Spacer()
            Button { navigate(.highlights) } label: {
                HStack(spacing: 5) {
                    Text("查看全部 \(album.catalog.memories.highlights.count) 张")
                    Image(systemName: "chevron.right").font(.caption.bold())
                }
            }.buttonStyle(.link)
        }.lineLimit(1)
    }

    private func highlightButton(_ photo: Photo) -> some View {
        Button {
            navigate(.highlights)
            focusedID = photo.id
            grid = false
        } label: {
            Color.clear.overlay { PhotoArtwork(photo: photo, edge: 640).allowsHitTesting(false) }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("查看精选照片")
    }

    private var selectionInfo: some View {
        let book = album.catalog.memories
        return Button { showingSelectionInfo.toggle() } label: {
            Image(systemName: "info.circle").font(.system(size: 14))
        }
        .buttonStyle(.borderless).accessibilityLabel("如何精选照片").help("如何精选照片")
        .popover(isPresented: $showingSelectionInfo) {
            VStack(alignment: .leading, spacing: 10) {
                Label("如何精选照片", systemImage: "sparkles").font(.headline)
                Text("优先挑选清晰、曝光合适的画面，兼顾收藏和不同拍摄日期。相似照片只选一张，文档、截图和已排除的照片会跳过。")
                Divider()
                LabeledContent("未选入的模糊或曝光异常照片", value: "\(book.skippedQuality) 张")
                LabeledContent("未选入的相似照片", value: "\(book.similar) 张")
                Text("分析在本机完成。所有原图都保留在“全部照片”中。")
                    .foregroundStyle(.secondary).font(.callout)
            }.padding(18).frame(width: 302).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func memoryCard(_ item: PhotoMemory, featured: Bool) -> some View {
        let title = item.name(library.memories)
        let liked = library.memories.favorites.contains(item.id)
        let target = Shelf.memory(item.id)
        return MemoryCover(item: item, title: title, featured: featured, liked: liked,
                           disabled: album.startingPreview, open: { navigate(target) },
                           play: { album.preview(item.photos, storyTitle: title) },
                           like: { favoriteMemory(item) }) {
            shelfActions(target)
        }
    }

    private func favoriteMemory(_ item: PhotoMemory) {
        let liked = library.memories.favorites.contains(item.id)
        album.edit { lib in
            lib.editMemories { edits in
                if liked { edits.favorites.remove(item.id) } else { edits.favorites.insert(item.id) }
            }
        }
        notify(liked ? "已取消收藏回忆" : "已收藏回忆，并排在前面")
    }

    @ViewBuilder func memoryCommands(_ item: PhotoMemory) -> some View {
        Button(library.memories.favorites.contains(item.id) ? "取消收藏回忆" : "收藏回忆") {
            favoriteMemory(item)
        }
        Button("编辑回忆标题…") {
            memoryDraft = item.name(library.memories)
            editingMemory = item
        }
        Button(library.source == .memory(item.id) ? "隐藏回忆并暂停此来源" : "隐藏回忆") {
            album.edit { $0.editMemories { $0.hidden.insert(item.id) } }
            if shelf == .memory(item.id) { navigate(.memories) }
            notify("回忆已隐藏，可在回忆底部恢复")
        }
    }

    var memoryHeader: some View {
        HStack(spacing: 9) {
            if let item = currentMemory {
                Image(systemName: item.symbol).foregroundStyle(.orange)
                Text([item.theme, item.dates].filter { !$0.isEmpty }.joined(separator: " · ")).lineLimit(1)
                Spacer()
                let liked = library.memories.favorites.contains(item.id)
                Button { favoriteMemory(item) } label: {
                    Image(systemName: liked ? "heart.fill" : "heart")
                        .foregroundStyle(liked ? Color.pink : Color.primary).frame(width: 24, height: 24)
                }.accessibilityLabel(liked ? "取消收藏回忆" : "收藏回忆")
            } else {
                Image(systemName: "sparkles").foregroundStyle(.pink)
                Text("从清晰、曝光合适的照片中精选，已合并相似画面。").lineLimit(1)
                selectionInfo
                Spacer()
            }
            if library.source == shelf {
                Label("当前相框来源", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("设为相框来源") {
                    album.chooseSource(shelf)
                    notify("闲置时将播放“\(album.title(shelf))”")
                }.foregroundStyle(tint)
            }
        }.buttonStyle(.borderless).foregroundStyle(.secondary).padding(.horizontal, 21).padding(.vertical, 8)
    }
}

private struct MemoryCover<Actions: View>: View {
    let item: PhotoMemory
    let title: String
    let featured: Bool
    let liked: Bool
    let disabled: Bool
    let open: () -> Void
    let play: () -> Void
    let like: () -> Void
    @ViewBuilder let actions: () -> Actions
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: featured ? 22 : 17, style: .continuous)
        let space: CGFloat = featured ? 25 : 16
        ZStack(alignment: .bottomLeading) {
            Button(action: open) {
                Color.clear.overlay {
                    PhotoArtwork(photo: item.cover, edge: featured ? 1800 : 960)
                        .allowsHitTesting(false).accessibilityHidden(true)
                        .scaleEffect(hovering && !reduceMotion ? 1.025 : 1)
                        .animation(.easeOut(duration: 0.35), value: hovering)
                }
                .overlay {
                    LinearGradient(stops: [.init(color: .black.opacity(0.18), location: 0),
                                           .init(color: .clear, location: 0.34),
                                           .init(color: .black.opacity(0.75), location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("浏览\(title)，\(item.subtitle)")
            .contextMenu { actions() }
            VStack(alignment: .leading, spacing: featured ? 8 : 5) {
                if featured {
                    Label(item.theme, systemImage: item.symbol).font(.system(size: 13, weight: .semibold))
                }
                Text(title).font(.system(size: featured ? 34 : 21, weight: .bold, design: .rounded))
                    .lineLimit(2).minimumScaleFactor(0.68)
                Text(item.subtitle).font(.system(size: featured ? 14 : 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88)).lineLimit(2)
            }.padding(space).padding(.trailing, featured ? 143 : 50)
                .allowsHitTesting(false).accessibilityHidden(true)
            VStack(alignment: .trailing) {
                HStack(spacing: 8) {
                    Button(action: like) {
                        Image(systemName: liked ? "heart.fill" : "heart")
                            .foregroundStyle(liked ? Color.pink : .white).frame(width: 33, height: 33)
                            .contentShape(Circle())
                    }.buttonStyle(.plain).albumGlass(in: Circle(), interactive: true)
                        .accessibilityLabel(liked ? "取消收藏回忆" : "收藏回忆")
                    Menu(content: actions) {
                        Image(systemName: "ellipsis").frame(width: 33, height: 33).contentShape(Circle())
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 33, height: 33)
                        .albumGlass(in: Circle(), interactive: true).accessibilityLabel("回忆选项")
                }.padding(15)
                Spacer()
                Button(action: play) {
                    HStack(spacing: 7) {
                        Image(systemName: "play.fill")
                        if featured { Text("播放回忆") }
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .frame(minWidth: 40, minHeight: 40)
                    .padding(.horizontal, featured ? 19 : 0)
                    .foregroundStyle(.black).background(.white, in: Capsule()).contentShape(Capsule())
                }.buttonStyle(.plain).disabled(disabled).accessibilityLabel("播放回忆，\(title)")
                    .help("按拍摄时间播放，结束后回到相册").padding(space)
            }.frame(maxWidth: .infinity, alignment: .trailing)
        }
        .foregroundStyle(.white).environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity).frame(height: featured ? 332 : 204)
        .clipShape(shape).contentShape(shape).onHover { hovering = $0 }
    }
}
