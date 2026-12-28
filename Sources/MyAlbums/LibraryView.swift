import SwiftUI

struct LibraryView: View {
    @ObservedObject var album: Album
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @AppStorage("library.grid") var grid = false
    @State var shelf: Shelf = .all
    @State var order = PhotoOrder.newest
    @State var query = ""
    @State var items: [Photo] = []
    @State var focusedID: String?
    @State var selecting = false
    @State var showingFrameStyle = false
    @State var showingPlaybackSettings = false
    @State var selected = Set<String>()
    @State var editor: AlbumEditor?
    @State var personEditor: PersonEditor?
    @State var editingMemory: PhotoMemory?
    @State var memoryDraft = ""
    @State var showingSelectionInfo = false
    @State var deleting: LocalAlbum?
    @State var message: String?
    @State var toastTask: Task<Void, Never>?
    @State var searching = false
    @State var searchTask: Task<Void, Never>?
    @State var filtering = false
    @State var hoveringPhoto = false

    var tint: Color { .accentColor }
    var active: Photo? { items.first { $0.id == focusedID } ?? items.first }
    var currentIndex: Int { items.firstIndex { $0.id == focusedID } ?? 0 }
    var library: Library { album.library }
    var online: Bool { album.connection == .online }
    var showsGrid: Bool { selecting || grid }
    var hasQuery: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var browsingTopics: Bool { shelf == .topics && !hasQuery }
    var browsingPeople: Bool { shelf == .people && !hasQuery }
    var browsingMemories: Bool { shelf == .memories && !hasQuery }
    var storyDetail: Bool { shelf.isStory || shelf == .highlights }
    var playsStory: Bool { storyDetail || (shelf == .frame && library.source?.isStory == true) }
    var playbackTitle: String? { playsStory ? (shelf == .frame ? album.sourceName : album.title(shelf)) : nil }
    var currentMemory: PhotoMemory? {
        guard case .memory(let key) = shelf else { return nil }
        return album.stories.first { $0.id == key }
    }
    var sidebarSelection: Shelf {
        if case .topic = shelf { return .topics }
        if case .person = shelf { return .people }
        if shelf.isStory { return .memories }
        return shelf
    }

    var subtitle: String {
        if !online { return "MyAlbums" }
        if filtering { return "搜索中…" }
        if browsingMemories { return "\(album.stories.count) 段回忆" }
        if browsingTopics { return "\(album.catalog.topics.count) 个分类" }
        if browsingPeople { return "\(album.catalog.people.groups.count) 人 · \(album.catalog.people.byPhoto.count) 张照片" }
        if selecting { return "已选 \(selected.count) 张" }
        if shelf == .anniversary {
            let date = album.catalog.today
            return "\(date.month)月\(date.day)日 · \(items.count) 张照片"
        }
        return "\(items.count) 张照片"
    }

    var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 212, ideal: 232, max: 310)
        } detail: {
            Group {
                if filtering {
                    ProgressView("搜索中…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if online && browsingMemories {
                    memoriesGallery
                } else if online && browsingPeople {
                    peopleGallery
                } else if online && browsingTopics && !album.catalog.topics.isEmpty {
                    categoryGallery
                } else if !online || items.isEmpty {
                    emptyView
                } else {
                    VStack(spacing: 0) {
                        if storyDetail { memoryHeader }
                        if case .person(let id) = shelf, let person = album.catalog.people.groups[id] {
                            personHeader(person)
                        }
                        if showsGrid { gridContent }
                        else if let photo = active { spotlight(photo) }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(nsColor: .windowBackgroundColor))
            .navigationTitle(album.title(shelf))
            .navigationSubtitle(subtitle)
            .toolbar { libraryToolbar }
            .searchable(text: $query, isPresented: $searching, placement: .toolbar, prompt: "搜索人物、内容或日期")
            .searchSuggestions {
                if !hasQuery && online {
                    ForEach(searchExamples, id: \.self) { example in
                        Label(example, systemImage: "magnifyingglass").searchCompletion(example)
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if let message {
                    Text(message)
                        .font(.body.weight(.medium))
                        .padding(.vertical, 10).padding(.horizontal, 16)
                        .albumGlass().padding(.bottom, showsGrid ? 26 : 94)
                        .allowsHitTesting(false).transition(.opacity)
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 840, minHeight: 550)
        .background {
            Button("搜索照片") { searching = true }
                .keyboardShortcut("f", modifiers: .command)
                .hidden()
        }
        .onAppear { rebuild() }
        .onDisappear { toastTask?.cancel(); searchTask?.cancel() }
        .onChange(of: album.photos) { _, _ in rebuild() }
        .onChange(of: album.library) { _, _ in rebuild() }
        .onChange(of: album.indexRevision) { _, _ in
            if (shelf.usesIndex && !browsingTopics && !browsingPeople && !browsingMemories) || hasQuery ||
                (shelf == .frame && library.source?.usesIndex == true) { rebuild() }
        }
        .onChange(of: query) { _, _ in rebuild() }
        .onChange(of: order) { _, _ in rebuild() }
        .onChange(of: album.notice) { _, notice in if let notice { notify(notice) } }
        .onExitCommand {
            if album.startingPreview { album.cancelPreview() }
            else if !query.isEmpty { query = "" }
            else if selecting { finishSelection() }
            else if shelf.isStory, grid { navigate(.memories) }
            else if browsingMemories { navigate(.all) }
            else if case .person = shelf, grid { navigate(.people) }
            else if browsingPeople { navigate(.all) }
            else if case .topic = shelf, grid { navigate(.topics) }
            else if browsingTopics { navigate(.all) }
            else if !grid { grid = true }
            else { NSApp.keyWindow?.performClose(nil) }
        }
        .sheet(isPresented: $album.showingIndexCenter) { IndexCenter(album: album) }
        .sheet(item: $editor) { action in
            AlbumNameSheet(album: album, action: action) { id in
                navigate(.album(id))
                notify(action.members.isEmpty ? "相册已创建" : "已将 \(action.members.count) 张照片加入新相册")
            }
        }
        .sheet(item: $personEditor) { action in
            PersonEditorSheet(album: album, action: action) { destination, message in
                if let destination { navigate(destination) }
                notify(message)
            }
        }
        .alert("编辑回忆标题", isPresented: Binding(get: { editingMemory != nil }, set: { if !$0 { editingMemory = nil } }),
               presenting: editingMemory) { item in
            TextField("回忆标题", text: $memoryDraft)
            Button("取消", role: .cancel) {}
            Button("恢复默认") { album.edit { $0.editMemories { $0.titles[item.id] = nil } } }
            Button("保存") {
                let title = memoryDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                album.edit { $0.editMemories { $0.titles[item.id] = title } }
            }.disabled(!(1...40).contains(memoryDraft.trimmingCharacters(in: .whitespacesAndNewlines).count))
        } message: { _ in Text("最多 40 个字。更改只保存在这台 Mac 上。") }
        .alert("移除这个相册？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { item in
            Button("取消", role: .cancel) {}
            Button("移除相册", role: .destructive) {
                album.edit { $0.delete(item.id) }
                if shelf == .album(item.id) { navigate(.all) }
            }
        } message: { item in
            Text("“\(item.name)”的分组会从这台 Mac 上移除，NAS 中的照片会保留。" +
                 (library.source == .album(item.id) ? "重新选择相框来源前，闲置播放会暂停。" : ""))
        }
    }

    func rebuild() {
        searchTask?.cancel()
        filtering = false
        if browsingTopics || browsingPeople || browsingMemories { finishSelection(); setItems([]); return }
        let catalog = album.catalog, library = library
        let matches = library.photos(in: shelf, from: album.photos, catalog: catalog)
        let order: PhotoOrder? = playsStory ? nil : self.order
        guard hasQuery else { setItems(order?.ordered(matches) ?? matches); return }
        let search = PhotoSearch(query, today: catalog.today)
        if matches.count <= 500 {
            let filtered = matches.filter { search.matches($0, catalog: catalog, library: library) }
            setItems(order?.ordered(filtered) ?? filtered)
            return
        }
        filtering = true
        searchTask = Task.detached(priority: .userInitiated) {
            do { try await Task.sleep(nanoseconds: 140_000_000) } catch { return }
            var results = [Photo]()
            for photo in matches {
                if Task.isCancelled { return }
                if search.matches(photo, catalog: catalog, library: library) { results.append(photo) }
            }
            let sorted = order?.ordered(results) ?? results
            await MainActor.run {
                if Task.isCancelled { return }
                filtering = false
                setItems(sorted)
            }
        }
    }

    func setItems(_ photos: [Photo]) {
        let previous = currentIndex
        items = photos
        let valid = Set(items.map(\.id))
        selected.formIntersection(valid)
        if !valid.contains(focusedID ?? "") {
            focusedID = items.isEmpty ? nil : items[min(previous, items.count-1)].id
        }
    }

    func navigate(_ next: Shelf) {
        query = ""
        searching = false
        finishSelection()
        shelf = next
        focusedID = nil
        rebuild()
    }

    func finishSelection() { selecting = false; selected.removeAll() }

    func notify(_ text: String) {
        toastTask?.cancel()
        withAnimation(.easeOut(duration: 0.15)) { message = text }
        toastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_750_000_000)
            if !Task.isCancelled { withAnimation { message = nil } }
        }
    }

    func changeFavorites(_ keys: Set<String>) {
        let remove = keys.isSubset(of: library.favorites)
        album.edit {
            if remove { $0.favorites.subtract(keys) }
            else { $0.favorites.formUnion(keys) }
        }
        if selecting { finishSelection() }
        notify(remove ? "已取消收藏" : "已加入个人收藏")
    }

    func changeVisibility(_ keys: Set<String>) {
        let restore = keys.isSubset(of: library.hidden)
        album.edit {
            if restore { $0.hidden.subtract(keys) }
            else { $0.hidden.formUnion(keys) }
        }
        if selecting { finishSelection() }
        notify(restore ? "已允许在相框中显示" : "相框将跳过这些照片")
    }

    @ViewBuilder func addMenu(_ keys: Set<String>) -> some View {
        Button { editor = AlbumEditor(members: keys) } label: { Label("新建相册…", systemImage: "plus") }
        if !library.albums.isEmpty { Divider() }
        ForEach(library.albums) { entry in
            let included = keys.isSubset(of: entry.members)
            Button {
                album.edit { $0.include(keys, in: entry.id) }
                if selecting { finishSelection() }
                notify("已加入“\(entry.name)”")
            } label: { Label(entry.name, systemImage: included ? "checkmark" : "rectangle.stack") }
            .disabled(included)
        }
    }

    @ViewBuilder func photoActions(_ keys: Set<String>) -> some View {
        Button(keys.isSubset(of: library.favorites) ? "取消收藏" : "加入个人收藏") { changeFavorites(keys) }
        Menu("添加到相册") { addMenu(keys) }
        Button(keys.isSubset(of: library.hidden) ? "允许在相框中显示" : "不在相框中显示") { changeVisibility(keys) }
        peoplePhotoActions(keys)
        if case .album(let id) = shelf {
            Divider()
            Button("从当前相册移除") {
                album.edit { $0.include(keys, in: id, add: false) }
                finishSelection()
                notify("已从相册移除，原图保留")
            }
        }
        if let photo = items.first(where: { keys.contains($0.id) }), keys.count == 1 {
            Divider()
            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([photo.url]) }
        }
    }

    @ViewBuilder func shelfActions(_ target: Shelf) -> some View {
        if target.isSource {
            Button(target == library.source ? "当前相框来源" : "设为相框来源") {
                album.chooseSource(target)
                notify("相框来源已设为“\(album.title(target))”")
            }.disabled(target == library.source)
        }
        if case .person(let id) = target, let person = album.catalog.people.groups[id] {
            Divider()
            personCommands(person)
        }
        if case .memory(let key) = target, let memory = album.stories.first(where: { $0.id == key }) {
            Divider()
            memoryCommands(memory)
        }
        if case .album(let id) = target, let item = library.albums.first(where: { $0.id == id }) {
            Divider()
            Button("重命名…") { editor = AlbumEditor(editing: id) }
            Button("移除相册…", role: .destructive) { deleting = item }
        }
    }
}
