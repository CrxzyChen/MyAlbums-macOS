import SwiftUI

extension Album {
    var analysisWaiting: Bool { catalog.working && indexPlan.limit == 0 }
    var indexCaption: String {
        guard connection == .online else { return connection == .connecting ? "连接中" : "离线" }
        if indexPaused || analysisWaiting { return "已暂停" }
        if catalog.working { return "\(catalog.completed) / \(catalog.total)" }
        if catalog.memoryOnly { return "未存储" }
        if catalog.failed > 0 { return "\(catalog.failed) 张待重试" }
        return "\(catalog.completed) 张"
    }
}

struct IndexStatusButton: View {
    @ObservedObject var album: Album
    var compact = false

    var body: some View {
        Button { album.showingIndexCenter = true } label: {
            if compact {
                Image(systemName: "chart.bar.xaxis").frame(width: 32, height: 32).contentShape(Circle())
            } else {
                HStack(spacing: 7) {
                    if album.indexPaused || album.analysisWaiting {
                        Image(systemName: "pause.circle").foregroundStyle(.secondary)
                    } else if album.catalog.working {
                        ProgressView().controlSize(.mini)
                    } else if album.catalog.failed > 0 || album.catalog.memoryOnly {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                    } else {
                        Image(systemName: "chart.bar.xaxis").foregroundStyle(Color.accentColor)
                    }
                    Text("索引管理中心").layoutPriority(1)
                    Spacer(minLength: 0)
                    Text(album.indexCaption).monospacedDigit().foregroundStyle(.secondary).minimumScaleFactor(0.8)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                }.font(.callout).lineLimit(1).frame(minHeight: 21).contentShape(Rectangle())
            }
        }.buttonStyle(.plain).help("查看分析速度、调度和索引状态")
            .accessibilityLabel("索引管理中心").accessibilityValue(album.indexCaption)
    }
}

struct IndexCenter: View {
    @ObservedObject var album: Album
    @Environment(\.dismiss) private var dismiss
    @State private var confirming = false
    @State private var expanded = false
    private var catalog: PhotoCatalog { album.catalog }
    private var online: Bool { album.connection == .online }
    private var plan: IndexPlan { album.indexPlan }
    private var canRebuild: Bool {
        online && !album.scanning && !catalog.working && !album.preparingMemories &&
        album.count > 0 && plan.limit > 0
    }
    private var summary: String {
        switch album.connection {
        case .notConfigured: return "请先配置共享盘"
        case .connecting: return "正在连接 NAS"
        case .denied: return "需要网络宗卷访问权限"
        case .missing: return "找不到 \(Share.folder) 文件夹"
        case .password: return "请在连接设置中登录 NAS"
        case .offline: return "NAS 离线，等待重连"
        case .online: break
        }
        if album.scanning { return "正在扫描照片" }
        if catalog.total == 0 { return "等待添加照片" }
        if album.analysisWaiting { return "照片分析已暂停" }
        if catalog.working { return "正在分析照片" }
        if album.preparingMemories { return "正在整理回忆" }
        if catalog.memoryOnly { return "索引未能保存" }
        if catalog.failed > 0 { return "有 \(catalog.failed) 张待重试" }
        return "索引已是最新"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "chart.bar.xaxis").font(.title2).foregroundStyle(Color.accentColor)
                Text("索引管理中心").font(.title2.weight(.semibold))
                Spacer()
                Button("完成") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }.padding(.horizontal, 22).frame(height: 56)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        let reading = album.indexReading
                        VStack(spacing: 11) {
                            progress(reading)
                            schedule(reading)
                        }
                    }
                    if catalog.failed > 0 || catalog.memoryOnly { issues }
                    details
                    Text("照片在这台 Mac 上分析。索引只保存在本机，NAS 原图保持不变。")
                        .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 3)
                }.padding(.horizontal, 20).padding(.vertical, 12)
            }
            Divider()
            HStack(spacing: 10) {
                Button {
                    album.refresh()
                } label: {
                    Label(online ? "立即扫描" : "重新连接", systemImage: "arrow.clockwise")
                }.disabled(album.scanning)
                if catalog.failed > 0 || catalog.memoryOnly {
                    Button(catalog.failed > 0 ? "重试失败项" : "重试保存") {
                        album.refresh(retryFailed: true)
                    }.disabled(!canRebuild)
                }
                Spacer()
                Button("重新建立索引…") { confirming = true }.disabled(!canRebuild)
            }.padding(.horizontal, 22).frame(height: 50)
        }
        .frame(width: 540, height: 556)
        .onExitCommand { dismiss() }
        .alert("重新分析全部照片？", isPresented: $confirming) {
            Button("取消", role: .cancel) {}
            Button("重新建立索引") {
                if canRebuild { album.startIndexing(rebuild: true) }
            }.disabled(!canRebuild)
        } message: {
            Text("将重新读取 \(album.count) 张照片并更新本机索引。分类和回忆会逐步恢复，NAS 原图、相册和收藏都会保留。")
        }
    }

    private func progress(_ reading: IndexReading) -> some View {
        let done = catalog.completed
        let remaining = catalog.total - done
        let fraction = Double(done) / Double(max(catalog.total, 1))
        let eta = reading.estimate(remaining: remaining, paused: plan.limit == 0 || !online)
        let tint = !online || catalog.failed > 0 || catalog.memoryOnly ? Color.orange : Color.accentColor
        return VStack(spacing: 12) {
            HStack(spacing: 19) {
                ZStack {
                    Circle().stroke(tint.opacity(0.12), lineWidth: 7)
                    Circle().trim(from: 0, to: fraction).stroke(tint.gradient,
                        style: StrokeStyle(lineWidth: 7, lineCap: .round)).rotationEffect(.degrees(-90))
                    Text(catalog.total > 0 ? "\(Int(fraction * 100))%" : "—")
                        .font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
                }.frame(width: 72, height: 72).padding(4).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(summary).font(.system(size: 18, weight: .semibold))
                    Text("\(online ? "已处理" : "上次进度") \(done) / \(catalog.total) 张").monospacedDigit()
                    Text("复用 \(catalog.reused) 张  ·  本次分析 \(done - catalog.reused) 张  ·  失败 \(catalog.failed) 张")
                        .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            Divider()
            HStack(spacing: 0) {
                if online && catalog.total > 0 && catalog.reused == catalog.total {
                    metric("索引复用率", "100%")
                } else {
                    metric(catalog.working ? "分析速度" : "本次平均速度", speed(reading))
                }
                Divider()
                metric("剩余照片", "\(remaining) 张")
                Divider()
                metric("预计剩余时间", eta.map(Self.duration) ?? (album.analysisWaiting ? "已暂停" :
                    catalog.working && online && remaining > 0 ? "估算中" : "—"))
            }.frame(height: 40)
        }.padding(.horizontal, 17).padding(.vertical, 13).settingsSurface()
    }

    private func speed(_ reading: IndexReading) -> String {
        guard online, !album.analysisWaiting, let rate = reading.rate, rate.isFinite, rate > 0 else { return "—" }
        return rate < 0.1 ? "< 0.1 张/秒" : String(format: "%.1f 张/秒", rate)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        if seconds < 1 { return "不到 1 秒" }
        if seconds < 60 { return "约 \(Int(ceil(seconds))) 秒" }
        if seconds < 3600 { return "约 \(Int(ceil(seconds / 60))) 分钟" }
        return String(format: "约 %.1f 小时", seconds / 3600)
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.system(size: 15, weight: .semibold)).monospacedDigit()
            Text(title).font(.callout).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity).accessibilityElement(children: .combine)
    }

    private func schedule(_ reading: IndexReading) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                Image(systemName: "cpu").font(.title3).foregroundStyle(Color.accentColor)
                Text("智能调度").font(.headline)
                Text(plan.reason.title).foregroundStyle(.secondary).font(.callout)
                Spacer()
                Button {
                    album.setIndexPaused(!album.indexPaused)
                } label: {
                    Label(album.indexPaused ? "继续分析" : "暂停分析",
                          systemImage: album.indexPaused ? "play.fill" : "pause.fill")
                }.help("仅影响本次运行的新分析，已开始的照片会处理完")
            }
            HStack(spacing: 7) {
                ForEach(0..<IndexPlan.maximum, id: \.self) { slot in
                    Capsule().fill(slot < reading.active ? Color.accentColor :
                        slot < plan.limit ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.15))
                        .frame(width: 18, height: 6)
                }
                Text("正在处理 \(reading.active) 张  ·  并行上限 \(plan.limit) 张")
                    .monospacedDigit().font(.callout).foregroundStyle(.secondary)
            }
            Text(scheduleNote).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(.horizontal, 16).padding(.vertical, 11).settingsSurface()
    }

    private var scheduleNote: String {
        switch plan.reason {
        case .paused: return "已开始的照片会处理完。点“继续分析”或重启应用后恢复。"
        case .critical, .unavailable: return "暂缓新分析，系统恢复后自动继续。"
        case .playback, .viewing: return "已降低分析频率，优先保证播放流畅。"
        case .lowPower, .hot: return "已降低分析频率，系统恢复后自动调整。"
        case .interactive, .idle: return "闲置 60 秒后加速，使用键鼠、观影或播放相框时降至单张分析。"
        }
    }

    private var details: some View {
        VStack(spacing: 6) {
            HStack(spacing: 18) {
                row("上次扫描", stamp(album.lastScanAt))
                Divider().frame(height: 13)
                row("索引完成", stamp(album.lastIndexAt))
            }
            Divider()
            row("拍摄日期与分类", "\(catalog.dated) 张有日期 · \(catalog.topics.count) 个分类")
            row("人物相册", album.library.recognizesPeople ?
                "\(catalog.people.groups.count) 人 · \(catalog.people.count) 张人脸" : "人物识别已关闭")
            row("回忆与精选", "\(album.stories.count) 段回忆 · \(catalog.memories.highlights.count) 张精选")
        }.padding(.horizontal, 16).padding(.vertical, 11).settingsSurface()
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }.font(.callout).accessibilityElement(children: .combine)
    }

    private func stamp(_ date: Date?) -> String {
        guard let date else { return "—" }
        return date.formatted(.dateTime.month().day().hour().minute().second().locale(Locale(identifier: "zh_CN")))
    }

    private var issues: some View {
        VStack(alignment: .leading, spacing: 9) {
            if catalog.memoryOnly {
                Text("无法写入本机索引。本次结果仍可使用，退出后可能需要重新分析。")
            }
            if catalog.failed > 0 {
                DisclosureGroup("读取或分析失败的照片（\(catalog.failed) 张）", isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(catalog.failedPaths, id: \.self) { path in
                            Text(path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                                .foregroundStyle(.primary).help(path)
                        }
                        if catalog.failed > catalog.failedPaths.count { Text("仅列出前 \(catalog.failedPaths.count) 张") }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                }
            }
        }.font(.callout).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
            .padding(15).settingsSurface()
    }
}
