import AVFoundation
import CryptoKit
import Foundation
import MediaPlayer
import UIKit

// MARK: - 睡眠定时选项

enum AudiobookSleepTimerOption: Equatable, Hashable, Sendable, CaseIterable {
    case off
    case minutes(Int)
    case endOfChapter

    static let allCases: [AudiobookSleepTimerOption] = [
        .off,
        .minutes(15),
        .minutes(30),
        .minutes(60),
        .endOfChapter,
    ]

    var title: String {
        switch self {
        case .off: return "关闭"
        case .minutes(let m): return "\(m) 分钟"
        case .endOfChapter: return "播完本章"
        }
    }

    static func formatRemaining(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        let mins = clamped / 60
        let secs = clamped % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

// MARK: - 本地分段音频缓存（Caches/AudiobookCache，100 MB LRU）

private final class AudiobookAudioCache: @unchecked Sendable {
    static let shared = AudiobookAudioCache()

    private let diskDir: URL
    private let fileManager = FileManager.default
    private let readQueue = DispatchQueue(
        label: "com.nowen.readerlite.audiobook-cache.read",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let writeQueue = DispatchQueue(
        label: "com.nowen.readerlite.audiobook-cache.write",
        qos: .utility
    )
    private var writesSincePrune = 0
    private let maxDiskBytes: Int64 = 100 * 1024 * 1024

    private init() {
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        diskDir = caches.appendingPathComponent("AudiobookCache", isDirectory: true)
        writeQueue.async { [fileManager, diskDir] in
            try? fileManager.createDirectory(at: diskDir, withIntermediateDirectories: true)
        }
    }

    func cacheKey(audioKey: String?, audioUrl: String) -> String {
        if let raw = audioKey?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           raw.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) {
            return raw
        }
        let digest = SHA256.hash(data: Data(audioUrl.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func load(forKey key: String) async -> Data? {
        let fileURL = diskDir.appendingPathComponent("\(key).audio")
        return await withCheckedContinuation { continuation in
            readQueue.async {
                continuation.resume(returning: try? Data(contentsOf: fileURL))
            }
        }
    }

    func store(_ data: Data, forKey key: String) {
        guard !data.isEmpty else { return }
        let fileURL = diskDir.appendingPathComponent("\(key).audio")
        writeQueue.async {
            if !self.fileManager.fileExists(atPath: self.diskDir.path) {
                try? self.fileManager.createDirectory(at: self.diskDir, withIntermediateDirectories: true)
            }
            try? data.write(to: fileURL, options: .atomic)
            self.writesSincePrune += 1
            if self.writesSincePrune >= 30 {
                self.writesSincePrune = 0
                self.pruneIfNeededUnlocked()
            }
        }
    }

    private func pruneIfNeededUnlocked() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let items = try? fileManager.contentsOfDirectory(
            at: diskDir,
            includingPropertiesForKeys: keys,
            options: .skipsHiddenFiles
        ) else { return }

        var entries: [(url: URL, size: Int64, modified: Date)] = []
        var totalBytes: Int64 = 0
        for url in items {
            let values = try? url.resourceValues(forKeys: Set(keys))
            let size = Int64(values?.fileSize ?? 0)
            let modified = values?.contentModificationDate ?? .distantPast
            totalBytes += size
            entries.append((url, size, modified))
        }
        guard totalBytes > maxDiskBytes else { return }

        let targetBytes = maxDiskBytes * 4 / 5
        entries.sort { $0.modified < $1.modified }
        for entry in entries {
            guard totalBytes > targetBytes else { break }
            try? fileManager.removeItem(at: entry.url)
            totalBytes -= entry.size
        }
    }
}

// MARK: - AVAudioPlayerDelegate 并发安全桥接

private final class AudioPlayerDelegateProxy: NSObject, AVAudioPlayerDelegate {
    var onFinish: (@Sendable (Bool) -> Void)?
    var onDecodeError: (@Sendable () -> Void)?

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        onFinish?(flag)
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        onDecodeError?()
    }
}

// MARK: - 有声书播放引擎（Neural TTS 在线听书 + 滑动窗口预取 + 锁屏播控）

@MainActor
@Observable
final class AudiobookPlayer {
    enum PlaybackState: Equatable {
        case idle
        case loading
        case playing
        case paused
        case error(String)
    }

    static let supportedRates: [Double] = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    // 可观察播放状态
    private(set) var state: PlaybackState = .idle
    private(set) var comicId: String = ""
    private(set) var bookTitle: String = ""
    private(set) var chapterIndex: Int = 0
    private(set) var totalChapters: Int = 0
    private(set) var chapterTitle: String = ""
    private(set) var manifest: AudiobookManifest?
    private(set) var currentSegmentIndex: Int = 0

    // 用户偏好（持久化到 UserDefaults）
    private(set) var rate: Double
    private(set) var selectedVoice: String
    private(set) var multiVoice: Bool

    // 音色列表
    private(set) var availableVoices: [TTSVoiceItem] = []
    private(set) var isLoadingVoices = false

    // 睡眠定时
    private(set) var sleepTimer: AudiobookSleepTimerOption = .off
    private(set) var sleepTimerRemainingSeconds: Int?

    // 联动回调
    @ObservationIgnored var onChapterChanged: ((Int) -> Void)?
    @ObservationIgnored var onProgressUpdated: ((Int, Double) -> Void)?

    // 内部音频与调度状态
    @ObservationIgnored private let api = APIClient.shared
    @ObservationIgnored private let cache = AudiobookAudioCache.shared
    @ObservationIgnored private let delegateProxy = AudioPlayerDelegateProxy()
    @ObservationIgnored private let audioSessionQueue = DispatchQueue(
        label: "com.nowen.readerlite.audiobook.session",
        qos: .userInitiated
    )
    @ObservationIgnored private var audioPlayer: AVAudioPlayer?
    @ObservationIgnored private var keepAlivePlayer: AVAudioPlayer?
    @ObservationIgnored private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var playbackGeneration: Int = 0
    @ObservationIgnored private var playTask: Task<Void, Never>?
    @ObservationIgnored private var gapTask: Task<Void, Never>?
    @ObservationIgnored private var sleepTimerTask: Task<Void, Never>?
    @ObservationIgnored private var nextChapterPrefetchTask: Task<Void, Never>?
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    @ObservationIgnored private var inFlightSegments: [String: Task<Data, Error>] = [:]
    @ObservationIgnored private var prefetchedNextChapter: (comicId: String, chapterIndex: Int, manifest: AudiobookManifest)?
    @ObservationIgnored private var nowPlayingArtwork: MPMediaItemArtwork?
    @ObservationIgnored private var nowPlayingArtworkComicId: String = ""
    @ObservationIgnored private var isAudioSessionActive = false
    @ObservationIgnored private var remoteCommandsRegistered = false
    @ObservationIgnored private var wasPlayingBeforeInterruption = false
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored private var routeChangeObserver: NSObjectProtocol?

    private let prefetchWindowAhead = 3

    init() {
        let defaults = UserDefaults.standard
        let storedRate = defaults.double(forKey: UserDefaultsKey.audiobookRate)
        self.rate = storedRate > 0 ? min(max(storedRate, 0.75), 2.0) : 1.0
        self.selectedVoice = defaults.string(forKey: UserDefaultsKey.audiobookVoice) ?? ""
        if let storedMulti = defaults.object(forKey: UserDefaultsKey.audiobookMultiVoice) as? Bool {
            self.multiVoice = storedMulti
        } else {
            self.multiVoice = true
        }
    }

    deinit {
        playTask?.cancel()
        gapTask?.cancel()
        sleepTimerTask?.cancel()
        nextChapterPrefetchTask?.cancel()
        artworkTask?.cancel()
        for task in inFlightSegments.values {
            task.cancel()
        }
        if let obs = interruptionObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = routeChangeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    // MARK: - 便捷计算属性

    var isSessionActive: Bool {
        state != .idle
    }

    var isPlaying: Bool {
        state == .playing
    }

    var isActivelyListening: Bool {
        state == .playing || state == .loading
    }

    var segmentCount: Int {
        manifest?.segments.count ?? 0
    }

    var currentSegment: AudiobookManifestSegment? {
        guard let segments = manifest?.segments,
              segments.indices.contains(currentSegmentIndex) else {
            return nil
        }
        return segments[currentSegmentIndex]
    }

    var chapterProgressRatio: Double {
        guard let count = manifest?.segments.count, count > 1 else { return 0 }
        let clamped = min(max(currentSegmentIndex, 0), count - 1)
        return Double(clamped) / Double(count - 1)
    }

    var errorMessage: String? {
        if case .error(let msg) = state { return msg }
        return nil
    }

    // MARK: - 外部控制入口

    func start(
        comicId: String,
        bookTitle: String,
        chapterIndex: Int,
        totalChapters: Int,
        chapterTitle: String,
        initialRatio: Double = 0
    ) {
        self.comicId = comicId
        self.bookTitle = bookTitle
        self.chapterIndex = max(0, chapterIndex)
        self.totalChapters = max(0, totalChapters)
        self.chapterTitle = chapterTitle

        Task { [weak self] in
            await self?.ensureAudioSessionActive()
        }
        registerRemoteCommandsIfNeeded()
        registerSystemObserversIfNeeded()
        loadArtworkIfNeeded(for: comicId)

        let clampedRatio = initialRatio.isFinite ? min(max(initialRatio, 0), 1) : 0
        loadChapterAndPlay(
            targetChapter: self.chapterIndex,
            initialSegment: nil,
            initialRatio: clampedRatio,
            autoPlay: true
        )
    }

    func updateContext(
        bookTitle: String? = nil,
        totalChapters: Int? = nil,
        chapterTitle: String? = nil
    ) {
        if let bookTitle, !bookTitle.isEmpty { self.bookTitle = bookTitle }
        if let totalChapters, totalChapters > 0 { self.totalChapters = totalChapters }
        if let chapterTitle, !chapterTitle.isEmpty { self.chapterTitle = chapterTitle }
        if isSessionActive {
            updateNowPlayingInfo()
        }
    }

    func switchToChapter(
        _ targetChapter: Int,
        chapterTitle: String? = nil,
        initialRatio: Double = 0,
        autoPlay: Bool? = nil
    ) {
        guard isSessionActive, !comicId.isEmpty else { return }
        let safeChapter = totalChapters > 0
            ? min(max(targetChapter, 0), totalChapters - 1)
            : max(0, targetChapter)
        if let chapterTitle, !chapterTitle.isEmpty {
            self.chapterTitle = chapterTitle
        }
        let shouldPlay = autoPlay ?? (state == .playing || state == .loading)
        let clampedRatio = initialRatio.isFinite ? min(max(initialRatio, 0), 1) : 0
        loadChapterAndPlay(
            targetChapter: safeChapter,
            initialSegment: nil,
            initialRatio: clampedRatio,
            autoPlay: shouldPlay
        )
    }

    func togglePlayPause() {
        switch state {
        case .playing:
            pause()
        case .paused:
            play()
        case .error:
            retry()
        case .loading, .idle:
            break
        }
    }

    func play() {
        guard isSessionActive else { return }
        if let player = audioPlayer, state == .paused {
            if isAudioSessionActive {
                if player.play() {
                    state = .playing
                    updateNowPlayingInfo()
                    return
                }
            } else {
                let gen = playbackGeneration
                state = .loading
                beginTransitionKeepAlive()
                playTask?.cancel()
                playTask = Task { [weak self] in
                    guard let self else { return }
                    await self.ensureAudioSessionActive()
                    guard !Task.isCancelled, gen == self.playbackGeneration, self.isSessionActive else { return }
                    if let currentPlayer = self.audioPlayer, currentPlayer.play() {
                        self.endTransitionKeepAlive()
                        self.state = .playing
                        self.updateNowPlayingInfo()
                    } else {
                        await self.runPlaySegment(index: self.currentSegmentIndex, generation: gen, didRefreshStale: false)
                    }
                }
                return
            }
        }
        if manifest != nil {
            playSegment(at: currentSegmentIndex)
        } else if !comicId.isEmpty {
            loadChapterAndPlay(
                targetChapter: chapterIndex,
                initialSegment: currentSegmentIndex,
                initialRatio: nil,
                autoPlay: true
            )
        }
    }

    func pause() {
        gapTask?.cancel()
        gapTask = nil
        playTask?.cancel()
        playTask = nil
        audioPlayer?.pause()
        endTransitionKeepAlive()
        if isSessionActive {
            state = .paused
            updateNowPlayingInfo()
        }
    }

    func retry() {
        guard !comicId.isEmpty else { return }
        if manifest != nil {
            playSegment(at: currentSegmentIndex)
        } else {
            loadChapterAndPlay(
                targetChapter: chapterIndex,
                initialSegment: currentSegmentIndex,
                initialRatio: nil,
                autoPlay: true
            )
        }
    }

    func stop() {
        playbackGeneration += 1
        playTask?.cancel()
        playTask = nil
        gapTask?.cancel()
        gapTask = nil
        nextChapterPrefetchTask?.cancel()
        nextChapterPrefetchTask = nil
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        cancelAllInFlightSegments()

        audioPlayer?.stop()
        audioPlayer = nil
        endTransitionKeepAlive()
        prefetchedNextChapter = nil
        manifest = nil
        currentSegmentIndex = 0
        sleepTimer = .off
        sleepTimerRemainingSeconds = nil
        wasPlayingBeforeInterruption = false
        state = .idle

        unregisterRemoteCommands()
        unregisterSystemObservers()
        clearNowPlayingInfo()
        deactivateAudioSession()
    }

    func nextSegment() {
        guard let manifest, !manifest.segments.isEmpty else { return }
        if let nextIdx = nextPlayableIndex(after: currentSegmentIndex, in: manifest) {
            playSegment(at: nextIdx)
        } else {
            nextChapter()
        }
    }

    func previousSegment() {
        guard let manifest, !manifest.segments.isEmpty else { return }
        if let prevIdx = previousPlayableIndex(before: currentSegmentIndex, in: manifest) {
            playSegment(at: prevIdx)
        } else if chapterIndex > 0 {
            let target = chapterIndex - 1
            onChapterChanged?(target)
            loadChapterAndPlay(
                targetChapter: target,
                initialSegment: nil,
                initialRatio: 1.0,
                autoPlay: state == .playing || state == .loading
            )
        }
    }

    func nextChapter() {
        guard isSessionActive else { return }
        let next = chapterIndex + 1
        guard totalChapters <= 0 || next < totalChapters else { return }
        let shouldPlay = state == .playing || state == .loading
        onChapterChanged?(next)
        loadChapterAndPlay(
            targetChapter: next,
            initialSegment: 0,
            initialRatio: nil,
            autoPlay: shouldPlay
        )
    }

    func previousChapter() {
        guard isSessionActive, chapterIndex > 0 else { return }
        let prev = chapterIndex - 1
        let shouldPlay = state == .playing || state == .loading
        onChapterChanged?(prev)
        loadChapterAndPlay(
            targetChapter: prev,
            initialSegment: 0,
            initialRatio: nil,
            autoPlay: shouldPlay
        )
    }

    func jumpToSegment(_ index: Int) {
        guard let manifest, manifest.segments.indices.contains(index) else { return }
        if let playable = firstPlayableIndex(from: index, in: manifest) {
            playSegment(at: playable)
        }
    }

    // MARK: - 偏好设置更新

    func updateRate(_ newRate: Double) {
        let clamped = min(max(newRate, 0.75), 2.0)
        guard abs(clamped - rate) >= 0.01 else { return }
        rate = clamped
        UserDefaults.standard.set(clamped, forKey: UserDefaultsKey.audiobookRate)
        reloadManifestPreservingPosition()
    }

    func updateVoice(_ newVoice: String) {
        let trimmed = newVoice.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != selectedVoice else { return }
        selectedVoice = trimmed
        UserDefaults.standard.set(trimmed, forKey: UserDefaultsKey.audiobookVoice)
        reloadManifestPreservingPosition()
    }

    func updateMultiVoice(_ enabled: Bool) {
        guard enabled != multiVoice else { return }
        multiVoice = enabled
        UserDefaults.standard.set(enabled, forKey: UserDefaultsKey.audiobookMultiVoice)
        reloadManifestPreservingPosition()
    }

    func loadVoicesIfNeeded(forceRefresh: Bool = false) async {
        guard !isLoadingVoices else { return }
        if !forceRefresh, !availableVoices.isEmpty { return }
        isLoadingVoices = true
        defer { isLoadingVoices = false }
        do {
            let resp = try await api.fetchTTSVoices(refresh: forceRefresh)
            availableVoices = resp.voices.sorted { lhs, rhs in
                let lhsZh = lhs.locale.lowercased().hasPrefix("zh")
                let rhsZh = rhs.locale.lowercased().hasPrefix("zh")
                if lhsZh != rhsZh { return lhsZh }
                return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
            }
        } catch {
            AppLogger.log("加载 TTS 音色列表失败: \(error.localizedDescription)")
        }
    }

    // MARK: - 睡眠定时

    func setSleepTimer(_ option: AudiobookSleepTimerOption) {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimer = option

        switch option {
        case .off, .endOfChapter:
            sleepTimerRemainingSeconds = nil
        case .minutes(let mins):
            let totalSec = max(60, mins * 60)
            sleepTimerRemainingSeconds = totalSec
            sleepTimerTask = Task { [weak self] in
                var remaining = totalSec
                while remaining > 0 {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, let self else { return }
                    remaining -= 1
                    self.sleepTimerRemainingSeconds = remaining
                }
                guard !Task.isCancelled, let self else { return }
                self.sleepTimer = .off
                self.sleepTimerRemainingSeconds = nil
                self.pause()
            }
        }
    }

    // MARK: - 章节加载与分段播放核心

    private func reloadManifestPreservingPosition() {
        guard isSessionActive, !comicId.isEmpty else { return }
        let shouldPlay = state == .playing || state == .loading
        let preservedIndex = currentSegmentIndex
        prefetchedNextChapter = nil
        loadChapterAndPlay(
            targetChapter: chapterIndex,
            initialSegment: preservedIndex,
            initialRatio: nil,
            autoPlay: shouldPlay
        )
    }

    private func loadChapterAndPlay(
        targetChapter: Int,
        initialSegment: Int?,
        initialRatio: Double?,
        autoPlay: Bool
    ) {
        playbackGeneration += 1
        let gen = playbackGeneration
        playTask?.cancel()
        gapTask?.cancel()
        gapTask = nil
        nextChapterPrefetchTask?.cancel()
        nextChapterPrefetchTask = nil
        audioPlayer?.stop()
        audioPlayer = nil
        cancelAllInFlightSegments()

        chapterIndex = targetChapter
        state = .loading
        if autoPlay {
            beginTransitionKeepAlive()
        } else {
            endTransitionKeepAlive()
        }
        let targetComicId = comicId

        playTask = Task { [weak self] in
            guard let self else { return }
            do {
                let loadedManifest: AudiobookManifest
                if let prefetched = self.prefetchedNextChapter,
                   prefetched.comicId == targetComicId,
                   prefetched.chapterIndex == targetChapter {
                    loadedManifest = prefetched.manifest
                    self.prefetchedNextChapter = nil
                } else {
                    loadedManifest = try await self.api.fetchAudiobookManifest(
                        comicId: targetComicId,
                        chapterIndex: targetChapter,
                        source: "auto",
                        voice: self.selectedVoice.isEmpty ? nil : self.selectedVoice,
                        rate: self.rate,
                        multiVoice: self.multiVoice
                    )
                }
                guard !Task.isCancelled, gen == self.playbackGeneration else { return }

                guard loadedManifest.tts.enabled else {
                    self.endTransitionKeepAlive()
                    self.state = .error("服务端语音合成暂不可用，请检查服务端 TTS 配置。")
                    return
                }

                self.manifest = loadedManifest
                if !loadedManifest.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.chapterTitle = loadedManifest.title
                }

                let startIndex: Int
                if let explicit = initialSegment {
                    startIndex = min(max(explicit, 0), max(0, loadedManifest.segments.count - 1))
                } else if let ratio = initialRatio, loadedManifest.segments.count > 1 {
                    startIndex = Int((ratio * Double(loadedManifest.segments.count - 1)).rounded())
                } else {
                    startIndex = 0
                }

                guard let firstPlayable = self.firstPlayableIndex(from: startIndex, in: loadedManifest)
                    ?? self.firstPlayableIndex(from: 0, in: loadedManifest) else {
                    self.currentSegmentIndex = 0
                    self.endTransitionKeepAlive()
                    self.state = .error("本章没有可朗读的文本内容。")
                    return
                }

                self.currentSegmentIndex = firstPlayable
                self.notifyProgress()

                if autoPlay {
                    await self.runPlaySegment(index: firstPlayable, generation: gen, didRefreshStale: false)
                } else {
                    self.endTransitionKeepAlive()
                    self.state = .paused
                    self.updateNowPlayingInfo()
                }
            } catch {
                guard !Task.isCancelled, gen == self.playbackGeneration else { return }
                self.endTransitionKeepAlive()
                self.state = .error(APIClient.friendlyTTSErrorMessage(from: error))
                self.updateNowPlayingInfo()
            }
        }
    }

    private func playSegment(at index: Int) {
        guard let manifest, manifest.segments.indices.contains(index) else { return }
        playbackGeneration += 1
        let gen = playbackGeneration
        playTask?.cancel()
        gapTask?.cancel()
        gapTask = nil
        audioPlayer?.stop()
        audioPlayer = nil

        currentSegmentIndex = index
        state = .loading
        beginTransitionKeepAlive()
        notifyProgress()

        playTask = Task { [weak self] in
            guard let self else { return }
            await self.runPlaySegment(index: index, generation: gen, didRefreshStale: false)
        }
    }

    private func runPlaySegment(index: Int, generation: Int, didRefreshStale: Bool) async {
        guard generation == playbackGeneration, let manifest else { return }
        guard let playableIndex = firstPlayableIndex(from: index, in: manifest) else {
            await handleChapterFinished(generation: generation)
            return
        }

        currentSegmentIndex = playableIndex
        let segment = manifest.segments[playableIndex]
        notifyProgress()

        // 启动滑动窗口预取（后续 3 段 + 临近章末时预取下一章）
        scheduleSlidingWindowPrefetch(around: playableIndex, in: manifest)

        do {
            let audioData = try await fetchSegmentAudioData(for: segment)
            guard !Task.isCancelled, generation == playbackGeneration else { return }

            let player = try AVAudioPlayer(data: audioData)
            delegateProxy.onFinish = { [weak self] success in
                Task { @MainActor [weak self] in
                    self?.handleSegmentDidFinish(successfully: success, generation: generation)
                }
            }
            delegateProxy.onDecodeError = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, generation == self.playbackGeneration else { return }
                    self.endTransitionKeepAlive()
                    self.state = .error("音频解码失败，请重试。")
                    self.updateNowPlayingInfo()
                }
            }
            player.delegate = delegateProxy
            player.prepareToPlay()

            await ensureAudioSessionActive()
            guard !Task.isCancelled, generation == playbackGeneration else { return }
            audioPlayer = player
            guard player.play() else {
                endTransitionKeepAlive()
                state = .error("无法启动音频播放，请检查系统音量或静音设置。")
                updateNowPlayingInfo()
                return
            }

            endTransitionKeepAlive()
            state = .playing
            updateNowPlayingInfo()
        } catch APIError.serverError(409, _) where !didRefreshStale {
            // 服务端返回 409 manifest_stale：自动刷新本章清单重试一次
            guard !Task.isCancelled, generation == playbackGeneration else { return }
            do {
                let refreshed = try await api.fetchAudiobookManifest(
                    comicId: comicId,
                    chapterIndex: chapterIndex,
                    source: "auto",
                    voice: selectedVoice.isEmpty ? nil : selectedVoice,
                    rate: rate,
                    multiVoice: multiVoice
                )
                guard !Task.isCancelled, generation == playbackGeneration else { return }
                self.manifest = refreshed
                let clamped = min(playableIndex, max(0, refreshed.segments.count - 1))
                await runPlaySegment(index: clamped, generation: generation, didRefreshStale: true)
            } catch {
                guard !Task.isCancelled, generation == playbackGeneration else { return }
                endTransitionKeepAlive()
                state = .error(APIClient.friendlyTTSErrorMessage(from: error))
                updateNowPlayingInfo()
            }
        } catch {
            guard !Task.isCancelled, generation == playbackGeneration else { return }
            endTransitionKeepAlive()
            state = .error(APIClient.friendlyTTSErrorMessage(from: error))
            updateNowPlayingInfo()
        }
    }

    private func handleSegmentDidFinish(successfully: Bool, generation: Int) {
        guard generation == playbackGeneration else { return }
        guard successfully else {
            endTransitionKeepAlive()
            state = .error("音频播放中断，请重试。")
            updateNowPlayingInfo()
            return
        }

        // 在段间停顿与下一段加载期间开启后台静音保活 + 后台任务断言，防止 iOS 挂起进程
        beginTransitionKeepAlive()

        let pauseMs = currentSegment?.pauseAfterMs ?? 0
        let scaledMs = Int((Double(pauseMs) / max(0.5, rate)).rounded())
        let clampedMs = min(max(scaledMs, 0), 1200)

        gapTask?.cancel()
        gapTask = Task { [weak self] in
            if clampedMs > 40 {
                try? await Task.sleep(for: .milliseconds(clampedMs))
            }
            guard !Task.isCancelled, let self, generation == self.playbackGeneration else { return }
            guard let manifest = self.manifest else { return }
            if let nextIdx = self.nextPlayableIndex(after: self.currentSegmentIndex, in: manifest) {
                await self.runPlaySegment(index: nextIdx, generation: generation, didRefreshStale: false)
            } else {
                await self.handleChapterFinished(generation: generation)
            }
        }
    }

    private func handleChapterFinished(generation: Int) async {
        guard generation == playbackGeneration else { return }

        if sleepTimer == .endOfChapter {
            endTransitionKeepAlive()
            sleepTimer = .off
            sleepTimerRemainingSeconds = nil
            state = .paused
            updateNowPlayingInfo()
            return
        }

        let nextChapter = chapterIndex + 1
        if totalChapters <= 0 || nextChapter < totalChapters {
            onChapterChanged?(nextChapter)
            loadChapterAndPlay(
                targetChapter: nextChapter,
                initialSegment: 0,
                initialRatio: nil,
                autoPlay: true
            )
        } else {
            endTransitionKeepAlive()
            state = .paused
            updateNowPlayingInfo()
        }
    }

    // MARK: - 滑动窗口预取

    private func fetchSegmentAudioData(for segment: AudiobookManifestSegment) async throws -> Data {
        guard let audioUrl = segment.audioUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !audioUrl.isEmpty else {
            throw APIError.invalidURL
        }
        let key = cache.cacheKey(audioKey: segment.audioKey, audioUrl: audioUrl)
        if let cached = await cache.load(forKey: key), !cached.isEmpty {
            return cached
        }

        let task: Task<Data, Error>
        if let existing = inFlightSegments[key] {
            task = existing
        } else {
            let newTask = Task<Data, Error> { [api, cache] in
                let data = try await api.fetchAudiobookSegmentAudio(audioPath: audioUrl)
                cache.store(data, forKey: key)
                return data
            }
            inFlightSegments[key] = newTask
            task = newTask
        }

        do {
            let data = try await task.value
            if inFlightSegments[key] == task {
                inFlightSegments.removeValue(forKey: key)
            }
            return data
        } catch {
            if inFlightSegments[key] == task {
                inFlightSegments.removeValue(forKey: key)
            }
            throw error
        }
    }

    private func scheduleSlidingWindowPrefetch(around index: Int, in manifest: AudiobookManifest) {
        let count = manifest.segments.count
        let upper = min(count - 1, index + prefetchWindowAhead)

        var keepKeys = Set<String>()
        if index < count {
            for idx in index...upper {
                let seg = manifest.segments[idx]
                if let url = seg.audioUrl, !url.isEmpty {
                    keepKeys.insert(cache.cacheKey(audioKey: seg.audioKey, audioUrl: url))
                }
            }
        }
        if let nextPrefetched = prefetchedNextChapter,
           let firstNext = firstPlayableIndex(from: 0, in: nextPrefetched.manifest).map({ nextPrefetched.manifest.segments[$0] }),
           let url = firstNext.audioUrl, !url.isEmpty {
            keepKeys.insert(cache.cacheKey(audioKey: firstNext.audioKey, audioUrl: url))
        }

        // 取消窗口之外的无用下载
        for (key, task) in inFlightSegments where !keepKeys.contains(key) {
            task.cancel()
            inFlightSegments.removeValue(forKey: key)
        }

        // 并发预取窗口内后继 1...3 段
        if index + 1 <= upper {
            for idx in (index + 1)...upper {
                let seg = manifest.segments[idx]
                guard let url = seg.audioUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !url.isEmpty else { continue }
                let key = cache.cacheKey(audioKey: seg.audioKey, audioUrl: url)
                guard inFlightSegments[key] == nil else { continue }
                let task = Task<Data, Error>(priority: .utility) { [api, cache] in
                    if let cached = await cache.load(forKey: key), !cached.isEmpty {
                        return cached
                    }
                    let data = try await api.fetchAudiobookSegmentAudio(audioPath: url)
                    cache.store(data, forKey: key)
                    return data
                }
                inFlightSegments[key] = task
            }
        }

        // 临近章末时预取下一章清单及首段音频
        let nextChapter = chapterIndex + 1
        if index >= max(0, count - 2),
           (totalChapters <= 0 || nextChapter < totalChapters),
           prefetchedNextChapter?.comicId != comicId || prefetchedNextChapter?.chapterIndex != nextChapter,
           nextChapterPrefetchTask == nil {
            let targetComicId = comicId
            let voice = selectedVoice.isEmpty ? nil : selectedVoice
            let currentRate = rate
            let currentMulti = multiVoice
            nextChapterPrefetchTask = Task(priority: .utility) { [weak self] in
                defer { self?.nextChapterPrefetchTask = nil }
                guard let self else { return }
                guard let nextManifest = try? await self.api.fetchAudiobookManifest(
                    comicId: targetComicId,
                    chapterIndex: nextChapter,
                    source: "auto",
                    voice: voice,
                    rate: currentRate,
                    multiVoice: currentMulti
                ), !Task.isCancelled, self.comicId == targetComicId else { return }

                self.prefetchedNextChapter = (targetComicId, nextChapter, nextManifest)
                if let firstIdx = self.firstPlayableIndex(from: 0, in: nextManifest) {
                    _ = try? await self.fetchSegmentAudioData(for: nextManifest.segments[firstIdx])
                }
            }
        }
    }

    private func cancelAllInFlightSegments() {
        for task in inFlightSegments.values {
            task.cancel()
        }
        inFlightSegments.removeAll()
    }

    private func firstPlayableIndex(from start: Int, in manifest: AudiobookManifest) -> Int? {
        guard !manifest.segments.isEmpty else { return nil }
        let clampedStart = min(max(start, 0), manifest.segments.count - 1)
        for idx in clampedStart..<manifest.segments.count {
            if manifest.segments[idx].hasPlayableAudio {
                return idx
            }
        }
        return nil
    }

    private func nextPlayableIndex(after index: Int, in manifest: AudiobookManifest) -> Int? {
        guard index + 1 < manifest.segments.count else { return nil }
        return firstPlayableIndex(from: index + 1, in: manifest)
    }

    private func previousPlayableIndex(before index: Int, in manifest: AudiobookManifest) -> Int? {
        guard index > 0, !manifest.segments.isEmpty else { return nil }
        let start = min(index - 1, manifest.segments.count - 1)
        for idx in stride(from: start, through: 0, by: -1) {
            if manifest.segments[idx].hasPlayableAudio {
                return idx
            }
        }
        return nil
    }

    private func notifyProgress() {
        onProgressUpdated?(chapterIndex, chapterProgressRatio)
    }

    // MARK: - 后台过渡保活（段间停顿与网络切章期间防 iOS 挂起）

    private func beginTransitionKeepAlive() {
        if backgroundTaskID == .invalid {
            backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "AudiobookTransition") { [weak self] in
                Task { @MainActor [weak self] in
                    self?.endTransitionBackgroundTaskOnly()
                }
            }
        }
        if keepAlivePlayer == nil {
            if let player = try? AVAudioPlayer(data: Self.silentWavData) {
                player.numberOfLoops = -1
                player.volume = 0.0
                player.prepareToPlay()
                keepAlivePlayer = player
            }
        }
        if let keepAlive = keepAlivePlayer, !keepAlive.isPlaying {
            keepAlive.play()
        }
    }

    private func endTransitionKeepAlive() {
        if let keepAlive = keepAlivePlayer, keepAlive.isPlaying {
            keepAlive.stop()
        }
        endTransitionBackgroundTaskOnly()
    }

    private func endTransitionBackgroundTaskOnly() {
        guard backgroundTaskID != .invalid else { return }
        let id = backgroundTaskID
        backgroundTaskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    /// 0.5 秒 8kHz 单声道 16-bit 全零静音 WAV（约 8 KB），仅用于后台段间/网络切换过渡保活。
    private static let silentWavData: Data = {
        let sampleRate: UInt32 = 8000
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let numSamples: UInt32 = 4000
        let dataSize: UInt32 = numSamples * UInt32(channels) * UInt32(bitsPerSample / 8)
        let chunkSize: UInt32 = 36 + dataSize
        let byteRate: UInt32 = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign: UInt16 = channels * (bitsPerSample / 8)

        var data = Data()
        data.reserveCapacity(Int(44 + dataSize))
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        appendLE(chunkSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16))
        appendLE(UInt16(1))
        appendLE(channels)
        appendLE(sampleRate)
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(bitsPerSample)
        data.append(contentsOf: "data".utf8)
        appendLE(dataSize)
        data.append(Data(count: Int(dataSize)))
        return data
    }()

    // MARK: - AVAudioSession 与系统中断/拔耳机监听

    private func ensureAudioSessionActive() async {
        guard !isAudioSessionActive else { return }
        let queue = audioSessionQueue
        let activationError: Error? = await withCheckedContinuation { continuation in
            queue.async {
                do {
                    let session = AVAudioSession.sharedInstance()
                    try session.setCategory(.playback, mode: .spokenAudio, options: [])
                    try session.setActive(true)
                    continuation.resume(returning: nil)
                } catch {
                    continuation.resume(returning: error)
                }
            }
        }
        if let activationError {
            AppLogger.error("激活音频会话失败: \(activationError)")
            return
        }
        if isSessionActive {
            isAudioSessionActive = true
        } else {
            deactivateAudioSession(force: true)
        }
    }

    private func deactivateAudioSession(force: Bool = false) {
        guard force || isAudioSessionActive else { return }
        isAudioSessionActive = false
        audioSessionQueue.async {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func registerSystemObserversIfNeeded() {
        if interruptionObserver == nil {
            interruptionObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                let optionsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                Task { @MainActor [weak self] in
                    guard let self, let typeRaw,
                          let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else {
                        return
                    }
                    switch type {
                    case .began:
                        self.wasPlayingBeforeInterruption = self.isPlaying
                        if self.isPlaying {
                            self.pause()
                        }
                    case .ended:
                        let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
                        if self.wasPlayingBeforeInterruption && options.contains(.shouldResume) {
                            self.play()
                        }
                        self.wasPlayingBeforeInterruption = false
                    @unknown default:
                        break
                    }
                }
            }
        }

        if routeChangeObserver == nil {
            routeChangeObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let reasonRaw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                Task { @MainActor [weak self] in
                    guard let self, let reasonRaw,
                          let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else {
                        return
                    }
                    if reason == .oldDeviceUnavailable && self.isPlaying {
                        self.pause()
                    }
                }
            }
        }
    }

    private func unregisterSystemObservers() {
        if let obs = interruptionObserver {
            NotificationCenter.default.removeObserver(obs)
            interruptionObserver = nil
        }
        if let obs = routeChangeObserver {
            NotificationCenter.default.removeObserver(obs)
            routeChangeObserver = nil
        }
    }

    // MARK: - 锁屏与耳机线控（MediaPlayer）

    private func registerRemoteCommandsIfNeeded() {
        guard !remoteCommandsRegistered else { return }
        remoteCommandsRegistered = true
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.play() }
            return .success
        }

        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.pause() }
            return .success
        }

        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.togglePlayPause() }
            return .success
        }

        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.nextSegment() }
            return .success
        }

        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.previousSegment() }
            return .success
        }
    }

    private func unregisterRemoteCommands() {
        guard remoteCommandsRegistered else { return }
        remoteCommandsRegistered = false
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.removeTarget(nil)
        center.pauseCommand.removeTarget(nil)
        center.togglePlayPauseCommand.removeTarget(nil)
        center.nextTrackCommand.removeTarget(nil)
        center.previousTrackCommand.removeTarget(nil)
        center.playCommand.isEnabled = false
        center.pauseCommand.isEnabled = false
        center.togglePlayPauseCommand.isEnabled = false
        center.nextTrackCommand.isEnabled = false
        center.previousTrackCommand.isEnabled = false
    }

    private func loadArtworkIfNeeded(for targetComicId: String) {
        guard !targetComicId.isEmpty, nowPlayingArtworkComicId != targetComicId else { return }
        nowPlayingArtworkComicId = targetComicId
        nowPlayingArtwork = nil
        artworkTask?.cancel()
        let key = "\(api.serverURL)/api/comics/\(targetComicId)/thumbnail"
        artworkTask = Task { [weak self] in
            guard let img = await ImageCache.shared.image(forKey: key),
                  !Task.isCancelled,
                  let self,
                  self.comicId == targetComicId else {
                return
            }
            let artwork = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
            self.nowPlayingArtwork = artwork
            self.updateNowPlayingInfo()
        }
    }

    private func updateNowPlayingInfo() {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: chapterTitle.isEmpty ? "第 \(chapterIndex + 1) 章" : chapterTitle,
            MPMediaItemPropertyArtist: bookTitle.isEmpty ? "Nowen Reader" : bookTitle,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPMediaItemPropertyPlaybackDuration: audioPlayer?.duration ?? 0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: audioPlayer?.currentTime ?? 0,
        ]
        if let artwork = nowPlayingArtwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func clearNowPlayingInfo() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}
