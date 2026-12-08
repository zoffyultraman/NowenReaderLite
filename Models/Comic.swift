import Foundation

// MARK: - 多格式版本与物理目录位置模型

/// 单个格式版本对应的书库相对目录与（管理员可见的）物理路径
struct ComicFileLocation: Codable, Equatable, Hashable, Sendable {
    let libraryId: String
    let libraryName: String
    let filename: String
    let relativePath: String
    let relativeDir: String
    let baseName: String
    let format: String
    let editionLabel: String?
    let canDownload: Bool
    let canManage: Bool
    let rootPath: String?
    let realDirPath: String?
    let absolutePath: String?
    let existsOnDisk: Bool?

    init(
        libraryId: String = "",
        libraryName: String = "",
        filename: String = "",
        relativePath: String = "",
        relativeDir: String = "",
        baseName: String = "",
        format: String = "",
        editionLabel: String? = nil,
        canDownload: Bool = false,
        canManage: Bool = false,
        rootPath: String? = nil,
        realDirPath: String? = nil,
        absolutePath: String? = nil,
        existsOnDisk: Bool? = nil
    ) {
        self.libraryId = libraryId
        self.libraryName = libraryName
        self.filename = filename
        self.relativePath = relativePath
        self.relativeDir = relativeDir
        self.baseName = baseName
        self.format = format.uppercased()
        self.editionLabel = editionLabel
        self.canDownload = canDownload
        self.canManage = canManage
        self.rootPath = rootPath
        self.realDirPath = realDirPath
        self.absolutePath = absolutePath
        self.existsOnDisk = existsOnDisk
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        libraryId = try container.decodeIfPresent(String.self, forKey: .libraryId) ?? ""
        libraryName = try container.decodeIfPresent(String.self, forKey: .libraryName) ?? ""
        filename = try container.decodeIfPresent(String.self, forKey: .filename) ?? ""
        relativePath = try container.decodeIfPresent(String.self, forKey: .relativePath) ?? ""
        relativeDir = try container.decodeIfPresent(String.self, forKey: .relativeDir) ?? ""
        baseName = try container.decodeIfPresent(String.self, forKey: .baseName) ?? ""
        format = (try container.decodeIfPresent(String.self, forKey: .format) ?? "").uppercased()
        editionLabel = try container.decodeIfPresent(String.self, forKey: .editionLabel)
        canDownload = try container.decodeIfPresent(Bool.self, forKey: .canDownload) ?? false
        canManage = try container.decodeIfPresent(Bool.self, forKey: .canManage) ?? false
        rootPath = try container.decodeIfPresent(String.self, forKey: .rootPath)
        realDirPath = try container.decodeIfPresent(String.self, forKey: .realDirPath)
        absolutePath = try container.decodeIfPresent(String.self, forKey: .absolutePath)
        existsOnDisk = try container.decodeIfPresent(Bool.self, forKey: .existsOnDisk)
    }

    var displayLibraryName: String {
        if !libraryName.isEmpty { return libraryName }
        return libraryId.isEmpty ? "默认书库" : libraryId
    }

    var displayRelativeSummary: String {
        let dir = relativeDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = baseName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !dir.isEmpty || !name.isEmpty {
            let pathPart = dir.isEmpty ? "" : " / \(dir)"
            let basePart = name.isEmpty ? "" : " · \(name)"
            return "\(displayLibraryName)\(pathPart)\(basePart)"
        }
        let rel = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        return rel.isEmpty ? displayLibraryName : "\(displayLibraryName) / \(rel)"
    }

    var isImageFolder: Bool {
        filename.hasSuffix("/") || format.uppercased() == "FOLDER"
    }
}

/// 同一本书下的单个格式/版本条目
struct ComicEditionInfo: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String { comicId }
    let comicId: String
    let title: String
    let format: String
    let editionLabel: String?
    let isCurrent: Bool
    let isFormatPrimary: Bool
    let isPreferred: Bool
    let detectionSource: String?
    let fileSize: Int64
    let pageCount: Int
    let lastReadPage: Int
    let lastReadAt: String?
    let readingStatus: String?
    let totalReadTime: Int
    let readerUrl: String?
    let downloadUrl: String?
    let fileLocation: ComicFileLocation?

    init(
        comicId: String,
        title: String = "",
        format: String = "",
        editionLabel: String? = nil,
        isCurrent: Bool = false,
        isFormatPrimary: Bool = false,
        isPreferred: Bool = false,
        detectionSource: String? = nil,
        fileSize: Int64 = 0,
        pageCount: Int = 0,
        lastReadPage: Int = 0,
        lastReadAt: String? = nil,
        readingStatus: String? = nil,
        totalReadTime: Int = 0,
        readerUrl: String? = nil,
        downloadUrl: String? = nil,
        fileLocation: ComicFileLocation? = nil
    ) {
        self.comicId = comicId
        self.title = title
        self.format = format.uppercased()
        self.editionLabel = editionLabel
        self.isCurrent = isCurrent
        self.isFormatPrimary = isFormatPrimary
        self.isPreferred = isPreferred
        self.detectionSource = detectionSource
        self.fileSize = fileSize
        self.pageCount = pageCount
        self.lastReadPage = lastReadPage
        self.lastReadAt = lastReadAt
        self.readingStatus = readingStatus
        self.totalReadTime = totalReadTime
        self.readerUrl = readerUrl
        self.downloadUrl = downloadUrl
        self.fileLocation = fileLocation
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        comicId = try container.decodeIfPresent(String.self, forKey: .comicId) ?? ""
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        format = (try container.decodeIfPresent(String.self, forKey: .format) ?? "").uppercased()
        editionLabel = try container.decodeIfPresent(String.self, forKey: .editionLabel)
        isCurrent = try container.decodeIfPresent(Bool.self, forKey: .isCurrent) ?? false
        isFormatPrimary = try container.decodeIfPresent(Bool.self, forKey: .isFormatPrimary) ?? false
        isPreferred = try container.decodeIfPresent(Bool.self, forKey: .isPreferred) ?? false
        detectionSource = try container.decodeIfPresent(String.self, forKey: .detectionSource)
        fileSize = try container.decodeIfPresent(Int64.self, forKey: .fileSize) ?? 0
        pageCount = max(0, try container.decodeIfPresent(Int.self, forKey: .pageCount) ?? 0)
        lastReadPage = max(0, try container.decodeIfPresent(Int.self, forKey: .lastReadPage) ?? 0)
        lastReadAt = try container.decodeIfPresent(String.self, forKey: .lastReadAt)
        readingStatus = try container.decodeIfPresent(String.self, forKey: .readingStatus)
        totalReadTime = max(0, try container.decodeIfPresent(Int.self, forKey: .totalReadTime) ?? 0)
        readerUrl = try container.decodeIfPresent(String.self, forKey: .readerUrl)
        downloadUrl = try container.decodeIfPresent(String.self, forKey: .downloadUrl)
        fileLocation = try container.decodeIfPresent(ComicFileLocation.self, forKey: .fileLocation)
    }

    var isPdf: Bool {
        format.uppercased() == "PDF" || fileLocation?.filename.lowercased().hasSuffix(".pdf") == true
    }

    var isImageFolder: Bool {
        format.uppercased() == "FOLDER" || fileLocation?.isImageFolder == true
    }

    var canDownloadOriginalFile: Bool {
        let hasDownloadURL = !(downloadUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return (fileLocation?.canDownload == true || hasDownloadURL) && !isImageFolder
    }

    var displayFormat: String {
        let trimmed = format.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed.uppercased() }
        let extracted = Comic.extractFormat(from: fileLocation?.filename)
        return extracted.isEmpty ? "BOOK" : extracted
    }

    var displayChipLabel: String {
        let label = (editionLabel ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? displayFormat : "\(displayFormat) · \(label)"
    }

    var hasReadingProgress: Bool {
        (lastReadAt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            || lastReadPage > 0
            || readingStatus == "reading"
            || readingStatus == "finished"
    }

    var progress: Int {
        if readingStatus == "finished" { return 100 }
        guard pageCount > 0, hasReadingProgress else { return 0 }
        let current = min(max(lastReadPage + 1, 0), pageCount)
        let percent = Int((Double(current) / Double(pageCount) * 100).rounded())
        return min(100, max(1, percent))
    }
}

// MARK: - 漫画/小说数据模型

struct Comic: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let author: String?
    let publisher: String?
    let description: String?
    let genre: String?
    let language: String?
    let year: Int?
    let pageCount: Int
    let fileSize: Int64?
    let lastReadPage: Int
    let lastReadPositionRatio: Double?
    let totalReadTime: Int?
    let readingStatus: String?
    let lastReadAt: String?
    let metadataSource: String?
    let coverUrl: String?
    let coverAspectRatio: Double?
    let rating: Double?
    let isFavorite: Bool
    let type: String? // "comic" | "novel"
    let filename: String?
    let titleSortKey: String?
    let sortOrder: Int?
    let libraryId: String?
    let canManage: Bool?
    let canDownload: Bool?
    let comicCount: Int?
    let relativePath: String?
    let format: String?
    let editionLabel: String?
    let editionGroupId: String?
    let formats: [String]?
    let editionCount: Int?
    let preferredComicId: String?
    let fileLocation: ComicFileLocation?
    let editions: [ComicEditionInfo]?
    let tags: [TagItem]?
    let categories: [CategoryItem]?

    init(
        id: String,
        title: String,
        author: String? = nil,
        publisher: String? = nil,
        description: String? = nil,
        genre: String? = nil,
        language: String? = nil,
        year: Int? = nil,
        pageCount: Int,
        fileSize: Int64? = nil,
        lastReadPage: Int,
        lastReadPositionRatio: Double? = nil,
        totalReadTime: Int? = nil,
        readingStatus: String? = nil,
        lastReadAt: String? = nil,
        metadataSource: String? = nil,
        coverUrl: String? = nil,
        coverAspectRatio: Double? = nil,
        rating: Double? = nil,
        isFavorite: Bool,
        type: String? = nil,
        filename: String? = nil,
        titleSortKey: String? = nil,
        sortOrder: Int? = nil,
        libraryId: String? = nil,
        canManage: Bool? = nil,
        canDownload: Bool? = nil,
        comicCount: Int? = nil,
        relativePath: String? = nil,
        format: String? = nil,
        editionLabel: String? = nil,
        editionGroupId: String? = nil,
        formats: [String]? = nil,
        editionCount: Int? = nil,
        preferredComicId: String? = nil,
        fileLocation: ComicFileLocation? = nil,
        editions: [ComicEditionInfo]? = nil,
        tags: [TagItem]? = nil,
        categories: [CategoryItem]? = nil
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.publisher = publisher
        self.description = description
        self.genre = genre
        self.language = language
        self.year = year
        self.pageCount = max(0, pageCount)
        self.fileSize = fileSize
        self.lastReadPage = max(0, lastReadPage)
        self.lastReadPositionRatio = lastReadPositionRatio.map { min(max($0, 0.0), 1.0) }
        self.totalReadTime = totalReadTime
        self.readingStatus = readingStatus
        self.lastReadAt = lastReadAt
        self.metadataSource = metadataSource
        self.coverUrl = coverUrl
        self.coverAspectRatio = coverAspectRatio
        self.rating = rating
        self.isFavorite = isFavorite
        self.type = type
        self.filename = filename
        self.titleSortKey = titleSortKey
        self.sortOrder = sortOrder
        self.libraryId = libraryId
        self.canManage = canManage
        self.canDownload = canDownload
        self.comicCount = comicCount
        self.relativePath = relativePath
        self.format = format?.uppercased()
        self.editionLabel = editionLabel
        self.editionGroupId = editionGroupId
        self.formats = formats?.map { $0.uppercased() }.filter { !$0.isEmpty }
        self.editionCount = editionCount
        self.preferredComicId = preferredComicId
        self.fileLocation = fileLocation
        self.editions = editions
        self.tags = tags
        self.categories = categories
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        author = try container.decodeIfPresent(String.self, forKey: .author)
        publisher = try container.decodeIfPresent(String.self, forKey: .publisher)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        genre = try container.decodeIfPresent(String.self, forKey: .genre)
        language = try container.decodeIfPresent(String.self, forKey: .language)
        year = try container.decodeIfPresent(Int.self, forKey: .year)
        pageCount = max(0, try container.decodeIfPresent(Int.self, forKey: .pageCount) ?? 0)
        fileSize = try container.decodeIfPresent(Int64.self, forKey: .fileSize)
        lastReadPage = max(0, try container.decodeIfPresent(Int.self, forKey: .lastReadPage) ?? 0)
        if let ratio = try container.decodeIfPresent(Double.self, forKey: .lastReadPositionRatio) {
            lastReadPositionRatio = min(max(ratio, 0.0), 1.0)
        } else {
            lastReadPositionRatio = nil
        }
        totalReadTime = try container.decodeIfPresent(Int.self, forKey: .totalReadTime)
        readingStatus = try container.decodeIfPresent(String.self, forKey: .readingStatus)
        lastReadAt = try container.decodeIfPresent(String.self, forKey: .lastReadAt)
        metadataSource = try container.decodeIfPresent(String.self, forKey: .metadataSource)
        coverUrl = try container.decodeIfPresent(String.self, forKey: .coverUrl)
        coverAspectRatio = try container.decodeIfPresent(Double.self, forKey: .coverAspectRatio)
        rating = try container.decodeIfPresent(Double.self, forKey: .rating)
        isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        type = try container.decodeIfPresent(String.self, forKey: .type)
        filename = try container.decodeIfPresent(String.self, forKey: .filename)
        titleSortKey = try container.decodeIfPresent(String.self, forKey: .titleSortKey)
        sortOrder = try container.decodeIfPresent(Int.self, forKey: .sortOrder)
        libraryId = try container.decodeIfPresent(String.self, forKey: .libraryId)
        canManage = try container.decodeIfPresent(Bool.self, forKey: .canManage)
        canDownload = try container.decodeIfPresent(Bool.self, forKey: .canDownload)
        comicCount = try container.decodeIfPresent(Int.self, forKey: .comicCount)
        relativePath = try container.decodeIfPresent(String.self, forKey: .relativePath)
        format = try container.decodeIfPresent(String.self, forKey: .format)?.uppercased()
        editionLabel = try container.decodeIfPresent(String.self, forKey: .editionLabel)
        editionGroupId = try container.decodeIfPresent(String.self, forKey: .editionGroupId)
        formats = try container.decodeIfPresent([String].self, forKey: .formats)?
            .map { $0.uppercased() }
            .filter { !$0.isEmpty }
        editionCount = try container.decodeIfPresent(Int.self, forKey: .editionCount)
        preferredComicId = try container.decodeIfPresent(String.self, forKey: .preferredComicId)
        fileLocation = try container.decodeIfPresent(ComicFileLocation.self, forKey: .fileLocation)
        editions = try container.decodeIfPresent([ComicEditionInfo].self, forKey: .editions)
        tags = try container.decodeIfPresent([TagItem].self, forKey: .tags)
        categories = try container.decodeIfPresent([CategoryItem].self, forKey: .categories)
    }

    static func extractFormat(from filename: String?) -> String {
        guard let filename else { return "" }
        let cleaned = filename
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "" }
        if cleaned.hasSuffix("/") { return "FOLDER" }
        guard let dotIndex = cleaned.lastIndex(of: ".") else { return "" }
        let nextIndex = cleaned.index(after: dotIndex)
        guard nextIndex < cleaned.endIndex else { return "" }
        return String(cleaned[nextIndex...]).uppercased()
    }

    var formatBadge: String {
        if isSeriesShelfItem { return "" }
        let normalizedFormats = (formats ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
            .filter { !$0.isEmpty }
        let explicitFormat = (format ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let primary = !explicitFormat.isEmpty
            ? explicitFormat
            : Self.extractFormat(from: filename ?? fileLocation?.filename)

        if normalizedFormats.count > 1 {
            return "\(normalizedFormats[0]) +\(normalizedFormats.count - 1)"
        }
        let resolvedCount = max(editionCount ?? 0, editions?.count ?? 0)
        if resolvedCount > 1 {
            let lead = normalizedFormats.first ?? primary
            return lead.isEmpty ? "\(resolvedCount)版" : "\(lead) · \(resolvedCount)版"
        }
        return normalizedFormats.first ?? primary
    }

    var isSeriesShelfItem: Bool {
        id.hasPrefix(Self.seriesShelfPrefix) && (filename == nil || filename == "__series__.cbz")
    }

    var seriesId: String? { Self.seriesId(from: id) }

    var seriesItemCount: Int {
        if let comicCount, comicCount > 0 { return comicCount }
        return max(pageCount, 0)
    }

    var hasReadingProgress: Bool {
        (lastReadAt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            || lastReadPage > 0
            || readingStatus == "reading"
            || readingStatus == "finished"
    }

    var displayPage: Int {
        let current = max(lastReadPage + 1, 0)
        if pageCount > 0 {
            return min(current, pageCount)
        }
        return current
    }

    var isFinished: Bool {
        if isSeriesShelfItem {
            let total = seriesItemCount
            return readingStatus == "finished" || (total > 0 && lastReadPage >= total)
        }
        return readingStatus == "finished"
            || (hasReadingProgress && pageCount > 0 && lastReadPage >= pageCount - 1)
    }

    var progress: Int {
        if isSeriesShelfItem {
            if isFinished { return 100 }
            let total = seriesItemCount
            guard total > 0, lastReadPage > 0 else { return 0 }
            let percent = Int((Double(lastReadPage) / Double(total) * 100).rounded())
            return min(100, max(0, percent))
        }
        guard pageCount > 0, hasReadingProgress else { return 0 }
        if readingStatus == "finished" { return 100 }
        let percent = Int((Double(displayPage) / Double(pageCount) * 100).rounded())
        return min(100, max(1, percent))
    }

    var seriesProgress: Int { progress }

    var isPdf: Bool {
        format?.uppercased() == "PDF"
            || filename?.lowercased().hasSuffix(".pdf") == true
            || fileLocation?.filename.lowercased().hasSuffix(".pdf") == true
    }

    var isNovel: Bool {
        type?.lowercased() == "novel" && !isPdf
    }

    var isImageFolder: Bool {
        format?.uppercased() == "FOLDER"
            || filename?.hasSuffix("/") == true
            || fileLocation?.isImageFolder == true
    }

    var canDownloadOriginalFile: Bool {
        (canDownload == true || fileLocation?.canDownload == true)
            && !isImageFolder
            && !isSeriesShelfItem
    }

    var resolvedEditions: [ComicEditionInfo] {
        if let editions, !editions.isEmpty {
            return editions
        }
        guard fileLocation != nil || !formatBadge.isEmpty || canDownload == true else {
            return []
        }
        return [
            ComicEditionInfo(
                comicId: id,
                title: title,
                format: format ?? Self.extractFormat(from: filename ?? fileLocation?.filename),
                editionLabel: editionLabel,
                isCurrent: true,
                isPreferred: true,
                fileSize: fileSize ?? 0,
                pageCount: pageCount,
                lastReadPage: lastReadPage,
                lastReadAt: lastReadAt,
                readingStatus: readingStatus,
                totalReadTime: totalReadTime ?? 0,
                downloadUrl: canDownloadOriginalFile ? "/api/comics/\(id)/download" : nil,
                fileLocation: fileLocation
            )
        ]
    }

    var sortTitle: String {
        guard let titleSortKey, !titleSortKey.isEmpty else { return title }
        return titleSortKey
    }

    enum ContentType: String {
        case comic, novel
    }

    var contentType: ContentType? {
        guard let type else { return nil }
        return ContentType(rawValue: type.lowercased())
    }

    enum CodingKeys: String, CodingKey {
        case id, title, author, publisher, description, genre, language
        case year, pageCount, fileSize, lastReadPage, lastReadPositionRatio, totalReadTime
        case readingStatus, lastReadAt, metadataSource, coverUrl
        case coverAspectRatio, rating, isFavorite, type, filename
        case titleSortKey, sortOrder
        case libraryId, canManage, canDownload, comicCount, relativePath
        case format, editionLabel, editionGroupId, formats, editionCount
        case preferredComicId, fileLocation, editions
        case tags, categories
    }

    static let seriesShelfPrefix = "series-"

    static func seriesId(from shelfId: String) -> String? {
        guard shelfId.hasPrefix(seriesShelfPrefix) else { return nil }
        return String(shelfId.dropFirst(seriesShelfPrefix.count))
    }
}

struct TagItem: Codable, Hashable, Sendable {
    let id: Int?
    let name: String
    let color: String?
}

struct CategoryItem: Codable, Hashable, Sendable {
    let id: Int
    let name: String
    let slug: String?
}

// MARK: - 列表响应

struct ComicListResponse: Codable, Sendable {
    let comics: [Comic]
    let total: Int
    let page: Int
    let pageSize: Int
    let totalPages: Int
    let nextCursor: String?
    let hasMore: Bool?

    init(
        comics: [Comic],
        total: Int,
        page: Int,
        pageSize: Int,
        totalPages: Int,
        nextCursor: String? = nil,
        hasMore: Bool? = nil
    ) {
        self.comics = comics
        self.total = total
        self.page = page
        self.pageSize = pageSize
        self.totalPages = totalPages
        self.nextCursor = nextCursor
        self.hasMore = hasMore
    }

    enum CodingKeys: String, CodingKey {
        case comics = "comics"
        case total, page, pageSize, totalPages
        case nextCursor, hasMore
    }
}

// MARK: - 页面列表

struct PageList: Codable, Sendable {
    let comicId: String?
    let title: String?
    let totalPages: Int
    let isNovel: Bool?
    let isPdf: Bool?
    let pages: [PageEntry]?
}

struct PageEntry: Codable, Identifiable, Hashable, Sendable {
    let index: Int
    let name: String?
    let url: String?
    let title: String?
    let level: Int?
    let parentIndex: Int?
    let hasChildren: Bool?

    var id: Int { index }
}

// MARK: - 章节内容

struct ChapterContent: Codable, Equatable, Sendable {
    let title: String?
    let content: String?
    let chapterIndex: Int?
    let totalChapters: Int?
    let mimeType: String?
}

// MARK: - 云端书签与批注（Phase 2）

struct UserBookmark: Codable, Equatable, Identifiable, Hashable, Sendable {
    let id: String
    let userId: String?
    let comicId: String
    let pageIndex: Int
    let positionRatio: Double
    let chapterTitle: String
    var name: String
    var note: String
    let createdAt: Int64
    var updatedAt: Int64

    init(
        id: String,
        userId: String? = nil,
        comicId: String,
        pageIndex: Int,
        positionRatio: Double = 0,
        chapterTitle: String = "",
        name: String = "",
        note: String = "",
        createdAt: Int64 = 0,
        updatedAt: Int64 = 0
    ) {
        self.id = id
        self.userId = userId
        self.comicId = comicId
        self.pageIndex = max(0, pageIndex)
        self.positionRatio = min(max(positionRatio, 0.0), 1.0)
        self.chapterTitle = chapterTitle
        self.name = name
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        userId = try container.decodeIfPresent(String.self, forKey: .userId)
        comicId = try container.decodeIfPresent(String.self, forKey: .comicId) ?? ""
        pageIndex = max(0, try container.decodeIfPresent(Int.self, forKey: .pageIndex) ?? 0)
        let rawRatio = try container.decodeIfPresent(Double.self, forKey: .positionRatio) ?? 0
        positionRatio = min(max(rawRatio, 0.0), 1.0)
        chapterTitle = try container.decodeIfPresent(String.self, forKey: .chapterTitle) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        note = try container.decodeIfPresent(String.self, forKey: .note) ?? ""
        createdAt = try container.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
        updatedAt = try container.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? 0
    }
}

struct BookmarkListResponse: Codable, Sendable {
    let bookmarks: [UserBookmark]
}

struct BookmarkSingleResponse: Codable, Sendable {
    let bookmark: UserBookmark
}

struct UserHighlight: Codable, Equatable, Identifiable, Hashable, Sendable {
    let id: String
    let userId: String?
    let comicId: String
    let chapterIndex: Int
    let chapterTitle: String
    let text: String
    var note: String
    var color: String
    let startOffset: Int
    let createdAt: Int64
    var updatedAt: Int64

    init(
        id: String,
        userId: String? = nil,
        comicId: String,
        chapterIndex: Int,
        chapterTitle: String = "",
        text: String,
        note: String = "",
        color: String = "#fbbf24",
        startOffset: Int = -1,
        createdAt: Int64 = 0,
        updatedAt: Int64 = 0
    ) {
        self.id = id
        self.userId = userId
        self.comicId = comicId
        self.chapterIndex = max(0, chapterIndex)
        self.chapterTitle = chapterTitle
        self.text = text
        self.note = note
        let trimmedColor = color.trimmingCharacters(in: .whitespacesAndNewlines)
        self.color = trimmedColor.isEmpty ? "#fbbf24" : trimmedColor
        self.startOffset = startOffset
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        userId = try container.decodeIfPresent(String.self, forKey: .userId)
        comicId = try container.decodeIfPresent(String.self, forKey: .comicId) ?? ""
        chapterIndex = max(0, try container.decodeIfPresent(Int.self, forKey: .chapterIndex) ?? 0)
        chapterTitle = try container.decodeIfPresent(String.self, forKey: .chapterTitle) ?? ""
        text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
        note = try container.decodeIfPresent(String.self, forKey: .note) ?? ""
        let rawColor = (try container.decodeIfPresent(String.self, forKey: .color) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        color = rawColor.isEmpty ? "#fbbf24" : rawColor
        startOffset = try container.decodeIfPresent(Int.self, forKey: .startOffset) ?? -1
        createdAt = try container.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
        updatedAt = try container.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? 0
    }
}

struct HighlightListResponse: Codable, Sendable {
    let highlights: [UserHighlight]
}

struct HighlightSingleResponse: Codable, Sendable {
    let highlight: UserHighlight
}

// MARK: - 云端阅读偏好（Phase 2）

enum ReaderPreferenceValue: Codable, Equatable, Hashable, Sendable,
    ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByStringLiteral
{
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case null

    init(booleanLiteral value: Bool) {
        self = .bool(value)
    }

    init(integerLiteral value: Int) {
        self = .int(value)
    }

    init(floatLiteral value: Double) {
        self = .double(value)
    }

    init(stringLiteral value: String) {
        self = .string(value)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let boolValue = try? container.decode(Bool.self) {
            self = .bool(boolValue)
        } else if let intValue = try? container.decode(Int.self) {
            self = .int(intValue)
        } else if let doubleValue = try? container.decode(Double.self) {
            self = .double(doubleValue)
        } else if let stringValue = try? container.decode(String.self) {
            self = .string(stringValue)
        } else {
            self = .null
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value):
            try container.encode(value)
        case .int(let value):
            try container.encode(value)
        case .double(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        }
    }

    var boolValue: Bool? {
        switch self {
        case .bool(let value):
            return value
        case .int(let value):
            return value != 0
        case .double(let value):
            return value != 0
        case .string(let value):
            switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        case .null:
            return nil
        }
    }

    var intValue: Int? {
        switch self {
        case .int(let value):
            return value
        case .double(let value):
            return Int(value)
        case .bool(let value):
            return value ? 1 : 0
        case .string(let value):
            return Int(value.trimmingCharacters(in: .whitespacesAndNewlines))
        case .null:
            return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .double(let value):
            return value
        case .int(let value):
            return Double(value)
        case .bool(let value):
            return value ? 1.0 : 0.0
        case .string(let value):
            return Double(value.trimmingCharacters(in: .whitespacesAndNewlines))
        case .null:
            return nil
        }
    }

    var stringValue: String? {
        switch self {
        case .string(let value):
            return value
        case .int(let value):
            return String(value)
        case .double(let value):
            return String(value)
        case .bool(let value):
            return value ? "true" : "false"
        case .null:
            return nil
        }
    }
}

struct ScopedReaderPreferences: Codable, Equatable, Identifiable, Sendable {
    var id: String = "scoped-reader-preferences"
    var globalComic: [String: ReaderPreferenceValue]
    var globalNovel: [String: ReaderPreferenceValue]
    var seriesOverride: [String: ReaderPreferenceValue]?
    var comicOverride: [String: ReaderPreferenceValue]?
    var resolvedComic: [String: ReaderPreferenceValue]

    enum CodingKeys: String, CodingKey {
        case globalComic, globalNovel, seriesOverride, comicOverride, resolvedComic
    }

    init(
        id: String = "scoped-reader-preferences",
        globalComic: [String: ReaderPreferenceValue] = [:],
        globalNovel: [String: ReaderPreferenceValue] = [:],
        seriesOverride: [String: ReaderPreferenceValue]? = nil,
        comicOverride: [String: ReaderPreferenceValue]? = nil,
        resolvedComic: [String: ReaderPreferenceValue] = [:]
    ) {
        self.id = id
        self.globalComic = globalComic
        self.globalNovel = globalNovel
        self.seriesOverride = seriesOverride
        self.comicOverride = comicOverride
        self.resolvedComic = resolvedComic
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = "scoped-reader-preferences"
        globalComic = try container.decodeIfPresent([String: ReaderPreferenceValue].self, forKey: .globalComic) ?? [:]
        globalNovel = try container.decodeIfPresent([String: ReaderPreferenceValue].self, forKey: .globalNovel) ?? [:]
        seriesOverride = try container.decodeIfPresent([String: ReaderPreferenceValue].self, forKey: .seriesOverride)
        comicOverride = try container.decodeIfPresent([String: ReaderPreferenceValue].self, forKey: .comicOverride)
        resolvedComic = try container.decodeIfPresent([String: ReaderPreferenceValue].self, forKey: .resolvedComic) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(globalComic, forKey: .globalComic)
        try container.encode(globalNovel, forKey: .globalNovel)
        try container.encodeIfPresent(seriesOverride, forKey: .seriesOverride)
        try container.encodeIfPresent(comicOverride, forKey: .comicOverride)
        try container.encode(resolvedComic, forKey: .resolvedComic)
    }
}

// MARK: - 小说服务端全书搜索（Phase 3）

struct NovelSearchResultItem: Codable, Identifiable, Equatable, Sendable {
    let chapterIndex: Int
    let chapterTitle: String
    let matchText: String
    let matchCount: Int

    var id: Int { chapterIndex }

    init(
        chapterIndex: Int,
        chapterTitle: String,
        matchText: String,
        matchCount: Int
    ) {
        self.chapterIndex = max(0, chapterIndex)
        self.chapterTitle = chapterTitle
        self.matchText = matchText
        self.matchCount = max(0, matchCount)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        chapterIndex = max(0, try container.decodeIfPresent(Int.self, forKey: .chapterIndex) ?? 0)
        chapterTitle = try container.decodeIfPresent(String.self, forKey: .chapterTitle) ?? ""
        matchText = try container.decodeIfPresent(String.self, forKey: .matchText) ?? ""
        matchCount = max(0, try container.decodeIfPresent(Int.self, forKey: .matchCount) ?? 0)
    }
}

struct NovelSearchResponse: Codable, Equatable, Sendable {
    let query: String
    let totalChapters: Int
    let matchedChapters: Int
    let totalMatches: Int
    let truncated: Bool
    let results: [NovelSearchResultItem]

    init(
        query: String,
        totalChapters: Int,
        matchedChapters: Int,
        totalMatches: Int,
        truncated: Bool,
        results: [NovelSearchResultItem]
    ) {
        self.query = query
        self.totalChapters = max(0, totalChapters)
        self.matchedChapters = max(0, matchedChapters)
        self.totalMatches = max(0, totalMatches)
        self.truncated = truncated
        self.results = results
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        query = try container.decodeIfPresent(String.self, forKey: .query) ?? ""
        totalChapters = max(0, try container.decodeIfPresent(Int.self, forKey: .totalChapters) ?? 0)
        matchedChapters = max(0, try container.decodeIfPresent(Int.self, forKey: .matchedChapters) ?? 0)
        totalMatches = max(0, try container.decodeIfPresent(Int.self, forKey: .totalMatches) ?? 0)
        truncated = try container.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
        results = try container.decodeIfPresent([NovelSearchResultItem].self, forKey: .results) ?? []
    }
}

// MARK: - AI 状态与阅读辅助

struct CloudAIStatus: Codable, Equatable, Sendable {
    let configured: Bool
    let provider: String
    let model: String

    init(configured: Bool = false, provider: String = "", model: String = "") {
        self.configured = configured
        self.provider = provider
        self.model = model
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        configured = try container.decodeIfPresent(Bool.self, forKey: .configured) ?? false
        provider = try container.decodeIfPresent(String.self, forKey: .provider) ?? ""
        model = try container.decodeIfPresent(String.self, forKey: .model) ?? ""
    }
}

struct LocalAIStatus: Codable, Equatable, Sendable {
    let configured: Bool
    let running: Bool
    let engine: String
    let modelPath: String

    init(configured: Bool = false, running: Bool = false, engine: String = "", modelPath: String = "") {
        self.configured = configured
        self.running = running
        self.engine = engine
        self.modelPath = modelPath
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        configured = try container.decodeIfPresent(Bool.self, forKey: .configured) ?? false
        running = try container.decodeIfPresent(Bool.self, forKey: .running) ?? false
        engine = try container.decodeIfPresent(String.self, forKey: .engine) ?? ""
        modelPath = try container.decodeIfPresent(String.self, forKey: .modelPath) ?? ""
    }
}

struct AIStatusResponse: Codable, Equatable, Sendable {
    let cloudAI: CloudAIStatus
    let localAI: LocalAIStatus?

    init(cloudAI: CloudAIStatus = CloudAIStatus(), localAI: LocalAIStatus? = nil) {
        self.cloudAI = cloudAI
        self.localAI = localAI
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cloudAI = try container.decodeIfPresent(CloudAIStatus.self, forKey: .cloudAI) ?? CloudAIStatus()
        localAI = try container.decodeIfPresent(LocalAIStatus.self, forKey: .localAI)
    }
}

struct ChapterRecap: Codable, Equatable, Sendable {
    let summary: String
    let keyCharacters: String
    let lastCliffhanger: String

    init(summary: String = "", keyCharacters: String = "", lastCliffhanger: String = "") {
        self.summary = summary
        self.keyCharacters = keyCharacters
        self.lastCliffhanger = lastCliffhanger
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        keyCharacters = try container.decodeIfPresent(String.self, forKey: .keyCharacters) ?? ""
        lastCliffhanger = try container.decodeIfPresent(String.self, forKey: .lastCliffhanger) ?? ""
    }
}

struct ChapterRecapResponse: Codable, Sendable {
    let success: Bool?
    let recap: ChapterRecap?
    let error: String?
}

struct TranslatedBubble: Codable, Equatable, Sendable {
    let original: String
    let translated: String
    let position: String
    let type: String
    let speaker: String

    init(
        original: String = "",
        translated: String = "",
        position: String = "",
        type: String = "",
        speaker: String = ""
    ) {
        self.original = original
        self.translated = translated
        self.position = position
        self.type = type
        self.speaker = speaker
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        original = try container.decodeIfPresent(String.self, forKey: .original) ?? ""
        translated = try container.decodeIfPresent(String.self, forKey: .translated) ?? ""
        position = try container.decodeIfPresent(String.self, forKey: .position) ?? ""
        type = try container.decodeIfPresent(String.self, forKey: .type) ?? ""
        speaker = try container.decodeIfPresent(String.self, forKey: .speaker) ?? ""
    }

    var typeDisplayName: String {
        switch type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "dialog", "dialogue": return "对话"
        case "narration": return "旁白"
        case "sfx": return "拟声"
        case "sign": return "标牌"
        case "thought": return "内心"
        default:
            let trimmed = type.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "文本" : trimmed
        }
    }

    var positionDisplayName: String {
        switch position.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "top-left": return "左上"
        case "top-center", "top": return "顶部"
        case "top-right": return "右上"
        case "center-left", "left": return "左侧"
        case "center": return "中央"
        case "center-right", "right": return "右侧"
        case "bottom-left": return "左下"
        case "bottom-center", "bottom": return "底部"
        case "bottom-right": return "右下"
        default:
            return position.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

struct PageTranslation: Codable, Equatable, Sendable {
    let bubbles: [TranslatedBubble]
    let rawText: String
    let summary: String

    init(bubbles: [TranslatedBubble] = [], rawText: String = "", summary: String = "") {
        self.bubbles = bubbles
        self.rawText = rawText
        self.summary = summary
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bubbles = try container.decodeIfPresent([TranslatedBubble].self, forKey: .bubbles) ?? []
        rawText = try container.decodeIfPresent(String.self, forKey: .rawText) ?? ""
        summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
    }
}

struct PageTranslationResponse: Codable, Sendable {
    let success: Bool?
    let translation: PageTranslation?
    let cached: Bool?
    let error: String?
}

struct AIGoalRecommendation: Codable, Equatable, Sendable {
    let dailyMins: Int
    let dailyBooks: Int
    let weeklyMins: Int
    let weeklyBooks: Int
    let reasoning: String
    let encouragement: String

    init(
        dailyMins: Int = 30,
        dailyBooks: Int = 0,
        weeklyMins: Int = 180,
        weeklyBooks: Int = 0,
        reasoning: String = "",
        encouragement: String = ""
    ) {
        self.dailyMins = max(0, dailyMins)
        self.dailyBooks = max(0, dailyBooks)
        self.weeklyMins = max(0, weeklyMins)
        self.weeklyBooks = max(0, weeklyBooks)
        self.reasoning = reasoning
        self.encouragement = encouragement
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        dailyMins = max(0, try container.decodeIfPresent(Int.self, forKey: .dailyMins) ?? 0)
        dailyBooks = max(0, try container.decodeIfPresent(Int.self, forKey: .dailyBooks) ?? 0)
        weeklyMins = max(0, try container.decodeIfPresent(Int.self, forKey: .weeklyMins) ?? 0)
        weeklyBooks = max(0, try container.decodeIfPresent(Int.self, forKey: .weeklyBooks) ?? 0)
        reasoning = try container.decodeIfPresent(String.self, forKey: .reasoning) ?? ""
        encouragement = try container.decodeIfPresent(String.self, forKey: .encouragement) ?? ""
    }
}

struct AIGoalRecommendationResponse: Codable, Sendable {
    let success: Bool?
    let recommendation: AIGoalRecommendation?
    let error: String?
}

// MARK: - 个性化推荐与相似作品

struct ComicRecommendationItem: Codable, Equatable, Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let score: Double
    let reasons: [String]
    let aiReason: String?
    let coverUrl: String?
    let author: String?
    let genre: String?
    let filename: String?
    let tags: [TagItem]?

    init(
        id: String,
        title: String,
        score: Double = 0,
        reasons: [String] = [],
        aiReason: String? = nil,
        coverUrl: String? = nil,
        author: String? = nil,
        genre: String? = nil,
        filename: String? = nil,
        tags: [TagItem]? = nil
    ) {
        self.id = id
        self.title = title
        self.score = score
        self.reasons = reasons
        self.aiReason = aiReason
        self.coverUrl = coverUrl
        self.author = author
        self.genre = genre
        self.filename = filename
        self.tags = tags
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        score = try container.decodeIfPresent(Double.self, forKey: .score) ?? 0
        reasons = try container.decodeIfPresent([String].self, forKey: .reasons) ?? []
        aiReason = try container.decodeIfPresent(String.self, forKey: .aiReason)
        coverUrl = try container.decodeIfPresent(String.self, forKey: .coverUrl)
        author = try container.decodeIfPresent(String.self, forKey: .author)
        genre = try container.decodeIfPresent(String.self, forKey: .genre)
        filename = try container.decodeIfPresent(String.self, forKey: .filename)
        tags = try container.decodeIfPresent([TagItem].self, forKey: .tags)
    }

    var isNovel: Bool {
        guard let lower = filename?.lowercased() else { return false }
        return lower.hasSuffix(".txt")
            || lower.hasSuffix(".epub")
            || lower.hasSuffix(".mobi")
            || lower.hasSuffix(".azw3")
    }

    var displayReason: String? {
        if let ai = aiReason?.trimmingCharacters(in: .whitespacesAndNewlines), !ai.isEmpty {
            return ai
        }
        for raw in reasons {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            switch trimmed {
            case "similar_tags": return "相似标签"
            case "similar_genre": return "相似题材"
            case "same_author": return "同作者"
            case "same_category": return "同分类"
            case "tag_match": return "符合标签偏好"
            case "genre_match": return "符合题材偏好"
            case "highly_rated": return "高分精选"
            case "unread": return "尚未阅读"
            case "recommended": return "为你推荐"
            default: return trimmed
            }
        }
        if let author = author?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty {
            return author
        }
        if let genre = genre?.trimmingCharacters(in: .whitespacesAndNewlines), !genre.isEmpty {
            return genre
        }
        return nil
    }
}

struct RecommendationsResponse: Codable, Sendable {
    let recommendations: [ComicRecommendationItem]

    init(recommendations: [ComicRecommendationItem] = []) {
        self.recommendations = recommendations
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        recommendations = try container.decodeIfPresent([ComicRecommendationItem].self, forKey: .recommendations) ?? []
    }
}

struct SimilarComicsResponse: Codable, Sendable {
    let similar: [ComicRecommendationItem]

    init(similar: [ComicRecommendationItem] = []) {
        self.similar = similar
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        similar = try container.decodeIfPresent([ComicRecommendationItem].self, forKey: .similar) ?? []
    }
}

// MARK: - 神经 TTS 与有声书

struct TTSCasting: Codable, Equatable, Sendable {
    let narrator: String
    let male: [String]
    let female: [String]
    let thought: String
    let system: String

    init(
        narrator: String = "",
        male: [String] = [],
        female: [String] = [],
        thought: String = "",
        system: String = ""
    ) {
        self.narrator = narrator
        self.male = male
        self.female = female
        self.thought = thought
        self.system = system
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        narrator = try container.decodeIfPresent(String.self, forKey: .narrator) ?? ""
        male = try container.decodeIfPresent([String].self, forKey: .male) ?? []
        female = try container.decodeIfPresent([String].self, forKey: .female) ?? []
        thought = try container.decodeIfPresent(String.self, forKey: .thought) ?? ""
        system = try container.decodeIfPresent(String.self, forKey: .system) ?? ""
    }
}

struct TTSStatusResponse: Codable, Equatable, Sendable {
    let enabled: Bool
    let canUse: Bool
    let provider: String
    let format: String
    let mimeType: String
    let defaultRate: Double
    let restrictToAIUsers: Bool
    let maxTextLength: Int
    let casting: TTSCasting

    init(
        enabled: Bool = false,
        canUse: Bool = false,
        provider: String = "",
        format: String = "mp3",
        mimeType: String = "audio/mpeg",
        defaultRate: Double = 1.0,
        restrictToAIUsers: Bool = false,
        maxTextLength: Int = 3000,
        casting: TTSCasting = TTSCasting()
    ) {
        self.enabled = enabled
        self.canUse = canUse
        self.provider = provider
        self.format = format
        self.mimeType = mimeType
        self.defaultRate = defaultRate
        self.restrictToAIUsers = restrictToAIUsers
        self.maxTextLength = maxTextLength
        self.casting = casting
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        canUse = try container.decodeIfPresent(Bool.self, forKey: .canUse) ?? false
        provider = try container.decodeIfPresent(String.self, forKey: .provider) ?? ""
        format = try container.decodeIfPresent(String.self, forKey: .format) ?? "mp3"
        mimeType = try container.decodeIfPresent(String.self, forKey: .mimeType) ?? "audio/mpeg"
        defaultRate = try container.decodeIfPresent(Double.self, forKey: .defaultRate) ?? 1.0
        restrictToAIUsers = try container.decodeIfPresent(Bool.self, forKey: .restrictToAIUsers) ?? false
        maxTextLength = try container.decodeIfPresent(Int.self, forKey: .maxTextLength) ?? 3000
        casting = try container.decodeIfPresent(TTSCasting.self, forKey: .casting) ?? TTSCasting()
    }
}

struct TTSVoiceItem: Codable, Equatable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let locale: String
    let gender: String
    let description: String?
    let roles: [String]?

    init(
        id: String,
        name: String = "",
        locale: String = "",
        gender: String = "",
        description: String? = nil,
        roles: [String]? = nil
    ) {
        self.id = id
        self.name = name
        self.locale = locale
        self.gender = gender
        self.description = description
        self.roles = roles
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? id
        locale = try container.decodeIfPresent(String.self, forKey: .locale) ?? ""
        gender = try container.decodeIfPresent(String.self, forKey: .gender) ?? ""
        description = try container.decodeIfPresent(String.self, forKey: .description)
        roles = try container.decodeIfPresent([String].self, forKey: .roles)
    }

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? id : trimmed
    }

    var genderLabel: String? {
        switch gender.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "female", "f": return "女声"
        case "male", "m": return "男声"
        case "neutral": return "中性"
        default: return nil
        }
    }
}

struct TTSVoiceListResponse: Codable, Equatable, Sendable {
    let provider: String
    let source: String
    let voices: [TTSVoiceItem]
    let casting: TTSCasting
    let warning: String?

    init(
        provider: String = "",
        source: String = "",
        voices: [TTSVoiceItem] = [],
        casting: TTSCasting = TTSCasting(),
        warning: String? = nil
    ) {
        self.provider = provider
        self.source = source
        self.voices = voices
        self.casting = casting
        self.warning = warning
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        provider = try container.decodeIfPresent(String.self, forKey: .provider) ?? ""
        source = try container.decodeIfPresent(String.self, forKey: .source) ?? ""
        voices = try container.decodeIfPresent([TTSVoiceItem].self, forKey: .voices) ?? []
        casting = try container.decodeIfPresent(TTSCasting.self, forKey: .casting) ?? TTSCasting()
        warning = try container.decodeIfPresent(String.self, forKey: .warning)
    }
}

struct AudiobookManifestTTS: Codable, Equatable, Sendable {
    let enabled: Bool
    let provider: String
    let format: String
    let mimeType: String
    let rate: Double
    let multiVoice: Bool
    let casting: TTSCasting?

    init(
        enabled: Bool = false,
        provider: String = "",
        format: String = "mp3",
        mimeType: String = "audio/mpeg",
        rate: Double = 1.0,
        multiVoice: Bool = true,
        casting: TTSCasting? = nil
    ) {
        self.enabled = enabled
        self.provider = provider
        self.format = format
        self.mimeType = mimeType
        self.rate = rate
        self.multiVoice = multiVoice
        self.casting = casting
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        provider = try container.decodeIfPresent(String.self, forKey: .provider) ?? ""
        format = try container.decodeIfPresent(String.self, forKey: .format) ?? "mp3"
        mimeType = try container.decodeIfPresent(String.self, forKey: .mimeType) ?? "audio/mpeg"
        rate = try container.decodeIfPresent(Double.self, forKey: .rate) ?? 1.0
        multiVoice = try container.decodeIfPresent(Bool.self, forKey: .multiVoice) ?? true
        casting = try container.decodeIfPresent(TTSCasting.self, forKey: .casting)
    }
}

struct AudiobookManifestSegment: Codable, Equatable, Identifiable, Sendable {
    let index: Int
    let type: String
    let speaker: String
    let gender: String?
    let emotion: String?
    let text: String
    let pauseAfterMs: Int
    let paragraph: Int
    let voiceRole: String
    let voiceSlot: Int
    let castIndex: Int?
    let voice: String?
    let audioKey: String?
    let audioUrl: String?
    let cached: Bool

    var id: Int { index }

    init(
        index: Int,
        type: String = "narration",
        speaker: String = "",
        gender: String? = nil,
        emotion: String? = nil,
        text: String = "",
        pauseAfterMs: Int = 0,
        paragraph: Int = -1,
        voiceRole: String = "",
        voiceSlot: Int = 0,
        castIndex: Int? = nil,
        voice: String? = nil,
        audioKey: String? = nil,
        audioUrl: String? = nil,
        cached: Bool = false
    ) {
        self.index = max(0, index)
        self.type = type
        self.speaker = speaker
        self.gender = gender
        self.emotion = emotion
        self.text = text
        self.pauseAfterMs = max(0, pauseAfterMs)
        self.paragraph = paragraph
        self.voiceRole = voiceRole
        self.voiceSlot = voiceSlot
        self.castIndex = castIndex
        self.voice = voice
        self.audioKey = audioKey
        self.audioUrl = audioUrl
        self.cached = cached
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        index = max(0, try container.decodeIfPresent(Int.self, forKey: .index) ?? 0)
        type = try container.decodeIfPresent(String.self, forKey: .type) ?? "narration"
        speaker = try container.decodeIfPresent(String.self, forKey: .speaker) ?? ""
        gender = try container.decodeIfPresent(String.self, forKey: .gender)
        emotion = try container.decodeIfPresent(String.self, forKey: .emotion)
        text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
        pauseAfterMs = max(0, try container.decodeIfPresent(Int.self, forKey: .pauseAfterMs) ?? 0)
        paragraph = try container.decodeIfPresent(Int.self, forKey: .paragraph) ?? -1
        voiceRole = try container.decodeIfPresent(String.self, forKey: .voiceRole) ?? ""
        voiceSlot = try container.decodeIfPresent(Int.self, forKey: .voiceSlot) ?? 0
        castIndex = try container.decodeIfPresent(Int.self, forKey: .castIndex)
        voice = try container.decodeIfPresent(String.self, forKey: .voice)
        audioKey = try container.decodeIfPresent(String.self, forKey: .audioKey)
        audioUrl = try container.decodeIfPresent(String.self, forKey: .audioUrl)
        cached = try container.decodeIfPresent(Bool.self, forKey: .cached) ?? false
    }

    var hasPlayableAudio: Bool {
        guard let url = audioUrl?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return !url.isEmpty
    }
}

struct AudiobookManifest: Codable, Equatable, Sendable {
    let version: Int
    let comicId: String
    let chapterIndex: Int
    let title: String
    let contentHash: String
    let source: String
    let model: String?
    let recap: String?
    let tts: AudiobookManifestTTS
    let segmentCount: Int
    let cachedCount: Int
    let segments: [AudiobookManifestSegment]
    let warning: String?

    init(
        version: Int = 1,
        comicId: String = "",
        chapterIndex: Int = 0,
        title: String = "",
        contentHash: String = "",
        source: String = "plain",
        model: String? = nil,
        recap: String? = nil,
        tts: AudiobookManifestTTS = AudiobookManifestTTS(),
        segmentCount: Int = 0,
        cachedCount: Int = 0,
        segments: [AudiobookManifestSegment] = [],
        warning: String? = nil
    ) {
        self.version = version
        self.comicId = comicId
        self.chapterIndex = max(0, chapterIndex)
        self.title = title
        self.contentHash = contentHash
        self.source = source
        self.model = model
        self.recap = recap
        self.tts = tts
        self.segmentCount = max(0, segmentCount)
        self.cachedCount = max(0, cachedCount)
        self.segments = segments
        self.warning = warning
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        comicId = try container.decodeIfPresent(String.self, forKey: .comicId) ?? ""
        chapterIndex = max(0, try container.decodeIfPresent(Int.self, forKey: .chapterIndex) ?? 0)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        contentHash = try container.decodeIfPresent(String.self, forKey: .contentHash) ?? ""
        source = try container.decodeIfPresent(String.self, forKey: .source) ?? "plain"
        model = try container.decodeIfPresent(String.self, forKey: .model)
        recap = try container.decodeIfPresent(String.self, forKey: .recap)
        tts = try container.decodeIfPresent(AudiobookManifestTTS.self, forKey: .tts) ?? AudiobookManifestTTS()
        segments = try container.decodeIfPresent([AudiobookManifestSegment].self, forKey: .segments) ?? []
        segmentCount = max(0, try container.decodeIfPresent(Int.self, forKey: .segmentCount) ?? segments.count)
        cachedCount = max(0, try container.decodeIfPresent(Int.self, forKey: .cachedCount) ?? 0)
        warning = try container.decodeIfPresent(String.self, forKey: .warning)
    }
}
