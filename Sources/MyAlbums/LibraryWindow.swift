import AppKit
import SwiftUI

final class LibraryWindow: NSWindowController, NSWindowDelegate {
    var onClose: (() -> Void)?

    init(album: Album) {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1110, height: 752),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                           backing: .buffered, defer: false)
        win.title = "MyAlbums"
        win.toolbarStyle = .unified
        win.isMovableByWindowBackground = false
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 940, height: 620)
        super.init(window: win)
        win.delegate = self
        win.contentViewController = NSHostingController(rootView: LibraryView(album: album))
        let available = win.screen?.visibleFrame.size ?? NSSize(width: 1110, height: 752)
        win.setContentSize(NSSize(width: min(1110, available.width), height: min(752, available.height)))
        win.center()
        win.setFrameAutosaveName("MyAlbumsLibrary")
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        NSApp.activate()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ note: Notification) {
        MainActor.assumeIsolated { LibraryImages.shared.clear() }
        onClose?()
    }
}

struct FrameSourceMenu: View {
    @ObservedObject var album: Album

    var body: some View {
        choice(.all, "photo.on.rectangle")
        choice(.favorites, "heart")
        choice(.highlights, "sparkles")
        if !album.stories.isEmpty {
            Menu("回忆") {
                ForEach(album.stories) { story in choice(.memory(story.id), story.symbol) }
            }
        }
        choice(.anniversary, "calendar.badge.clock")
        if !album.catalog.people.groups.isEmpty {
            Menu("人物相册") {
                ForEach(album.catalog.people.ordered) { person in choice(.person(person.id), "person.fill") }
            }
        }
        if !album.catalog.topics.isEmpty {
            Menu("内容分类") {
                ForEach(album.catalog.topics) { topic in choice(.topic(topic), topic.symbol) }
            }
        }
        if !album.library.albums.isEmpty {
            Divider()
            ForEach(album.library.albums) { item in choice(.album(item.id), "rectangle.stack") }
        }
        if !album.folders.isEmpty {
            Divider()
            ForEach(album.folders, id: \.self) { folder in choice(.folder(folder), "folder") }
        }
    }

    private func choice(_ shelf: Shelf, _ icon: String) -> some View {
        Button { album.chooseSource(shelf) } label: {
            Label(album.title(shelf), systemImage: album.library.source == shelf ? "checkmark" : icon)
        }
    }
}

struct AlbumEditor: Identifiable {
    let id = UUID()
    var editing: UUID?
    var members = Set<String>()
}

struct AlbumNameSheet: View {
    @ObservedObject var album: Album
    let action: AlbumEditor
    let onCreate: (UUID) -> Void
    @Environment(\.dismiss) var dismiss
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(action.editing == nil ? "新建相册" : "重命名相册", systemImage: "rectangle.stack")
                .font(.system(size: 18, weight: .semibold))
            TextField("相册名称", text: $name).textFieldStyle(.roundedBorder).controlSize(.large)
                .focused($focused).onSubmit(save)
            Group {
                if name.count > 60 { Text("名称不能超过 60 个字。") }
                else if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !valid {
                    Text("已经有同名相册了。")
                } else if !action.members.isEmpty {
                    Text("会加入选中的 \(action.members.count) 张照片，原图保留在 NAS 中。")
                } else { Text("相册保存在这台 Mac 上，原图保留在 NAS 中。") }
            }.font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(action.editing == nil ? "创建" : "保存", action: save)
                    .keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }.padding(24).frame(width: 390)
        .onAppear {
            if let id = action.editing { name = album.library.title(.album(id)) }
            focused = true
        }
    }

    private var valid: Bool { album.library.validName(name, except: action.editing) != nil }
    private func save() {
        guard valid else { return }
        if let id = action.editing {
            album.edit { $0.rename(id, to: name) }
        } else {
            var created: UUID?
            album.edit { created = $0.create(name, members: action.members) }
            if let created { onCreate(created) }
        }
        dismiss()
    }
}
