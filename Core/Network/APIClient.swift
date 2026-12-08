import CryptoKit
import Foundation
import SwiftUI
import SwiftData
import Network
import UIKit

// MARK: - 统一网络层

@MainActor
@Observable
final class APIClient: ReaderWarmupClient {
    static let shared = APIClient()

    /// 服务器身份始终使用主线路；serverURL 是当前实际发出请求的线路。
    private(set) var primaryServerURL: String
    private(set) var backupServerURL: String?
    private(set) var routeMode: ServerRouteMode
    private(set) var serverURL: String
    private(set) var routeVerification: ServerRouteVerification
    private(set) var routeVerificationMessage: String?
    private(set) var routeLatencies: [String: ServerRouteLatency] = [:]
    private(set) var routeLatenciesMeasuredAt: Date?
    private(set) var isMeasuringRouteLatencies = false
    private(set) var hasConfiguredAPIKey: Bool
    @ObservationIgnored private var apiKey: String?
    @ObservationIgnored private var cookiePreferredRoutes: Set<String>
    @ObservationIgnored private var routeIdentityCache: ServerRouteIdentityCache
    @ObservationIgnored private var routeSelectionHandle: RouteSelectionHandle?
    @ObservationIgnored private var routeSelectionID = UUID()
    @ObservationIgnored private var lastRouteSwitch: ContinuousClock.Instant?
    @ObservationIgnored private var siteIconLoadTask: Task<Void, Never>?
    @ObservationIgnored private var pendingActivitySyncTask: Task<Void, Never>?
    var isLoggedIn: Bool = false
    var currentUser: AuthUser?
    /// 服务端 AI 配置状态（从 /api/ai/status 获取；旧版服务端 404 时保持 nil）
    private(set) var aiStatus: AIStatusResponse?
    /// 服务端神经 TTS 配置状态（从 /api/tts/status 获取；旧版服务端 404 时保持 nil）
    private(set) var ttsStatus: TTSStatusResponse?
    /// 断网离线模式：有历史登录记录但服务器不可达
    var isOfflineMode: Bool = false
    /// 网络是否可用（NWPathMonitor 实时更新，初始 false 阻止未检测到状态前的请求）
    private(set) var isNetworkReachable: Bool = false

    /// 当前账号与服务端是否满足使用云端 AI 辅助阅读的条件
    var isAIAvailable: Bool {
        !isOfflineMode
            && isNetworkReachable
            && isLoggedIn
            && (aiStatus?.cloudAI.configured == true)
            && (currentUser?.isAdmin == true || currentUser?.aiEnabled == true)
    }

    /// 当前账号与服务端是否满足使用在线 Neural TTS 听书的条件
    var isTTSAvailable: Bool {
        !isOfflineMode
            && isNetworkReachable
            && isLoggedIn
            && (ttsStatus?.enabled == true)
            && (ttsStatus?.canUse == true)
    }
    /// 网络恢复标记（用于通知 UI 刷新）
    var networkRecovered: Bool = false
    /// 服务器站点名称（从 /api/site-settings 获取，按服务器身份缓存）
    var siteName: String {
        get { UserDefaults.standard.string(forKey: "siteName_\(primaryServerURL)") ?? "" }
        set {
            UserDefaults.standard.set(newValue, forKey: "siteName_\(primaryServerURL)")
            siteBrandingRevision += 1
        }
    }
    /// 离线可用的本地站点图标数据（按 primaryServerURL 隔离存储）
    private(set) var siteIconData: Data?
    /// 缓存解码后的站点图标实例（避免视图 body 重复解码 Data）
    private(set) var siteIconImage: UIImage?

    private func applySiteIcon(data: Data?, image: UIImage?, bumpRevision: Bool = false) {
        siteIconData = data
        siteIconImage = image
        if bumpRevision {
            siteBrandingRevision += 1
        }
    }
    /// 站点品牌刷新版本号（用于在名称/图标刷新时触发视图更新）
    private(set) var siteBrandingRevision: Int = 0
    /// 站点图标 URL（固定端点 /api/site-settings/icon）
    var siteIconURL: URL? {
        guard !serverURL.isEmpty else { return nil }
        return URL(string: "\(serverURL)/api/site-settings/icon")
    }
    /// 内容删除/变更递增版本号（触发书架刷新）
    var contentMutationRevision: Int = 0
    /// 详情页点击 Tag 联动书架的激活筛选标签
    var activeTagFilter: String?
    /// Tag 筛选跳转修订号（用于通知 Tab 切回书架）
    var tagFilterNavigationRevision: Int = 0

    func activateTagFilter(_ tagName: String) {
        let trimmed = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        activeTagFilter = trimmed
        tagFilterNavigationRevision += 1
    }

    func clearTagFilter() {
        activeTagFilter = nil
    }

    /// 用户可访问的书库列表
    var accessibleLibraries: [Library] = [] {
        didSet {
            let enabled = accessibleLibraries.filter(\.enabled)
            enabledAccessibleLibraries = enabled
            let target = enabled.isEmpty ? accessibleLibraries : enabled
            totalLogicalCount = target.isEmpty ? nil : target.reduce(0) { $0 + $1.logicalCount }
        }
    }
    /// 已启用的可访问书库（预先过滤以供 ForEach 直接遍历）
    private(set) var enabledAccessibleLibraries: [Library] = []
    /// 全部书库汇总的逻辑作品数
    private(set) var totalLogicalCount: Int?
    /// 当前选中的书库 ID（nil = 全部）
    var selectedLibraryId: String? {
        didSet { UserDefaults.standard.set(selectedLibraryId, forKey: "selectedLibraryId") }
    }
    /// 当前选中书库名称（nil 时返回"全部书库"）
    var selectedLibraryName: String {
        guard let id = selectedLibraryId,
              let lib = accessibleLibraries.first(where: { $0.id == id }) else {
            return "全部书库"
        }
        return lib.name
    }
    /// 当前选中书库类型图标（nil 时返回 grid 图标）
    var selectedLibraryIcon: String {
        guard let id = selectedLibraryId,
              let lib = accessibleLibraries.first(where: { $0.id == id }) else {
            return "square.grid.2x2"
        }
        return libraryIcon(for: lib.type)
    }
    /// 当前选中书库的逻辑作品数（"全部书库"时汇总已启用书库的 logicalCount）
    var selectedLibraryLogicalCount: Int? {
        guard !accessibleLibraries.isEmpty else { return nil }
        if let id = selectedLibraryId,
           let lib = accessibleLibraries.first(where: { $0.id == id }) {
            return lib.logicalCount
        }
        return totalLogicalCount
    }
    /// 当前用于目录分类导航的单一活跃书库（显式选中或唯一可访问书库）
    var activeDirectoryLibrary: Library? {
        if let id = selectedLibraryId {
            return accessibleLibraries.first(where: { $0.id == id })
        }
        if enabledAccessibleLibraries.count == 1 {
            return enabledAccessibleLibraries.first
        }
        return accessibleLibraries.count == 1 ? accessibleLibraries.first : nil
    }
    /// 书库类型对应图标
    func libraryIcon(for type: String) -> String {
        switch type {
        case "comic": return "photo.stack"
        case "novel": return "text.book.closed"
        default: return "rectangle.stack"
        }
    }

    @ObservationIgnored private var session: URLSession
    private let cookieStorage = HTTPCookieStorage.shared
    private let pathMonitor = NWPathMonitor()
    @ObservationIgnored private var recoveryMonitorStarted = false

    private init() {
        let defaults = UserDefaults.standard
        let primary = Self.normalizedServerURL(
            defaults.string(forKey: UserDefaultsKey.serverURL) ?? ""
        ) ?? ""
        let backup = defaults.string(forKey: UserDefaultsKey.backupServerURL)
            .flatMap(Self.normalizedServerURL)
        let storedMode = defaults.string(forKey: UserDefaultsKey.serverRouteMode)
            .flatMap(ServerRouteMode.init(rawValue:)) ?? .automatic
        let effectiveMode: ServerRouteMode = backup == nil && storedMode == .backup
            ? .automatic
            : storedMode
        let storedActive = defaults.string(
            forKey: UserDefaultsKey.activeServerRoute(for: primary)
        )
        let allowedRoutes = [primary, backup].compactMap { $0 }
        let identityCache = ServerRouteIdentityCache(
            data: defaults.data(forKey: UserDefaultsKey.serverRouteIdentities)
        )

        self.primaryServerURL = primary
        self.backupServerURL = backup
        self.routeMode = effectiveMode
        self.routeIdentityCache = identityCache
        self.routeVerification = backup.map {
            identityCache.status(primaryURL: primary, backupURL: $0)
        } ?? .notConfigured
        let storedAPIKey = KeychainHelper.readAPIKey(for: primary)
        self.apiKey = storedAPIKey
        self.hasConfiguredAPIKey = storedAPIKey != nil
        self.cookiePreferredRoutes = Set(
            defaults.stringArray(
                forKey: UserDefaultsKey.cookiePreferredRoutes(for: primary)
            ) ?? []
        )
        switch effectiveMode {
        case .primary:
            self.serverURL = primary
        case .backup:
            self.serverURL = backup ?? primary
        case .automatic:
            self.serverURL = storedActive.flatMap { allowedRoutes.contains($0) ? $0 : nil } ?? primary
        }

        let config = URLSessionConfiguration.default
        config.httpCookieStorage = cookieStorage
        config.httpCookieAcceptPolicy = .always
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 120
        self.session = URLSession(configuration: config)
        self.selectedLibraryId = UserDefaults.standard.string(forKey: "selectedLibraryId")
        self.siteIconData = nil
        self.siteIconImage = nil
        loadCachedSiteIconAsync(for: primary)

        guard !serverURL.isEmpty else { return }

        // 即时恢复登录态，避免闪现登录页（RootRouter 依赖 isLoggedIn）
        if hasLocalAuthentication {
            isLoggedIn = true
        }

        startNetworkRecovery()
    }

    // MARK: - Server

    func setServerURL(_ url: String) {
        configureServerRoutes(
            primaryURL: url,
            backupURL: nil,
            mode: .automatic
        )
    }

    func configureServerRoutes(
        primaryURL: String,
        backupURL: String?,
        mode: ServerRouteMode
    ) {
        guard let primary = Self.normalizedServerURL(primaryURL) else { return }
        let normalizedBackup = backupURL
            .flatMap(Self.normalizedServerURL)
            .flatMap { $0 == primary ? nil : $0 }
        let effectiveMode: ServerRouteMode = normalizedBackup == nil && mode == .backup
            ? .automatic
            : mode
        let isSameProfile = primaryServerURL == primary
        let oldActiveURL = serverURL
        let storedActive = UserDefaults.standard.string(
            forKey: UserDefaultsKey.activeServerRoute(for: primary)
        )
        let allowedRoutes = [primary, normalizedBackup].compactMap { $0 }
        let automaticRoute = [isSameProfile ? oldActiveURL : nil, storedActive, primary]
            .compactMap { $0 }
            .first(where: allowedRoutes.contains) ?? primary
        let targetURL: String
        switch effectiveMode {
        case .automatic: targetURL = automaticRoute
        case .primary: targetURL = primary
        case .backup: targetURL = normalizedBackup ?? primary
        }

        cancelRouteSelection()
        routeLatencies = [:]
        routeLatenciesMeasuredAt = nil
        primaryServerURL = primary
        backupServerURL = normalizedBackup
        routeMode = effectiveMode
        routeVerification = normalizedBackup.map {
            routeIdentityCache.status(primaryURL: primary, backupURL: $0)
        } ?? .notConfigured
        routeVerificationMessage = nil
        apiKey = KeychainHelper.readAPIKey(for: primary)
        hasConfiguredAPIKey = apiKey != nil
        cookiePreferredRoutes = Set(
            UserDefaults.standard.stringArray(
                forKey: UserDefaultsKey.cookiePreferredRoutes(for: primary)
            ) ?? []
        ).intersection(allowedRoutes)
        UserDefaults.standard.set(primary, forKey: UserDefaultsKey.serverURL)
        UserDefaults.standard.set(normalizedBackup, forKey: UserDefaultsKey.backupServerURL)
        UserDefaults.standard.set(effectiveMode.rawValue, forKey: UserDefaultsKey.serverRouteMode)
        if !isSameProfile {
            aiStatus = nil
            ttsStatus = nil
            applySiteIcon(data: nil, image: nil)
            loadCachedSiteIconAsync(for: primary)
        } else if siteIconData == nil {
            loadCachedSiteIconAsync(for: primary)
        }
        siteBrandingRevision += 1
        activateRoute(targetURL, copyAuthentication: isSameProfile)
        lastRouteSwitch = nil
    }

    func matchesServerProfile(_ primaryURL: String) -> Bool {
        Self.normalizedServerURL(primaryURL) == primaryServerURL
    }

    /// 主线路地址变更前迁移客户端本地认证状态，不修改服务端。
    func preparePrimaryRouteChange(from oldURL: String, to newURL: String) {
        guard let oldPrimary = Self.normalizedServerURL(oldURL),
              let newPrimary = Self.normalizedServerURL(newURL),
              oldPrimary != newPrimary else {
            return
        }
        copySessionCookie(from: oldPrimary, to: newPrimary)
        let defaults = UserDefaults.standard
        let oldLoginKey = "hasLoggedInBefore_\(oldPrimary)"
        if defaults.bool(forKey: oldLoginKey) {
            defaults.set(true, forKey: "hasLoggedInBefore_\(newPrimary)")
        }
        if let siteName = defaults.string(forKey: "siteName_\(oldPrimary)") {
            defaults.set(siteName, forKey: "siteName_\(newPrimary)")
        }
        Self.migrateCachedSiteIcon(from: oldPrimary, to: newPrimary)
    }

    var isUsingBackupRoute: Bool {
        guard let backupServerURL else { return false }
        return serverURL == backupServerURL
    }

    var activeRouteTitle: String {
        isUsingBackupRoute ? "备用线路" : "主线路"
    }

    var activeRouteIsLocal: Bool {
        ServerRouteSelector.isLocalURL(serverURL)
    }

    var activeAuthenticationTitle: String {
        if hasConfiguredAPIKey, !cookiePreferredRoutes.contains(serverURL) {
            return "API Key"
        }
        return "Cookie"
    }

    @discardableResult
    func setAPIKey(_ value: String?, for serverPrimaryURL: String) -> Bool {
        guard let normalizedURL = Self.normalizedServerURL(serverPrimaryURL) else {
            return false
        }
        let trimmedKey = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        let success: Bool
        if let trimmedKey, !trimmedKey.isEmpty {
            success = KeychainHelper.saveAPIKey(trimmedKey, for: normalizedURL)
        } else {
            success = KeychainHelper.deleteAPIKey(for: normalizedURL)
        }
        guard success else { return false }
        if normalizedURL == primaryServerURL {
            apiKey = trimmedKey.flatMap { $0.isEmpty ? nil : $0 }
            hasConfiguredAPIKey = apiKey != nil
        }
        return true
    }

    func testAPIKey(_ value: String, serverURL: String) async throws -> AuthUser {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.hasPrefix("nwr_"),
              let baseURL = Self.normalizedServerURL(serverURL),
              let url = URL(string: "\(baseURL)/api/auth/me") else {
            throw APIError.invalidAPIKey
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw APIError.networkError
        }
        if http.statusCode == 401 {
            throw APIError.invalidAPIKey
        }
        if !(200..<300).contains(http.statusCode) {
            let message = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw APIError.serverError(http.statusCode, message)
        }
        let auth: AuthMeResponse = try await decode(AuthMeResponse.self, from: data)
        guard let user = auth.user else { throw APIError.invalidAPIKey }
        return user
    }

    private static func normalizedServerURL(_ value: String) -> String? {
        let trimmed = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let parsed = URL(string: trimmed),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = parsed.host,
              !host.isEmpty,
              parsed.user == nil else {
            return nil
        }
        return trimmed
    }

    /// 手动设置网络可达状态（首次配置服务器时使用）
    func setNetworkReachable(_ reachable: Bool) {
        isNetworkReachable = reachable
    }

    /// 获取服务器站点名称与 Logo 并按主线路隔离持久化（在线时始终刷新以感知服务端修改）
    func fetchSiteSettings() async {
        guard !serverURL.isEmpty, isNetworkReachable else { return }
        let targetPrimary = primaryServerURL
        let previousCachedName = UserDefaults.standard.string(forKey: "siteName_\(targetPrimary)") ?? ""

        do {
            let resp: SiteSettingsResponse = try await get("/api/site-settings")
            guard targetPrimary == primaryServerURL else { return }
            let nextName = (resp.siteName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if nextName != previousCachedName {
                UserDefaults.standard.set(nextName, forKey: "siteName_\(targetPrimary)")
                siteBrandingRevision += 1
            }
        } catch {
            // 静默保留本地缓存名称
        }

        await refreshSiteIconCache(for: targetPrimary)
    }

    private func loadCachedSiteIconAsync(for primaryURL: String) {
        siteIconLoadTask?.cancel()
        guard !primaryURL.isEmpty else {
            siteIconLoadTask = nil
            applySiteIcon(data: nil, image: nil)
            return
        }
        siteIconLoadTask = Task { @MainActor [weak self] in
            let loaded = await Task.detached(priority: .utility) {
                Self.readCachedSiteIcon(for: primaryURL)
            }.value
            guard let self, !Task.isCancelled, self.primaryServerURL == primaryURL else { return }
            self.siteIconLoadTask = nil
            if let loaded {
                if self.siteIconData != loaded.data || self.siteIconImage == nil {
                    self.applySiteIcon(data: loaded.data, image: loaded.image, bumpRevision: true)
                }
            } else if self.siteIconData != nil || self.siteIconImage != nil {
                self.applySiteIcon(data: nil, image: nil, bumpRevision: true)
            }
        }
    }

    private func refreshSiteIconCache(for targetPrimary: String) async {
        guard !serverURL.isEmpty, isNetworkReachable, !targetPrimary.isEmpty else { return }
        do {
            let (data, response) = try await performTransportRequest(allowsFailover: true) { baseURL in
                guard let url = URL(string: "\(baseURL)/api/site-settings/icon") else {
                    throw APIError.invalidURL
                }
                var request = URLRequest(url: url)
                request.timeoutInterval = 5
                request.cachePolicy = .reloadIgnoringLocalCacheData
                request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
                return request
            }
            guard let http = response as? HTTPURLResponse,
                  targetPrimary == primaryServerURL else {
                return
            }

            if http.statusCode == 404 {
                Task.detached(priority: .utility) {
                    Self.removeCachedSiteIcon(for: targetPrimary)
                }
                if siteIconData != nil || siteIconImage != nil {
                    applySiteIcon(data: nil, image: nil, bumpRevision: true)
                }
                return
            }

            guard (200..<300).contains(http.statusCode),
                  !data.isEmpty,
                  data.count <= 2 * 1024 * 1024 else {
                return
            }

            if siteIconData == data, siteIconImage != nil {
                return
            }

            let decoded = await Task.detached(priority: .utility) {
                UIImage(data: data)
            }.value
            guard let decoded, targetPrimary == primaryServerURL else { return }

            applySiteIcon(data: data, image: decoded, bumpRevision: true)
            Task.detached(priority: .utility) {
                Self.writeCachedSiteIcon(data, for: targetPrimary)
            }
        } catch {
            // 静默保留本地离线图标缓存
        }
    }

    private nonisolated static func siteBrandingDirectory(for primaryURL: String) -> URL? {
        let trimmed = primaryURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let supportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let digest = SHA256.hash(data: Data(trimmed.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return supportDir
            .appendingPathComponent("ServerBranding", isDirectory: true)
            .appendingPathComponent(digest, isDirectory: true)
    }

    private nonisolated static func siteIconFileURL(for primaryURL: String) -> URL? {
        siteBrandingDirectory(for: primaryURL)?.appendingPathComponent("icon.bin", isDirectory: false)
    }

    private nonisolated static func readCachedSiteIcon(for primaryURL: String) -> (data: Data, image: UIImage)? {
        guard let url = siteIconFileURL(for: primaryURL),
              let data = try? Data(contentsOf: url),
              !data.isEmpty,
              let image = UIImage(data: data) else {
            return nil
        }
        return (data, image)
    }

    private nonisolated static func writeCachedSiteIcon(_ data: Data, for primaryURL: String) {
        guard let dir = siteBrandingDirectory(for: primaryURL),
              let fileURL = siteIconFileURL(for: primaryURL) else {
            return
        }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            AppLogger.error("保存站点图标缓存失败: \(error.localizedDescription)")
        }
    }

    private nonisolated static func removeCachedSiteIcon(for primaryURL: String) {
        guard let fileURL = siteIconFileURL(for: primaryURL) else { return }
        try? FileManager.default.removeItem(at: fileURL)
    }

    private nonisolated static func migrateCachedSiteIcon(from oldPrimary: String, to newPrimary: String) {
        guard let oldURL = siteIconFileURL(for: oldPrimary),
              let data = try? Data(contentsOf: oldURL),
              !data.isEmpty else { return }
        writeCachedSiteIcon(data, for: newPrimary)
    }

    func testConnection(_ url: String) async -> Bool {
        guard let trimmed = Self.normalizedServerURL(url) else { return false }
        let probeSession = self.session
        return await ServerRouteProbe.measure(trimmed, session: probeSession).milliseconds != nil
    }

    /// 使用同一份现有凭据比较两条线路返回的用户与书库身份。
    func verifyServerPair(
        primaryURL: String,
        backupURL: String,
        apiKeyOverride: String? = nil
    ) async -> ServerRouteVerification {
        await verifyServerPairReport(
            primaryURL: primaryURL, backupURL: backupURL, apiKeyOverride: apiKeyOverride
        ).status
    }

    func verifyServerPairReport(
        primaryURL: String,
        backupURL: String,
        apiKeyOverride: String? = nil
    ) async -> ServerRouteVerificationReport {
        guard let primary = Self.normalizedServerURL(primaryURL),
              let backup = Self.normalizedServerURL(backupURL),
              primary != backup else {
            return ServerRouteVerificationReport(status: .notConfigured)
        }

        let credentials = routeVerificationCredentials(
            primaryURL: primary,
            backupURL: backup,
            apiKeyOverride: apiKeyOverride
        )
        guard !credentials.isEmpty else {
            return ServerRouteVerificationReport(status: .authenticationRequired)
        }

        async let primaryFingerprint = fetchServerFingerprint(
            from: primary,
            credentials: credentials
        )
        async let backupFingerprint = fetchServerFingerprint(
            from: backup,
            credentials: credentials
        )
        let (primaryResult, backupResult) = await (
            primaryFingerprint,
            backupFingerprint
        )
        let messages = [
            primaryResult.failureMessage.map { String(localized: "主线路：\($0)") },
            backupResult.failureMessage.map { String(localized: "备用线路：\($0)") },
        ].compactMap { $0 }

        switch (primaryResult, backupResult) {
        case let (.success(primarySnapshot), .success(backupSnapshot)):
            guard primarySnapshot.fingerprint == backupSnapshot.fingerprint else {
                recordRouteIdentity(.mismatch, primaryURL: primary, backupURL: backup)
                return ServerRouteVerificationReport(status: .mismatch)
            }
            updateRouteAuthenticationPreferences(
                primaryURL: primary,
                backupURL: backup,
                primaryUsesCookie: primarySnapshot.usesCookie,
                backupUsesCookie: backupSnapshot.usesCookie
            )
            recordRouteIdentity(.verified, primaryURL: primary, backupURL: backup)
            return ServerRouteVerificationReport(status: .verified)
        case (.authenticationFailed, _), (_, .authenticationFailed):
            return ServerRouteVerificationReport(status: .authenticationFailed, messages: messages)
        case (.unavailable, _), (_, .unavailable):
            return ServerRouteVerificationReport(status: .unavailable, messages: messages)
        case (.unreachable, _), (_, .unreachable):
            return routeIdentityCache.resolving(
                ServerRouteVerificationReport(status: .deferred, messages: messages),
                primaryURL: primary, backupURL: backup
            )
        }
    }

    private func recordRouteIdentity(
        _ status: ServerRouteVerification, primaryURL: String, backupURL: String
    ) {
        routeIdentityCache.record(status, primaryURL: primaryURL, backupURL: backupURL)
        UserDefaults.standard.set(routeIdentityCache.data, forKey: UserDefaultsKey.serverRouteIdentities)
    }

    @discardableResult
    func refreshRouteVerification() async -> ServerRouteVerification {
        guard let backupServerURL else {
            routeVerification = .notConfigured
            routeVerificationMessage = nil
            return .notConfigured
        }
        let primaryURL = primaryServerURL
        routeVerification = .checking
        routeVerificationMessage = nil
        let report = await verifyServerPairReport(
            primaryURL: primaryURL,
            backupURL: backupServerURL
        )
        if primaryServerURL == primaryURL, self.backupServerURL == backupServerURL {
            routeVerification = report.status
            routeVerificationMessage = report.message
        }
        return report.status
    }

    private func routeVerificationCredentials(
        primaryURL: String,
        backupURL: String,
        apiKeyOverride: String?
    ) -> [ServerRouteCredential] {
        var credentials: [ServerRouteCredential] = []
        let candidateKey: String?
        if let apiKeyOverride {
            let trimmed = apiKeyOverride.trimmingCharacters(in: .whitespacesAndNewlines)
            candidateKey = trimmed.isEmpty ? nil : trimmed
        } else {
            candidateKey = primaryURL == primaryServerURL ? self.apiKey : KeychainHelper.readAPIKey(for: primaryURL)
        }
        if let candidateKey {
            credentials.append(.bearer(candidateKey))
        }

        for source in [primaryURL, backupURL] {
            guard let url = URL(string: source) else { continue }
            let sessionCookies = (cookieStorage.cookies(for: url) ?? [])
                .filter { $0.name == "nowen_session" }
            guard !sessionCookies.isEmpty,
                  let cookieHeader = HTTPCookie.requestHeaderFields(
                    with: sessionCookies
                  )["Cookie"] else {
                continue
            }
            credentials.append(.cookie(cookieHeader))
            break
        }
        return credentials
    }

    private func fetchServerFingerprint(
        from baseURL: String,
        credentials: [ServerRouteCredential]
    ) async -> ServerFingerprintResult {
        var authenticationMessage = String(localized: "现有凭据无法通过认证")
        for credential in credentials {
            let result = await fetchServerFingerprint(
                from: baseURL,
                credential: credential
            )
            switch result {
            case .success:
                return result
            case .authenticationFailed(let message):
                authenticationMessage = message
                continue
            case .unavailable, .unreachable:
                return result
            }
        }
        return .authenticationFailed(authenticationMessage)
    }

    private func fetchServerFingerprint(
        from baseURL: String,
        credential: ServerRouteCredential
    ) async -> ServerFingerprintResult {
        guard let authURL = URL(string: "\(baseURL)/api/auth/me"),
              let librariesURL = URL(string: "\(baseURL)/api/libraries/accessible") else {
            return .unavailable(String(localized: "服务器地址无效"))
        }

        async let authRequest = fetchVerificationData(
            from: authURL,
            credential: credential
        )
        async let librariesRequest = fetchVerificationData(
            from: librariesURL,
            credential: credential
        )
        let (authResult, librariesResult) = await (authRequest, librariesRequest)

        switch (authResult, librariesResult) {
        case (.authenticationFailed(let message), _), (_, .authenticationFailed(let message)):
            return .authenticationFailed(message)
        case let (.success(authData), .success(librariesData)):
            do {
                guard let fingerprint = try ServerRouteFingerprint.decode(
                    authData: authData, librariesData: librariesData
                ) else {
                    AppLogger.log("线路验证认证失败: \(baseURL) 未返回登录用户")
                    return .authenticationFailed(String(localized: "/api/auth/me：未返回登录用户"))
                }
                return .success(AuthenticatedServerRouteFingerprint(
                    fingerprint: fingerprint,
                    usesCookie: credential.usesCookie
                ))
            } catch let error as ServerRouteResponseError {
                AppLogger.error("线路验证响应解析失败: \(baseURL) \(error.message)")
                return .unavailable(error.message)
            } catch {
                AppLogger.error("线路验证响应解析失败: \(baseURL) \(error.localizedDescription)")
                return .unavailable(String(localized: "响应格式不兼容"))
            }
        case (.unavailable(let message), _), (_, .unavailable(let message)):
            return .unavailable(message)
        case (.unreachable(let message), _), (_, .unreachable(let message)):
            return .unreachable(message)
        }
    }

    private func fetchVerificationData(
        from url: URL,
        credential: ServerRouteCredential
    ) async -> VerificationDataResult {
        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        switch credential {
        case .bearer(let key):
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .cookie(let value):
            request.setValue(value, forHTTPHeaderField: "Cookie")
        }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                AppLogger.log("线路验证失败: \(url.host ?? url.absoluteString) 未返回 HTTP 响应")
                return .unavailable("\(verificationEndpointDescription(url))：未返回 HTTP 响应")
            }
            switch http.statusCode {
            case 200..<300:
                return .success(data)
            case 401, 403:
                AppLogger.log(
                    "线路验证认证失败: \(verificationEndpointDescription(url)) "
                        + "HTTP \(http.statusCode)\(verificationErrorSummary(data))"
                )
                return .authenticationFailed(
                    "\(verificationEndpointDescription(url))：\(ServerRouteDiagnostics.httpReason(http.statusCode))"
                )
            default:
                AppLogger.log(
                    "线路验证失败: \(verificationEndpointDescription(url)) "
                        + "HTTP \(http.statusCode)\(verificationErrorSummary(data))"
                )
                return .unavailable(
                    "\(verificationEndpointDescription(url))：\(ServerRouteDiagnostics.httpReason(http.statusCode))"
                )
            }
        } catch {
            AppLogger.log(
                "线路验证连接失败: \(verificationEndpointDescription(url)) "
                    + error.localizedDescription
            )
            let message = "\(verificationEndpointDescription(url))：\(error.localizedDescription)"
            return ServerRouteDiagnostics.isConnectionUnavailable(error)
                ? .unreachable(message)
                : .unavailable(message)
        }
    }

    private func verificationEndpointDescription(_ url: URL) -> String {
        let host = url.port.map { "\(url.host ?? "未知主机"):\($0)" }
            ?? url.host
            ?? url.absoluteString
        return "\(host)\(url.path)"
    }

    private func verificationErrorSummary(_ data: Data) -> String {
        guard !data.isEmpty,
              let text = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return ""
        }
        return ": \(text.prefix(160))"
    }

    private func updateRouteAuthenticationPreferences(
        primaryURL: String,
        backupURL: String,
        primaryUsesCookie: Bool,
        backupUsesCookie: Bool
    ) {
        let defaultsKey = UserDefaultsKey.cookiePreferredRoutes(for: primaryURL)
        var preferences = Set(
            UserDefaults.standard.stringArray(forKey: defaultsKey) ?? []
        )
        if primaryUsesCookie {
            preferences.insert(primaryURL)
            copySessionCookieIfNeeded(to: primaryURL, candidates: [primaryURL, backupURL])
        } else {
            preferences.remove(primaryURL)
        }
        if backupUsesCookie {
            preferences.insert(backupURL)
            copySessionCookieIfNeeded(to: backupURL, candidates: [primaryURL, backupURL])
        } else {
            preferences.remove(backupURL)
        }
        UserDefaults.standard.set(Array(preferences).sorted(), forKey: defaultsKey)
        if primaryURL == primaryServerURL {
            cookiePreferredRoutes = preferences
        }
        if primaryUsesCookie || backupUsesCookie {
            AppLogger.log("部分线路不接受 API Key，已自动改用 Cookie 认证")
        }
    }

    private func copySessionCookieIfNeeded(
        to destinationURL: String,
        candidates: [String]
    ) {
        guard let destination = URL(string: destinationURL) else { return }
        let hasCookie = (cookieStorage.cookies(for: destination) ?? [])
            .contains { $0.name == "nowen_session" }
        guard !hasCookie else { return }
        for sourceURL in candidates where sourceURL != destinationURL {
            guard let source = URL(string: sourceURL),
                  (cookieStorage.cookies(for: source) ?? [])
                    .contains(where: { $0.name == "nowen_session" }) else {
                continue
            }
            copySessionCookie(from: sourceURL, to: destinationURL)
            return
        }
    }

    private final class RouteSelectionHandle: @unchecked Sendable {
        let id: UUID
        let task: Task<ServerRouteSelection, Never>
        private let lock = NSLock()
        private var activeWaiterIDs: Set<UUID> = []

        init(id: UUID, task: Task<ServerRouteSelection, Never>) {
            self.id = id
            self.task = task
        }

        func registerWaiter(_ waiterID: UUID) {
            lock.withLock { _ = activeWaiterIDs.insert(waiterID) }
        }

        func unregisterWaiter(_ waiterID: UUID, cancelIfEmpty: Bool) {
            let shouldCancel: Bool = lock.withLock {
                guard activeWaiterIDs.remove(waiterID) != nil else { return false }
                return cancelIfEmpty && activeWaiterIDs.isEmpty
            }
            if shouldCancel {
                task.cancel()
            }
        }

        func cancel() {
            task.cancel()
        }
    }

    /// 自动模式并发测速，身份一致时选择明显更快的线路；手动模式只更新测速结果。
    @discardableResult
    func selectReachableRoute() async -> Bool {
        guard !Task.isCancelled else { return false }
        let primaryURL = primaryServerURL
        let backupURL = backupServerURL
        let mode = routeMode
        let selectionID: UUID
        let handle: RouteSelectionHandle
        if let pendingHandle = routeSelectionHandle {
            selectionID = routeSelectionID
            handle = pendingHandle
        } else {
            selectionID = UUID()
            routeSelectionID = selectionID
            let currentURL = serverURL
            let verification = routeVerification
            let probeSession = self.session
            let allowsLatencySwitch = lastRouteSwitch.map {
                $0.duration(to: .now) >= ServerRouteSelector.reevaluationInterval
            } ?? true
            let task = Task { @MainActor [self] in
                switch mode {
                case .automatic:
                    return await ServerRouteSelector.selectAutomaticRoute(
                        primaryURL: primaryURL, backupURL: backupURL, currentURL: currentURL,
                        verification: verification, allowsLatencySwitch: allowsLatencySwitch,
                        measureLatency: { await ServerRouteProbe.measure($0, session: probeSession) },
                        verifyPair: {
                            guard self.routeSelectionID == selectionID, !Task.isCancelled else {
                                return .unverified
                            }
                            return await self.refreshRouteVerification()
                        }
                    )
                case .primary, .backup:
                    let latencies = await ServerRouteSelector.measureRoutes(
                        primaryURL: primaryURL, backupURL: backupURL,
                        measureLatency: { await ServerRouteProbe.measure($0, session: probeSession) }
                    )
                    let target = mode == .primary ? primaryURL : backupURL
                    return ServerRouteSelection(
                        selectedURL: target.flatMap { latencies[$0]?.milliseconds == nil ? nil : $0 },
                        latencies: latencies
                    )
                }
            }
            handle = RouteSelectionHandle(id: selectionID, task: task)
            routeSelectionHandle = handle
            isMeasuringRouteLatencies = true
        }

        let waiterID = UUID()
        handle.registerWaiter(waiterID)
        let result = await withTaskCancellationHandler {
            defer { handle.unregisterWaiter(waiterID, cancelIfEmpty: false) }
            return await handle.task.value
        } onCancel: {
            handle.unregisterWaiter(waiterID, cancelIfEmpty: true)
        }

        if Task.isCancelled || handle.task.isCancelled {
            if routeSelectionID == selectionID && handle.task.isCancelled {
                routeSelectionHandle = nil
                isMeasuringRouteLatencies = false
            }
            return false
        }

        // 同一配置的并发请求共享测速；旧配置、断网前或故障切换前的结果不可覆盖新状态。
        guard routeSelectionID == selectionID,
              primaryServerURL == primaryURL, backupServerURL == backupURL, routeMode == mode else {
            return isNetworkReachable
        }
        routeSelectionHandle = nil
        isMeasuringRouteLatencies = false
        routeLatencies = result.latencies
        routeLatenciesMeasuredAt = Date()
        // 测速期间手动验证若发现身份不一致，不能应用较早的已验证快照。
        let selectedURL: String?
        if mode == .automatic, routeVerification == .mismatch {
            selectedURL = result.latencies[primaryURL]?.milliseconds == nil ? nil : primaryURL
        } else {
            selectedURL = result.selectedURL
        }
        if let selectedURL {
            activateRoute(selectedURL, copyAuthentication: routeVerification != .mismatch)
            isNetworkReachable = true
            return true
        }
        isNetworkReachable = false
        return false
    }

    private func cancelRouteSelection() {
        routeSelectionHandle?.cancel()
        routeSelectionHandle = nil
        routeSelectionID = UUID()
        isMeasuringRouteLatencies = false
    }

    private func markRoutesUnavailable() {
        cancelRouteSelection()
        routeLatencies = Dictionary(
            uniqueKeysWithValues: Set([primaryServerURL, backupServerURL].compactMap { $0 })
                .filter { !$0.isEmpty }.map { ($0, .unreachable) }
        )
        routeLatenciesMeasuredAt = Date()
    }

    private func activateRoute(_ newURL: String, copyAuthentication: Bool) {
        let key = UserDefaultsKey.activeServerRoute(for: primaryServerURL)
        guard serverURL != newURL else {
            if UserDefaults.standard.string(forKey: key) != newURL {
                UserDefaults.standard.set(newURL, forKey: key)
            }
            return
        }
        let previousURL = serverURL
        if copyAuthentication {
            copySessionCookie(from: previousURL, to: newURL)
        }
        serverURL = newURL
        lastRouteSwitch = .now
        UserDefaults.standard.set(newURL, forKey: key)
        NotificationCenter.default.post(name: .serverRouteDidChange, object: nil)
    }

    private func copySessionCookie(from sourceURL: String, to destinationURL: String) {
        guard let source = URL(string: sourceURL),
              let destination = URL(string: destinationURL),
              let destinationHost = destination.host else {
            return
        }
        let sourceCookies = cookieStorage.cookies(for: source) ?? []
        for cookie in sourceCookies where cookie.name == "nowen_session" {
            var properties = cookie.properties ?? [:]
            properties[.domain] = destinationHost
            properties[.originURL] = destination
            properties[.path] = destination.path.isEmpty ? "/" : destination.path
            if destination.scheme?.lowercased() != "https" {
                properties.removeValue(forKey: .secure)
            }
            guard let copiedCookie = HTTPCookie(properties: properties) else { continue }
            cookieStorage.setCookie(copiedCookie)
        }
    }

    private func alternateRoute(afterFailureAt failedURL: String) async -> String? {
        guard routeMode == .automatic,
              routeVerification != .mismatch,
              let backupServerURL else { return nil }
        if serverURL != failedURL {
            return serverURL
        }
        let alternate = failedURL == primaryServerURL ? backupServerURL : primaryServerURL
        let primaryURL = primaryServerURL
        let probeSession = self.session
        let latency = await ServerRouteProbe.measure(alternate, session: probeSession)
        guard latency.milliseconds != nil,
              primaryServerURL == primaryURL, self.backupServerURL == backupServerURL,
              routeMode == .automatic, routeVerification != .mismatch else { return nil }
        if serverURL != failedURL {
            return serverURL
        }
        cancelRouteSelection()
        routeLatencies[failedURL] = .unreachable
        routeLatencies[alternate] = latency
        routeLatenciesMeasuredAt = Date()
        activateRoute(alternate, copyAuthentication: true)
        isNetworkReachable = true
        isOfflineMode = false
        AppLogger.log("线路不可达，已自动切换到\(activeRouteTitle): \(alternate)")
        return alternate
    }

    private func shouldFailover(for error: Error) -> Bool {
        let code: URLError.Code?
        if let urlError = error as? URLError {
            code = urlError.code
        } else {
            let nsError = error as NSError
            code = nsError.domain == NSURLErrorDomain ? URLError.Code(rawValue: nsError.code) : nil
        }
        guard let code else { return false }
        return [
            .timedOut,
            .cannotFindHost,
            .cannotConnectToHost,
            .networkConnectionLost,
            .dnsLookupFailed,
        ].contains(code)
    }

    // MARK: - Auth

    func checkAuth() async {
        guard !serverURL.isEmpty, isNetworkReachable else { return }
        do {
            let resp: AuthMeResponse = try await get("/api/auth/me")
            if let user = resp.user {
                currentUser = user
                isLoggedIn = true
                isOfflineMode = false
                markHasLoggedInBefore()
                await selectFastestRouteAfterAuthentication()
                await fetchSiteSettings()
                async let aiTask: Void = fetchAIStatus()
                async let ttsTask: Void = fetchTTSStatus()
                _ = await (aiTask, ttsTask)
            } else {
                // 服务器明确返回未登录 → 清除历史记录
                isLoggedIn = false
                currentUser = nil
                aiStatus = nil
                ttsStatus = nil
                isOfflineMode = false
                clearHasLoggedInBefore()
            }
        } catch APIError.unauthorized {
            isLoggedIn = false
            currentUser = nil
            aiStatus = nil
            ttsStatus = nil
            isOfflineMode = false
            clearHasLoggedInBefore()
        } catch {
            // 网络不可达：区分"从未登录"和"曾经登录但现在断网"
            if hasLocalAuthentication {
                isOfflineMode = true
                isLoggedIn = true   // 保持登录态，允许访问离线内容
            } else {
                isLoggedIn = false
                isOfflineMode = false
            }
            currentUser = nil
            aiStatus = nil
            ttsStatus = nil
        }
    }

    func login(username: String, password: String) async throws -> AuthUser {
        let body = LoginRequest(username: username, password: password)
        let resp: AuthLoginResponse = try await post(
            "/api/auth/login",
            body: body,
            retryOnTransportFailure: true,
            usesAuthentication: false
        )
        currentUser = resp.user
        isLoggedIn = true
        isOfflineMode = false
        markHasLoggedInBefore()
        await selectFastestRouteAfterAuthentication()
        await fetchSiteSettings()
        async let aiTask: Void = fetchAIStatus()
        async let ttsTask: Void = fetchTTSStatus()
        _ = await (aiTask, ttsTask)
        return resp.user
    }

    func register(username: String, password: String, nickname: String) async throws -> AuthUser {
        let body = RegisterRequest(username: username, password: password, nickname: nickname)
        let resp: AuthLoginResponse = try await post(
            "/api/auth/register",
            body: body,
            usesAuthentication: false
        )
        currentUser = resp.user
        isLoggedIn = true
        isOfflineMode = false
        markHasLoggedInBefore()
        await selectFastestRouteAfterAuthentication()
        async let aiTask: Void = fetchAIStatus()
        async let ttsTask: Void = fetchTTSStatus()
        _ = await (aiTask, ttsTask)
        return resp.user
    }

    private func selectFastestRouteAfterAuthentication() async {
        guard routeMode == .automatic,
              backupServerURL != nil,
              routeVerification != .verified else {
            return
        }
        _ = await selectReachableRoute()
    }

    func logout() async {
        let apiKeyServerURL = hasConfiguredAPIKey ? primaryServerURL : nil
        do {
            let _: EmptyResponse = try await post("/api/auth/logout", body: EmptyBody())
        } catch {
            AppLogger.error("服务端登出失败: \(error)")
        }
        isLoggedIn = false
        currentUser = nil
        aiStatus = nil
        ttsStatus = nil
        isOfflineMode = false
        clearHasLoggedInBefore()
        clearCookiesForCurrentServer()
        if let apiKeyServerURL {
            _ = setAPIKey(nil, for: apiKeyServerURL)
        }
    }

    /// 清除当前服务器两条线路的 Cookie，不影响其他服务器。
    func clearCookiesForCurrentServer() {
        let hosts = Set(
            [primaryServerURL, backupServerURL]
                .compactMap { $0 }
                .compactMap { URL(string: $0)?.host }
        )
        cookieStorage.cookies?.forEach { cookie in
            if hosts.contains(where: { host in
                cookie.domain == host || cookie.domain.hasSuffix(".\(host)")
            }) {
                cookieStorage.deleteCookie(cookie)
            }
        }
    }

    // MARK: - 历史登录记录（离线模式用）

    private var hasLoggedInBefore: Bool {
        UserDefaults.standard.bool(forKey: "hasLoggedInBefore_\(primaryServerURL)")
    }

    private var hasLocalAuthentication: Bool {
        hasLoggedInBefore || hasConfiguredAPIKey
    }

    private func markHasLoggedInBefore() {
        UserDefaults.standard.set(true, forKey: "hasLoggedInBefore_\(primaryServerURL)")
    }

    private func clearHasLoggedInBefore() {
        UserDefaults.standard.removeObject(forKey: "hasLoggedInBefore_\(primaryServerURL)")
    }

    // MARK: - 连接测试

    /// 并发检测已配置线路的可达性与 HTTP 响应延迟。
    func testServerReachable() async -> Bool {
        await selectReachableRoute()
    }

    /// 持续网络监听（断线 + 重连都处理，逻辑与启动时一致，永不取消）
    func startNetworkRecovery() {
        guard !recoveryMonitorStarted else { return }
        recoveryMonitorStarted = true
        pathMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor [weak self] in
                guard let self, !self.serverURL.isEmpty else { return }
                if path.status == .satisfied {
                    let reachable = await self.testServerReachable()
                    self.isNetworkReachable = reachable
                    if reachable {
                        await self.checkAuth()
                        self.isOfflineMode = false
                        self.networkRecovered = true
                    } else if self.hasLocalAuthentication {
                        self.networkRecovered = false
                        self.isOfflineMode = true
                    }
                } else {
                    self.markRoutesUnavailable()
                    self.isNetworkReachable = false
                    self.networkRecovered = false
                    if self.hasLocalAuthentication {
                        self.isOfflineMode = true
                    }
                }
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "NetworkRecovery"))
    }

    /// App 回到前台时重新评估自动线路，覆盖网络路径未触发回调的情况。
    func reevaluateAutomaticRoute() async {
        guard routeMode == .automatic, backupServerURL != nil else { return }
        await refreshRouteLatencies()
    }

    /// 设置页可在任意线路模式下测速，只有自动模式允许根据结果改变当前线路。
    func refreshRouteLatencies() async {
        let previousURL = serverURL
        let wasOffline = isOfflineMode
        let primaryURL = primaryServerURL
        let backupURL = backupServerURL
        let reachable = await selectReachableRoute()
        guard primaryServerURL == primaryURL, backupServerURL == backupURL else { return }
        guard reachable else {
            networkRecovered = false
            if hasLocalAuthentication { isOfflineMode = true }
            return
        }
        if serverURL != previousURL || wasOffline {
            await checkAuth()
            networkRecovered = !isOfflineMode
        }
    }

    /// 手动重试连接（离线提示按钮调用）
    func retryConnection() async {
        let reachable = await testServerReachable()
        isNetworkReachable = reachable
        if reachable {
            await checkAuth()
            isOfflineMode = false
            networkRecovered = true
        } else {
            networkRecovered = false
        }
    }

    // MARK: - Account Management

    /// 新建账号（保存到 SwiftData + Keychain）
    func createAccount(alias: String, username: String, password: String, context: ModelContext) -> SavedAccount {
        let account = SavedAccount(alias: alias, username: username)
        if !KeychainHelper.savePassword(password, for: account.id) {
            AppLogger.error("Keychain 保存密码失败: \(account.username)")
        }
        context.insert(account)
        context.saveOrLog()
        return account
    }

    /// 更新账号信息
    func updateAccount(_ account: SavedAccount, alias: String, username: String, password: String?, context: ModelContext) {
        account.alias = alias
        account.username = username
        if let password = password {
            if !KeychainHelper.savePassword(password, for: account.id) {
                AppLogger.error("Keychain 更新密码失败: \(account.username)")
            }
        }
        context.saveOrLog()
    }

    /// 删除账号
    func deleteAccount(_ account: SavedAccount, context: ModelContext) {
        if !KeychainHelper.deletePassword(for: account.id) {
            AppLogger.error("Keychain 删除密码失败: \(account.username)")
        }
        // 解绑引用此账号的服务器（@Relationship 会自动处理，但显式清理更安全）
        let allServers = context.fetchOrLog(FetchDescriptor<ServerRecord>(), label: "删除账号前查询所有服务器")
        for server in allServers where server.boundAccount?.id == account.id {
            server.boundAccount = nil
        }
        context.delete(account)
        context.saveOrLog()
    }

    /// 获取所有已保存账号
    func fetchAllAccounts(context: ModelContext) -> [SavedAccount] {
        context.fetchOrLog(FetchDescriptor<SavedAccount>(), label: "fetchAllAccounts")
    }

    /// 快速登录：用指定账号的凭据登录当前服务器
    func quickLogin(account: SavedAccount) async throws -> AuthUser {
        guard var password = KeychainHelper.readPassword(for: account.id) else {
            throw APIError.networkError
        }
        defer { password = "" }
        let user = try await login(username: account.username, password: password)
        account.lastUsed = Date()
        return user
    }

    // MARK: - User Self-Service (Phase 4)

    /// 自助修改当前用户昵称（PUT /api/auth/users）
    func updateProfile(nickname: String) async throws {
        let trimmed = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = UpdateProfileBody(nickname: trimmed)
        let _: EmptyResponse = try await put("/api/auth/users", body: body)
        if let user = currentUser {
            currentUser = AuthUser(
                id: user.id,
                username: user.username,
                nickname: trimmed,
                role: user.role,
                aiEnabled: user.aiEnabled
            )
        }
    }

    /// 自助修改当前用户密码，若当前账号保存在 SavedAccount 中则同步更新 Keychain 密码
    func changePassword(
        oldPassword: String,
        newPassword: String,
        context: ModelContext? = nil
    ) async throws {
        let body = ChangePasswordBody(oldPassword: oldPassword, newPassword: newPassword)
        let _: EmptyResponse = try await put("/api/auth/users", body: body)
        if let context {
            syncSavedAccountPassword(newPassword: newPassword, context: context)
        }
    }

    func syncSavedAccountPassword(newPassword: String, context: ModelContext) {
        guard let username = currentUser?.username, !username.isEmpty else { return }
        let accounts = fetchAllAccounts(context: context)
        for account in accounts where account.username == username {
            if !KeychainHelper.savePassword(newPassword, for: account.id) {
                AppLogger.error("同步更新 Keychain 密码失败: \(account.username)")
            }
        }
    }

    // MARK: - Comics

    func fetchComics(
        page: Int = 1,
        pageSize: Int = 20,
        sortBy: String = "addedAt",
        sortOrder: String = "desc",
        search: String? = nil,
        contentType: String? = nil,
        favorites: Bool? = nil,
        readingStatus: String? = nil,
        tag: String? = nil,
        category: String? = nil,
        excludeGrouped: Bool? = nil,
        libraryId: String? = nil,
        directoryPath: String? = nil,
        seriesView: Bool = false,
        cursor: String? = nil
    ) async throws -> ComicListResponse {
        var params: [String: String] = [
            "page": "\(page)",
            "pageSize": "\(pageSize)",
            "sortBy": sortBy,
            "sortOrder": sortOrder,
        ]
        if let s = search, !s.isEmpty { params["search"] = s }
        if let t = contentType { params["contentType"] = t }
        if favorites == true { params["favorites"] = "true" }
        if let s = readingStatus { params["readingStatus"] = s }
        if let t = tag { params["tags"] = t }
        if let c = category { params["category"] = c }
        if excludeGrouped == true { params["excludeGrouped"] = "true" }
        if let lid = libraryId ?? selectedLibraryId, !lid.isEmpty {
            params["libraryIds"] = lid
            if let dir = directoryPath?.trimmingCharacters(in: .whitespacesAndNewlines),
               !dir.isEmpty {
                params["directoryPath"] = dir
            }
        }
        if seriesView { params["seriesView"] = "true" }
        if let cursor, !cursor.isEmpty { params["cursor"] = cursor }
        return try await get("/api/comics", query: params)
    }

    func fetchComic(id: String) async throws -> Comic {
        try await get("/api/comics/\(id)")
    }

    func toggleFavorite(comicId: String) async throws -> [String: Bool] {
        try await put("/api/comics/\(comicId)/favorite", body: EmptyBody())
    }

    func updateRating(comicId: String, rating: Int?) async throws {
        let body = RatingBody(rating: rating)
        let _: EmptyResponse = try await put(
            "/api/comics/\(comicId)/rating",
            body: body,
            retryOnTransportFailure: true
        )
    }

    func updateProgress(
        comicId: String,
        page: Int,
        totalPages: Int? = nil,
        positionRatio: Double? = nil
    ) async throws {
        let clampedRatio = positionRatio.map { min(max($0, 0.0), 1.0) }
        let body = PageBody(page: page, totalPages: totalPages, positionRatio: clampedRatio)
        let _: EmptyResponse = try await put(
            "/api/comics/\(comicId)/progress",
            body: body,
            retryOnTransportFailure: true
        )
    }

    /// 删除单个作品（仅管理员可用）
    func deleteComic(
        comicId: String,
        deleteFiles: Bool = false,
        deleteEditions: Bool = false
    ) async throws {
        let encodedId = comicId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? comicId
        var query: [String: String] = [:]
        if deleteFiles { query["deleteFiles"] = "true" }
        if deleteEditions { query["deleteEditions"] = "true" }
        let _: EmptyResponse = try await delete(
            "/api/comics/\(encodedId)",
            query: query.isEmpty ? nil : query
        )
    }

    /// 批量删除作品（仅管理员可用）
    func batchDeleteComics(
        comicIds: [String],
        deleteFiles: Bool = false,
        deleteEditions: Bool = true
    ) async throws {
        guard !comicIds.isEmpty else { return }
        let body = BatchDeleteComicsBody(
            comicIds: comicIds,
            deleteFiles: deleteFiles,
            deleteEditions: deleteEditions
        )
        let _: EmptyResponse = try await post("/api/comics/batch", body: body)
    }

    /// 批量收藏 / 取消收藏作品（合集与目录作品共用）
    func batchSetFavorite(comicIds: [String], isFavorite: Bool) async throws {
        let uniqueIds = Array(Set(comicIds.filter { !$0.isEmpty }))
        guard !uniqueIds.isEmpty else { return }
        let body = BatchFavoriteComicsBody(comicIds: uniqueIds, isFavorite: isFavorite)
        let _: EmptyResponse = try await post("/api/comics/batch", body: body)
    }

    // MARK: - Pages & Content

    var readerServerIdentity: String { primaryServerURL }

    var readerSessionIdentity: String? {
        guard isLoggedIn, let userId = currentUser?.id else { return nil }
        return "\(primaryServerURL)|\(userId)"
    }

    var isReaderWarmupAvailable: Bool {
        isNetworkReachable && !isOfflineMode && readerSessionIdentity != nil
    }

    func warmupReaderPages(comicId: String, body: ReaderWarmupBody) async throws -> ReaderWarmupResponse {
        do {
            // 能力探测可能命中使用累计锁的旧服务端，不自动重试 POST。
            return try await post("/api/comics/\(comicId)/warmup", body: body)
        } catch APIError.serverError(let code, _) where code == 404 || code == 405 {
            throw ReaderWarmupError.unsupportedEndpoint
        }
    }

    func endReaderWarmup(comicId: String, sessionId: String) async throws {
        let _: EmptyResponse = try await post(
            "/api/comics/\(comicId)/warmup-done",
            body: ReaderWarmupEndBody(sessionId: sessionId)
        )
    }

    func fetchPages(comicId: String) async throws -> PageList {
        try await get(
            "/api/comics/\(comicId)/pages",
            timeout: 120
        )
    }

    func fetchChapter(comicId: String, index: Int) async throws -> ChapterContent {
        try await get(
            "/api/comics/\(comicId)/chapter/\(index)",
            timeout: 120
        )
    }

    /// 服务端小说全书关键词检索（GET /api/comics/:id/search?q=...&limit=...）
    func searchNovel(
        comicId: String,
        query: String,
        limit: Int = 100
    ) async throws -> NovelSearchResponse {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let clampedLimit = min(max(limit, 1), 500)
        let encodedId = comicId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? comicId
        return try await get(
            "/api/comics/\(encodedId)/search",
            query: [
                "q": trimmedQuery,
                "limit": "\(clampedLimit)",
            ],
            timeout: 60
        )
    }

    func thumbnailURL(comicId: String) -> URL? {
        URL(string: "\(serverURL)/api/comics/\(comicId)/thumbnail")
    }

    func pageImageURL(comicId: String, page: Int) -> URL? {
        URL(string: "\(serverURL)/api/comics/\(comicId)/page/\(page)")
    }

    func pdfURL(comicId: String) -> URL? {
        URL(string: "\(serverURL)/api/comics/\(comicId)/pdf")
    }

    func comicDownloadURL(comicId: String, downloadPath: String? = nil) -> URL? {
        if let downloadPath = downloadPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !downloadPath.isEmpty {
            if let absolute = URL(string: downloadPath), absolute.scheme != nil {
                return absolute
            }
            if downloadPath.hasPrefix("/") {
                guard !serverURL.isEmpty else { return nil }
                return URL(string: "\(serverURL)\(downloadPath)")
            }
            return serverResourceURL(from: downloadPath)
        }
        guard !serverURL.isEmpty else { return nil }
        let encodedId = comicId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? comicId
        return URL(string: "\(serverURL)/api/comics/\(encodedId)/download")
    }

    /// 将 EPUB 章节中的相对资源地址解析到当前线路。
    func serverResourceURL(from source: String) -> URL? {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let absolute = URL(string: trimmed), absolute.scheme != nil {
            return absolute
        }
        guard let baseURL = URL(string: serverURL),
              var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        if trimmed.hasPrefix("/") {
            guard let pathComponents = URLComponents(string: trimmed) else { return nil }
            components.percentEncodedPath = pathComponents.percentEncodedPath
            components.percentEncodedQuery = pathComponents.percentEncodedQuery
            components.fragment = pathComponents.fragment
            return components.url
        }
        let base = serverURL.hasSuffix("/") ? serverURL : "\(serverURL)/"
        return URL(string: trimmed, relativeTo: URL(string: base))?.absoluteURL
    }

    /// 创建带 Bearer 或 Cookie 认证的 URLRequest，供图片、PDF 和后台下载复用。
    func authenticatedRequest(url: URL, timeout: TimeInterval = 15) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        applyAuthentication(to: &request)
        return request
    }

    private func applyAuthentication(to request: inout URLRequest) {
        guard let url = request.url else { return }
        let serverBaseURL = currentServerBaseURL(for: url)
        if let serverBaseURL,
           cookiePreferredRoutes.contains(serverBaseURL),
           applyCookies(to: &request, for: url) {
            return
        }
        if let apiKey, serverBaseURL != nil {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            return
        }
        _ = applyCookies(to: &request, for: url)
    }

    private func applyCookies(to request: inout URLRequest, for url: URL) -> Bool {
        guard let cookies = cookieStorage.cookies(for: url), !cookies.isEmpty else {
            return false
        }
        let cookieHeaders = HTTPCookie.requestHeaderFields(with: cookies)
        for (field, value) in cookieHeaders {
            request.setValue(value, forHTTPHeaderField: field)
        }
        return cookieHeaders["Cookie"] != nil
    }

    private func isCurrentServerResource(_ url: URL) -> Bool {
        currentServerBaseURL(for: url) != nil
    }

    private func currentServerBaseURL(for url: URL) -> String? {
        [primaryServerURL, backupServerURL]
            .compactMap { $0 }
            .first { value in
                guard let baseURL = URL(string: value) else { return false }
                guard url.scheme?.lowercased() == baseURL.scheme?.lowercased(),
                      url.host?.lowercased() == baseURL.host?.lowercased(),
                      url.port == baseURL.port else {
                    return false
                }
                let basePath = baseURL.path.trimmingCharacters(
                    in: CharacterSet(charactersIn: "/")
                )
                guard !basePath.isEmpty else { return true }
                let normalizedBasePath = "/\(basePath)"
                return url.path == normalizedBasePath
                    || url.path.hasPrefix("\(normalizedBasePath)/")
            }
    }

    enum ConditionalDataResponse: Sendable {
        case notModified(etag: String?)
        case data(Data, etag: String?)
    }

    /// 加载受保护的图片或 PDF；仅在本服务器资源遇到连接错误时切换线路并重试一次。
    func authenticatedData(from url: URL, timeout: TimeInterval = 15) async throws -> Data {
        let response = try await authenticatedConditionalData(
            from: url,
            ifNoneMatch: nil,
            timeout: timeout
        )
        switch response {
        case .data(let data, _):
            return data
        case .notModified:
            throw APIError.serverError(304, "Not Modified")
        }
    }

    /// 条件加载受保护资源（支持 If-None-Match / ETag / 304 Not Modified）。
    func authenticatedConditionalData(
        from url: URL,
        ifNoneMatch: String? = nil,
        timeout: TimeInterval = 15
    ) async throws -> ConditionalDataResponse {
        let absoluteURL = url.absoluteString
        let knownBase = [primaryServerURL, backupServerURL]
            .compactMap { $0 }
            .first(where: absoluteURL.hasPrefix)
        let isServerResource = knownBase != nil
        let suffix = knownBase.map { String(absoluteURL.dropFirst($0.count)) }
        let normalizedTag = ifNoneMatch?.trimmingCharacters(in: .whitespacesAndNewlines)

        let (data, response) = try await performTransportRequest(
            allowsFailover: isServerResource
        ) { [self] baseURL in
            let targetURL: URL
            if let suffix, let remappedURL = URL(string: "\(baseURL)\(suffix)") {
                targetURL = remappedURL
            } else {
                targetURL = url
            }
            var request = authenticatedRequest(url: targetURL, timeout: timeout)
            if let normalizedTag, !normalizedTag.isEmpty {
                request.setValue(normalizedTag, forHTTPHeaderField: "If-None-Match")
                request.cachePolicy = .reloadIgnoringLocalCacheData
            } else if url.path.hasSuffix("/thumbnail") {
                request.cachePolicy = .reloadIgnoringLocalCacheData
            }
            return request
        }

        if let http = response as? HTTPURLResponse {
            let responseETag = http.value(forHTTPHeaderField: "ETag")
            if http.statusCode == 304 {
                return .notModified(etag: responseETag ?? normalizedTag)
            }
            try validate(response: response, data: data)
            return .data(data, etag: responseETag)
        }

        try validate(response: response, data: data)
        return .data(data, etag: nil)
    }

    /// 下载到临时文件；调用方负责移动文件，并在不再使用时删除。
    func authenticatedDownload(from url: URL, timeout: TimeInterval = 60) async throws -> URL {
        let (fileURL, _) = try await authenticatedDownloadWithResponse(from: url, timeout: timeout)
        return fileURL
    }

    /// 下载原始漫画/电子书文件（/api/comics/:id/download）到带原文件名的临时目录，便于分享或保存到“文件”。
    func downloadOriginalComicFile(
        comicId: String,
        downloadPath: String? = nil,
        preferredFilename: String? = nil,
        timeout: TimeInterval = 300
    ) async throws -> URL {
        guard isNetworkReachable else { throw APIError.networkError }
        guard let downloadURL = comicDownloadURL(comicId: comicId, downloadPath: downloadPath) else {
            throw APIError.invalidURL
        }
        let (tempFileURL, response) = try await authenticatedDownloadWithResponse(
            from: downloadURL,
            timeout: timeout
        )
        let resolvedName = Self.resolvedDownloadFilename(
            preferred: preferredFilename,
            suggested: response.suggestedFilename,
            fallbackId: comicId
        )
        let exportRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("OriginalExports", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: exportRoot,
                withIntermediateDirectories: true
            )
            let destinationURL = exportRoot.appendingPathComponent(resolvedName, isDirectory: false)
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: tempFileURL, to: destinationURL)
            return destinationURL
        } catch {
            try? FileManager.default.removeItem(at: tempFileURL)
            throw error
        }
    }

    private func authenticatedDownloadWithResponse(
        from url: URL,
        timeout: TimeInterval
    ) async throws -> (URL, URLResponse) {
        let absoluteURL = url.absoluteString
        let knownBase = currentServerBaseURL(for: url)
        let suffix = knownBase.map { String(absoluteURL.dropFirst($0.count)) }
        let initialURL = serverURL

        func request(for baseURL: String) -> URLRequest {
            let targetURL = suffix.flatMap { URL(string: "\(baseURL)\($0)") } ?? url
            var request = authenticatedRequest(url: targetURL, timeout: timeout)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            return request
        }

        let result: (URL, URLResponse)
        do {
            result = try await session.download(for: request(for: initialURL))
        } catch {
            guard knownBase != nil,
                  shouldFailover(for: error),
                  let alternateURL = await alternateRoute(afterFailureAt: initialURL) else {
                throw error
            }
            try Task.checkCancellation()
            result = try await session.download(for: request(for: alternateURL))
        }

        let (fileURL, response) = result
        do {
            try Task.checkCancellation()
            var errorData = Data()
            if let http = response as? HTTPURLResponse,
               !(200..<300).contains(http.statusCode) {
                let file = try FileHandle(forReadingFrom: fileURL)
                defer { try? file.close() }
                errorData = try file.read(upToCount: 64 * 1024) ?? Data()
            }
            try validate(response: response, data: errorData)
            return (fileURL, response)
        } catch {
            try? FileManager.default.removeItem(at: fileURL)
            throw error
        }
    }

    private static func resolvedDownloadFilename(
        preferred: String?,
        suggested: String?,
        fallbackId: String
    ) -> String {
        let candidates = [preferred, suggested, fallbackId]
        for candidate in candidates {
            guard let raw = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty,
                  !raw.hasSuffix("/") else {
                continue
            }
            let normalized = raw.replacingOccurrences(of: "\\", with: "/")
            let base = (normalized as NSString).lastPathComponent
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let sanitized = base
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: ":", with: "_")
            if !sanitized.isEmpty && sanitized != "." && sanitized != ".." {
                return sanitized
            }
        }
        return fallbackId
    }

    /// 供后台下载在连接失败后恢复线路；已由其他请求完成切换时也视为恢复成功。
    func recoverRoute(after error: Error, failedResourceURL: URL?) async -> Bool {
        guard shouldFailover(for: error),
              let failedResourceURL else {
            return false
        }
        let absoluteURL = failedResourceURL.absoluteString
        guard let failedBase = [primaryServerURL, backupServerURL]
            .compactMap({ $0 })
            .first(where: absoluteURL.hasPrefix) else {
            return false
        }
        return await alternateRoute(afterFailureAt: failedBase) != nil
    }

    // MARK: - Reading Activity

    func recordReadingActivity(
        comicId: String,
        clientSessionId: String,
        page: Int,
        totalPages: Int,
        positionRatio: Double? = nil,
        activeSeconds: Int,
        sequence: Int,
        finalize: Bool = false,
        trackProgress: Bool = true
    ) async throws {
        let clampedRatio = positionRatio.map { min(max($0, 0.0), 1.0) }
        let body = ReadingActivityBody(
            clientSessionId: clientSessionId,
            page: page,
            totalPages: totalPages,
            positionRatio: clampedRatio,
            activeSeconds: activeSeconds,
            sequence: sequence,
            finalize: finalize,
            trackProgress: trackProgress
        )
        let _: EmptyResponse = try await post(
            "/api/reading/\(comicId)/activity",
            body: body,
            retryOnTransportFailure: true
        )
    }

    func syncPendingReadingActivities() async {
        if let existing = pendingActivitySyncTask {
            await existing.value
            return
        }
        guard !isOfflineMode, isNetworkReachable, PendingReadingActivityManager.shared.hasPending else { return }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let pending = PendingReadingActivityManager.shared.loadAll()
            AppLogger.log("同步离线阅读活动: \(pending.count) 个会话")
            for activity in pending {
                guard !Task.isCancelled else { break }
                do {
                    try await self.recordReadingActivity(
                        comicId: activity.comicId,
                        clientSessionId: activity.clientSessionId,
                        page: activity.page,
                        totalPages: activity.totalPages,
                        positionRatio: activity.positionRatio,
                        activeSeconds: activity.activeSeconds,
                        sequence: activity.sequence,
                        finalize: activity.finalize,
                        trackProgress: activity.trackProgress
                    )
                    PendingReadingActivityManager.shared.removeIfSynced(
                        clientSessionId: activity.clientSessionId,
                        sequence: activity.sequence
                    )
                    AppLogger.log("离线阅读活动已同步: \(activity.comicId) seq=\(activity.sequence)")
                } catch {
                    AppLogger.log("离线阅读活动同步失败: \(activity.comicId) \(error.localizedDescription)")
                }
            }
        }
        pendingActivitySyncTask = task
        defer { pendingActivitySyncTask = nil }
        await task.value
    }

    // MARK: - Bookmarks & Highlights (Phase 2)

    func fetchBookmarks(comicId: String) async throws -> [UserBookmark] {
        let encodedId = comicId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? comicId
        let resp: BookmarkListResponse = try await get("/api/comics/\(encodedId)/bookmarks")
        return resp.bookmarks
    }

    func upsertBookmark(
        comicId: String,
        id: String? = nil,
        pageIndex: Int,
        positionRatio: Double = 0,
        chapterTitle: String = "",
        name: String = "",
        note: String = ""
    ) async throws -> UserBookmark {
        let encodedId = comicId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? comicId
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let body = UpsertBookmarkBody(
            id: id ?? UUID().uuidString,
            pageIndex: max(0, pageIndex),
            positionRatio: min(max(positionRatio, 0.0), 1.0),
            chapterTitle: chapterTitle,
            name: name,
            note: note,
            createdAt: nowMs,
            updatedAt: nowMs
        )
        let resp: BookmarkSingleResponse = try await post(
            "/api/comics/\(encodedId)/bookmarks",
            body: body
        )
        return resp.bookmark
    }

    func updateBookmark(
        comicId: String,
        bookmarkId: String,
        name: String,
        note: String
    ) async throws -> UserBookmark {
        let encodedComicId = comicId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? comicId
        let encodedBookmarkId = bookmarkId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? bookmarkId
        let resp: BookmarkSingleResponse = try await put(
            "/api/comics/\(encodedComicId)/bookmarks/\(encodedBookmarkId)",
            body: UpdateBookmarkBody(name: name, note: note)
        )
        return resp.bookmark
    }

    func deleteBookmark(comicId: String, bookmarkId: String) async throws {
        let encodedComicId = comicId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? comicId
        let encodedBookmarkId = bookmarkId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? bookmarkId
        let _: EmptyResponse = try await delete(
            "/api/comics/\(encodedComicId)/bookmarks/\(encodedBookmarkId)"
        )
    }

    func fetchHighlights(comicId: String) async throws -> [UserHighlight] {
        let encodedId = comicId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? comicId
        let resp: HighlightListResponse = try await get("/api/comics/\(encodedId)/highlights")
        return resp.highlights
    }

    func upsertHighlight(
        comicId: String,
        id: String? = nil,
        chapterIndex: Int,
        chapterTitle: String = "",
        text: String,
        note: String = "",
        color: String = "#fbbf24",
        startOffset: Int = -1
    ) async throws -> UserHighlight {
        let encodedId = comicId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? comicId
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let trimmedColor = color.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = UpsertHighlightBody(
            id: id ?? UUID().uuidString,
            chapterIndex: max(0, chapterIndex),
            chapterTitle: chapterTitle,
            text: text,
            note: note,
            color: trimmedColor.isEmpty ? "#fbbf24" : trimmedColor,
            startOffset: startOffset,
            createdAt: nowMs,
            updatedAt: nowMs
        )
        let resp: HighlightSingleResponse = try await post(
            "/api/comics/\(encodedId)/highlights",
            body: body
        )
        return resp.highlight
    }

    func updateHighlight(
        comicId: String,
        highlightId: String,
        note: String,
        color: String
    ) async throws -> UserHighlight {
        let encodedComicId = comicId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? comicId
        let encodedHighlightId = highlightId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? highlightId
        let trimmedColor = color.trimmingCharacters(in: .whitespacesAndNewlines)
        let resp: HighlightSingleResponse = try await put(
            "/api/comics/\(encodedComicId)/highlights/\(encodedHighlightId)",
            body: UpdateHighlightBody(
                note: note,
                color: trimmedColor.isEmpty ? "#fbbf24" : trimmedColor
            )
        )
        return resp.highlight
    }

    func deleteHighlight(comicId: String, highlightId: String) async throws {
        let encodedComicId = comicId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? comicId
        let encodedHighlightId = highlightId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? highlightId
        let _: EmptyResponse = try await delete(
            "/api/comics/\(encodedComicId)/highlights/\(encodedHighlightId)"
        )
    }

    func exportHighlightsMarkdown(
        comicId: String,
        preferredTitle: String? = nil,
        timeout: TimeInterval = 60
    ) async throws -> URL {
        guard isNetworkReachable else { throw APIError.networkError }
        guard !serverURL.isEmpty else { throw APIError.invalidURL }
        let encodedId = comicId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? comicId
        guard let exportURL = URL(string: "\(serverURL)/api/comics/\(encodedId)/highlights/export") else {
            throw APIError.invalidURL
        }
        let (tempFileURL, response) = try await authenticatedDownloadWithResponse(
            from: exportURL,
            timeout: timeout
        )
        let preferredName = preferredTitle?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty == false
            ? "\(preferredTitle!.trimmingCharacters(in: .whitespacesAndNewlines))-notes.md"
            : nil
        var resolvedName = Self.resolvedDownloadFilename(
            preferred: preferredName,
            suggested: response.suggestedFilename,
            fallbackId: "\(comicId)-notes.md"
        )
        if !resolvedName.lowercased().hasSuffix(".md") {
            resolvedName += ".md"
        }
        let exportRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("OriginalExports", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: exportRoot,
                withIntermediateDirectories: true
            )
            let destinationURL = exportRoot.appendingPathComponent(resolvedName, isDirectory: false)
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: tempFileURL, to: destinationURL)
            return destinationURL
        } catch {
            try? FileManager.default.removeItem(at: tempFileURL)
            throw error
        }
    }

    // MARK: - Cloud Reader Preferences (Phase 2)

    func fetchReaderPreferences(
        comicId: String? = nil,
        seriesId: String? = nil
    ) async throws -> ScopedReaderPreferences {
        var params: [String: String] = [:]
        if let comicId = comicId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !comicId.isEmpty {
            params["comicId"] = comicId
        }
        if let seriesId = seriesId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !seriesId.isEmpty {
            params["seriesId"] = seriesId
        }
        return try await get(
            "/api/user/reader-preferences",
            query: params.isEmpty ? nil : params
        )
    }

    func saveReaderPreference(
        scope: String,
        prefs: [String: ReaderPreferenceValue]
    ) async throws {
        let body = SaveReaderPreferenceBody(scope: scope, prefs: prefs)
        let _: EmptyResponse = try await put(
            "/api/user/reader-preferences",
            body: body,
            retryOnTransportFailure: true
        )
    }

    func deleteReaderPreference(scope: String) async throws {
        let _: EmptyResponse = try await delete(
            "/api/user/reader-preferences",
            query: ["scope": scope],
            retryOnTransportFailure: true
        )
    }

    // MARK: - Stats

    func fetchStats() async throws -> ReadingStats {
        try await get("/api/stats")
    }

    func fetchEnhancedStats() async throws -> EnhancedReadingStats {
        try await get("/api/stats/enhanced")
    }

    func fetchYearlyStats(year: Int? = nil) async throws -> YearlyReadingStats {
        var params: [String: String]?
        if let year { params = ["year": "\(year)"] }
        return try await get("/api/stats/yearly", query: params)
    }

    // MARK: - Goals

    func fetchGoals() async throws -> [ReadingGoalProgress] {
        try await get("/api/goals")
    }

    func setGoal(goalType: String, targetMins: Int, targetBooks: Int) async throws -> ReadingGoal {
        let body = GoalSetRequest(goalType: goalType, targetMins: targetMins, targetBooks: targetBooks)
        return try await post("/api/goals", body: body)
    }

    func deleteGoal(goalType: String) async throws {
        let trimmed = goalType.trimmingCharacters(in: .whitespacesAndNewlines)
        let encodedType = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? trimmed
        do {
            let _: EmptyResponse = try await delete(
                "/api/goals/\(encodedType)",
                query: ["goalType": trimmed],
                retryOnTransportFailure: true
            )
        } catch APIError.serverError(let code, _) where code == 404 || code == 405 {
            let _: EmptyResponse = try await delete(
                "/api/goals",
                query: ["goalType": trimmed],
                retryOnTransportFailure: true
            )
        }
    }

    // MARK: - Reading Status

    func updateReadingStatus(comicId: String, status: String) async throws {
        let body = ReadingStatusRequest(status: status)
        let _: EmptyResponse = try await put(
            "/api/comics/\(comicId)/reading-status",
            body: body,
            retryOnTransportFailure: true
        )
    }

    // MARK: - Tags & Categories

    func fetchTags() async throws -> [Tag] {
        let resp: TagListResponse = try await get("/api/tags")
        return resp.tags
    }

    func fetchCategories() async throws -> [Category] {
        let resp: CategoryListResponse = try await get("/api/categories")
        return resp.categories
    }

    // MARK: - Groups

    func fetchGroups(
        contentType: String? = nil,
        category: String? = nil,
        tags: [String] = [],
        favoritesOnly: Bool = false,
        libraryId: String? = nil
    ) async throws -> [ComicGroup] {
        var params: [String: String]?
        var hasParams = false
        if let t = contentType, !t.isEmpty {
            params = ["contentType": t]
            hasParams = true
        }
        if let category, !category.isEmpty {
            if params == nil { params = [:] }
            params!["category"] = category
            hasParams = true
        }
        if !tags.isEmpty {
            if params == nil { params = [:] }
            params!["tags"] = tags.joined(separator: ",")
            hasParams = true
        }
        if favoritesOnly {
            if params == nil { params = [:] }
            params!["favoritesOnly"] = "true"
            hasParams = true
        }
        if let lid = libraryId ?? selectedLibraryId {
            if params == nil { params = [:] }
            params!["libraryIds"] = lid
            hasParams = true
        }
        let resp: GroupListResponse = try await get("/api/groups", query: hasParams ? params : nil)
        return resp.groups
    }

    func fetchGroupDetail(id: Int, contentType: String? = nil) async throws -> GroupDetailResponse {
        var params: [String: String]?
        if let contentType, !contentType.isEmpty {
            params = ["contentType": contentType]
        }
        return try await get("/api/groups/\(id)", query: params)
    }

    func fetchCatalogItems(
        contentType: String = "comic",
        search: String? = nil,
        page: Int = 1,
        pageSize: Int = 24,
        sortBy: String = "title",
        sortOrder: String = "asc",
        libraryId: String? = nil
    ) async throws -> CatalogItemListResponse {
        var params: [String: String] = [
            "contentType": contentType,
            "page": "\(page)",
            "pageSize": "\(pageSize)",
            "sortBy": sortBy,
            "sortOrder": sortOrder,
        ]
        if let search, !search.isEmpty { params["search"] = search }
        if let lid = libraryId ?? selectedLibraryId { params["libraryIds"] = lid }
        return try await get("/api/catalog/items", query: params)
    }

    // MARK: - Series

    func fetchSeries(search: String? = nil, libraryId: String? = nil) async throws -> [SeriesSummary] {
        var params: [String: String]?
        if let lid = libraryId ?? selectedLibraryId {
            params = ["libraryIds": lid]
        }
        if let search, !search.isEmpty {
            if params == nil { params = [:] }
            params?["search"] = search
        }
        let resp: SeriesListResponse = try await get("/api/series", query: params)
        return resp.series
    }

    func fetchSeriesDetail(id: String) async throws -> SeriesDetailResponse {
        try await get("/api/series/\(id)")
    }

    /// 删除目录系列（仅管理员可用）
    func deleteSeries(
        seriesId: String,
        deleteContent: Bool = true,
        deleteFiles: Bool = false,
        deleteEditions: Bool = true
    ) async throws {
        let encodedId = seriesId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? seriesId
        var query: [String: String] = [
            "deleteContent": deleteContent ? "true" : "false",
            "deleteEditions": deleteEditions ? "true" : "false",
        ]
        if deleteFiles {
            query["deleteFiles"] = "true"
        }
        let _: EmptyResponse = try await delete(
            "/api/series/\(encodedId)",
            query: query
        )
    }

    /// 返回已分组的漫画 ID 集合
    func fetchComicGroupMap() async throws -> Set<String> {
        var params: [String: String]?
        if let lid = selectedLibraryId {
            params = ["libraryIds": lid]
        }
        let resp: ComicMapResponse = try await get("/api/groups/comic-map", query: params)
        return Set(resp.map.keys)
    }

    /// 获取漫画 ID → 合集 ID 列表的完整映射
    func fetchComicGroupMapFull() async throws -> [String: [Int]] {
        var params: [String: String]?
        if let lid = selectedLibraryId {
            params = ["libraryIds": lid]
        }
        let resp: ComicMapResponse = try await get("/api/groups/comic-map", query: params)
        return resp.map
    }

    /// 当从“继续阅读”或单本详情进入阅读器且未携带合集/目录上下文时，自动解析所属目录系列或合集的分卷顺序
    func resolveReadingGroupContext(
        for comicId: String,
        libraryId: String?,
        relativePath: String?
    ) async -> (context: ReadingGroupContext, seriesId: String?)? {
        guard !comicId.isEmpty else { return nil }

        if isNetworkReachable && !isOfflineMode {
            // 1. 优先匹配物理目录系列（按 rootRelativePath 最长前缀匹配）
            let normalizedRel = (relativePath ?? "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/ \n\t"))
            if !normalizedRel.isEmpty,
               let seriesList = try? await fetchSeries(libraryId: libraryId) {
                let candidates = seriesList
                    .compactMap { summary -> (summary: SeriesSummary, rootLen: Int)? in
                        let root = summary.rootRelativePath
                            .trimmingCharacters(in: CharacterSet(charactersIn: "/ \n\t"))
                        guard !root.isEmpty else { return nil }
                        guard normalizedRel == root || normalizedRel.hasPrefix(root + "/") else {
                            return nil
                        }
                        return (summary, root.count)
                    }
                    .sorted { $0.rootLen > $1.rootLen }

                for candidate in candidates {
                    if let detail = try? await fetchSeriesDetail(id: candidate.summary.id),
                       let resolved = Self.buildSeriesReadingContext(from: detail, comicId: comicId) {
                        return (context: resolved, seriesId: detail.series.id)
                    }
                }
            }

            // 2. 回退匹配所属合集
            if let groupMap = try? await fetchComicGroupMapFull(),
               let groupIds = groupMap[comicId] {
                for groupId in groupIds {
                    if let detail = try? await fetchGroupDetail(id: groupId) {
                        let unitIds = detail.readingUnits.map(\.id)
                        if unitIds.count > 1, let index = unitIds.firstIndex(of: comicId) {
                            return (
                                context: ReadingGroupContext(
                                    groupId: detail.id,
                                    volumeIds: unitIds,
                                    currentIndex: index
                                ),
                                seriesId: nil
                            )
                        }
                    }
                }
            }
        }

        // 离线模式或在线未命中时，尝试从离线元数据解析目录系列或合集上下文
        return await Task.detached(priority: .utility) {
            Self.resolveOfflineReadingGroupContext(for: comicId)
        }.value
    }

    private nonisolated static func resolveOfflineReadingGroupContext(
        for comicId: String
    ) -> (context: ReadingGroupContext, seriesId: String?)? {
        for detail in OfflineFileManager.shared.loadAllSeries() {
            if let context = buildSeriesReadingContext(from: detail, comicId: comicId) {
                return (context: context, seriesId: detail.series.id)
            }
        }
        for group in OfflineFileManager.shared.loadGroups() {
            if group.comicIds.count > 1,
               let index = group.comicIds.firstIndex(of: comicId) {
                return (
                    context: ReadingGroupContext(
                        groupId: group.id,
                        volumeIds: group.comicIds,
                        currentIndex: index
                    ),
                    seriesId: nil
                )
            }
        }
        return nil
    }

    private nonisolated static func buildSeriesReadingContext(
        from detail: SeriesDetailResponse,
        comicId: String
    ) -> ReadingGroupContext? {
        let items = (detail.unsectioned + detail.sections.flatMap(\.items))
            .sorted { $0.sortIndex < $1.sortIndex }
        guard items.count > 1 else { return nil }

        var matchedIndex: Int?
        var volumeIds: [String] = []
        volumeIds.reserveCapacity(items.count)
        for (index, item) in items.enumerated() {
            if item.comic.id == comicId {
                matchedIndex = index
                volumeIds.append(item.comic.id)
            } else if item.resolvedEditions.contains(where: { $0.comicId == comicId }) {
                matchedIndex = index
                volumeIds.append(comicId)
            } else {
                volumeIds.append(item.comic.id)
            }
        }
        guard let matchedIndex, volumeIds.count > 1 else { return nil }
        return ReadingGroupContext(
            groupId: 0,
            volumeIds: volumeIds,
            currentIndex: matchedIndex
        )
    }

    // MARK: - AI & Recommendations

    /// 探测服务端 AI 配置状态；旧版服务端返回 404 或出错时静默降级为 nil。
    func fetchAIStatus() async {
        guard isNetworkReachable, !isOfflineMode, isLoggedIn, !serverURL.isEmpty else {
            aiStatus = nil
            return
        }
        do {
            let status: AIStatusResponse = try await get("/api/ai/status", timeout: 8)
            aiStatus = status
        } catch {
            aiStatus = nil
        }
    }

    /// 小说 AI 前情提要（POST /api/comics/:id/ai-chapter-recap，chapterIndex >= 1）。
    func fetchChapterRecap(
        comicId: String,
        chapterIndex: Int,
        targetLang: String = "zh"
    ) async throws -> ChapterRecap {
        let body = ChapterRecapBody(chapterIndex: chapterIndex, targetLang: targetLang)
        let resp: ChapterRecapResponse = try await post(
            "/api/comics/\(comicId)/ai-chapter-recap",
            body: body,
            timeout: 115
        )
        if let recap = resp.recap {
            return recap
        }
        throw APIError.serverError(500, resp.error ?? "AI 未返回前情提要")
    }

    /// 漫画 AI 页面翻译（POST /api/comics/:id/ai-translate-page）。
    func translateComicPage(
        comicId: String,
        pageIndex: Int,
        sourceLang: String = "",
        targetLang: String = "zh"
    ) async throws -> (translation: PageTranslation, cached: Bool) {
        let body = TranslatePageBody(
            pageIndex: pageIndex,
            sourceLang: sourceLang,
            targetLang: targetLang
        )
        let resp: PageTranslationResponse = try await post(
            "/api/comics/\(comicId)/ai-translate-page",
            body: body,
            timeout: 115
        )
        if let translation = resp.translation {
            return (translation, resp.cached == true)
        }
        throw APIError.serverError(500, resp.error ?? "AI 未返回页面翻译结果")
    }

    /// AI 阅读目标推荐（POST /api/ai/recommend-goal）。
    func fetchAIGoalRecommendation(targetLang: String = "zh") async throws -> AIGoalRecommendation {
        let body = RecommendGoalBody(targetLang: targetLang)
        let resp: AIGoalRecommendationResponse = try await post(
            "/api/ai/recommend-goal",
            body: body,
            timeout: 60
        )
        if let rec = resp.recommendation {
            return rec
        }
        throw APIError.serverError(500, resp.error ?? "AI 未返回目标建议")
    }

    /// 个性化推荐（GET /api/recommendations）。
    func fetchRecommendations(
        limit: Int = 12,
        excludeRead: Bool = false,
        contentType: String? = nil,
        shuffle: Bool = false
    ) async throws -> [ComicRecommendationItem] {
        var params: [String: String] = [
            "limit": "\(max(1, limit))",
            "excludeRead": excludeRead ? "true" : "false",
        ]
        if let contentType, !contentType.isEmpty {
            params["contentType"] = contentType
        }
        if shuffle {
            params["shuffle"] = "true"
        }
        let resp: RecommendationsResponse = try await get(
            "/api/recommendations",
            query: params,
            timeout: 15
        )
        return resp.recommendations
    }

    /// 相似作品推荐（GET /api/recommendations/similar/:id）。
    func fetchSimilarComics(
        comicId: String,
        limit: Int = 10
    ) async throws -> [ComicRecommendationItem] {
        let resp: SimilarComicsResponse = try await get(
            "/api/recommendations/similar/\(comicId)",
            query: ["limit": "\(max(1, limit))"],
            timeout: 15
        )
        return resp.similar
    }

    /// 将 AI 接口常见服务端错误转为更友好的中文提示。
    static func friendlyAIErrorMessage(from error: Error) -> String {
        let raw = error.localizedDescription
        let lower = raw.lowercased()
        if lower.contains("does not support vision") {
            return "当前服务端配置的 AI 模型不支持图片视觉识别，请在服务端切换支持视觉的模型。"
        }
        if lower.contains("ai not configured") || lower.contains("cloud ai not configured") {
            return "服务端尚未配置云端 AI。"
        }
        if lower.contains("chapterindex must be >= 1") {
            return "第一章暂无前文可回顾，请翻到第二章及以后使用。"
        }
        if let urlError = error as? URLError, urlError.code == .timedOut {
            return "AI 生成耗时较长，请求已超时，请稍后重试。"
        }
        return raw
    }

    // MARK: - TTS & Audiobook

    /// 探测服务端神经 TTS 配置状态；旧版服务端返回 404 或出错时静默降级为 nil。
    func fetchTTSStatus() async {
        guard isNetworkReachable, !isOfflineMode, isLoggedIn, !serverURL.isEmpty else {
            ttsStatus = nil
            return
        }
        do {
            let status: TTSStatusResponse = try await get("/api/tts/status", timeout: 8)
            ttsStatus = status
        } catch {
            ttsStatus = nil
        }
    }

    /// 获取服务端可用 TTS 音色列表（GET /api/tts/voices）。
    func fetchTTSVoices(
        provider: String? = nil,
        locale: String? = nil,
        refresh: Bool = false
    ) async throws -> TTSVoiceListResponse {
        var params: [String: String] = [:]
        if let provider, !provider.isEmpty { params["provider"] = provider }
        if let locale, !locale.isEmpty { params["locale"] = locale }
        if refresh { params["refresh"] = "1" }
        return try await get("/api/tts/voices", query: params.isEmpty ? nil : params, timeout: 15)
    }

    /// 获取章节听书确定性清单（GET /api/comics/:id/chapter/:chapterIndex/audiobook/manifest）。
    func fetchAudiobookManifest(
        comicId: String,
        chapterIndex: Int,
        source: String = "auto",
        voice: String? = nil,
        rate: Double = 1.0,
        multiVoice: Bool = true
    ) async throws -> AudiobookManifest {
        var params: [String: String] = ["source": source]
        let roundedRate = (rate * 100).rounded() / 100
        if abs(roundedRate - 1.0) >= 0.01 {
            params["rate"] = String(format: "%.2g", roundedRate)
        }
        if let voice = voice?.trimmingCharacters(in: .whitespacesAndNewlines), !voice.isEmpty {
            params["voice"] = voice
        }
        if !multiVoice {
            params["multiVoice"] = "0"
        }
        let escapedId = comicId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? comicId
        return try await get(
            "/api/comics/\(escapedId)/chapter/\(chapterIndex)/audiobook/manifest",
            query: params,
            timeout: 60
        )
    }

    /// 下载听书清单中的单个音频分段（复用认证与双线路容灾）。
    func fetchAudiobookSegmentAudio(audioPath: String, timeout: TimeInterval = 45) async throws -> Data {
        let trimmed = audioPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw APIError.invalidURL }
        let fullURLString: String
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            fullURLString = trimmed
        } else {
            let normalizedPath = trimmed.hasPrefix("/") ? trimmed : "/\(trimmed)"
            fullURLString = "\(serverURL)\(normalizedPath)"
        }
        guard let url = URL(string: fullURLString) else {
            throw APIError.invalidURL
        }
        return try await authenticatedData(from: url, timeout: timeout)
    }

    /// 将 TTS / 听书服务端错误转为友好中文提示。
    static func friendlyTTSErrorMessage(from error: Error) -> String {
        if case APIError.serverError(let code, let body) = error {
            let lower = body.lowercased()
            if code == 409 || lower.contains("manifest_stale") {
                return "听书清单已更新，正在重新同步…"
            }
            if code == 403 || lower.contains("tts_forbidden") {
                return "管理员已将语音合成限制为开通 AI 的用户。"
            }
            if lower.contains("tts_disabled") || lower.contains("tts_unavailable") {
                return "服务端语音合成尚未启用或配置不可用。"
            }
            if lower.contains("provider_timeout") {
                return "语音合成响应超时，请稍后重试。"
            }
            if code == 404 || lower.contains("chapter_not_found") {
                return "未找到该章节内容。"
            }
        }
        if let urlError = error as? URLError, urlError.code == .timedOut {
            return "音频加载超时，请检查网络连接后重试。"
        }
        return error.localizedDescription
    }

    // MARK: - Libraries

    /// 获取用户可访问的书库列表
    func fetchAccessibleLibraries() async throws -> [Library] {
        let resp: LibraryListResponse = try await get("/api/libraries/accessible")
        accessibleLibraries = resp.libraries
        // 如果当前选中的书库不在可访问列表中，重置为 nil
        if let selectedId = selectedLibraryId,
           !accessibleLibraries.contains(where: { $0.id == selectedId }) {
            selectedLibraryId = nil
        }
        return resp.libraries
    }

    /// 获取书库物理目录派生的目录分类节点（仅展开至 d-1 层，独立于人工 Category）
    func fetchLibraryDirectories(
        libraryId: String,
        parent: String = "",
        page: Int = 1,
        pageSize: Int = 100
    ) async throws -> LibraryDirectoryListResponse {
        let trimmedParent = parent.trimmingCharacters(in: .whitespacesAndNewlines)
        let clampedPage = max(1, page)
        let clampedPageSize = max(1, pageSize)
        var params: [String: String] = [
            "page": "\(clampedPage)",
            "pageSize": "\(clampedPageSize)",
        ]
        if !trimmedParent.isEmpty {
            params["parent"] = trimmedParent
        }
        let encodedId = libraryId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? libraryId
        do {
            return try await get("/api/libraries/\(encodedId)/directories", query: params)
        } catch APIError.serverError(let code, _) where code == 404 {
            return LibraryDirectoryListResponse(
                libraryId: libraryId,
                parent: trimmedParent,
                page: clampedPage,
                pageSize: clampedPageSize
            )
        }
    }

    // MARK: - HTTP Methods

    private func get<T: Decodable & Sendable>(
        _ path: String,
        query: [String: String]? = nil,
        timeout: TimeInterval? = nil
    ) async throws -> T {
        // 网络不可达时立即失败，不等超时
        guard isNetworkReachable else { throw APIError.networkError }

        let (data, response) = try await performTransportRequest(
            allowsFailover: true
        ) { baseURL in
            guard var components = URLComponents(string: "\(baseURL)\(path)") else {
                throw APIError.invalidURL
            }
            if let query {
                components.queryItems = query.map {
                    URLQueryItem(name: $0.key, value: $0.value)
                }
            }
            guard let url = components.url else { throw APIError.invalidURL }
            var request = URLRequest(url: url)
            if let timeout {
                request.timeoutInterval = timeout
            }
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            applyAuthentication(to: &request)
            return request
        }
        try validate(response: response, data: data)
        return try await decode(T.self, from: data)
    }

    private func post<T: Decodable & Sendable, B: Encodable>(
        _ path: String,
        body: B,
        retryOnTransportFailure: Bool = false,
        usesAuthentication: Bool = true,
        timeout: TimeInterval? = nil
    ) async throws -> T {
        try await performRequest(
            path: path,
            method: "POST",
            body: body,
            retryOnTransportFailure: retryOnTransportFailure,
            usesAuthentication: usesAuthentication,
            timeout: timeout
        )
    }

    private func put<T: Decodable & Sendable, B: Encodable>(
        _ path: String,
        body: B,
        retryOnTransportFailure: Bool = false
    ) async throws -> T {
        try await performRequest(
            path: path,
            method: "PUT",
            body: body,
            retryOnTransportFailure: retryOnTransportFailure,
            usesAuthentication: true
        )
    }

    private func delete<T: Decodable & Sendable>(
        _ path: String,
        query: [String: String]? = nil,
        retryOnTransportFailure: Bool = false
    ) async throws -> T {
        guard isNetworkReachable else { throw APIError.networkError }

        let (data, response) = try await performTransportRequest(
            allowsFailover: retryOnTransportFailure
        ) { baseURL in
            guard var components = URLComponents(string: "\(baseURL)\(path)") else {
                throw APIError.invalidURL
            }
            if let query, !query.isEmpty {
                components.queryItems = query.map {
                    URLQueryItem(name: $0.key, value: $0.value)
                }
            }
            guard let url = components.url else { throw APIError.invalidURL }
            var request = URLRequest(url: url)
            request.httpMethod = "DELETE"
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            applyAuthentication(to: &request)
            return request
        }
        try validate(response: response, data: data)

        if data.isEmpty, let empty = EmptyResponse() as? T {
            return empty
        }
        return try await decode(T.self, from: data)
    }

    private func performRequest<T: Decodable & Sendable, B: Encodable>(
        path: String,
        method: String,
        body: B,
        retryOnTransportFailure: Bool,
        usesAuthentication: Bool,
        timeout: TimeInterval? = nil
    ) async throws -> T {
        guard isNetworkReachable else { throw APIError.networkError }
        let encoder = JSONEncoder()
        let encodedBody = try encoder.encode(body)
        let (data, response) = try await performTransportRequest(
            allowsFailover: retryOnTransportFailure
        ) { baseURL in
            guard let url = URL(string: "\(baseURL)\(path)") else {
                throw APIError.invalidURL
            }
            var request = URLRequest(url: url)
            request.httpMethod = method
            if let timeout {
                request.timeoutInterval = timeout
            }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.httpBody = encodedBody
            if usesAuthentication {
                applyAuthentication(to: &request)
            }
            return request
        }
        try validate(response: response, data: data)

        // 处理空响应
        if data.isEmpty, let empty = EmptyResponse() as? T {
            return empty
        }
        return try await decode(T.self, from: data)
    }

    private func performTransportRequest(
        allowsFailover: Bool,
        makeRequest: (String) throws -> URLRequest
    ) async throws -> (Data, URLResponse) {
        let initialURL = serverURL
        do {
            return try await session.data(for: makeRequest(initialURL))
        } catch {
            guard allowsFailover,
                  shouldFailover(for: error),
                  let alternateURL = await alternateRoute(afterFailureAt: initialURL) else {
                throw error
            }
            return try await session.data(for: makeRequest(alternateURL))
        }
    }

    private func decode<T: Decodable & Sendable>(_ type: T.Type, from data: Data) async throws -> T {
        do {
            let task = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                return try JSONDecoder().decode(T.self, from: data)
            }
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
        } catch is DecodingError {
            throw APIError.dataFormat
        }
    }

    private func validate(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw APIError.networkError
        }
        if http.statusCode == 401 {
            isLoggedIn = false
            currentUser = nil
            aiStatus = nil
            ttsStatus = nil
            throw APIError.unauthorized
        }
        if http.statusCode < 200 || http.statusCode >= 300 {
            let message = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw APIError.serverError(http.statusCode, message)
        }
    }
}

// MARK: - 辅助类型

struct EmptyBody: Encodable, Sendable {}

private struct ChapterRecapBody: Encodable, Sendable {
    let chapterIndex: Int
    let targetLang: String
}

private struct TranslatePageBody: Encodable, Sendable {
    let pageIndex: Int
    let sourceLang: String
    let targetLang: String
}

private struct RecommendGoalBody: Encodable, Sendable {
    let targetLang: String
}

struct EmptyResponse: Decodable, Sendable {
    init() {}
    init(from decoder: Decoder) throws {}
}

struct AuthMeResponse: Decodable, Sendable {
    let user: AuthUser?
    let needsSetup: Bool?
}

struct AuthLoginResponse: Decodable, Sendable {
    let user: AuthUser
}

struct SiteSettingsResponse: Decodable, Sendable {
    let siteName: String?
}

private struct AuthenticatedServerRouteFingerprint: Sendable {
    let fingerprint: ServerRouteFingerprint
    let usesCookie: Bool
}

private enum ServerRouteCredential: Sendable {
    case bearer(String)
    case cookie(String)

    var usesCookie: Bool {
        if case .cookie = self { return true }
        return false
    }
}

private enum ServerFingerprintResult: Sendable {
    case success(AuthenticatedServerRouteFingerprint)
    case authenticationFailed(String)
    case unavailable(String)
    case unreachable(String)

    var failureMessage: String? {
        switch self {
        case .success: return nil
        case .authenticationFailed(let message), .unavailable(let message), .unreachable(let message):
            return message
        }
    }
}

private enum VerificationDataResult: Sendable {
    case success(Data)
    case authenticationFailed(String)
    case unavailable(String)
    case unreachable(String)
}

struct RatingBody: Encodable, Sendable {
    let rating: Int?
}

struct PageBody: Encodable, Sendable {
    let page: Int
    let totalPages: Int?
    let positionRatio: Double?
}

struct ReadingActivityBody: Encodable, Sendable {
    let clientSessionId: String
    let page: Int
    let totalPages: Int
    let positionRatio: Double?
    let activeSeconds: Int
    let sequence: Int
    let finalize: Bool
    let trackProgress: Bool
}

struct UpsertBookmarkBody: Encodable, Sendable {
    let id: String
    let pageIndex: Int
    let positionRatio: Double
    let chapterTitle: String
    let name: String
    let note: String
    let createdAt: Int64
    let updatedAt: Int64
}

struct UpdateBookmarkBody: Encodable, Sendable {
    let name: String
    let note: String
}

struct UpsertHighlightBody: Encodable, Sendable {
    let id: String
    let chapterIndex: Int
    let chapterTitle: String
    let text: String
    let note: String
    let color: String
    let startOffset: Int
    let createdAt: Int64
    let updatedAt: Int64
}

struct UpdateHighlightBody: Encodable, Sendable {
    let note: String
    let color: String
}

struct SaveReaderPreferenceBody: Encodable, Sendable {
    let scope: String
    let prefs: [String: ReaderPreferenceValue]
}

struct UpdateProfileBody: Encodable, Sendable {
    let action: String
    let nickname: String

    init(nickname: String) {
        self.action = "updateProfile"
        self.nickname = nickname
    }
}

struct ChangePasswordBody: Encodable, Sendable {
    let action: String
    let oldPassword: String
    let newPassword: String

    init(oldPassword: String, newPassword: String) {
        self.action = "changePassword"
        self.oldPassword = oldPassword
        self.newPassword = newPassword
    }
}

struct BatchDeleteComicsBody: Encodable, Sendable {
    let action: String
    let comicIds: [String]
    let deleteFiles: Bool
    let deleteEditions: Bool

    init(comicIds: [String], deleteFiles: Bool, deleteEditions: Bool) {
        self.action = "delete"
        self.comicIds = comicIds
        self.deleteFiles = deleteFiles
        self.deleteEditions = deleteEditions
    }
}

struct BatchFavoriteComicsBody: Encodable, Sendable {
    let action: String
    let comicIds: [String]
    let isFavorite: Bool

    init(comicIds: [String], isFavorite: Bool) {
        self.action = isFavorite ? "favorite" : "unfavorite"
        self.comicIds = comicIds
        self.isFavorite = isFavorite
    }
}

struct ComicMapResponse: Decodable, Sendable {
    let map: [String: [Int]]
}

enum APIError: LocalizedError {
    case invalidURL
    case invalidAPIKey
    case secureStorage
    case networkError
    case unauthorized
    case serverError(Int, String)
    case dataFormat

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "无效的 URL"
        case .invalidAPIKey: return "API Key 无效、已过期或已被撤销"
        case .secureStorage: return "无法访问本机 Keychain"
        case .networkError: return "网络连接失败"
        case .unauthorized: return "登录已过期，请重新登录"
        case .serverError(let code, let msg):
            if let data = msg.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let errMsg = obj["error"] as? String,
               !errMsg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "服务器错误 (\(code)): \(errMsg)"
            }
            return "服务器错误 (\(code)): \(msg)"
        case .dataFormat: return "数据格式异常，请检查服务器版本"
        }
    }
}

extension Notification.Name {
    static let serverRouteDidChange = Notification.Name("serverRouteDidChange")
}
