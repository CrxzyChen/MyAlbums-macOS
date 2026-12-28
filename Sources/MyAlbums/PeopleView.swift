import SwiftUI

/// A face-aware crop of an existing, coalesced library thumbnail. The crop
/// belongs only to its visible view, never to the photo library or the NAS.
struct PersonAvatar: View {
    let portrait: FacePortrait
    let size: CGFloat
    @State private var crop: CGImage?
    @State private var cancel: (() -> Void)?
    @State private var failed = false

    static func cropRect(_ box: CGRect, image: CGSize) -> CGRect {
        let width = image.width, height = image.height
        let side = min(width, height, max(box.width * width, box.height * height) * 1.68)
        let x = min(max(0, box.midX * width - side / 2), width - side)
        let y = min(max(0, box.midY * height - side * 0.55), height - side)
        return CGRect(x: x, y: y, width: side, height: side).integral
    }

    var body: some View {
        ZStack {
            Circle().fill(Color.primary.opacity(0.065))
            if let crop {
                Image(decorative: crop, scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: failed ? "photo.badge.exclamationmark" : "person.fill")
                    .font(.system(size: size * 0.43)).foregroundStyle(.tertiary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.65))
        .accessibilityHidden(true)
        .onAppear(perform: load)
        .onChange(of: portrait.id) { _, _ in load() }
        .onChange(of: portrait.photo) { _, _ in load() }
        .onDisappear { cancel?(); cancel = nil; crop = nil }
    }

    private func load() {
        cancel?()
        crop = nil
        failed = false
        cancel = LibraryImages.shared.request(portrait.photo, edge: 1280) { image in
            if let image {
                let rect = Self.cropRect(portrait.box, image: CGSize(width: image.width, height: image.height))
                crop = image.cropping(to: rect)
            }
            failed = crop == nil
        }
    }
}

private struct PersonTile: View {
    let person: PersonAlbum
    let title: String
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 4) {
            PersonAvatar(portrait: person.cover, size: 122)
                .scaleEffect(hovered && !reduceMotion ? 1.04 : 1)
                .shadow(color: .black.opacity(hovered ? 0.15 : 0.055), radius: 7, y: 3)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hovered)
                .padding(.bottom, 7)
            Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
            Text("\(person.count) 张照片").font(.callout).foregroundStyle(.secondary).monospacedDigit()
        }
        .frame(maxWidth: .infinity).padding(.vertical, 8)
        .contentShape(Rectangle()).onHover { hovered = $0 }
    }
}

extension LibraryView {
    var peopleGallery: some View {
        let people = album.catalog.people
        let groups = people.ordered
        let split = groups.partitionedByName(people.changes)
        return VStack(spacing: 0) {
            if album.catalog.working {
                ProgressView(value: Double(album.catalog.completed), total: Double(max(1,album.catalog.total)))
                    .progressViewStyle(.linear).padding(.horizontal, 20)
                    .accessibilityLabel(album.analysisWaiting ? "人物识别已暂停" : "正在识别人物")
            }
            if !library.recognizesPeople {
                VStack(spacing: 12) {
                    Image(systemName: "person.crop.circle.badge.minus")
                        .font(.system(size: 46, weight: .light)).foregroundStyle(.secondary)
                    Text("人物识别已关闭").font(.title2.weight(.semibold))
                    Text("开启后，这台 Mac 会在本机比对人脸并自动分组。")
                        .foregroundStyle(.secondary)
                    Button("开启人物识别") { album.setRecognition(true) }
                        .controlSize(.large).buttonStyle(.borderedProminent)
                        .disabled(album.catalog.working)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if groups.isEmpty {
                peoplePlaceholder
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if !split.named.isEmpty { personGrid("已命名", groups: split.named) }
                        if !split.other.isEmpty { personGrid("待命名", groups: split.other) }
                    }
                    .padding(.horizontal, 22).padding(.vertical, 18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Divider()
            HStack(spacing: 9) {
                Image(systemName: "lock.fill").foregroundStyle(.secondary)
                Text(peoplePrivacyText)
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if !people.ignored.isEmpty {
                    Button("已忽略（\(people.ignored.count)）") { personEditor = PersonEditor(.ignored) }
                }
                if people.failed > 0 || album.catalog.memoryOnly {
                    Button("重试") { album.startIndexing() }
                        .disabled(album.catalog.working || album.scanning)
                }
                if library.recognizesPeople {
                    Button("管理识别…") { personEditor = PersonEditor(.privacy) }
                }
            }.padding(.horizontal, 18).padding(.vertical, 12)
        }
    }

    private var peoplePrivacyText: String {
        if album.analysisWaiting { return "照片分析已暂停，可在索引管理中心查看详情。" }
        if !library.recognizesPeople {
            if album.catalog.memoryOnly { return "无法确认本机人物数据已清除，请点“重试”。" }
            return album.catalog.working ? "正在更新本机索引…" : "只保留照片分类和人脸数量。"
        }
        if album.catalog.memoryOnly { return "暂时无法保存本机索引，建议修复后再命名。" }
        if album.catalog.working { return "正在本机识别 · \(album.catalog.completed) / \(album.catalog.total) 张" }
        return "人脸特征只保存在这台 Mac 上，原图保留在 NAS。"
    }

    private var peoplePlaceholder: some View {
        VStack(spacing: 12) {
            Spacer()
            HStack(spacing: -13) {
                ForEach(0..<3, id: \.self) { i in
                    let color: Color = [.indigo, .blue, .teal][i]
                    let size: CGFloat = i == 1 ? 88 : 66
                    Image(systemName: "person.fill")
                        .font(.system(size: size * 0.49, weight: .medium)).foregroundStyle(color.gradient)
                        .frame(width: size, height: size)
                        .background(color.opacity(0.12), in: Circle())
                        .background(Color(nsColor: .windowBackgroundColor), in: Circle())
                        .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 4))
                        .zIndex(i == 1 ? 1 : 0)
                }
            }.accessibilityHidden(true).padding(.bottom, 8)
            Text(album.analysisWaiting ? "人物识别已暂停" : album.catalog.working ? "正在寻找照片中的人物" :
                    album.catalog.people.failed > 0 ? "部分人脸分析未完成" :
                    album.catalog.people.ignored.isEmpty ? "还没有发现人物" : "暂时没有可显示的人物")
                .font(.title2.weight(.semibold))
            Text(album.analysisWaiting ? "恢复分析后会继续寻找照片中的人物。" :
                    album.catalog.working ? "你可以继续浏览照片，识别结果会在这里更新。" :
                    album.catalog.people.failed > 0 ? "点下方的“重试”重新分析，其他照片仍可正常浏览。" :
                    "把清晰的人像或合影放入 MyAlbums，同一个人的照片会自动整理到一起。你可以为人物取名，也可以手动调整分组。")
                .font(.body).foregroundStyle(.secondary).lineSpacing(3)
                .multilineTextAlignment(.center).frame(maxWidth: 365).fixedSize(horizontal: false, vertical: true)
            if !album.catalog.working {
                HStack(spacing: 12) {
                    if let url = album.albumURL {
                        Button("打开 MyAlbums 文件夹") { NSWorkspace.shared.open(url) }
                            .buttonStyle(.borderedProminent)
                    }
                    Button("重新扫描") { album.refresh(retryFailed: true) }.disabled(album.scanning)
                }.controlSize(.large).padding(.top, 6)
            }
            Spacer()
        }.padding(22).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func personGrid(_ title: String, groups: [PersonAlbum]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(.title2.weight(.semibold))
                Text("\(groups.count)").font(.title3).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 142, maximum: 185), spacing: 14)],
                      alignment: .leading, spacing: 18) {
                ForEach(groups) { person in
                    let name = person.title(in: library.people)
                    Button { navigate(.person(person.id)) } label: {
                        PersonTile(person: person, title: name)
                    }.buttonStyle(.plain)
                        .accessibilityLabel("\(name)，\(person.count) 张照片")
                        .contextMenu { shelfActions(.person(person.id)) }
                }
            }
        }
    }

    func personHeader(_ person: PersonAlbum) -> some View {
        HStack(spacing: 12) {
            PersonAvatar(portrait: person.cover, size: 44)
            Button(library.people.names[person.id] == nil ? "添加姓名" : "编辑姓名") {
                personEditor = PersonEditor(.name(person.id))
            }.buttonStyle(.link)
            Spacer(minLength: 6)
            Button("整理人脸") { personEditor = PersonEditor(.review(person.id)) }
            if album.catalog.people.groups.count > 1 {
                Button("合并人物…") { personEditor = PersonEditor(.merge(person.id)) }
            }
            if library.source == .person(person.id) {
                Label("相框来源", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
            } else {
                Button("设为相框来源") {
                    album.chooseSource(.person(person.id))
                    notify("相框将播放“\(person.title(in: library.people))”的照片")
                }
            }
        }.lineLimit(1).padding(.horizontal, 18).padding(.top, 7).padding(.bottom, 4)
    }

    @ViewBuilder func personCommands(_ person: PersonAlbum) -> some View {
        Button(library.people.names[person.id] == nil ? "添加姓名…" : "编辑姓名…") {
            personEditor = PersonEditor(.name(person.id))
        }
        Button("整理人脸…") { personEditor = PersonEditor(.review(person.id)) }
        Button("合并人物…") { personEditor = PersonEditor(.merge(person.id)) }
            .disabled(album.catalog.people.groups.count < 2)
    }

    @ViewBuilder func peoplePhotoActions(_ keys: Set<String>) -> some View {
        if case .person(let id) = shelf, let person = album.catalog.people.groups[id] {
            let matches = person.faces.filter { keys.contains($0.photo.id) }
            if !matches.isEmpty {
                Divider()
                if matches.count == 1, let chosen = matches.first {
                    Button("设为人物封面") {
                        album.edit { $0.editPeople { $0.covers[id] = chosen.id } }
                        notify("人物封面已更新")
                    }.disabled(chosen.id == person.cover.id)
                }
                Button("纠正人物归属…") {
                    personEditor = PersonEditor(.review(id), selected: Set(matches.map(\.id)))
                }
            }
        } else if keys.count == 1, let key = keys.first, let ids = album.catalog.people.byPhoto[key] {
            Menu("照片中的人物") {
                ForEach(ids.sorted(by: { album.title(.person($0)) < album.title(.person($1)) }), id: \.self) { id in
                    Button(album.title(.person(id))) { navigate(.person(id)) }
                }
            }
        }
    }
}

private extension Array where Element == PersonAlbum {
    func partitionedByName(_ edits: PersonChanges) -> (named: [PersonAlbum], other: [PersonAlbum]) {
        (filter { edits.names[$0.id] != nil }, filter { edits.names[$0.id] == nil })
    }
}
