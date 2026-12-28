import SwiftUI

extension LibraryView {
    var sidebar: some View {
        List(selection: Binding<Shelf?>(get: { sidebarSelection }, set: { target in
            if let target, target != shelf { navigate(target) }
        })) {
            Section("照片库") {
                shelfRow(.all, symbol: "photo.on.rectangle.angled", color: .accentColor)
                shelfRow(.favorites, symbol: "heart.fill", color: .pink)
                shelfRow(.frame, symbol: "photo.artframe", color: .orange)
                if !library.hidden.isEmpty || shelf == .hidden {
                    shelfRow(.hidden, symbol: "eye.slash", color: .secondary)
                }
            }
            Section("智能相册") {
                shelfRow(.memories, symbol: "memories", color: .orange)
                shelfRow(.highlights, symbol: "sparkles", color: .pink)
                shelfRow(.people, symbol: "person.2.fill", color: .blue)
                shelfRow(.anniversary, symbol: "calendar.badge.clock", color: .purple)
                shelfRow(.topics, symbol: "square.grid.2x2.fill", color: .indigo)
            }
            Section {
                if library.albums.isEmpty {
                    Button { editor = AlbumEditor() } label: {
                        Label("新建相册", systemImage: "plus.circle")
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
                ForEach(library.albums) { item in
                    shelfRow(.album(item.id), symbol: "rectangle.stack", color: .accentColor,
                             cover: album.photos.first { item.members.contains($0.id) })
                }
            } header: {
                HStack {
                    Text("我的相册")
                    Spacer()
                    Button { editor = AlbumEditor() } label: {
                        Image(systemName: "plus").frame(width: 18, height: 18).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("新建相册").accessibilityLabel("新建相册")
                }
            }
            if !album.folders.isEmpty {
                Section("NAS 文件夹") {
                    ForEach(album.folders, id: \.self) { name in
                        shelfRow(.folder(name), symbol: "folder.fill", color: .blue)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) { framePreferences }
    }

    private func shelfRow(_ target: Shelf, symbol: String, color: Color, cover: Photo? = nil) -> some View {
        let count: Int
        switch target {
        case .memories: count = album.stories.count
        case .highlights: count = album.catalog.memories.highlights.count
        case .people: count = album.catalog.people.groups.count
        case .anniversary: count = album.catalog.anniversaries.count
        case .topics: count = album.catalog.topics.count
        default: count = album.shelfCounts[target, default: 0]
        }
        let title = library.title(target)
        return HStack(spacing: 9) {
            if let cover {
                PhotoArtwork(photo: cover, edge: 100).frame(width: 24, height: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .accessibilityHidden(true)
            } else {
                Image(systemName: symbol).symbolRenderingMode(.hierarchical)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(target == sidebarSelection ? AnyShapeStyle(.primary) : AnyShapeStyle(color))
                    .frame(width: 24)
            }
            Text(title).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            Text("\(count)").monospacedDigit().font(.callout).foregroundStyle(.secondary)
        }
        .frame(minHeight: 29).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .tag(target).contextMenu { shelfActions(target) }
    }

    private var framePreferences: some View {
        VStack(alignment: .leading, spacing: 11) {
            Divider()
            IndexStatusButton(album: album)
            HStack {
                Text("相框来源").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                Button { showingFrameStyle.toggle() } label: {
                    Image(systemName: "slider.horizontal.3").frame(width: 23, height: 21)
                }
                .buttonStyle(.borderless).help("相框样式").accessibilityLabel("相框样式")
                .popover(isPresented: $showingFrameStyle, arrowEdge: .trailing) {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("相框样式").font(.headline)
                        FrameStyleControls(album: album)
                    }.padding(18).frame(width: 332)
                }
            }
            Menu { FrameSourceMenu(album: album) } label: {
                Label(album.sourceName, systemImage: "photo.on.rectangle")
                    .lineLimit(1).truncationMode(.middle)
            }.menuStyle(.borderlessButton).menuIndicator(.visible).help("选择自动播放的相册")
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("闲置播放")
                    Spacer()
                    Toggle("闲置播放", isOn: $album.automatic).toggleStyle(.switch).labelsHidden()
                        .controlSize(.small).help("闲置 5 分钟后播放")
                }
                Text(!album.automatic || album.playbackStatus.hold != nil ? album.playbackSummary :
                        album.framePhotos.isEmpty ? "暂无可播放的照片" :
                        "\(album.framePhotos.count) 张 · 闲置 5 分钟后播放")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Button { showingPlaybackSettings = true } label: {
                HStack(spacing: 5) {
                    Text("播放设置")
                    Spacer(minLength: 0)
                    Text(album.shortPlaybackStatus).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }.frame(minHeight: 21).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("播放设置").accessibilityValue(album.shortPlaybackStatus)
                .popover(isPresented: $showingPlaybackSettings, arrowEdge: .trailing) {
                    PlaybackSettings(album: album) { showingPlaybackSettings = false }
                }
            Divider()
            HStack(spacing: 7) {
                Circle().fill(online ? .green : .orange).frame(width: 7, height: 7)
                Text(online ? "NAS 已连接" : album.scanning ? "正在连接 NAS" : "NAS 未连接")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    if let url = album.albumURL { NSWorkspace.shared.open(url) }
                } label: { Image(systemName: "folder").frame(width: 21, height: 22) }
                    .disabled(!online).help("打开 MyAlbums 文件夹").accessibilityLabel("打开照片文件夹")
                Button { album.refresh(retryFailed: true) } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 21, height: 22)
                }.disabled(album.scanning).help("重新扫描照片").accessibilityLabel("重新扫描照片")
            }.buttonStyle(.borderless)
        }
        .padding(.horizontal, 16).padding(.bottom, 12)
    }

    @ToolbarContentBuilder var libraryToolbar: some ToolbarContent {
        if shelf.isStory {
            ToolbarItem(placement: .navigation) {
                Button { navigate(.memories) } label: {
                    Label("返回回忆", systemImage: "chevron.left")
                }.help("返回回忆")
            }
        }
        if case .person = shelf {
            ToolbarItem(placement: .navigation) {
                Button { navigate(.people) } label: {
                    Label("返回人物相册", systemImage: "chevron.left")
                }.help("返回人物相册")
            }
        }
        if case .topic = shelf {
            ToolbarItem(placement: .navigation) {
                Button { navigate(.topics) } label: {
                    Label("返回内容分类", systemImage: "chevron.left")
                }.help("返回内容分类")
            }
        }
        if !browsingTopics && !browsingPeople && !browsingMemories {
            ToolbarItem(placement: .principal) {
                Picker("浏览方式", selection: Binding(get: { showsGrid }, set: { value in
                    finishSelection()
                    grid = value
                })) {
                    Image(systemName: "rectangle").tag(false).accessibilityLabel("大图浏览").help("大图浏览")
                    Image(systemName: "square.grid.2x2").tag(true).accessibilityLabel("网格浏览").help("网格浏览")
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button(selecting ? "完成" : "选择") {
                    if selecting { finishSelection() } else { selecting = true }
                }.disabled(filtering || (!selecting && items.isEmpty))
                Menu {
                    shelfActions(shelf)
                    Divider()
                    if playsStory { Text("按拍摄时间排列") }
                    else {
                        Picker("排序", selection: $order) {
                            ForEach(PhotoOrder.allCases) { value in Text(value.rawValue).tag(value) }
                        }.pickerStyle(.inline)
                    }
                    Divider()
                    Button("新建相册…") { editor = AlbumEditor() }
                } label: {
                    Label("相册选项", systemImage: "ellipsis")
                }.menuIndicator(.hidden).help("相册选项与排序")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    if album.startingPreview { album.cancelPreview() }
                    else { album.preview(playable, storyTitle: playbackTitle) }
                } label: {
                    Label(album.startingPreview ? "取消" : (playsStory ? "播放回忆" : "播放"),
                          systemImage: album.startingPreview ? "stop.fill" : "play.fill")
                }.labelStyle(.titleAndIcon).buttonStyle(.borderedProminent).disabled(!canPlay)
                    .help("全屏播放当前范围，不更改相框来源。空格暂停，← → 翻页，I 查看信息，F 收藏，Esc 退出。")
            }
        } else {
            if browsingMemories && album.startingPreview {
                ToolbarItem(placement: .primaryAction) {
                    Button("取消播放") { album.cancelPreview() }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                IndexStatusButton(album: album, compact: true)
            }
        }
    }

    var playable: [Photo] {
        items.filter { !library.hidden.contains($0.id) && (!selecting || selected.contains($0.id)) }
    }

    var canPlay: Bool { album.startingPreview || (online && !filtering && !playable.isEmpty) }
}
