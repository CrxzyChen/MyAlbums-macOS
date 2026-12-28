import SwiftUI

struct PersonEditor: Identifiable {
    enum Mode { case name(UUID), merge(UUID), review(UUID), ignored, privacy }
    let id = UUID()
    let mode: Mode
    let selected: Set<UUID>
    init(_ mode: Mode, selected: Set<UUID> = []) {
        self.mode = mode
        self.selected = selected
    }
}

struct PersonEditorSheet: View {
    @ObservedObject var album: Album
    let action: PersonEditor
    let complete: (Shelf?, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var chosen: UUID?
    @State private var selected = Set<UUID>()
    @State private var error: String?
    @FocusState private var focused: Bool

    private var people: PeopleCatalog { album.catalog.people }
    private var edits: PersonChanges { album.library.people }
    private var clean: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 14) {
            switch action.mode {
            case .name(let id):
                if let person = people.groups[id] { naming(person) } else { unavailable }
            case .merge(let id):
                if let person = people.groups[id] { merging(person) } else { unavailable }
            case .review(let id):
                if let person = people.groups[id] { review(person.faces, person: person) } else { unavailable }
            case .ignored:
                review(people.ignored, person: nil)
            case .privacy:
                privacy
            }
            if let error { Text(error).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(24)
        .onAppear {
            selected = action.selected
            if case .name(let id) = action.mode { name = edits.names[id] ?? ""; focused = true }
        }
    }

    private var privacy: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("管理人物识别", systemImage: "lock.shield")
                .font(.title2.weight(.semibold))
            Text("MyAlbums 在这台 Mac 上比对人脸。姓名由你填写，照片和人脸特征不会上传。")
            Text("关闭后会清除本机的人脸特征、头像位置、姓名、分组调整和人物回忆设置。再次开启需要重新识别和命名。NAS 原图、照片收藏和普通相册会保留。")
                .foregroundStyle(.secondary)
            if album.library.source?.identifiesPerson == true {
                Text("当前相框使用人物相册或人物回忆。关闭后，闲置播放将暂停，直到你选择其他来源。")
                    .foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                cancel
                Button("关闭并清除人物数据", role: .destructive) {
                    album.setRecognition(false)
                    if !album.library.recognizesPeople { dismiss() }
                    else { error = "未能关闭，请在连接恢复后重试。" }
                }.disabled(album.connection != .online)
            }
        }.fixedSize(horizontal: false, vertical: true).frame(width: 380)
    }

    private var unavailable: some View {
        VStack(spacing: 15) {
            Text("人物相册已更新，请返回后重试。")
            Button("返回") { dismiss() }.keyboardShortcut(.cancelAction)
        }.frame(width: 290)
    }

    private var cancel: some View {
        Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
    }

    private func commit(_ message: String, to target: Shelf? = nil, _ update: (inout PersonChanges) -> Void) {
        var next = album.library
        next.editPeople(update)
        album.edit { $0 = next }
        guard album.library == next else { error = "未能保存，请再试一次。"; return }
        dismiss()
        complete(target, message)
    }

    private func naming(_ person: PersonAlbum) -> some View {
        VStack(spacing: 16) {
            PersonAvatar(portrait: person.cover, size: 108)
            VStack(spacing: 5) {
                Text(edits.names[person.id] == nil ? "这是谁？" : "编辑姓名").font(.title2.weight(.semibold))
                Text("\(person.count) 张照片 · 命名后可以按姓名搜索").foregroundStyle(.secondary)
            }
            TextField("姓名或昵称", text: $name).textFieldStyle(.roundedBorder)
                .controlSize(.large).focused($focused)
            if clean.count > 40 {
                Text("姓名最多 40 个字符。").foregroundStyle(.orange)
            } else if !clean.isEmpty && edits.names.contains(where: {
                $0.key != person.id && $0.value.localizedCaseInsensitiveCompare(clean) == .orderedSame
            }) {
                Text("已有同名人物。保存姓名会保留两个相册，也可以返回后选择“合并人物”。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if edits.names[person.id] != nil {
                    Button("移除姓名") {
                        commit("已移除姓名，照片仍保留在人物相册中") { $0.name(person.id, "") }
                    }.buttonStyle(.link)
                }
                Spacer()
                cancel
                Button("完成") { commit("已保存姓名") { $0.name(person.id, clean) } }
                    .disabled(clean.isEmpty || clean.count > 40)
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }.frame(width: 325)
    }

    private func merging(_ person: PersonAlbum) -> some View {
        let candidates = people.ordered.filter { $0.id != person.id }
        let target = chosen.flatMap { people.groups[$0] }
        return VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 14) {
                PersonAvatar(portrait: person.cover, size: 60)
                VStack(alignment: .leading, spacing: 5) {
                    Text("合并人物").font(.title2.weight(.semibold))
                    Text("选择另一本也属于“\(person.title(in: edits))”的人物相册。")
                        .lineLimit(2).foregroundStyle(.secondary)
                }
            }
            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(candidates) { other in
                        Button { chosen = other.id } label: {
                            HStack(spacing: 12) {
                                PersonAvatar(portrait: other.cover, size: 46)
                                Text(other.title(in: edits)).lineLimit(1).fontWeight(.medium)
                                Spacer()
                                Text("\(other.count) 张").foregroundStyle(.secondary)
                                Image(systemName: chosen == other.id ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(chosen == other.id ? Color.accentColor : Color.secondary.opacity(0.4))
                            }
                            .padding(8).background(Color.accentColor.opacity(chosen == other.id ? 0.12 : 0),
                                                   in: RoundedRectangle(cornerRadius: 12))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(chosen == other.id ? .isSelected : [])
                    }
                }
            }.frame(height: min(267, max(74, CGFloat(candidates.count) * 66)))
            if let target {
                let name = edits.names[target.id] ?? edits.names[person.id] ?? target.title(in: edits)
                Text("将合并为“\(name)”，共 \(target.photoIDs.union(person.photoIDs).count) 张照片。重叠的合影只计一次。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("合并只更改这台 Mac 的人物分组，不会移动原图。").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                cancel
                Button("确认合并") {
                    guard let target, target.id != person.id else { return }
                    commit("人物已合并", to: .person(target.id)) { $0.merge(person.id, into: target.id) }
                }.buttonStyle(.borderedProminent).disabled(target == nil || candidates.isEmpty)
            }
        }.frame(width: 410)
    }

    private func review(_ faces: [FacePortrait], person: PersonAlbum?) -> some View {
        let valid = selected.intersection(faces.map(\.id))
        let remaining = faces.count - valid.count
        let destination: Shelf? = remaining == 0 && person != nil ? .people : nil
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(person == nil ? "已忽略的人脸" : "整理人脸").font(.title2.weight(.semibold))
                Spacer()
                Text("已选 \(valid.count) / \(faces.count)").foregroundStyle(.secondary).monospacedDigit()
            }
            Text(person == nil ? "选择要恢复到人物相册的人脸。" :
                    "选择分错的人脸，将它们移入其他人物相册。误检的面孔可以忽略，原图会保留。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 14) {
                    ForEach(faces) { face in
                        let marked = selected.contains(face.id)
                        Button {
                            if marked { selected.remove(face.id) } else { selected.insert(face.id) }
                        } label: {
                            PersonAvatar(portrait: face, size: 78)
                                .overlay(Circle().strokeBorder(marked ? Color.accentColor : .clear, lineWidth: 3))
                                .overlay(alignment: .bottomTrailing) {
                                    if marked {
                                        Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, Color.accentColor).font(.title3)
                                            .background(.white, in: Circle())
                                    }
                                }.contentShape(Circle())
                        }.buttonStyle(.plain).help(face.photo.url.lastPathComponent)
                            .accessibilityLabel(face.photo.url.lastPathComponent)
                            .accessibilityAddTraits(marked ? .isSelected : [])
                    }
                }.padding(.vertical, 5)
            }.frame(height: min(284, max(92, CGFloat((faces.count + 4) / 5) * 94)))
            HStack(spacing: 10) {
                if let person {
                    Button("忽略") { commit("已忽略，可从人物相册恢复", to: destination) { $0.ignore(valid) } }
                        .disabled(valid.isEmpty)
                    if valid.count == 1, let face = valid.first {
                        Button("设为封面") { commit("人物封面已更新") { $0.covers[person.id] = face } }
                    }
                    Spacer()
                    cancel
                    Menu("移至人物") {
                        Button("新建人物相册") {
                            let id = UUID()
                            commit("已分为单独的人物", to: .person(id)) { $0.move(valid, to: id) }
                        }.disabled(remaining == 0)
                        Divider()
                        ForEach(people.ordered.filter { $0.id != person.id }) { other in
                            Button(other.title(in: edits)) {
                                commit("已移入“\(other.title(in: edits))”", to: destination) { $0.move(valid, to: other.id) }
                            }
                        }
                    }.fixedSize().disabled(valid.isEmpty || (remaining == 0 && people.groups.count == 1))
                } else {
                    Spacer()
                    cancel
                    Button("恢复所选") { commit("已恢复人脸") { $0.ignored.subtract(valid) } }
                        .disabled(valid.isEmpty).buttonStyle(.borderedProminent)
                }
            }
        }.frame(width: 482)
    }
}
