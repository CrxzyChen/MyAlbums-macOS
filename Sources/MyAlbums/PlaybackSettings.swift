import SwiftUI

extension Album {
    var scheduleLabel: String { rules.scheduled ? rules.hours.summary : "全天" }

    var playbackSummary: String {
        guard automatic else { return "已暂停自动播放" }
        switch playbackStatus.hold {
        case .outsideHours: return "时段外 · \(DailyHours.clock(rules.hours.start)) 起播放"
        case .video: return "观影中 · 暂停自动播放"
        case .fullScreen: return "全屏中 · 暂停自动播放"
        case .afterViewing: return "观影结束 · 重新等待 5 分钟"
        case nil: return "\(scheduleLabel) · 闲置 5 分钟后播放"
        }
    }

    var shortPlaybackStatus: String {
        if !automatic { return "已暂停" }
        switch playbackStatus.hold {
        case .outsideHours: return "时段外"
        case .video, .fullScreen: return "免打扰中"
        case .afterViewing: return "等待恢复"
        case nil:
            if playbackStatus.brightness < 100 { return "夜间 \(playbackStatus.brightness)%" }
            return rules.scheduled && rules.hours.start != rules.hours.end ? "已定时" : "全天"
        }
    }
}

struct PlaybackSettings: View {
    @ObservedObject var album: Album
    let close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("播放设置").font(.title2.weight(.semibold))
                    HStack(spacing: 6) {
                        Circle().fill(album.automatic && album.playbackStatus.hold == nil ? .green : .orange)
                            .frame(width: 7, height: 7)
                        Text(album.playbackSummary).font(.callout).foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.85)
                    }
                }
                Spacer()
                Button("完成", action: close).keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }.padding(.horizontal, 5).padding(.vertical, 3)
            group("定时播放", "calendar", .red, $album.rules.scheduled) {
                TimeRangeFields(label: "定时播放", hours: $album.rules.hours)
                    .disabled(!album.rules.scheduled)
                hint(album.rules.scheduled
                    ? (album.rules.hours.start == album.rules.hours.end ? "起止时间相同，全天均可自动播放。" : "到结束时间自动退出相框。手动播放不受限制。")
                    : "全天均可自动播放。开启后可设置每日时段。")
            }
            group("观影免打扰", "play.rectangle.fill", .blue, $album.rules.protectViewing) {
                hint("检测到视频播放或全屏演示时，暂停自动播放。结束后重新等待 5 分钟。")
                Toggle("其他全屏应用也免打扰", isOn: $album.rules.protectAllFullScreen)
                    .toggleStyle(.checkbox).font(.system(size: 12))
                    .disabled(!album.rules.protectViewing)
            }
            group("夜间模式", "moon.stars.fill", .indigo, $album.rules.nightMode) {
                TimeRangeFields(label: "夜间模式", hours: $album.rules.nightHours)
                    .disabled(!album.rules.nightMode)
                HStack(spacing: 10) {
                    Text("亮度").font(.system(size: 12))
                    Slider(value: Binding(get: { Double(album.rules.nightBrightness) },
                                          set: { album.rules.nightBrightness = Int($0.rounded()) }),
                           in: Double(PlaybackRules.brightnessRange.lowerBound)...Double(PlaybackRules.brightnessRange.upperBound),
                           step: 5)
                        .controlSize(.small).accessibilityLabel("夜间亮度")
                        .accessibilityValue("\(album.rules.nightBrightness)%")
                    Text("\(album.rules.nightBrightness)%").monospacedDigit().font(.system(size: 12, weight: .medium))
                        .frame(width: 35, alignment: .trailing)
                }.disabled(!album.rules.nightMode)
                nightPreview
                hint(album.rules.nightMode && album.rules.nightHours.start == album.rules.nightHours.end
                    ? "起止时间相同，全天调暗相框。显示器亮度不变。"
                    : "只调暗相框中的照片和时钟，显示器亮度不变。")
            }
        }
        .padding(13).frame(width: 360)
        .onAppear { album.updatePlayback(force: true) }
        .onExitCommand(perform: close)
    }

    private func group<Content: View>(_ title: String, _ icon: String, _ color: Color, _ enabled: Binding<Bool>,
                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                Image(systemName: icon).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white).frame(width: 25, height: 25)
                    .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                Text(title).font(.system(size: 14, weight: .semibold))
                Spacer()
                Toggle(title, isOn: enabled).toggleStyle(.switch).labelsHidden().controlSize(.small)
            }
            content()
        }.padding(13).settingsSurface()
    }

    private func hint(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).font(.system(size: 12))
            .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
    }

    private var nightPreview: some View {
        ZStack {
            Scenery()
            if album.options.clock {
                Text(DailyHours.clock(album.rules.nightHours.start))
                    .font(.system(size: 21, weight: .light)).monospacedDigit().foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.6), radius: 3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, 12).padding(.bottom, 7)
            }
            Color.black.opacity(album.rules.nightMode ? 1 - Double(album.rules.nightBrightness) / 100 : 0)
        }
        .frame(height: 82)
        .overlay(alignment: .topLeading) {
            Text(album.rules.nightMode ? "夜间预览" : "正常亮度").font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white).padding(.vertical, 3).padding(.horizontal, 7)
                .background(.black.opacity(0.35), in: Capsule()).padding(8)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct TimeRangeFields: View {
    var label: String
    @Binding var hours: DailyHours

    var body: some View {
        HStack(spacing: 5) {
            field("开始", $hours.start)
            Spacer(minLength: 2)
            Text(hours.crossesMidnight ? "至次日" : "至").foregroundStyle(.secondary)
            Spacer(minLength: 2)
            field("结束", $hours.end)
        }.font(.system(size: 12))
    }

    // Keep the editing date fixed in UTC. Only the hour and minute are saved,
    // so a DST transition on today's date cannot skew an edited daily time.
    private func field(_ title: String, _ value: Binding<Int>) -> some View {
        let selection = Binding<Date>(
            get: { Date(timeIntervalSinceReferenceDate: Double(value.wrappedValue * 60)) },
            set: { date in
                let minutes = Int(floor(date.timeIntervalSinceReferenceDate / 60))
                value.wrappedValue = ((minutes % 1440) + 1440) % 1440
            })
        return DatePicker(label + title, selection: selection, displayedComponents: .hourAndMinute)
            .labelsHidden().datePickerStyle(.stepperField)
            .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .fixedSize()
    }
}
