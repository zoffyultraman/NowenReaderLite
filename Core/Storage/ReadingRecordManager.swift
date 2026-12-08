import Foundation

// MARK: - UserDefaults Key 常量

enum UserDefaultsKey {
    static let serverURL = "server_url"
    static let backupServerURL = "backup_server_url"
    static let serverRouteMode = "server_route_mode"
    static let serverRouteIdentities = "server_route_identities"
    static let novelFontSize = "novel_font_size"
    static let novelLineSpacing = "novel_line_spacing"
    static let novelLetterSpacing = "novel_letter_spacing"
    static let readingRecords = "reading_records"
    static let audiobookRate = "audiobook_rate"
    static let audiobookVoice = "audiobook_voice"
    static let audiobookMultiVoice = "audiobook_multi_voice"

    static func activeServerRoute(for primaryURL: String) -> String {
        "active_server_route_\(primaryURL)"
    }

    static func cookiePreferredRoutes(for primaryURL: String) -> String {
        "cookie_preferred_routes_\(primaryURL)"
    }
}

// MARK: - 阅读记录管理器

@MainActor
final class ReadingRecordManager {
    static let shared = ReadingRecordManager()
    private let defaults = UserDefaults.standard

    struct Record: Codable, Sendable {
        let chapter: Int
        let page: Int
        let totalPages: Int?
        let positionRatio: Double?
        let timestamp: Date

        init(
            chapter: Int,
            page: Int,
            totalPages: Int? = nil,
            positionRatio: Double? = nil,
            timestamp: Date = Date()
        ) {
            self.chapter = chapter
            self.page = page
            self.totalPages = totalPages
            self.positionRatio = positionRatio.map { min(max($0, 0.0), 1.0) }
            self.timestamp = timestamp
        }
    }

    // 内存缓存，避免每次读写都做 JSON 编解码
    private var cache: [String: Record]?
    // 节流写入
    private var flushTask: Task<Void, Never>?
    private var writeTask: Task<Void, Never>?
    private let flushDelay: UInt64 = 1_000_000_000 // 1 秒

    private init() {}

    func save(
        comicId: String,
        chapter: Int,
        page: Int,
        totalPages: Int? = nil,
        positionRatio: Double? = nil
    ) {
        ensureCacheLoaded()
        cache?[comicId] = Record(
            chapter: chapter,
            page: page,
            totalPages: totalPages,
            positionRatio: positionRatio,
            timestamp: Date()
        )
        scheduleFlush()
    }

    func load(comicId: String) -> Record? {
        ensureCacheLoaded()
        return cache?[comicId]
    }

    func remove(comicId: String) {
        ensureCacheLoaded()
        guard cache?.removeValue(forKey: comicId) != nil else { return }
        scheduleFlush()
    }

    /// 清除超过 30 天的过期记录
    func cleanup(olderThan days: Int = 30) {
        let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? Date()
        ensureCacheLoaded()
        guard let current = cache else { return }
        let filtered = current.filter { $0.value.timestamp >= cutoff }
        guard filtered.count != current.count else { return }
        cache = filtered
        flush()
    }

    // MARK: - Private

    private func ensureCacheLoaded() {
        if cache != nil { return }
        guard let data = defaults.data(forKey: UserDefaultsKey.readingRecords),
              let records = try? JSONDecoder().decode([String: Record].self, from: data) else {
            cache = [:]
            return
        }
        let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
        let filtered = records.filter { $0.value.timestamp >= cutoff }
        cache = filtered
        if filtered.count != records.count {
            scheduleFlush()
        }
    }

    /// 节流：1 秒内的多次 save 只触发一次磁盘写入
    private func scheduleFlush() {
        flushTask?.cancel()
        flushTask = Task {
            try? await Task.sleep(nanoseconds: flushDelay)
            guard !Task.isCancelled else { return }
            self.flush()
        }
    }

    /// 立即在后台序列化并写入磁盘
    private func flush() {
        guard let snapshot = cache else { return }
        writeTask?.cancel()
        writeTask = Task.detached(priority: .utility) {
            guard !Task.isCancelled,
                  let data = try? JSONEncoder().encode(snapshot),
                  !Task.isCancelled else {
                return
            }
            UserDefaults.standard.set(data, forKey: UserDefaultsKey.readingRecords)
        }
    }
}

// MARK: - 小说跨端阅读位置解析器

struct NovelInitialPositionDecision: Equatable, Sendable {
    let chapter: Int
    let ratio: Double?
    let useLocalExactPage: Bool
}

enum NovelReadingPositionResolver: Sendable {
    /// 解析服务端时间字符串并统一转为 UTC；无时区后缀的时间按 UTC 解释，
    /// 避免设备本地时区偏移导致服务端时间被误判为更新。
    static func parseServerTimestamp(_ raw: String?) -> Date? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }

        // 1) Go time.Time.String(): "2026-12-06 10:20:30.123456 +0000 UTC m=+0.123"
        if let goNormalized = normalizeGoTimestamp(trimmed) {
            return parseISO8601(goNormalized)
        }

        // 2) 带显式时区（Z / z / +HH:MM / -HH:MM / +HHMM / -HHMM）
        if let zonedNormalized = normalizeExplicitTimezoneTimestamp(trimmed) {
            return parseISO8601(zonedNormalized)
        }

        // 3) 无时区后缀（如 SQLite "YYYY-MM-DD HH:MM:SS"），按 UTC 解释
        let naiveISO: String
        if trimmed.contains("T") {
            naiveISO = "\(trimmed)Z"
        } else if let spaceIndex = trimmed.firstIndex(of: " ") {
            var replaced = trimmed
            replaced.replaceSubrange(spaceIndex...spaceIndex, with: "T")
            naiveISO = "\(replaced)Z"
        } else {
            naiveISO = "\(trimmed)Z"
        }
        return parseISO8601(naiveISO)
    }

    /// 根据服务端进度与本机缓存决定初始章节及章内恢复位置。
    ///
    /// 同章节内若服务端未返回有效的 `positionRatio`、时间不比本机新，或比例与本机接近（<= 0.01），
    /// 则保留本机精确页码与比例；绝不将其他章节的 `positionRatio` 套用到不匹配的章节。
    static func resolve(
        totalChapters: Int,
        initialChapter: Int,
        localRecord: ReadingRecordManager.Record?,
        serverChapter: Int?,
        serverPositionRatio: Double?,
        serverReadAt: Date?
    ) -> NovelInitialPositionDecision {
        let clampedServerRatio: Double
        if let rawRatio = serverPositionRatio, rawRatio.isFinite {
            clampedServerRatio = min(max(rawRatio, 0.0), 1.0)
        } else {
            clampedServerRatio = 0.0
        }

        let validLocal: ReadingRecordManager.Record?
        if let record = localRecord,
           record.chapter >= 0,
           (totalChapters <= 0 || record.chapter < totalChapters) {
            validLocal = record
        } else {
            validLocal = nil
        }

        let validServerChapter: Int?
        if let chapter = serverChapter,
           chapter >= 0,
           (totalChapters <= 0 || chapter < totalChapters) {
            validServerChapter = chapter
        } else {
            validServerChapter = nil
        }

        let serverIsNewer: Bool
        if let serverReadAt {
            if let localTimestamp = validLocal?.timestamp {
                serverIsNewer = serverReadAt > localTimestamp
            } else {
                serverIsNewer = true
            }
        } else {
            serverIsNewer = false
        }

        if let local = validLocal {
            let localRatio: Double
            if let storedRatio = local.positionRatio, storedRatio.isFinite {
                localRatio = min(max(storedRatio, 0.0), 1.0)
            } else if let totalPages = local.totalPages, totalPages > 1 {
                localRatio = min(max(Double(max(0, local.page - 1)) / Double(totalPages - 1), 0.0), 1.0)
            } else {
                localRatio = 0.0
            }

            if let srvChapter = validServerChapter, local.chapter == srvChapter {
                let matchesSavedRatio = abs(clampedServerRatio - localRatio) <= 0.01
                if clampedServerRatio <= 0 || !serverIsNewer || matchesSavedRatio {
                    return NovelInitialPositionDecision(
                        chapter: local.chapter,
                        ratio: local.positionRatio,
                        useLocalExactPage: true
                    )
                }
                return NovelInitialPositionDecision(
                    chapter: local.chapter,
                    ratio: clampedServerRatio,
                    useLocalExactPage: false
                )
            }

            if !serverIsNewer || validServerChapter == nil {
                return NovelInitialPositionDecision(
                    chapter: local.chapter,
                    ratio: local.positionRatio,
                    useLocalExactPage: true
                )
            }

            let targetChapter = validServerChapter!
            return NovelInitialPositionDecision(
                chapter: targetChapter,
                ratio: clampedServerRatio > 0 ? clampedServerRatio : nil,
                useLocalExactPage: false
            )
        }

        let fallbackChapter = totalChapters > 0
            ? min(max(initialChapter, 0), totalChapters - 1)
            : max(0, initialChapter)

        if let srvChapter = validServerChapter,
           (serverIsNewer || srvChapter > 0 || clampedServerRatio > 0) {
            let startChapter = (srvChapter > 0 || serverIsNewer) ? srvChapter : fallbackChapter
            let resolvedRatio: Double? = (startChapter == srvChapter && clampedServerRatio > 0)
                ? clampedServerRatio
                : nil
            return NovelInitialPositionDecision(
                chapter: startChapter,
                ratio: resolvedRatio,
                useLocalExactPage: false
            )
        }

        return NovelInitialPositionDecision(
            chapter: fallbackChapter,
            ratio: nil,
            useLocalExactPage: false
        )
    }

    // MARK: - Timestamp Helpers

    private static func normalizeGoTimestamp(_ text: String) -> String? {
        let pattern = #"^(\d{4}-\d{2}-\d{2})\s+(\d{2}:\d{2}:\d{2}(?:\.\d+)?)\s+([+-]\d{4})\s+[A-Z]+(?:\s+m=[+-]\d+\.\d+)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let dateRange = Range(match.range(at: 1), in: text),
              let timeRange = Range(match.range(at: 2), in: text),
              let offsetRange = Range(match.range(at: 3), in: text) else {
            return nil
        }
        let offset = String(text[offsetRange])
        let splitIdx = offset.index(offset.startIndex, offsetBy: 3)
        let isoOffset = "\(offset[..<splitIdx]):\(offset[splitIdx...])"
        return "\(text[dateRange])T\(text[timeRange])\(isoOffset)"
    }

    private static func normalizeExplicitTimezoneTimestamp(_ text: String) -> String? {
        let zonePattern = #"(?:[Zz]|[+-]\d{2}:?\d{2})$"#
        guard let regex = try? NSRegularExpression(pattern: zonePattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let zoneRange = Range(match.range, in: text) else {
            return nil
        }
        var prefix = String(text[..<zoneRange.lowerBound])
        if let spaceIdx = prefix.firstIndex(of: " "), !prefix.contains("T") {
            prefix.replaceSubrange(spaceIdx...spaceIdx, with: "T")
        }
        var zone = String(text[zoneRange])
        if zone == "z" {
            zone = "Z"
        } else if zone.count == 5, (zone.hasPrefix("+") || zone.hasPrefix("-")) {
            let splitIdx = zone.index(zone.startIndex, offsetBy: 3)
            zone = "\(zone[..<splitIdx]):\(zone[splitIdx...])"
        }
        return prefix + zone
    }

    private static func parseISO8601(_ iso: String) -> Date? {
        let normalized = normalizeFractionalSeconds(iso)
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFrac.date(from: normalized) {
            return date
        }
        let basic = ISO8601DateFormatter()
        basic.formatOptions = [.withInternetDateTime]
        return basic.date(from: normalized)
    }

    /// ISO8601DateFormatter 在部分系统版本中对超长纳秒位数兼容不佳，统一规范为 3 位毫秒。
    private static func normalizeFractionalSeconds(_ iso: String) -> String {
        let pattern = #"\.(\d+)(?=[Z+-])"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: iso, range: NSRange(iso.startIndex..., in: iso)),
              let digitsRange = Range(match.range(at: 1), in: iso) else {
            return iso
        }
        let digits = String(iso[digitsRange])
        let millis: String
        if digits.count >= 3 {
            millis = String(digits.prefix(3))
        } else {
            millis = digits + String(repeating: "0", count: 3 - digits.count)
        }
        var result = iso
        result.replaceSubrange(digitsRange, with: millis)
        return result
    }
}
