import SwiftUI
import SwiftData

struct HomeView: View {
    @State private var continueReadingVM = ContinueReadingViewModel()
    @State private var searchVM = SearchViewModel()
    @Environment(\.modelContext) private var modelContext
    @Environment(APIClient.self) private var api
    @Environment(\.bookCoverNamespace) private var coverNamespace
    @Namespace private var inactiveCoverNamespace
    @FocusState private var isSearchFocused: Bool
    @State private var isSearchPresented = false

    /// 是否处于搜索状态
    private var isSearching: Bool {
        isSearchPresented
    }

    var body: some View {
        @Bindable var searchVM = searchVM
        ZStack {
            HomeMainContent(continueReadingVM: continueReadingVM)
            .opacity(isSearching ? 0 : 1)
            .allowsHitTesting(!isSearching)
            .accessibilityHidden(isSearching)
            .environment(\.bookCoverNamespace, isSearching ? inactiveCoverNamespace : coverNamespace)

            if isSearching {
                HomeSearchResults(
                    searchVM: searchVM,
                    isSearchFocused: $isSearchFocused,
                    onCancel: {
                        searchVM.clear()
                        isSearchFocused = false
                        isSearchPresented = false
                    }
                )
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HomeSiteIdentityView()
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isSearchPresented = true
                    Task { @MainActor in
                        await Task.yield()
                        isSearchFocused = true
                    }
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .accessibilityLabel("搜索")
            }
        }
        .navigationDestination(for: String.self) { value in
            if value.hasPrefix("group_") {
                let route = parseGroupRoute(value)
                GroupDetailView(groupId: route.id, contentType: route.contentType)
            } else if let seriesId = Comic.seriesId(from: value) {
                SeriesDetailView(seriesId: seriesId)
                    .bookCoverDestination(id: "comic-\(value)")
            } else {
                ComicDetailView(comicId: value)
                    .bookCoverDestination(id: "comic-\(value)")
            }
        }
        .comicDetailNavigation()
        .task(id: HomeRefreshID(
            selectedLibraryId: api.selectedLibraryId,
            isOffline: api.isOfflineMode,
            networkRecovered: api.networkRecovered,
            contentMutationRevision: api.contentMutationRevision
        )) {
            continueReadingVM.setModelContext(modelContext)
            await continueReadingVM.load()
        }
    }
}

private func parseGroupRoute(_ value: String) -> (id: Int, contentType: String?) {
    let parts = value.split(separator: "_", maxSplits: 2, omittingEmptySubsequences: false)
    let id = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
    let contentType = parts.count > 2 && !parts[2].isEmpty ? String(parts[2]) : nil
    return (id, contentType)
}

private enum HomeViewMode {
    case grid
    case list
}

private enum LibrarySortOption: String, CaseIterable {
    case addedAt
    case title
    case lastReadAt
    case rating
    case readTime

    var label: String {
        switch self {
        case .addedAt: return "最近添加"
        case .title: return "标题"
        case .lastReadAt: return "最近阅读"
        case .rating: return "评分"
        case .readTime: return "阅读时间"
        }
    }
}

private struct HomeRefreshID: Hashable {
    let selectedLibraryId: String?
    let isOffline: Bool
    let networkRecovered: Bool
    let contentMutationRevision: Int
}

private struct LibraryContentLoadID: Hashable {
    let selectedLibraryId: String?
    let activeDirectoryLibraryId: String?
    let supportsDirectoryCategories: Bool
    let directoryPath: String
    let contentType: String?
    let sortOption: String?
    let activeTagFilter: String?
    let isOffline: Bool
    let networkRecovered: Bool
    let contentMutationRevision: Int
    let refreshNonce: Int
}

// MARK: - 搜索栏

private struct HomeSiteIdentityView: View {
    @Environment(APIClient.self) private var api

    private var displayName: String {
        _ = api.siteBrandingRevision
        let name = api.siteName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "弄文阅读" : name
    }

    var body: some View {
        HStack(spacing: 8) {
            if let cachedImage = api.siteIconImage {
                Image(uiImage: cachedImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 30, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
            } else if !api.isOfflineMode,
                      api.isNetworkReachable,
                      let iconURL = api.siteIconURL {
                AuthenticatedImage(url: iconURL)
                    .frame(width: 30, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
            } else {
                Image(systemName: "books.vertical.fill")
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .frame(width: 30, height: 30)
            }

            Text(displayName)
                .font(.title3.weight(.bold))
                .lineLimit(1)
                .layoutPriority(1)
        }
        .accessibilityElement(children: .combine)
    }
}

struct HomeSearchBar: View {
    @Bindable var searchVM: SearchViewModel
    @FocusState.Binding var isSearchFocused: Bool
    var onCancel: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索漫画或小说", text: $searchVM.query)
                .textInputAutocapitalization(.never)
                .focused($isSearchFocused)
                .onSubmit { searchVM.search(immediately: true) }
                .onChange(of: searchVM.query) { _, _ in
                    searchVM.search()
                }
            if !searchVM.query.isEmpty {
                Button {
                    searchVM.clear()
                    isSearchFocused = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("清除搜索")
            }

            if let onCancel {
                Button("取消", action: onCancel)
                    .font(.subheadline.weight(.medium))
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 16)
    }
}

// MARK: - 书库选择器

struct LibraryPickerView: View {
    @Environment(APIClient.self) private var api

    private var pickerDisplayName: String {
        if api.selectedLibraryId == nil,
           let single = api.activeDirectoryLibrary {
            return single.name
        }
        return api.selectedLibraryName
    }

    var body: some View {
        if api.accessibleLibraries.count > 1 {
            Menu {
                Button(
                    api.totalLogicalCount.map { "全部书库 (\($0))" } ?? "全部书库",
                    systemImage: "square.grid.2x2"
                ) {
                    api.selectedLibraryId = nil
                }
                ForEach(api.enabledAccessibleLibraries) { library in
                    Button(
                        "\(library.name) (\(library.logicalCount))",
                        systemImage: api.libraryIcon(for: library.type)
                    ) {
                        api.selectedLibraryId = library.id
                    }
                }
            } label: {
                LibraryPickerLabel(
                    icon: api.selectedLibraryIcon,
                    title: pickerDisplayName,
                    count: api.selectedLibraryLogicalCount,
                    showsChevron: true
                )
            }
        } else {
            LibraryPickerLabel(
                icon: api.selectedLibraryIcon,
                title: pickerDisplayName,
                count: api.selectedLibraryLogicalCount,
                showsChevron: false
            )
        }
    }
}

private struct LibraryPickerLabel: View {
    let icon: String
    let title: String
    let count: Int?
    let showsChevron: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(.tint)
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .layoutPriority(1)
            if let count {
                Text("\(count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(uiColor: .tertiarySystemFill))
                    .clipShape(Capsule())
            }
            Spacer(minLength: 4)
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - 搜索结果

struct HomeSearchResults: View {
    @Bindable var searchVM: SearchViewModel
    @FocusState.Binding var isSearchFocused: Bool
    let onCancel: () -> Void
    @Environment(APIClient.self) private var api

    var body: some View {
        List {
            if searchVM.isLoading {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            } else if let error = searchVM.errorMessage {
                SearchErrorView(message: error) {
                    searchVM.search(immediately: true)
                }
                .listRowBackground(Color.clear)
            } else if searchVM.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView("搜索漫画或小说", systemImage: "magnifyingglass")
                    .listRowBackground(Color.clear)
            } else if searchVM.results.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                    Text("没有找到结果")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
                .listRowBackground(Color.clear)
            } else {
                ForEach(searchVM.results) { comic in
                    NavigationLink(value: ComicDetailRoute(comic: comic)) {
                        SearchResultRow(id: comic.id, title: comic.title, author: comic.author, isNovel: comic.isNovel, isFavorite: comic.isFavorite, serverURL: api.serverURL)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .listStyle(.plain)
        .safeAreaInset(edge: .top, spacing: 0) {
            HomeSearchBar(
                searchVM: searchVM,
                isSearchFocused: $isSearchFocused,
                onCancel: onCancel
            )
                .padding(.vertical, 8)
                .background(.bar)
        }
        .onAppear {
            isSearchFocused = true
        }
    }
}

// MARK: - 主内容

struct HomeMainContent: View {
    let continueReadingVM: ContinueReadingViewModel
    @Environment(APIClient.self) private var api
    @State private var viewMode: HomeViewMode = .grid
    @State private var librarySortOption: LibrarySortOption = .addedAt
    @State private var currentDirectoryPath = ""
    @State private var refreshNonce = 0
    @State private var recommendationsVM = HomeRecommendationsViewModel()

    /// 根据选中的书库类型决定内容筛选
    private var selectedLibraryType: String? {
        guard let selectedId = api.selectedLibraryId,
              let library = api.accessibleLibraries.first(where: { $0.id == selectedId }) else {
            return nil  // "全部" — 不筛选类型
        }
        if library.type == "mixed" { return nil }
        return library.type  // "comic" or "novel"
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ScrollView {
                ContinueReadingSection(
                    items: continueReadingVM.items,
                    errorMessage: continueReadingVM.errorMessage
                )

                if !api.isOfflineMode,
                   (api.activeTagFilter?.isEmpty ?? true),
                   currentDirectoryPath.isEmpty,
                   !recommendationsVM.items.isEmpty {
                    HomeRecommendationsSection(
                        items: recommendationsVM.items,
                        isShuffling: recommendationsVM.isShuffling,
                        onShuffle: {
                            Task {
                                await recommendationsVM.load(
                                    contentType: selectedLibraryType,
                                    shuffle: true
                                )
                            }
                        }
                    )
                }

                HomeLibraryControlBar(
                    viewMode: $viewMode,
                    sortOption: $librarySortOption
                )
                .padding(.horizontal, 16)

                if let activeTag = api.activeTagFilter, !activeTag.isEmpty {
                    ActiveTagFilterBar(tagName: activeTag) {
                        api.clearTagFilter()
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                }

                LibraryContentView(
                    contentType: selectedLibraryType,
                    viewMode: $viewMode,
                    sortOption: $librarySortOption,
                    directoryPath: $currentDirectoryPath,
                    refreshNonce: refreshNonce
                )
            }
            .refreshable {
                refreshNonce += 1
                async let libs = api.fetchAccessibleLibraries()
                async let branding: Void = api.fetchSiteSettings()
                async let continueTask: Void = continueReadingVM.load()
                _ = try? await libs
                await branding
                await continueTask
            }
            .contentMargins(.bottom, 104, for: .scrollContent)
            .onChange(of: api.selectedLibraryId) { _, _ in
                currentDirectoryPath = ""
            }
            .task(id: HomeRecommendationsLoadID(
                selectedLibraryId: api.selectedLibraryId,
                contentType: selectedLibraryType,
                isOffline: api.isOfflineMode,
                isLoggedIn: api.isLoggedIn,
                networkRecovered: api.networkRecovered,
                refreshNonce: refreshNonce
            )) {
                await recommendationsVM.load(contentType: selectedLibraryType)
            }

            if api.isOfflineMode {
                Button {
                    Task { await api.retryConnection() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "wifi.slash")
                            .font(.system(size: 10))
                        Text("离线")
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .padding(.trailing, 16)
                .padding(.bottom, 8)
            }
        }
    }
}

private struct HomeLibraryControlBar: View {
    @Binding var viewMode: HomeViewMode
    @Binding var sortOption: LibrarySortOption

    var body: some View {
        HStack(spacing: 10) {
            LibraryPickerView()
                .frame(maxWidth: .infinity)

            Menu {
                ForEach(LibrarySortOption.allCases, id: \.self) { option in
                    Button {
                        sortOption = option
                    } label: {
                        Label(
                            option.label,
                            systemImage: sortOption == option ? "checkmark" : "circle"
                        )
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down")
                    Text(sortOption.label)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.caption2)
                }
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .accessibilityLabel("排序：\(sortOption.label)")

            Button {
                withAnimation(.snappy) {
                    viewMode = viewMode == .grid ? .list : .grid
                }
            } label: {
                Image(systemName: viewMode == .grid ? "list.bullet" : "square.grid.2x2")
                    .font(.body.weight(.medium))
                    .frame(width: 44, height: 44)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .accessibilityLabel(viewMode == .grid ? "切换到列表" : "切换到网格")
        }
    }
}

// MARK: - 继续阅读段落

struct ContinueReadingSection: View {
    let items: [Comic]
    let errorMessage: String?
    @Environment(APIClient.self) private var api
    @State private var selectedItemID: String?

    private var selectedIndex: Int {
        guard let selectedItemID,
              let index = items.firstIndex(where: { $0.id == selectedItemID }) else {
            return 0
        }
        return index
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !items.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Image(systemName: "clock.arrow.circlepath")
                            .foregroundStyle(.tint)
                        Text("继续阅读")
                            .font(.title3.weight(.bold))
                    }
                    .padding(.horizontal, 16)

                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 12) {
                            ForEach(items) { comic in
                                NavigationLink {
                                    comic.readerView()
                                        .bookCoverDestination(id: "continue-\(comic.id)")
                                } label: {
                                    ContinueReadingCard(
                                        id: comic.id,
                                        title: comic.title,
                                        progress: comic.progress,
                                        lastReadPage: comic.lastReadPage,
                                        pageCount: comic.pageCount,
                                        isNovel: comic.isNovel,
                                        serverURL: api.serverURL
                                    )
                                }
                                .buttonStyle(.plain)
                                .id(comic.id)
                                .containerRelativeFrame(.horizontal) { length, _ in
                                    min(length * 0.84, 340)
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .scrollTargetLayout()
                    }
                    .scrollIndicators(.hidden)
                    .scrollTargetBehavior(.viewAligned)
                    .scrollPosition(id: $selectedItemID)
                    .frame(height: 184)

                    if items.count > 1 {
                        HStack(spacing: 8) {
                            ForEach(0..<min(items.count, 5), id: \.self) { index in
                                Capsule()
                                    .fill(index == min(selectedIndex, 4) ? Color.accentColor : Color.secondary.opacity(0.45))
                                    .frame(width: index == min(selectedIndex, 4) ? 16 : 6, height: 6)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                    }
                }
                .padding(.top, 16)
                .onAppear {
                    if selectedItemID == nil {
                        selectedItemID = items.first?.id
                    }
                }
                .onChange(of: items.map(\.id)) { _, ids in
                    if !ids.contains(selectedItemID ?? "") {
                        selectedItemID = ids.first
                    }
                }
            }

            if let error = errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
            }
        }
        .padding(.bottom, 12)
    }
}

// MARK: - 继续阅读卡片

struct ContinueReadingCard: View {
    let id: String
    let title: String
    let progress: Int
    let lastReadPage: Int
    let pageCount: Int
    let isNovel: Bool
    let serverURL: String

    private var currentPage: Int {
        min(lastReadPage + 1, max(pageCount, 1))
    }

    var body: some View {
        HStack(spacing: 12) {
            AuthenticatedImage(serverURL: serverURL, comicId: id, thumbnail: true)
                .aspectRatio(3/4, contentMode: .fill)
                .frame(width: 116, height: 158)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .topLeading) {
                    Text(isNovel ? "小说" : "漫画")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(isNovel ? Color.blue.opacity(0.88) : Color.green.opacity(0.88))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .padding(7)
                }
                .bookCoverSource(id: "continue-\(id)")

            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                Text("第 \(currentPage) \(isNovel ? "章" : "页")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()

                HStack(spacing: 4) {
                    Text("\(progress)%")
                        .foregroundStyle(.tint)
                    Text("· \(currentPage)/\(max(pageCount, 1)) \(isNovel ? "章" : "页")")
                        .foregroundStyle(.secondary)
                }
                .font(.caption.weight(.medium))
                .monospacedDigit()

                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color(uiColor: .systemGray5))
                        Capsule()
                            .fill(.tint)
                            .frame(
                                width: geometry.size.width
                                    * CGFloat(min(max(progress, 0), 100))
                                    / 100
                            )
                    }
                }
                .frame(height: 4)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("阅读进度")
                .accessibilityValue("\(progress)%")

                Text("继续阅读")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .background(Color.accentColor)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .padding(.vertical, 8)
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 178, maxHeight: 178)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color(uiColor: .separator).opacity(0.35), lineWidth: 0.5)
        }
    }
}

// MARK: - 内容列表（漫画 or 小说）

private struct LibraryContentView: View {
    let contentType: String?
    @State private var viewModel = LibraryViewModel()
    @State private var collectionViewModel = CollectionViewModel()
    @Binding var viewMode: HomeViewMode
    @Binding var sortOption: LibrarySortOption
    @Binding var directoryPath: String
    let refreshNonce: Int
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.modelContext) private var modelContext
    @Environment(APIClient.self) private var api
    @State private var cachedEntries: [LibraryShelfEntry] = []
    @State private var lastRefreshNonce: Int = 0

    private func computeEntries() -> [LibraryShelfEntry] {
        let trimmedDir = directoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let groups = trimmedDir.isEmpty
            ? collectionViewModel.groups.map(LibraryShelfEntry.group)
            : []
        let comics = viewModel.comics
            .filter { comic in
                guard trimmedDir.isEmpty else { return true }
                if collectionViewModel.groupedComicIds.contains(comic.id) {
                    return false
                }
                guard let seriesId = comic.seriesId else { return true }
                return !collectionViewModel.groupedSeriesIds.contains(seriesId)
            }
            .map(LibraryShelfEntry.comic)
        guard sortOption == .title else { return groups + comics }
        return (groups + comics).sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    private func rebuildEntries() {
        let next = computeEntries()
        if next != cachedEntries {
            cachedEntries = next
        }
    }

    private var isLoading: Bool {
        viewModel.isLoading || (directoryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && collectionViewModel.isLoading)
    }

    private var gridColumns: [GridItem] {
        [GridItem(.adaptive(minimum: sizeClass == .regular ? 160 : 105), spacing: 12)]
    }

    var body: some View {
        let shelfEntries = cachedEntries
        let loading = isLoading
        let dirLibrary = api.activeDirectoryLibrary

        VStack(alignment: .leading, spacing: 12) {
            if let dirLibrary,
               dirLibrary.supportsDirectoryCategories,
               !api.isOfflineMode {
                LibraryDirectoryNavigationView(
                    currentPath: directoryPath,
                    response: viewModel.directoryResponse,
                    isLoading: viewModel.isLoadingDirectories,
                    currentPage: viewModel.directoryPage,
                    serverURL: api.serverURL,
                    onNavigate: { nextPath in
                        directoryPath = nextPath
                    },
                    onPageChange: { nextPage in
                        Task {
                            await viewModel.loadDirectories(library: dirLibrary, page: nextPage)
                        }
                    }
                )
            }

            Group {
                if shelfEntries.isEmpty && !loading {
                    LibraryEmptyState(contentType: contentType)
                } else if viewMode == .grid {
                    LibraryShelfGridView(
                        entries: shelfEntries,
                        columns: gridColumns,
                        serverURL: api.serverURL,
                        contentType: contentType,
                        isLoading: loading,
                        hasMore: viewModel.hasMore,
                        loadMore: { viewModel.requestLoadMore() }
                    )
                } else {
                    LibraryShelfListView(
                        entries: shelfEntries,
                        serverURL: api.serverURL,
                        contentType: contentType,
                        isLoading: loading,
                        hasMore: viewModel.hasMore,
                        loadMore: { viewModel.requestLoadMore() }
                    )
                }
            }
        }
        .onAppear {
            rebuildEntries()
        }
        .onChange(of: viewModel.comics) { _, _ in rebuildEntries() }
        .onChange(of: collectionViewModel.groups) { _, _ in rebuildEntries() }
        .onChange(of: collectionViewModel.groupedComicIds) { _, _ in rebuildEntries() }
        .onChange(of: collectionViewModel.groupedSeriesIds) { _, _ in rebuildEntries() }
        .onChange(of: directoryPath) { _, _ in rebuildEntries() }
        .onChange(of: sortOption) { _, _ in rebuildEntries() }
        .refreshable {
            async let comics: Void = viewModel.loadAll(refresh: true)
            async let directories: Void = viewModel.loadDirectories(library: dirLibrary, page: viewModel.directoryPage)
            async let groups: Void = collectionViewModel.load(refresh: true)
            _ = await (comics, directories, groups)
        }
        .task(id: LibraryContentLoadID(
            selectedLibraryId: api.selectedLibraryId,
            activeDirectoryLibraryId: dirLibrary?.id,
            supportsDirectoryCategories: dirLibrary?.supportsDirectoryCategories ?? false,
            directoryPath: directoryPath,
            contentType: contentType,
            sortOption: sortOption.rawValue,
            activeTagFilter: api.activeTagFilter,
            isOffline: api.isOfflineMode,
            networkRecovered: api.networkRecovered,
            contentMutationRevision: api.contentMutationRevision,
            refreshNonce: refreshNonce
        )) {
            viewModel.setModelContext(modelContext)
            collectionViewModel.setModelContext(modelContext)
            let forceGroupRefresh = refreshNonce != lastRefreshNonce
            lastRefreshNonce = refreshNonce
            let effectiveDir = (dirLibrary?.supportsDirectoryCategories == true) ? directoryPath : ""
            async let comics: Void = viewModel.configure(
                contentType: contentType,
                sortBy: sortOption.rawValue,
                sortOrder: sortOption == .title ? "asc" : "desc",
                library: dirLibrary,
                directoryPath: effectiveDir,
                tag: api.activeTagFilter
            )
            if effectiveDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                async let groups: Void = collectionViewModel.configure(
                    contentType: contentType,
                    sortBy: sortOption == .title ? "title" : "defaultOrder",
                    sortOrder: "asc",
                    tag: api.activeTagFilter,
                    contentMutationRevision: api.contentMutationRevision,
                    networkRecovered: api.networkRecovered,
                    refresh: forceGroupRefresh
                )
                _ = await (comics, groups)
            } else {
                _ = await comics
            }
        }
    }

}

private struct ActiveTagFilterBar: View {
    let tagName: String
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "tag.fill")
                .font(.caption)
                .foregroundStyle(Color.accentColor)
            Text("标签筛选：\(tagName)")
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer()
            Button(action: onClear) {
                Label("清除", systemImage: "xmark.circle.fill")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("清除标签筛选")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }
}

private enum LibraryShelfEntry: Identifiable, Equatable {
    case group(ComicGroup)
    case comic(Comic)

    var id: String {
        switch self {
        case .group(let group): return "group-\(group.id)"
        case .comic(let comic): return "comic-\(comic.id)"
        }
    }

    var title: String {
        switch self {
        case .group(let group): return group.name
        case .comic(let comic): return comic.sortTitle
        }
    }
}

private struct LibraryShelfGridCell: View {
    let entry: LibraryShelfEntry
    let serverURL: String
    let contentType: String?

    var body: some View {
        switch entry {
        case .group(let group):
            NavigationLink(value: groupRoute(group.id, contentType: contentType)) {
                GroupCardView(group: group, serverURL: serverURL)
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
        case .comic(let comic):
            NavigationLink(value: ComicDetailRoute(comic: comic)) {
                if comic.isSeriesShelfItem {
                    SeriesShelfCardView(comic: comic, serverURL: serverURL)
                } else {
                    ComicCardView(
                        id: comic.id,
                        title: comic.title,
                        isFavorite: comic.isFavorite,
                        isNovel: comic.isNovel,
                        progress: comic.progress,
                        serverURL: serverURL,
                        readingStatus: comic.readingStatus,
                        rating: comic.rating,
                        formatBadge: comic.formatBadge
                    )
                }
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
        }
    }
}

private struct LibraryShelfGridView: View {
    let entries: [LibraryShelfEntry]
    let columns: [GridItem]
    let serverURL: String
    let contentType: String?
    let isLoading: Bool
    let hasMore: Bool
    let loadMore: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(entries) { entry in
                    LibraryShelfGridCell(
                        entry: entry,
                        serverURL: serverURL,
                        contentType: contentType
                    )
                }
            }

            if hasMore {
                Color.clear
                    .frame(height: 1)
                    .onAppear { loadMore() }
            }

            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

private struct LibraryShelfListView: View {
    let entries: [LibraryShelfEntry]
    let serverURL: String
    let contentType: String?
    let isLoading: Bool
    let hasMore: Bool
    let loadMore: () -> Void

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(entries) { entry in
                VStack {
                    switch entry {
                    case .group(let group):
                        NavigationLink(value: groupRoute(group.id, contentType: contentType)) {
                            GroupListRowView(group: group, serverURL: serverURL)
                                .padding(.horizontal, 16)
                        }
                        .buttonStyle(.plain)
                        .contentShape(Rectangle())
                    case .comic(let comic):
                        NavigationLink(value: ComicDetailRoute(comic: comic)) {
                            if comic.isSeriesShelfItem {
                                SeriesShelfListRowView(comic: comic, serverURL: serverURL)
                                    .padding(.horizontal, 16)
                            } else {
                                ComicListRowView(
                                    id: comic.id,
                                    title: comic.title,
                                    author: comic.author,
                                    pageCount: comic.pageCount,
                                    fileSize: comic.fileSize,
                                    progress: comic.progress,
                                    isFavorite: comic.isFavorite,
                                    serverURL: serverURL,
                                    readingStatus: comic.readingStatus,
                                    rating: comic.rating,
                                    formatBadge: comic.formatBadge
                                )
                                .padding(.horizontal, 16)
                            }
                        }
                        .buttonStyle(.plain)
                        .contentShape(Rectangle())
                    }
                    Divider().padding(.leading, 80)
                }
            }

            if hasMore {
                Color.clear
                    .frame(height: 1)
                    .onAppear { loadMore() }
            }

            if isLoading {
                ProgressView().padding()
            }
        }
    }
}

private func groupRoute(_ id: Int, contentType: String?) -> String {
    guard let contentType, !contentType.isEmpty else { return "group_\(id)" }
    return "group_\(id)_\(contentType)"
}

private struct LibraryEmptyState: View {
    let contentType: String?

    private var title: String {
        switch contentType {
        case "comic": return "还没有漫画"
        case "novel": return "还没有小说"
        default: return "还没有作品"
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: contentType == "novel" ? "text.book.closed" : "books.vertical")
                .font(.system(size: 44))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 60)
    }
}

// MARK: - 合集卡片

struct GroupCardView: View {
    let group: ComicGroup
    let serverURL: String

    private var coverImageURL: URL? {
        if let cover = group.coverUrl, !cover.isEmpty {
            return URL(string: cover.hasPrefix("http") ? cover : "\(serverURL)\(cover)")
        }
        if let firstId = group.firstComicId {
            return URL(string: "\(serverURL)/api/comics/\(firstId)/thumbnail")
        }
        return nil
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                if let url = coverImageURL {
                    AuthenticatedImage(url: url)
                } else {
                    Color(uiColor: .systemGray5)
                        .overlay {
                            Image(systemName: "rectangle.stack")
                                .font(.title2)
                                .foregroundStyle(.tertiary)
                        }
                }
            }
            .aspectRatio(3/4, contentMode: .fill)

            VStack(alignment: .leading, spacing: 4) {
                Text(group.name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 4) {
                    Image(systemName: "rectangle.stack.fill")
                    Text("\(group.comicCount ?? 0) 项")
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.88))
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.black.opacity(0.68))

            Text("合集")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.indigo.opacity(0.9))
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .aspectRatio(3/4, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color(uiColor: .separator).opacity(0.35), lineWidth: 0.5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(group.name)
        .accessibilityValue("\(group.comicCount ?? 0) 项")
    }
}

// MARK: - 目录作品卡片（网格）

struct SeriesShelfCardView: View {
    let comic: Comic
    let serverURL: String

    private var coverImageURL: URL? {
        guard let cover = comic.coverUrl, !cover.isEmpty else { return nil }
        return URL(string: cover.hasPrefix("http") ? cover : "\(serverURL)\(cover)")
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                if let url = coverImageURL {
                    AuthenticatedImage(url: url)
                } else {
                    Color(uiColor: .systemGray5)
                        .overlay {
                            Image(systemName: "books.vertical")
                                .font(.title2)
                                .foregroundStyle(.tertiary)
                        }
                }
            }
            .aspectRatio(3/4, contentMode: .fill)

            VStack(alignment: .leading, spacing: 4) {
                Text(comic.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 4) {
                    Text("\(comic.seriesItemCount) 项")
                    Spacer(minLength: 2)
                    if comic.seriesProgress > 0 {
                        Text("\(comic.seriesProgress)%")
                            .monospacedDigit()
                    }
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.88))

                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.2))
                        Capsule()
                            .fill(Color.accentColor)
                            .frame(
                                width: geometry.size.width
                                    * CGFloat(min(max(comic.seriesProgress, 0), 100))
                                    / 100
                            )
                    }
                }
                .frame(height: 3)
                .opacity(comic.seriesProgress > 0 ? 1 : 0)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.black.opacity(0.68))

            Text("目录")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.orange.opacity(0.9))
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if comic.isFavorite {
                Image(systemName: "heart.fill")
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .padding(6)
                    .background(.ultraThinMaterial, in: Circle())
                    .padding(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
        }
        .aspectRatio(3/4, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color(uiColor: .separator).opacity(0.35), lineWidth: 0.5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(comic.title)
        .bookCoverSource(id: "comic-\(comic.id)")
        .accessibilityValue("\(comic.seriesItemCount) 项，进度 \(comic.seriesProgress)%")
    }
}


// MARK: - 目录作品行（列表）

struct SeriesShelfListRowView: View {
    let comic: Comic
    let serverURL: String

    private var coverImageURL: URL? {
        guard let cover = comic.coverUrl, !cover.isEmpty else { return nil }
        return URL(string: cover.hasPrefix("http") ? cover : "\(serverURL)\(cover)")
    }

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let url = coverImageURL {
                    AuthenticatedImage(url: url)
                } else {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(uiColor: .systemGray5))
                        .overlay {
                            Image(systemName: "books.vertical")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                }
            }
            .aspectRatio(contentMode: .fill)
            .frame(width: 56, height: 75)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .bookCoverSource(id: "comic-\(comic.id)")

            VStack(alignment: .leading, spacing: 4) {
                Text(comic.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                let sizeText = comic.fileSize.map { formatFileSize($0) } ?? ""
                Text(
                    "目录作品 · \(comic.seriesItemCount) 项"
                        + (
                            comic.seriesProgress > 0
                                ? " · \(ReadingStatus.progressLabel(progress: comic.seriesProgress, status: comic.seriesProgress >= 100 ? "finished" : "reading"))"
                                : ""
                        )
                        + (sizeText.isEmpty ? "" : " · \(sizeText)")
                )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if (comic.totalReadTime ?? 0) > 0 {
                    Text(formatDuration(comic.totalReadTime ?? 0))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            if comic.isFavorite {
                Image(systemName: "heart.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
    }
}


// MARK: - 合集行（列表）

struct GroupListRowView: View {
    let group: ComicGroup
    let serverURL: String

    private var coverImageURL: URL? {
        if let cover = group.coverUrl, !cover.isEmpty {
            return URL(string: cover.hasPrefix("http") ? cover : "\(serverURL)\(cover)")
        }
        if let firstId = group.firstComicId {
            return URL(string: "\(serverURL)/api/comics/\(firstId)/thumbnail")
        }
        return nil
    }

    var body: some View {
        HStack(spacing: 12) {
            if let url = coverImageURL {
                AuthenticatedImage(url: url)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 56, height: 75)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(uiColor: .systemGray5))
                    .frame(width: 56, height: 75)
                    .overlay {
                        Image(systemName: "rectangle.stack")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(group.name)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text("\(group.comicCount ?? 0) 项")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - 继续阅读 ViewModel

@MainActor
@Observable
final class ContinueReadingViewModel {
    var items: [Comic] = []
    var errorMessage: String?

    private var modelContext: ModelContext?
    private var loadVersion = 0

    func setModelContext(_ context: ModelContext) {
        self.modelContext = context
    }

    func load() async {
        loadVersion += 1
        let version = loadVersion
        let api = APIClient.shared

        // 离线或网络状态未就绪：直接从缓存加载，等待 networkRecovered 后再刷新线上数据。
        guard !api.isOfflineMode, api.isNetworkReachable else {
            await loadFromCache(version: version)
            return
        }

        do {
            let resp = try await api.fetchComics(
                page: 1,
                pageSize: 20,
                sortBy: "lastReadAt",
                sortOrder: "desc"
            )
            guard !Task.isCancelled, version == loadVersion else { return }
            items = resp.comics.filter {
                ($0.lastReadPage > 0 || $0.lastReadAt != nil || $0.readingStatus == "reading")
                    && $0.progress > 0
                    && $0.progress < 100
            }
            errorMessage = nil
        } catch {
            guard !Task.isCancelled,
                  (error as? URLError)?.code != .cancelled,
                  version == loadVersion else {
                return
            }
            AppLogger.log("加载继续阅读失败，使用本地缓存: \(error.localizedDescription)")
            await loadFromCache(version: version)
        }
    }

    /// 离线 fallback：从 SwiftData 缓存 + 本地已下载漫画加载
    private func loadFromCache(version: Int) async {
        let downloadedIds = await Task.detached(priority: .utility) {
            Set(OfflineFileManager.shared.completedDownloads().keys)
        }.value
        guard !Task.isCancelled, version == loadVersion else { return }
        guard let context = modelContext else { return }
        let cached = context.fetchOrLog(FetchDescriptor<CachedComic>(), label: "离线加载继续阅读")

        // 优先显示已下载且有阅读进度的漫画
        let offlineItems = cached
            .filter {
                downloadedIds.contains($0.id)
                    && ($0.lastReadPage > 0 || $0.lastReadAt != nil || $0.readingStatus == "reading")
                    && $0.progress > 0
                    && $0.progress < 100
            }
            .sorted { ($0.lastReadAt ?? .distantPast) > ($1.lastReadAt ?? .distantPast) }
            .map { $0.toComic() }

        if !offlineItems.isEmpty {
            items = offlineItems
            errorMessage = nil
        } else {
            // 没有已下载的在读漫画，显示所有已下载漫画
            let allDownloaded = cached
                .filter { downloadedIds.contains($0.id) }
                .sorted { ($0.lastReadAt ?? $0.cachedAt) > ($1.lastReadAt ?? $1.cachedAt) }
                .map { $0.toComic() }
            items = allDownloaded
            errorMessage = nil
        }
    }
}

// MARK: - 首页猜你喜欢

private struct HomeRecommendationsLoadID: Hashable {
    let selectedLibraryId: String?
    let contentType: String?
    let isOffline: Bool
    let isLoggedIn: Bool
    let networkRecovered: Bool
    let refreshNonce: Int
}

@MainActor
@Observable
final class HomeRecommendationsViewModel {
    var items: [ComicRecommendationItem] = []
    var isLoading = false
    var isShuffling = false
    private var loadVersion = 0

    func load(contentType: String?, shuffle: Bool = false) async {
        loadVersion += 1
        let version = loadVersion

        guard !APIClient.shared.isOfflineMode,
              APIClient.shared.isNetworkReachable,
              APIClient.shared.isLoggedIn else {
            items = []
            isLoading = false
            isShuffling = false
            return
        }

        if shuffle {
            isShuffling = true
        } else {
            isLoading = true
        }
        defer {
            if version == loadVersion {
                isLoading = false
                isShuffling = false
            }
        }

        do {
            let fetched = try await APIClient.shared.fetchRecommendations(
                limit: 12,
                excludeRead: false,
                contentType: contentType,
                shuffle: shuffle
            )
            guard !Task.isCancelled, version == loadVersion else { return }
            items = fetched
        } catch {
            guard !Task.isCancelled,
                  (error as? URLError)?.code != .cancelled,
                  version == loadVersion else {
                return
            }
            if !shuffle {
                items = []
            }
        }
    }
}

private struct HomeRecommendationsSection: View {
    let items: [ComicRecommendationItem]
    let isShuffling: Bool
    let onShuffle: () -> Void
    @Environment(APIClient.self) private var api

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(.tint)
                    Text("猜你喜欢")
                        .font(.title3.weight(.bold))
                }

                Spacer()

                Button(action: onShuffle) {
                    HStack(spacing: 4) {
                        if isShuffling {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.caption)
                        }
                        Text("换一批")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isShuffling)
                .accessibilityLabel("换一批推荐")
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(items) { item in
                        NavigationLink(
                            value: ComicDetailRoute(preview: ComicDetailPreview(recommendation: item))
                        ) {
                            VStack(alignment: .leading, spacing: 6) {
                                AuthenticatedImage(
                                    serverURL: api.serverURL,
                                    comicId: item.id,
                                    thumbnail: true
                                )
                                .aspectRatio(3 / 4, contentMode: .fill)
                                .frame(width: 110, height: 148)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(alignment: .topLeading) {
                                    Text(item.isNovel ? "小说" : "漫画")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(item.isNovel ? Color.blue.opacity(0.88) : Color.green.opacity(0.88))
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                        .padding(5)
                                }
                                .bookCoverSource(id: "comic-\(item.id)")

                                Text(item.title)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)

                                if let reason = item.displayReason {
                                    Text(reason)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .frame(width: 110, alignment: .topLeading)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.bottom, 16)
    }
}
