import SwiftUI

// MARK: - 阅读器底部迷你听书条

struct NovelAudiobookMiniBar: View {
    let player: AudiobookPlayer
    let darkMode: Bool
    let onExpand: () -> Void
    let onStop: () -> Void

    private var subtitleText: String {
        if let err = player.errorMessage {
            return err
        }
        if let text = player.currentSegment?.text.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            return text
        }
        return player.state == .loading ? "正在加载听书音频…" : "听书中"
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.18))
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(width: max(0, geo.size.width * player.chapterProgressRatio))
                }
            }
            .frame(height: 2)

            HStack(spacing: 10) {
                Button(action: onExpand) {
                    HStack(spacing: 8) {
                        Image(systemName: "waveform")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.tint)
                            .frame(width: 24, height: 24)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                if let speaker = player.currentSegment?.speaker.trimmingCharacters(in: .whitespacesAndNewlines),
                                   !speaker.isEmpty,
                                   player.multiVoice {
                                    Text(speaker)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.tint)
                                        .lineLimit(1)
                                }

                                if player.segmentCount > 0 {
                                    Text("\(player.currentSegmentIndex + 1)/\(player.segmentCount)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }

                                if let remaining = player.sleepTimerRemainingSeconds {
                                    Text("定时 \(AudiobookSleepTimerOption.formatRemaining(remaining))")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.orange)
                                } else if player.sleepTimer == .endOfChapter {
                                    Text("播完本章")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                            }

                            Text(subtitleText)
                                .font(.caption)
                                .foregroundStyle(player.errorMessage != nil ? Color.red : (darkMode ? Color.white : Color.primary))
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    player.togglePlayPause()
                } label: {
                    Group {
                        if player.state == .loading {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.body.weight(.semibold))
                        }
                    }
                    .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.isPlaying ? "暂停听书" : "继续听书")
                .sensoryFeedback(.impact(flexibility: .soft), trigger: player.isPlaying)

                Button(action: onStop) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("停止听书")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous))
        .liquidGlassRoundedRect(cornerRadius: AppRadius.card, interactive: true, darkMode: darkMode)
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
        .environment(\.colorScheme, darkMode ? .dark : .light)
    }
}

// MARK: - 完整听书控制面板

struct NovelAudiobookSheet: View {
    let player: AudiobookPlayer
    let onStop: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showVoicePicker = false
    @ScaledMetric(relativeTo: .largeTitle) private var playButtonSize: CGFloat = 52

    private var sourceBadgeLabel: String? {
        guard let source = player.manifest?.source else { return nil }
        switch source {
        case "ai": return "AI 剧本"
        case "plain": return "标准分段"
        default: return nil
        }
    }

    private var currentVoiceLabel: String {
        if player.selectedVoice.isEmpty {
            return "默认音色"
        }
        if let matched = player.availableVoices.first(where: { $0.id == player.selectedVoice }) {
            return matched.displayName
        }
        return player.selectedVoice
    }

    private var rateDisplayText: String {
        let formatted = String(format: "%.2g", player.rate)
        return "\(formatted)×"
    }

    private var sleepTimerDisplayText: String {
        if let remaining = player.sleepTimerRemainingSeconds {
            return AudiobookSleepTimerOption.formatRemaining(remaining)
        }
        return player.sleepTimer == .off ? "定时" : player.sleepTimer.title
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                // 顶部章节与状态信息
                VStack(spacing: 4) {
                    Text(player.chapterTitle.isEmpty ? "第 \(player.chapterIndex + 1) 章" : player.chapterTitle)
                        .font(.headline)
                        .lineLimit(1)

                    HStack(spacing: 8) {
                        if !player.bookTitle.isEmpty {
                            Text(player.bookTitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        if player.segmentCount > 0 {
                            Text("第 \(player.currentSegmentIndex + 1) / \(player.segmentCount) 段")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        if let badge = sourceBadgeLabel {
                            Text(badge)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tint)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)

                // 错误提示
                if let error = player.errorMessage {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Spacer()
                        Button("重试") {
                            player.retry()
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 16)
                }

                // 实时字幕与分段上下文
                if let segments = player.manifest?.segments, !segments.isEmpty {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                ForEach(segments) { seg in
                                    let isCurrent = seg.index == player.currentSegmentIndex
                                    Button {
                                        player.jumpToSegment(seg.index)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            if !seg.speaker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                                HStack(spacing: 6) {
                                                    Text(seg.speaker)
                                                        .font(.caption2.weight(.semibold))
                                                        .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
                                                    if let emotion = seg.emotion?.trimmingCharacters(in: .whitespacesAndNewlines),
                                                       !emotion.isEmpty, emotion != "neutral" {
                                                        Text(emotion)
                                                            .font(.caption2)
                                                            .foregroundStyle(.tertiary)
                                                    }
                                                }
                                            }

                                            Text(seg.text)
                                                .font(isCurrent ? .body.weight(.medium) : .subheadline)
                                                .foregroundStyle(isCurrent ? Color.primary : Color.secondary)
                                                .multilineTextAlignment(.leading)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        .padding(10)
                                        .background(
                                            isCurrent
                                                ? Color.accentColor.opacity(0.12)
                                                : Color(uiColor: .secondarySystemGroupedBackground),
                                            in: RoundedRectangle(cornerRadius: 10)
                                        )
                                        .opacity(seg.hasPlayableAudio ? 1.0 : 0.45)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(!seg.hasPlayableAudio)
                                    .id(seg.index)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 4)
                        }
                        .onAppear {
                            proxy.scrollTo(player.currentSegmentIndex, anchor: .center)
                        }
                        .onChange(of: player.currentSegmentIndex) { _, nextIndex in
                            withAnimation(.easeInOut(duration: 0.25)) {
                                proxy.scrollTo(nextIndex, anchor: .center)
                            }
                        }
                    }
                } else {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在准备本章听书清单…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                // 章节分段进度条
                VStack(spacing: 6) {
                    ProgressView(value: player.chapterProgressRatio)
                        .tint(.accentColor)
                        .padding(.horizontal, 16)

                    // 主播控按钮组
                    HStack(spacing: 24) {
                        Button {
                            player.previousChapter()
                        } label: {
                            Image(systemName: "backward.end.fill")
                                .font(.title3)
                                .frame(width: 40, height: 40)
                        }
                        .disabled(player.chapterIndex <= 0)
                        .accessibilityLabel("上一章")

                        Button {
                            player.previousSegment()
                        } label: {
                            Image(systemName: "gobackward")
                                .font(.title2)
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("上一段")

                        Button {
                            player.togglePlayPause()
                        } label: {
                            Group {
                                if player.state == .loading {
                                    ProgressView()
                                        .controlSize(.regular)
                                        .frame(width: 56, height: 56)
                                } else {
                                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                        .font(.system(size: playButtonSize))
                                }
                            }
                        }
                        .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
                        .sensoryFeedback(.impact(flexibility: .soft), trigger: player.isPlaying)

                        Button {
                            player.nextSegment()
                        } label: {
                            Image(systemName: "goforward")
                                .font(.title2)
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("下一段")

                        Button {
                            player.nextChapter()
                        } label: {
                            Image(systemName: "forward.end.fill")
                                .font(.title3)
                                .frame(width: 40, height: 40)
                        }
                        .disabled(player.totalChapters > 0 && player.chapterIndex + 1 >= player.totalChapters)
                        .accessibilityLabel("下一章")
                    }
                    .foregroundStyle(.primary)
                }

                // 快捷参数栏：语速 / 音色 / 多角色 / 定时
                HStack(spacing: 8) {
                    Menu {
                        ForEach(AudiobookPlayer.supportedRates, id: \.self) { value in
                            Button {
                                player.updateRate(value)
                            } label: {
                                Label(
                                    "\(String(format: "%.2g", value))×",
                                    systemImage: abs(player.rate - value) < 0.01 ? "checkmark" : "circle"
                                )
                            }
                        }
                    } label: {
                        controlPill(icon: "gauge.with.needle", text: rateDisplayText, active: abs(player.rate - 1.0) >= 0.01)
                    }
                    .sensoryFeedback(.selection, trigger: player.rate)

                    Button {
                        showVoicePicker = true
                    } label: {
                        controlPill(icon: "waveform", text: currentVoiceLabel, active: !player.selectedVoice.isEmpty)
                    }
                    .buttonStyle(.plain)

                    Button {
                        player.updateMultiVoice(!player.multiVoice)
                    } label: {
                        controlPill(icon: "person.2", text: "多角色", active: player.multiVoice)
                    }
                    .buttonStyle(.plain)
                    .sensoryFeedback(.selection, trigger: player.multiVoice)

                    Menu {
                        ForEach(AudiobookSleepTimerOption.allCases, id: \.self) { option in
                            Button {
                                player.setSleepTimer(option)
                            } label: {
                                Label(
                                    option.title,
                                    systemImage: player.sleepTimer == option ? "checkmark" : "circle"
                                )
                            }
                        }
                    } label: {
                        controlPill(icon: "moon.zzz", text: sleepTimerDisplayText, active: player.sleepTimer != .off)
                    }
                    .sensoryFeedback(.selection, trigger: player.sleepTimer)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
            .navigationTitle("AI 听书")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("停止", role: .destructive) {
                        onStop()
                        dismiss()
                    }
                    .foregroundStyle(.red)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("收起") { dismiss() }
                }
            }
            .sheet(isPresented: $showVoicePicker) {
                AudiobookVoicePickerSheet(player: player)
            }
            .task {
                await player.loadVoicesIfNeeded()
            }
        }
    }

    private func controlPill(icon: String, text: String, active: Bool) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .font(.subheadline)
            Text(text)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(active ? Color.accentColor : Color.secondary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .padding(.horizontal, 4)
        .background(
            active ? Color.accentColor.opacity(0.12) : Color(uiColor: .secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 10)
        )
    }
}

// MARK: - 音色选择弹窗

private struct AudiobookVoicePickerSheet: View {
    let player: AudiobookPlayer
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        player.updateVoice("")
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("服务端默认旁白")
                                    .foregroundStyle(.primary)
                                Text("跟随服务端 TTS 配置的默认音色")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if player.selectedVoice.isEmpty {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                }

                Section("可用音色") {
                    if player.isLoadingVoices && player.availableVoices.isEmpty {
                        HStack {
                            Spacer()
                            ProgressView("正在加载音色…")
                            Spacer()
                        }
                        .padding(.vertical, 12)
                    } else if player.availableVoices.isEmpty {
                        ContentUnavailableView(
                            "暂无可选音色",
                            systemImage: "waveform.slash",
                            description: Text("点击右上角刷新重试")
                        )
                    } else {
                        ForEach(player.availableVoices) { voice in
                            Button {
                                player.updateVoice(voice.id)
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(voice.displayName)
                                                .foregroundStyle(.primary)
                                            if let gender = voice.genderLabel {
                                                Text(gender)
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 1)
                                                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                                            }
                                        }
                                        HStack(spacing: 6) {
                                            if !voice.locale.isEmpty {
                                                Text(voice.locale)
                                                    .font(.caption2)
                                                    .foregroundStyle(.tertiary)
                                            }
                                            if let desc = voice.description, !desc.isEmpty {
                                                Text(desc)
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                    }
                                    Spacer()
                                    if player.selectedVoice == voice.id {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.tint)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("选择朗读音色")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await player.loadVoicesIfNeeded(forceRefresh: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(player.isLoadingVoices)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                await player.loadVoicesIfNeeded()
            }
        }
    }
}
