import SwiftUI

extension LibraryView {
    func spotlight(_ photo: Photo) -> some View {
        VStack(spacing: 0) {
            ZStack {
                PhotoArtwork(photo: photo, edge: 2800, large: true)
                if items.count > 1 {
                    HStack {
                        arrow(-1).keyboardShortcut(.leftArrow, modifiers: [])
                        Spacer()
                        arrow(1).keyboardShortcut(.rightArrow, modifiers: [])
                    }
                    .padding(.horizontal, 15).opacity(hoveringPhoto ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hoveringPhoto)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(alignment: .bottomLeading) { anniversaryBadge(photo).padding(14) }
            .overlay(alignment: .topLeading) {
                if library.hidden.contains(photo.id) {
                    Label("不在相框显示", systemImage: "eye.slash")
                        .font(.callout).padding(.horizontal, 11).padding(.vertical, 7)
                        .albumGlass().padding(14)
                }
            }
            .contentShape(Rectangle())
            .onHover { hoveringPhoto = $0 }
            .contextMenu { photoActions([photo.id]) }

            GeometryReader { area in
                let wing = min(240, max(146, area.size.width * 0.24))
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(photo.url.lastPathComponent).font(.body.weight(.medium))
                            .lineLimit(1).truncationMode(.middle)
                        Text(details(photo)).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                        let description = photoTags(photo)
                        if !description.isEmpty {
                            Text(description)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                .help(description)
                        }
                    }
                    .frame(width: wing, alignment: .leading).help(photo.id)
                    if items.count > 1 { filmstrip } else { Spacer(minLength: 0) }
                    photoCommands(photo).frame(width: wing, alignment: .trailing)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }.frame(height: 82)
        }
        .padding(.horizontal, 16).padding(.top, 8)
    }

    private func photoCommands(_ photo: Photo) -> some View {
        let liked = library.favorites.contains(photo.id)
        return HStack(spacing: 2) {
            Button { changeFavorites([photo.id]) } label: {
                Image(systemName: liked ? "heart.fill" : "heart")
                    .foregroundStyle(liked ? Color.pink : .primary)
                    .frame(width: 36, height: 34).contentShape(Circle())
            }
            .buttonStyle(.plain).help(liked ? "取消收藏" : "加入个人收藏")
            .accessibilityLabel(liked ? "取消收藏" : "加入个人收藏")
            Menu { addMenu([photo.id]) } label: {
                Label("添加到相册", systemImage: "plus.rectangle.on.rectangle").labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().frame(width: 36)
            .help("添加到相册")
            Menu { photoActions([photo.id]) } label: {
                Label("照片选项", systemImage: "ellipsis").labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().frame(width: 36)
            .help("照片选项")
        }
        .font(.system(size: 16, weight: .medium)).padding(.horizontal, 5).padding(.vertical, 2)
        .albumGlass()
    }

    private func photoTags(_ photo: Photo) -> String {
        let people = album.catalog.people
        let names = (people.byPhoto[photo.id] ?? []).compactMap { people.changes.names[$0] }.sorted()
        let topics = (album.catalog.entries[photo.id]?.topics ?? []).filter { names.isEmpty || $0 != .people }
        return (names + topics.map(\.title)).joined(separator: " · ")
    }

    private func details(_ photo: Photo) -> String {
        var parts = ["\(currentIndex + 1) / \(items.count)"]
        if let day = album.catalog.entries[photo.id]?.info.day {
            parts.append(day.text)
        } else if let date = photo.modified {
            parts.append("修改于 " + date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).locale(Locale(identifier: "zh_CN"))))
        }
        if let name = photo.folderName { parts.append(name) }
        if let size = photo.size { parts.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)) }
        return parts.joined(separator: "  ·  ")
    }

    private func arrow(_ delta: Int) -> some View {
        Button { move(delta) } label: {
            Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 15, weight: .semibold)).frame(width: 36, height: 36)
                .contentShape(Circle())
        }
        .buttonStyle(.plain).albumGlass(in: Circle(), interactive: true)
        .accessibilityLabel(delta < 0 ? "上一张" : "下一张")
        .help(delta < 0 ? "上一张  ←" : "下一张  →")
    }

    private func move(_ count: Int) {
        guard !items.isEmpty else { return }
        focusedID = items[(currentIndex + count + items.count) % items.count].id
    }

    private var filmstrip: some View {
        GeometryReader { area in
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 5) {
                        ForEach(items) { photo in
                            let active = focusedID == photo.id
                            Button { focusedID = photo.id } label: {
                                PhotoArtwork(photo: photo, edge: 300)
                                    .frame(width: 58, height: 46)
                                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    .opacity(active ? 1 : 0.82)
                                    .overlay(alignment: .bottomTrailing) { badge(photo) }
                                    .padding(3)
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(active ? tint : .clear, lineWidth: 2))
                            }
                            .buttonStyle(.plain).id(photo.id).help(photo.url.lastPathComponent)
                            .accessibilityLabel(photo.url.lastPathComponent)
                            .accessibilityAddTraits(active ? [.isSelected] : [])
                            .contextMenu { photoActions([photo.id]) }
                        }
                    }
                    .frame(minWidth: area.size.width, minHeight: area.size.height)
                }
                .onChange(of: focusedID, initial: true) { _, id in
                    if let id {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                }
            }
        }.frame(height: 58)
    }

    @ViewBuilder private func badge(_ photo: Photo) -> some View {
        let hidden = library.hidden.contains(photo.id)
        if hidden || library.favorites.contains(photo.id) {
            Image(systemName: hidden ? "eye.slash.fill" : "heart.fill")
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
                .shadow(color: .black.opacity(0.7), radius: 2).padding(6)
        }
    }

    var gridContent: some View {
        VStack(spacing: 12) {
            GeometryReader { space in
                let smallAlbum = items.count <= 4
                let columns = smallAlbum ? min(2, max(1, items.count)) : max(3, Int(space.size.width / 184))
                let cellWidth = (space.size.width - 28 - 5 * CGFloat(columns - 1)) / CGFloat(columns)
                let rows: CGFloat = items.count > 2 ? 2 : 1
                let ratio = smallAlbum ? min(1.55, max(0.85, cellWidth * rows / max(1, space.size.height - 28))) : 1
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: columns), spacing: 5) {
                        ForEach(items) { photo in
                            let marked = selected.contains(photo.id)
                            Button {
                                if selecting {
                                    if marked { selected.remove(photo.id) } else { selected.insert(photo.id) }
                                } else {
                                    focusedID = photo.id
                                    grid = false
                                }
                            } label: {
                                Color.clear.aspectRatio(ratio, contentMode: .fit)
                                    .overlay { PhotoArtwork(photo: photo, edge: smallAlbum ? 1200 : 600) }
                                    .overlay(alignment: .bottomTrailing) { badge(photo).padding(4) }
                                    .overlay(alignment: .bottomLeading) { anniversaryBadge(photo).padding(9) }
                                    .overlay(alignment: .topLeading) {
                                        if selecting {
                                            Image(systemName: marked ? "checkmark.circle.fill" : "circle")
                                                .symbolRenderingMode(.palette).foregroundStyle(.white, Color.accentColor)
                                                .font(.system(size: 20)).shadow(radius: 2).padding(10)
                                        }
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(marked ? tint : .clear, lineWidth: 3))
                            }.buttonStyle(.plain).help(photo.id).accessibilityLabel(photo.url.lastPathComponent)
                                .accessibilityAddTraits(marked ? [.isSelected] : [])
                                .contextMenu { photoActions(marked ? selected : [photo.id]) }
                        }
                    }.padding(.horizontal, 14).padding(.vertical, 10)
                }
            }
            if selecting {
                HStack(spacing: 17) {
                    Text("已选 \(selected.count) 张").foregroundStyle(.secondary).monospacedDigit()
                    Button(selected.count == items.count ? "取消全选" : "全选") {
                        selected = selected.count == items.count ? [] : Set(items.map(\.id))
                    }.buttonStyle(.plain).foregroundStyle(tint)
                    Spacer()
                    Group {
                        Button(selected.isSubset(of: library.favorites) && !selected.isEmpty ? "取消收藏" : "收藏") {
                            changeFavorites(selected)
                        }.buttonStyle(.plain)
                        Menu("添加到相册") { addMenu(selected) }.fixedSize()
                        Menu("更多") { photoActions(selected) }.fixedSize()
                    }.disabled(selected.isEmpty)
                }.padding(.horizontal, 17).padding(.vertical, 10)
                    .albumGlass().padding(.horizontal, 16).padding(.bottom, 12)
            }
        }
    }

    private var emptyText: (String, String, String) {
        if !online {
            switch album.connection {
            case .notConfigured: return ("gearshape", "请先配置共享盘", "请在菜单栏相框的“连接设置”中查看配置说明。")
            case .connecting: return ("externaldrive", "正在连接共享盘", "如果系统询问是否允许访问网络宗卷，请点“允许”。")
            case .denied: return ("lock", "需要访问网络宗卷", "请在系统设置的“文件与文件夹”中允许 MyAlbums 访问网络宗卷。")
            case .password: return ("key", "需要登录共享盘", "请在菜单栏相框的“连接设置”中更新 SMB 密码。")
            case .missing: return ("folder.badge.questionmark", "找不到 \(Share.folder)", "请检查共享盘中的照片目录。")
            default: return ("wifi.slash", "暂时无法连接 NAS", "连接恢复后会自动刷新相册。")
            }
        }
        if album.preparingMemories && shelf.usesMemories {
            return ("memories", "正在整理回忆", "正在这台 Mac 上挑选照片。")
        }
        if album.catalog.working && (shelf.usesIndex || hasQuery) {
            if album.analysisWaiting { return ("pause.circle", "照片分析已暂停", "可在侧栏的索引管理中心查看进度和暂停原因。") }
            return ("sparkles", "正在分析照片", "已处理 \(album.catalog.completed) / \(album.catalog.total) 张，结果将自动显示。")
        }
        if hasQuery { return ("magnifyingglass", "没有找到匹配的照片", "试试人物姓名、“海边”或“去年夏天”。多个条件用空格隔开。") }
        switch shelf {
        case .memories, .memory:
            return ("memories", "暂时没有回忆", "至少需要两张清晰、内容有区别的照片。新照片会自动加入分析。")
        case .highlights:
            return ("sparkles", "还没有入选的照片", "这里优先展示清晰、曝光合适的照片。相似画面只保留一张，原图仍在全部照片里。")
        case .people: return ("person.2", "还没有人物相册", "添加清晰的人像或合影后，这里会自动整理出人物。")
        case .person: return ("person.crop.circle", "暂时没有这位人物的照片", "添加照片后会继续在本机识别。")
        case .anniversary:
            let day = album.catalog.today
            return ("calendar.badge.clock", "往年这一天还没有照片",
                    "只收录往年 \(day.month) 月 \(day.day) 日拍摄的照片。没有原始拍摄日期的照片会跳过。")
        case .topics, .topic:
            return ("square.grid.2x2", "暂时没有分类照片",
                    album.catalog.failed > 0 ? "部分照片未能分析，可以在“索引管理中心”中重试。" : "添加照片后，分类会自动更新。")
        case .favorites: return ("heart", "还没有收藏", "在大图下方点按爱心，就能在这里找到它。")
        case .frame: return ("photo.artframe", "相框中还没有照片", "从左下角选择相框来源，或向当前相册添加照片。")
        case .hidden: return ("eye", "没有排除的照片", "在照片菜单中选“不在相框中显示”，照片将出现在这里。")
        case .album: return ("rectangle.stack", "这本相册还是空的", "前往“全部照片”，选择照片后点“添加到相册”。")
        case .folder: return ("folder", "文件夹里没有照片", "在 NAS 上添加照片或检查文件夹是否已改名。")
        case .all: return ("photo.on.rectangle", "还没有照片", "把照片放进 MyAlbums 共享文件夹即可开始。")
        }
    }

    var emptyView: some View {
        let text = emptyText
        return VStack(spacing: 12) {
            Spacer()
            Image(systemName: text.0).font(.system(size: 34, weight: .light)).foregroundStyle(tint)
            Text(text.1).font(.title3.weight(.semibold))
            Text(text.2).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if !online {
                if album.connection == .denied {
                    Button("打开隐私设置") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!)
                    }
                } else {
                    Button("重新连接") { album.refresh(retryFailed: true) }.disabled(album.scanning)
                }
            } else if hasQuery {
                Button("清除搜索") { query = "" }
            } else if case .person = shelf {
                Button("返回人物相册") { navigate(.people) }
            } else if case .memory = shelf {
                Button("返回回忆") { navigate(.memories) }
            } else if case .topic = shelf {
                Button("返回内容分类") { navigate(.topics) }
            } else if shelf == .all, let url = album.albumURL {
                Button("打开共享文件夹") { NSWorkspace.shared.open(url) }
            } else {
                Button("浏览全部照片") { navigate(.all) }
            }
            Spacer()
        }.padding(26).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
