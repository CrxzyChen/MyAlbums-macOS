import SwiftUI
import ServiceManagement

struct Panel: View {
    @ObservedObject var album: Album
    let openLibrary: () -> Void
    let close: () -> Void
    @State private var credentials = false
    @State private var playbackSettings = false
    @State private var password = ""
    @State private var saving = false
    @State private var saveFailed = false

    private var online: Bool { album.connection == .online }
    private var status: String {
        switch album.connection {
        case .notConfigured: return "未配置"
        case .connecting: return "正在连接"
        case .online: return "已连接"
        case .offline: return "等待重连"
        case .password: return "需要登录"
        case .missing: return "找不到目录"
        case .denied: return "需要访问权限"
        }
    }
    private var caption: String {
        switch album.connection {
        case .notConfigured: return "请在“连接设置”中查看共享盘配置说明"
        case .connecting: return "正在连接，如有提示请允许访问网络宗卷"
        case .denied: return "请在“文件与文件夹”中允许访问网络宗卷"
        case .offline: return "服务器暂时不可用，稍后自动重试"
        case .missing: return "请检查共享盘中的 \(Share.folder) 文件夹"
        case .password: return "请更新共享盘的登录密码"
        case .online:
            if album.count == 0 { return "相册为空，添加照片后即可播放" }
            if album.library.source?.usesMemories == true && (album.preparingMemories || album.catalog.working) {
                if album.analysisWaiting { return "照片分析已暂停，回忆将在恢复后更新" }
                return "正在整理回忆和精选照片…"
            }
            if album.framePhotos.isEmpty { return "相框暂无照片，请选择播放来源" }
            if album.noReadablePhotos { return "无法打开照片，请检查文件格式和权限" }
            if album.playbackStatus.hold != nil || !album.automatic { return album.playbackSummary }
            let style = album.library.source?.isStory == true ? "按拍摄时间播放" : "随机轮播"
            return "\(album.sourceName) · \(album.framePhotos.count) 张 · \(style)"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if playbackSettings {
                PlaybackSettings(album: album) { playbackSettings = false }
            } else {
                hero.padding(.top, 12)
                if credentials { credentialForm }
                else { controls }
            }
        }
        .frame(width: 360)
        .onDisappear { password = ""; credentials = false; saveFailed = false; playbackSettings = false }
    }

    private var hero: some View {
        ZStack {
            if let page = album.ready, online {
                HStack(spacing: 2) {
                    cover(page.primary, width: page.companion == nil ? 336 : 167)
                    if let other = page.companion { cover(other, width: 167) }
                }.background(.black)
            } else {
                Scenery()
            }
            LinearGradient(colors: [.black.opacity(0.1), .clear, .black.opacity(0.7)],
                           startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    HStack(spacing: 6) {
                        Circle().fill(online ? .green : .orange).frame(width: 7, height: 7)
                        Text("NAS " + status).font(.caption.weight(.medium))
                    }
                    .padding(.horizontal, 10).frame(height: 25).albumGlass()
                    Spacer()
                    Button { album.refresh(retryFailed: true) } label: {
                        Image(systemName: "arrow.clockwise").font(.body.weight(.medium))
                            .frame(width: 29, height: 29).contentShape(Circle())
                    }
                    .buttonStyle(.plain).albumGlass(in: Circle(), interactive: true)
                    .disabled(album.scanning).help("重新扫描照片").accessibilityLabel("重新扫描照片")
                }
                Spacer()
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("MyAlbums").font(.system(size: 23, weight: .semibold))
                        Text(caption).font(.callout).foregroundStyle(.white.opacity(0.92)).lineLimit(2)
                    }.shadow(color: .black.opacity(0.24), radius: 3)
                    Spacer(minLength: 0)
                    if album.ready != nil && online {
                        Button {
                            close()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { album.play() }
                        } label: {
                            Image(systemName: "play.fill").font(.system(size: 17)).offset(x: 1)
                                .frame(width: 42, height: 42).contentShape(Circle())
                        }
                        .buttonStyle(.plain).albumGlass(in: Circle(), interactive: true)
                        .help("全屏播放相框来源。空格暂停，← → 翻页，I 查看信息，F 收藏，Esc 退出。")
                        .accessibilityLabel("立即全屏播放")
                    }
                }
            }.foregroundStyle(.white).padding(13)
        }
        .frame(width: 336, height: 146)
        .environment(\.colorScheme, .dark)
        .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
    }

    private func cover(_ slide: Slide, width: CGFloat) -> some View {
        Image(decorative: slide.image, scale: 1).resizable().scaledToFill()
            .frame(width: width, height: 146).clipped()
    }

    private func shortcut(_ name: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(name, systemImage: icon).font(.body.weight(.medium))
                .frame(maxWidth: .infinity).frame(height: 36).contentShape(Capsule())
        }.buttonStyle(.plain).albumGlass(interactive: true)
    }

    private var shortcuts: some View {
        HStack(spacing: 10) {
            shortcut("浏览相册", icon: "square.grid.2x2") {
                close()
                DispatchQueue.main.async { openLibrary() }
            }.help("浏览相册，共 \(album.count) 张照片")
            shortcut(online ? "照片文件夹" : album.connection == .denied ? "打开隐私设置" : "连接共享盘",
                     icon: online ? "folder" : "externaldrive") {
                if let url = album.albumURL {
                    close()
                    NSWorkspace.shared.open(url)
                } else if album.connection == .denied {
                    close()
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!)
                } else { credentials = true }
            }.help(Share.address?.absoluteString ?? "查看共享盘配置说明")
        }
    }

    private func setting<Control: View>(_ name: String, icon: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.body).foregroundStyle(.secondary).frame(width: 18)
            Text(name).lineLimit(1)
            Spacer(minLength: 4)
            control()
        }.frame(minHeight: 35)
    }

    private var controls: some View {
        VStack(spacing: 11) {
            shortcuts
            VStack(spacing: 0) {
                setting("相框来源", icon: "photo.artframe") {
                    Menu(album.sourceName) { FrameSourceMenu(album: album) }
                        .controlSize(.small).frame(maxWidth: 148, alignment: .trailing).lineLimit(1)
                }
                setting("闲置 5 分钟后播放", icon: "timer") {
                    Toggle("闲置 5 分钟后播放", isOn: $album.automatic)
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                setting("每屏停留", icon: "rectangle.stack") {
                    Picker("每屏停留", selection: $album.seconds) {
                        ForEach(Album.speeds, id: \.self) { value in Text("\(value) 秒").tag(value) }
                    }.labelsHidden().fixedSize().controlSize(.small)
                }
                setting(album.loginStatus == .requiresApproval ? "允许登录时启动…" : "登录时启动", icon: "power") {
                    Toggle("登录时启动", isOn: Binding(get: { album.loginStatus == .enabled }, set: { album.setLogin($0) }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                Divider().padding(.leading, 28).padding(.vertical, 4)
                Button { playbackSettings = true } label: {
                    setting("播放设置", icon: "clock.badge.checkmark") {
                        Text(album.shortPlaybackStatus).font(.callout).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help("定时播放、观影免打扰和夜间模式")
                Button {
                    close()
                    DispatchQueue.main.async {
                        openLibrary()
                        album.showingIndexCenter = true
                    }
                } label: {
                    setting("索引管理中心", icon: "chart.bar.xaxis") {
                        Text(album.indexCaption).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            .padding(.horizontal, 13).padding(.vertical, 6).settingsSurface()
            FrameStyleControls(album: album)
                .padding(.horizontal, 13).padding(.vertical, 5).settingsSurface()
            if let notice = album.notice {
                Text(notice).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button { credentials = true } label: { Label("连接设置…", systemImage: "gearshape") }
                Spacer()
                Button("退出相框") { NSApp.terminate(nil) }.keyboardShortcut("q")
            }
            .buttonStyle(.plain).foregroundStyle(.secondary).font(.callout)
            .padding(.horizontal, 7).frame(height: 23)
        }.padding(12)
    }

    private var credentialForm: some View {
        VStack(alignment: .leading, spacing: 13) {
            if let settings = Share.settings {
                Text("共享盘登录").font(.headline)
                Text("\(settings.user)@\(settings.host) / \(settings.volume)").font(.callout).foregroundStyle(.secondary)
                SecureField("SMB 密码", text: $password).textFieldStyle(.roundedBorder).onSubmit(savePassword)
                Text(saveFailed ? "保存失败，请检查登录钥匙串是否已解锁。" : "密码仅保存在本机的登录钥匙串中。修改后将在下次连接共享盘时使用。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("请先配置共享盘").font(.headline)
                Text("参照项目中的 Share.example.json 填写下方文件，保存后重启应用。密码请在重启后单独输入。")
                    .fixedSize(horizontal: false, vertical: true)
                Text(ShareSettings.file.path).font(.caption).foregroundStyle(.secondary)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("返回") { password = ""; credentials = false; saveFailed = false }
                Spacer()
                if Share.settings != nil {
                    Button("保存") { savePassword() }.buttonStyle(.borderedProminent).disabled(password.isEmpty || saving)
                }
            }
        }.padding(20).frame(height: 224)
    }

    private func savePassword() {
        guard !password.isEmpty, !saving else { return }
        saving = true
        let value = password
        password = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = (try? Vault.save(value)) != nil
            DispatchQueue.main.async {
                saving = false
                saveFailed = !ok
                if ok { credentials = false; album.refresh(retryFailed: true) }
            }
        }
    }
}

struct FrameStyleControls: View {
    @ObservedObject var album: Album
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            setting("智能排版", "rectangle.split.2x1", "横屏时竖图并排", $album.options.smartLayout)
            setting("照片动效", "arrow.up.left.and.arrow.down.right", reduceMotion ? "系统已减少动态效果" : "缓慢缩放和平移", $album.options.motion)
            setting("极简时钟", "clock", "时间、日期和星期", $album.options.clock)
        }
    }

    private func setting(_ title: String, _ symbol: String, _ caption: String, _ value: Binding<Bool>) -> some View {
        HStack(spacing: 11) {
            Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(.secondary).frame(width: 18)
            Text(title).font(.system(size: 13)).fixedSize()
            Spacer(minLength: 2)
            Text(caption).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            Toggle(title, isOn: value).labelsHidden().toggleStyle(.switch).controlSize(.small)
                .accessibilityHint(caption)
        }.frame(height: 36)
    }
}
