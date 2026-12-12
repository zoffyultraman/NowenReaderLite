import Charts
import SwiftUI

struct StatsView: View {
    @State private var viewModel = StatsViewModel()
    @State private var showGoalSheet = false
    @Environment(APIClient.self) private var api

    var body: some View {
        if api.isOfflineMode {
            OfflineUnavailableView(
                icon: "wifi.slash",
                title: "离线模式不可用",
                subtitle: "统计功能需要连接服务器"
            )
        } else {
            StatsMainContent(viewModel: viewModel, showGoalSheet: $showGoalSheet)
        }
    }
}

// MARK: - 统计主内容

struct StatsMainContent: View {
    let viewModel: StatsViewModel
    @Binding var showGoalSheet: Bool
    @Environment(APIClient.self) private var api

    var body: some View {
        ScrollView {
            if let stats = viewModel.enhancedStats {
                VStack(spacing: 20) {
                    GoalSectionView(
                        goals: viewModel.goals,
                        canManage: !api.isOfflineMode && api.isLoggedIn,
                        onAddGoal: { showGoalSheet = true }
                    )

                    StatsOverviewCardsView(stats: stats)

                    StreakCardView(current: stats.currentStreak, longest: stats.longestStreak)

                    DailyChartCardView(dailyStats: stats.dailyStats)

                    if !stats.genreStats.isEmpty {
                        GenreSectionView(genreStats: stats.genreStats)
                    }
                }
                .padding(.vertical, 8)
            } else if viewModel.isLoading {
                VStack(spacing: 16) {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        ForEach(0..<4, id: \.self) { _ in
                            StatCard(icon: "clock.fill", title: "加载中", value: "0 分钟", color: .accentColor)
                        }
                    }
                    .padding(.horizontal, 16)

                    StreakCardView(current: 0, longest: 0)

                    RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                        .fill(Color(uiColor: .secondarySystemGroupedBackground))
                        .frame(height: 180)
                        .padding(.horizontal, 16)
                }
                .padding(.vertical, 8)
                .redacted(reason: .placeholder)
                .allowsHitTesting(false)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("统计")
        .navigationBarTitleDisplayMode(.large)
        .task {
            await viewModel.loadAll()
        }
        .onChange(of: api.isOfflineMode) { _, isOffline in
            if isOffline {
                viewModel.isLoading = false
                viewModel.enhancedStats = nil
                viewModel.goals = []
                viewModel.invalidateCache()
            }
        }
        .refreshable {
            await viewModel.loadAll(force: true)
        }
        .sheet(isPresented: $showGoalSheet) {
            GoalSettingSheet(
                goals: viewModel.goals,
                onSave: { type, mins, books in
                    await viewModel.setGoal(goalType: type, targetMins: mins, targetBooks: books)
                },
                onDelete: { type in
                    await viewModel.deleteGoal(goalType: type)
                }
            )
        }
    }
}

// MARK: - 目标进度卡片

struct GoalProgressCard: View {
    let progress: ReadingGoalProgress

    var body: some View {
        VStack(spacing: 10) {
            ProgressRingView(
                progress: Double(progress.progressPct) / 100.0,
                lineWidth: 6,
                color: progress.achieved ? .green : Color.accentColor
            )
            .frame(width: 64, height: 64)
            .overlay {
                VStack(spacing: 1) {
                    Text("\(progress.progressPct)%")
                        .font(.caption.weight(.bold).monospacedDigit())
                    if progress.goal.targetBooks > 0 {
                        Text("\(progress.currentBooks)/\(progress.goal.targetBooks)本")
                            .font(.caption2.monospacedDigit())
                            .minimumScaleFactor(0.75)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Text(progress.goal.goalType == "daily" ? "每日目标" : "每周目标")
                .font(.caption.weight(.semibold))

            Text("\(progress.currentMins) / \(progress.goal.targetMins) 分钟")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)

            if progress.achieved {
                Text("已达成!")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.green)
            }
        }
        .padding(16)
        .frame(minWidth: 144)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
        )
    }
}

// MARK: - 进度环

struct ProgressRingView: View {
    let progress: Double
    var lineWidth: CGFloat = 8
    var color: Color = .accentColor

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color(uiColor: .systemGray4), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: min(max(progress, 0), 1))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

// MARK: - 每日柱状图（Apple 原生 Swift Charts）

struct DailyBarChart: View {
    let dailyStats: [EnhancedDailyStat]
    @State private var selectedDate: String?

    private var recentStats: [EnhancedDailyStat] {
        Array(dailyStats.suffix(30))
    }

    private var selectedStat: EnhancedDailyStat? {
        guard let selectedDate else { return nil }
        return recentStats.first(where: { $0.date == selectedDate })
    }

    private var axisDates: [String] {
        let count = recentStats.count
        guard count > 0 else { return [] }
        if count <= 6 { return recentStats.map(\.date) }
        let strideStep = max(1, count / 5)
        var picked: [String] = []
        for idx in stride(from: 0, to: count, by: strideStep) {
            picked.append(recentStats[idx].date)
        }
        if let last = recentStats.last?.date, picked.last != last {
            picked.append(last)
        }
        return picked
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if let stat = selectedStat {
                    Label(
                        "\(formatMonthDay(stat.date)) · \(formatDuration(stat.duration))",
                        systemImage: "chart.bar.fill"
                    )
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Color.accentColor)
                } else {
                    Text("近 \(recentStats.count) 天阅读时长（轻按柱条查看详情）")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Chart {
                ForEach(recentStats) { stat in
                    BarMark(
                        x: .value("日期", stat.date),
                        y: .value("分钟", Double(stat.duration) / 60.0)
                    )
                    .foregroundStyle(barColor(for: stat))
                    .cornerRadius(3)
                }
            }
            .chartXSelection(value: $selectedDate)
            .chartYScale(domain: .automatic(includesZero: true))
            .chartXAxis {
                AxisMarks(values: axisDates) { value in
                    AxisValueLabel {
                        if let raw = value.as(String.self) {
                            Text(formatDay(raw))
                                .font(.caption2.monospacedDigit())
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                        .foregroundStyle(Color(uiColor: .separator).opacity(0.45))
                    AxisValueLabel {
                        if let mins = value.as(Double.self) {
                            Text("\(Int(mins.rounded()))分")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            .frame(height: 150)
            .sensoryFeedback(.selection, trigger: selectedDate)
        }
    }

    private func barColor(for stat: EnhancedDailyStat) -> Color {
        if let selectedDate {
            return stat.date == selectedDate ? Color.accentColor : Color.accentColor.opacity(0.32)
        }
        return stat.duration > 0 ? Color.accentColor : Color(uiColor: .systemGray4)
    }

    private func formatDay(_ iso: String) -> String {
        let parts = iso.split(separator: "-")
        guard parts.count >= 3 else { return iso }
        return "\(parts[1])/\(parts[2])"
    }

    private func formatMonthDay(_ iso: String) -> String {
        let parts = iso.split(separator: "-")
        guard parts.count >= 3 else { return iso }
        return "\(parts[1])月\(parts[2])日"
    }
}

// MARK: - 目标设定弹窗

struct GoalSettingSheet: View {
    let goals: [ReadingGoalProgress]
    let onSave: (String, Int, Int) async -> Void
    let onDelete: (String) async -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(APIClient.self) private var api
    @State private var selectedType = "daily"
    @State private var targetMins = 30
    @State private var targetBooks = 0
    @State private var isSaving = false
    @State private var savedFeedbackToken = 0
    @State private var aiRecommendation: AIGoalRecommendation?
    @State private var isLoadingAIRecommendation = false
    @State private var aiErrorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("目标类型") {
                    Picker("类型", selection: $selectedType) {
                        Text("每日目标").tag("daily")
                        Text("每周目标").tag("weekly")
                    }
                    .pickerStyle(.segmented)
                }

                Section("时长目标") {
                    Stepper("\(targetMins) 分钟", value: $targetMins, in: 5...480, step: 5)
                }

                Section("书籍数量（可选）") {
                    Stepper(targetBooks == 0 ? "不限" : "\(targetBooks) 本", value: $targetBooks, in: 0...50, step: 1)
                }

                if api.isAIAvailable {
                    Section("AI 建议") {
                        Button {
                            guard !isLoadingAIRecommendation else { return }
                            isLoadingAIRecommendation = true
                            aiErrorMessage = nil
                            Task {
                                defer { isLoadingAIRecommendation = false }
                                do {
                                    aiRecommendation = try await api.fetchAIGoalRecommendation()
                                } catch {
                                    aiErrorMessage = APIClient.friendlyAIErrorMessage(from: error)
                                }
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "sparkles")
                                    .foregroundStyle(.tint)
                                Text(aiRecommendation == nil ? "根据阅读习惯智能推荐" : "重新获取 AI 推荐")
                                Spacer()
                                if isLoadingAIRecommendation {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                            }
                        }
                        .disabled(isLoadingAIRecommendation || isSaving)

                        if let aiErrorMessage {
                            Text(aiErrorMessage)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }

                        if let rec = aiRecommendation {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 12) {
                                    Text("每日：\(rec.dailyMins) 分钟\(rec.dailyBooks > 0 ? " / \(rec.dailyBooks) 本" : "")")
                                        .font(.caption.weight(.medium))
                                    Text("每周：\(rec.weeklyMins) 分钟\(rec.weeklyBooks > 0 ? " / \(rec.weeklyBooks) 本" : "")")
                                        .font(.caption.weight(.medium))
                                }
                                .foregroundStyle(.primary)

                                if !rec.reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    Text(rec.reasoning)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                if !rec.encouragement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    Text(rec.encouragement)
                                        .font(.caption2)
                                        .foregroundStyle(.tint)
                                }

                                Button("填入当前\(selectedType == "daily" ? "每日" : "每周")目标") {
                                    let rawMins = selectedType == "daily" ? rec.dailyMins : rec.weeklyMins
                                    let rawBooks = selectedType == "daily" ? rec.dailyBooks : rec.weeklyBooks
                                    let stepped = Int((Double(rawMins) / 5.0).rounded()) * 5
                                    targetMins = min(max(stepped, 5), 480)
                                    targetBooks = min(max(rawBooks, 0), 50)
                                }
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }

                if goals.contains(where: { $0.goal.goalType == selectedType }) {
                    Section {
                        Button(role: .destructive) {
                            guard !isSaving else { return }
                            isSaving = true
                            Task {
                                defer { isSaving = false }
                                await onDelete(selectedType)
                                dismiss()
                            }
                        } label: {
                            Text("删除\(selectedType == "daily" ? "每日" : "每周")目标")
                        }
                        .disabled(isSaving)
                    }
                }
            }
            .navigationTitle("设定阅读目标")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard !isSaving else { return }
                        isSaving = true
                        Task {
                            defer { isSaving = false }
                            await onSave(selectedType, targetMins, targetBooks)
                            savedFeedbackToken += 1
                            dismiss()
                        }
                    }
                    .disabled(isSaving)
                    .sensoryFeedback(.success, trigger: savedFeedbackToken)
                }
            }
            .onAppear {
                if let existingGoal = goals.first(where: { $0.goal.goalType == selectedType }) {
                    targetMins = existingGoal.goal.targetMins
                    targetBooks = existingGoal.goal.targetBooks
                }
            }
            .onChange(of: selectedType) { _, newValue in
                if let existingGoal = goals.first(where: { $0.goal.goalType == newValue }) {
                    targetMins = existingGoal.goal.targetMins
                    targetBooks = existingGoal.goal.targetBooks
                } else {
                    targetMins = newValue == "daily" ? 30 : 120
                    targetBooks = 0
                }
            }
        }
    }
}

// MARK: - 目标进度段落

struct GoalSectionView: View {
    let goals: [ReadingGoalProgress]
    let canManage: Bool
    let onAddGoal: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("阅读目标")
                    .font(.headline)
                Spacer()
                if canManage {
                    Button {
                        onAddGoal()
                    } label: {
                        Image(systemName: "plus.circle")
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            .padding(.horizontal, 20)

            if goals.isEmpty {
                if canManage {
                    Button {
                        onAddGoal()
                    } label: {
                        VStack(spacing: 8) {
                            Image(systemName: "target")
                                .font(.title2)
                                .foregroundStyle(.tertiary)
                            Text("设定阅读目标")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                            Text("追踪每日或每周阅读进度")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                        .background(
                            Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 16)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "target")
                            .font(.title2)
                            .foregroundStyle(.tertiary)
                        Text("暂无阅读目标")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text("登录后可设置每日或每周目标")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                    .background(
                        Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                    )
                    .padding(.horizontal, 16)
                }
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 12) {
                        ForEach(goals) { goal in
                            GoalProgressCard(progress: goal)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .scrollIndicators(.hidden)
            }
        }
    }
}

// MARK: - 概览卡片段落

struct StatsOverviewCardsView: View {
    let stats: EnhancedReadingStats

    var body: some View {
        LazyVGrid(columns: [
            GridItem(.flexible()),
            GridItem(.flexible()),
        ], spacing: 12) {
            StatCard(
                icon: "hourglass",
                title: "今日",
                value: formatDuration(stats.todayReadTime),
                color: .blue
            )
            StatCard(
                icon: "calendar",
                title: "本周",
                value: formatDuration(stats.weekReadTime),
                color: .green
            )
            StatCard(
                icon: "book.fill",
                title: "已读书籍",
                value: "\(stats.totalComicsRead)",
                color: .orange
            )
            StatCard(
                icon: "clock.fill",
                title: "总时长",
                value: formatDuration(stats.totalReadTime),
                color: .purple
            )
        }
        .padding(.horizontal, 16)
    }
}

// MARK: - 连续阅读卡片

struct StreakCardView: View {
    let current: Int
    let longest: Int

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 6) {
                Text("\(current)")
                    .font(.title.weight(.bold).monospacedDigit())
                Text("当前连续")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)

            Divider()
                .frame(height: 40)

            VStack(spacing: 6) {
                Text("\(longest)")
                    .font(.title.weight(.bold).monospacedDigit())
                Text("最长连续")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.vertical, 16)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
        )
        .padding(.horizontal, 16)
    }
}

// MARK: - 每日阅读柱状图卡片

struct DailyChartCardView: View {
    let dailyStats: [EnhancedDailyStat]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("每日阅读")
                .font(.headline)
                .padding(.horizontal, 20)

            if dailyStats.isEmpty {
                Text("暂无数据")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 20)
            } else {
                DailyBarChart(dailyStats: dailyStats)
                    .padding(.horizontal, 16)
            }
        }
        .padding(.vertical, 14)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
        )
        .padding(.horizontal, 16)
    }
}

// MARK: - 类型偏好段落

struct GenreSectionView: View {
    let genreStats: [GenreStat]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("类型偏好")
                .font(.headline)
                .padding(.horizontal, 20)

            let maxTime = max(1, genreStats.map(\.totalTime).max() ?? 1)

            ForEach(genreStats.prefix(5)) { genre in
                HStack(spacing: 10) {
                    Text(genre.genre)
                        .font(.caption.weight(.medium))
                        .frame(width: 56, alignment: .leading)
                        .lineLimit(1)

                    GeometryReader { geo in
                        let ratio = CGFloat(genre.totalTime) / CGFloat(maxTime)
                        Capsule()
                            .fill(Color.accentColor.opacity(0.78))
                            .frame(width: max(4, geo.size.width * ratio), height: 10)
                    }
                    .frame(height: 10)

                    Text(formatDuration(genre.totalTime))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 48, alignment: .trailing)
                }
                .padding(.horizontal, 20)
            }
        }
        .padding(.vertical, 14)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
        )
        .padding(.horizontal, 16)
    }
}

// MARK: - ViewModel

@MainActor
@Observable
final class StatsViewModel {
    var enhancedStats: EnhancedReadingStats?
    var goals: [ReadingGoalProgress] = []
    var isLoading = false
    @ObservationIgnored private var lastLoadedAt: ContinuousClock.Instant?
    @ObservationIgnored private let reloadTTL: Duration = .seconds(60)

    func invalidateCache() {
        lastLoadedAt = nil
    }

    func loadAll(force: Bool = false) async {
        // 离线或网络不可达：立即返回，不挂起等超时
        guard !APIClient.shared.isOfflineMode, APIClient.shared.isNetworkReachable else {
            isLoading = false
            return
        }
        guard !isLoading else { return }
        if !force,
           enhancedStats != nil,
           !PendingReadingActivityManager.shared.hasPending,
           let lastLoadedAt,
           lastLoadedAt.duration(to: .now) < reloadTTL {
            return
        }
        isLoading = true
        await APIClient.shared.syncPendingReadingActivities()
        async let statsTask = APIClient.shared.fetchEnhancedStats()
        async let goalsTask = APIClient.shared.fetchGoals()
        do {
            let (stats, fetchedGoals) = try await (statsTask, goalsTask)
            self.enhancedStats = stats
            self.goals = fetchedGoals
            self.lastLoadedAt = .now
        } catch {
            AppLogger.error("加载统计数据失败: \(error)")
            if APIClient.shared.isOfflineMode {
                enhancedStats = nil
                goals = []
                lastLoadedAt = nil
            }
        }
        isLoading = false
    }

    func setGoal(goalType: String, targetMins: Int, targetBooks: Int) async {
        do {
            _ = try await APIClient.shared.setGoal(goalType: goalType, targetMins: targetMins, targetBooks: targetBooks)
            invalidateCache()
            await reloadGoals()
        } catch {
            AppLogger.error("设定目标失败: \(error)")
        }
    }

    func deleteGoal(goalType: String) async {
        do {
            try await APIClient.shared.deleteGoal(goalType: goalType)
            invalidateCache()
            await reloadGoals()
        } catch {
            AppLogger.error("删除目标失败: \(error)")
        }
    }

    private func reloadGoals() async {
        do {
            goals = try await APIClient.shared.fetchGoals()
        } catch {
            AppLogger.error("刷新目标失败: \(error)")
        }
    }
}

// MARK: - 统计卡片

struct StatCard: View {
    let icon: String
    let title: String
    let value: String
    let color: Color

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
        )
    }
}
