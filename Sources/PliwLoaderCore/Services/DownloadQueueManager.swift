import Foundation

public struct UnifiedProbeResult: Sendable {
    public let url: URL
    public let suggestedTitle: String
    public let suggestedFilename: String
    public let suggestedMode: DownloadMode
    public let suggestedCategory: DownloadCategory
    public let fileInfo: ProbeFileInfo?
    public let mediaInfo: MediaProbeResult?
}

private final class LiveSpeedLimitStore: @unchecked Sendable {
    private let lock = NSLock()
    private var limits: [UUID: Int] = [:]

    func set(_ kbps: Int, for id: UUID) {
        lock.lock()
        limits[id] = kbps
        lock.unlock()
    }

    func get(for id: UUID) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return limits[id] ?? 0
    }
}

@MainActor
public final class DownloadQueueManager: ObservableObject {
    @Published public var tasks: [DownloadTask] = []
    @Published public var speedHistory: [Double] = Array(repeating: 0, count: 24)
    @Published public var pendingConfirmationRequest: IncomingDownloadRequest?
    @Published public var toolchainStatus: ToolchainStatus = ToolchainStatus(ytDlpPath: nil, ffmpegPath: nil, ytDlpSource: nil, ffmpegSource: nil)
    @Published public var isUpdatingYtDlp: Bool = false
    @Published public var ytDlpUpdateProgress: Double = 0

    @Published public var maxConcurrentDownloads: Int {
        didSet {
            defaults.set(maxConcurrentDownloads, forKey: "pliwloader.maxConcurrent")
            scheduleQueue()
        }
    }
    @Published public var defaultSegments: Int {
        didSet { defaults.set(defaultSegments, forKey: "pliwloader.defaultSegments") }
    }
    @Published public var defaultSaveDirectoryPath: String {
        didSet { defaults.set(defaultSaveDirectoryPath, forKey: "pliwloader.defaultSaveDir") }
    }
    @Published public var useCategorySubfolders: Bool {
        didSet { defaults.set(useCategorySubfolders, forKey: "pliwloader.useCategorySubfolders") }
    }
    @Published public var confirmBeforeDownload: Bool {
        didSet { defaults.set(confirmBeforeDownload, forKey: "pliwloader.confirmBeforeDownload") }
    }
    @Published public var bridgePort: UInt16 {
        didSet { defaults.set(Int(bridgePort), forKey: "pliwloader.bridgePort") }
    }

    public var onBrowserConfirmationRequested: (() -> Void)?
    public var onDownloadStarted: ((UUID) -> Void)?

    public let store: DownloadStore
    public let segmentEngine: SegmentDownloadEngine
    public let mediaEngine: MediaDownloadEngine
    public let toolchain: BinaryToolchainManager

    private let defaults: UserDefaults
    private let speedLimitStore = LiveSpeedLimitStore()
    private var smoothedSpeeds: [UUID: Double] = [:]
    private var lastDisplayTick: [UUID: Date] = [:]
    private var transientCookies: [UUID: [BrowserCookie]] = [:]
    private var runningTaskHandles: [UUID: Task<Void, Never>] = [:]
    private var saveDebounceTask: Task<Void, Never>?
    private var speedSampleTask: Task<Void, Never>?

    public init(
        store: DownloadStore = DownloadStore(storageURL: DownloadStore.defaultStorageURL()),
        segmentEngine: SegmentDownloadEngine = SegmentDownloadEngine(),
        toolchain: BinaryToolchainManager = BinaryToolchainManager(),
        defaults: UserDefaults = .standard
    ) {
        self.store = store
        self.segmentEngine = segmentEngine
        self.toolchain = toolchain
        self.mediaEngine = MediaDownloadEngine(toolchain: toolchain)
        self.defaults = defaults

        let defaultDownloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
            .appendingPathComponent("PliwLoader", isDirectory: true).path

        let savedConcurrent = defaults.integer(forKey: "pliwloader.maxConcurrent")
        self.maxConcurrentDownloads = savedConcurrent > 0 ? savedConcurrent : 3

        let savedSegments = defaults.integer(forKey: "pliwloader.defaultSegments")
        self.defaultSegments = savedSegments > 0 ? savedSegments : 8

        self.defaultSaveDirectoryPath = defaults.string(forKey: "pliwloader.defaultSaveDir") ?? defaultDownloads

        if defaults.object(forKey: "pliwloader.useCategorySubfolders") != nil {
            self.useCategorySubfolders = defaults.bool(forKey: "pliwloader.useCategorySubfolders")
        } else {
            self.useCategorySubfolders = true
        }

        if defaults.object(forKey: "pliwloader.confirmBeforeDownload") != nil {
            self.confirmBeforeDownload = defaults.bool(forKey: "pliwloader.confirmBeforeDownload")
        } else {
            self.confirmBeforeDownload = true
        }

        let savedPort = defaults.integer(forKey: "pliwloader.bridgePort")
        self.bridgePort = (savedPort >= 1024 && savedPort <= 65535) ? UInt16(savedPort) : 47821

        Task {
            await loadPersistedTasks()
            await refreshToolchainStatus()
        }
        startSpeedSampler()
    }

    private func startSpeedSampler() {
        speedSampleTask?.cancel()
        speedSampleTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self else { break }
                let current = self.totalSpeedBytesPerSec
                if self.activeDownloadCount > 0 || self.speedHistory.contains(where: { $0 > 0 }) {
                    var next = self.speedHistory
                    next.append(current)
                    if next.count > 24 { next.removeFirst(next.count - 24) }
                    self.speedHistory = next
                }
            }
        }
    }

    public var activeDownloadCount: Int {
        tasks.filter { $0.status == .downloading || $0.status == .probing || $0.status == .merging }.count
    }

    public var totalSpeedBytesPerSec: Double {
        tasks.filter { $0.status == .downloading }.reduce(0) { $0 + $1.speedBytesPerSec }
    }

    public func resolvedDestinationDirectory(for category: DownloadCategory, customRoot: String? = nil) -> String {
        let base = URL(fileURLWithPath: customRoot ?? defaultSaveDirectoryPath, isDirectory: true)
        if useCategorySubfolders {
            return base.appendingPathComponent(category.subfolderName, isDirectory: true).path
        }
        return base.path
    }

    public func loadPersistedTasks() async {
        guard let loaded = try? await store.load(), !loaded.isEmpty else { return }
        // Any task that was active when app quit becomes paused so user can resume cleanly
        let restored = loaded.map { t -> DownloadTask in
            var copy = t
            if copy.status == .downloading || copy.status == .probing || copy.status == .merging || copy.status == .queued {
                copy.status = .paused
                copy.speedBytesPerSec = 0
                copy.etaSeconds = nil
            }
            return copy
        }
        let existingIds = Set(self.tasks.map(\.id))
        let uniqueRestored = restored.filter { !existingIds.contains($0.id) }
        self.tasks.append(contentsOf: uniqueRestored)
    }

    public func refreshToolchainStatus() async {
        self.toolchainStatus = await toolchain.status()
    }

    public func updateYtDlp() async throws {
        isUpdatingYtDlp = true
        ytDlpUpdateProgress = 0
        defer { isUpdatingYtDlp = false }
        _ = try await toolchain.installOrUpdateYtDlp { [weak self] progress in
            Task { @MainActor in
                self?.ytDlpUpdateProgress = progress
            }
        }
        await refreshToolchainStatus()
    }

    public func probe(
        url: URL,
        mode: DownloadMode = .auto,
        headers: [String: String] = [:],
        cookies: [BrowserCookie] = []
    ) async throws -> UnifiedProbeResult {
        if MediaDownloadEngine.shouldUseMediaEngine(url: url, mode: mode) {
            let media = try await mediaEngine.probe(url: url, headers: headers, cookies: cookies)
            let suggestedExt = (mode == .audio) ? "mp3" : "mp4"
            let safeName = FilenameSanitizer.sanitize("\(media.title).\(suggestedExt)")
            let effectiveMode: DownloadMode = (mode == .audio) ? .audio : .video
            return UnifiedProbeResult(
                url: url,
                suggestedTitle: media.title,
                suggestedFilename: safeName,
                suggestedMode: effectiveMode,
                suggestedCategory: effectiveMode == .audio ? .audio : .video,
                fileInfo: nil,
                mediaInfo: media
            )
        } else {
            let fileInfo = try await segmentEngine.probe(url: url, headers: headers, cookies: cookies)
            // If HEAD returned HTML in auto mode, try media engine
            if mode == .auto, MediaDownloadEngine.shouldUseMediaEngine(url: url, mode: .auto, contentType: fileInfo.mimeType) {
                if let media = try? await mediaEngine.probe(url: url, headers: headers, cookies: cookies) {
                    let safeName = FilenameSanitizer.sanitize("\(media.title).mp4")
                    return UnifiedProbeResult(
                        url: url,
                        suggestedTitle: media.title,
                        suggestedFilename: safeName,
                        suggestedMode: .video,
                        suggestedCategory: .video,
                        fileInfo: nil,
                        mediaInfo: media
                    )
                }
            }
            let category = DownloadCategory.detect(filename: fileInfo.filename, mode: .file)
            return UnifiedProbeResult(
                url: url,
                suggestedTitle: fileInfo.filename,
                suggestedFilename: fileInfo.filename,
                suggestedMode: .file,
                suggestedCategory: category,
                fileInfo: fileInfo,
                mediaInfo: nil
            )
        }
    }

    public func receiveFromBrowser(_ request: IncomingDownloadRequest, forcePrompt: Bool? = nil) -> DownloadTask? {
        let shouldPrompt = forcePrompt ?? confirmBeforeDownload
        if shouldPrompt {
            pendingConfirmationRequest = request
            onBrowserConfirmationRequested?()
            return nil
        } else {
            return enqueue(
                urlString: request.url,
                title: request.title,
                filename: request.filename,
                mode: request.mode,
                formatId: request.formatId,
                audioFormat: request.audioFormat,
                headers: request.headers,
                cookies: request.cookies,
                pageUrl: request.pageUrl,
                destinationDir: nil,
                segmentCount: request.segmentCount
            )
        }
    }

    @discardableResult
    public func enqueue(
        urlString: String,
        title: String? = nil,
        filename: String? = nil,
        mode: DownloadMode = .auto,
        formatId: String? = nil,
        audioFormat: String? = nil,
        headers: [String: String] = [:],
        cookies: [BrowserCookie] = [],
        pageUrl: String? = nil,
        destinationDir: String? = nil,
        segmentCount: Int? = nil
    ) -> DownloadTask {
        let rawName: String
        if let filename, !filename.isEmpty {
            rawName = FilenameSanitizer.sanitize(filename)
        } else if let title, !title.isEmpty {
            let ext = (mode == .audio) ? "mp3" : (mode == .video ? "mp4" : "")
            rawName = FilenameSanitizer.sanitize(ext.isEmpty ? title : "\(title).\(ext)")
        } else if let url = URL(string: urlString), !url.lastPathComponent.isEmpty, url.lastPathComponent != "/" {
            rawName = FilenameSanitizer.sanitize(url.lastPathComponent)
        } else {
            rawName = "download"
        }

        let category = DownloadCategory.detect(filename: rawName, mode: mode)
        let resolvedDir = destinationDir ?? resolvedDestinationDirectory(for: category)

        var cleanHeaders = headers
        cleanHeaders.removeValue(forKey: "Cookie")
        cleanHeaders.removeValue(forKey: "cookie")

        let task = DownloadTask(
            url: urlString,
            title: title ?? rawName,
            filename: rawName,
            destinationDir: resolvedDir,
            mode: mode,
            formatId: formatId,
            audioFormat: audioFormat,
            status: .queued,
            segmentCount: segmentCount ?? defaultSegments,
            headers: cleanHeaders,
            pageUrl: pageUrl,
            category: category
        )

        if !cookies.isEmpty {
            transientCookies[task.id] = cookies
        }

        tasks.insert(task, at: 0)
        persistDebounced()
        scheduleQueue()
        return task
    }

    public func pause(taskId: UUID) {
        guard let idx = tasks.firstIndex(where: { $0.id == taskId }) else { return }
        tasks[idx].status = .paused
        tasks[idx].speedBytesPerSec = 0
        tasks[idx].etaSeconds = nil
        runningTaskHandles[taskId]?.cancel()
        runningTaskHandles.removeValue(forKey: taskId)

        let engineUsed = tasks[idx].engineUsed
        Task {
            if engineUsed == .media {
                await mediaEngine.pause(taskId: taskId)
            } else {
                await segmentEngine.pause(taskId: taskId)
            }
        }
        persistDebounced()
        scheduleQueue()
    }

    public func resume(taskId: UUID) {
        guard let idx = tasks.firstIndex(where: { $0.id == taskId }) else { return }
        guard tasks[idx].status == .paused || tasks[idx].status == .failed else { return }
        tasks[idx].status = .queued
        tasks[idx].errorMessage = nil
        persistDebounced()
        scheduleQueue()
    }

    public func retry(taskId: UUID) {
        resume(taskId: taskId)
    }

    public func pauseAll() {
        for task in tasks where task.isActive {
            pause(taskId: task.id)
        }
    }

    public func resumeAll() {
        for task in tasks where task.isResumable {
            resume(taskId: task.id)
        }
    }

    public func setSpeedLimit(taskId: UUID, limitKBps: Int) {
        let clamped = max(0, limitKBps)
        speedLimitStore.set(clamped, for: taskId)

        guard let idx = tasks.firstIndex(where: { $0.id == taskId }) else { return }
        let oldLimit = tasks[idx].speedLimitKBps
        tasks[idx].speedLimitKBps = clamped
        persistDebounced()

        // For active yt-dlp media downloads, restart seamlessly with --continue --limit-rate
        if oldLimit != clamped, tasks[idx].engineUsed == .media, tasks[idx].status == .downloading {
            pause(taskId: taskId)
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 250_000_000)
                self?.resume(taskId: taskId)
            }
        }
    }

    public nonisolated func currentSpeedLimitKBps(for taskId: UUID) -> Int {
        speedLimitStore.get(for: taskId)
    }

    public func delete(taskId: UUID, deleteFiles: Bool = false) {
        pause(taskId: taskId)
        transientCookies.removeValue(forKey: taskId)
        if let idx = tasks.firstIndex(where: { $0.id == taskId }) {
            let finalPath = tasks[idx].finalFilePath
            tasks.remove(at: idx)
            Task {
                await segmentEngine.cancelAndCleanup(taskId: taskId)
            }
            if deleteFiles, let finalPath {
                try? FileManager.default.removeItem(atPath: finalPath)
            }
        }
        persistDebounced()
    }

    // MARK: - Queue Scheduler

    private func scheduleQueue() {
        let activeCount = runningTaskHandles.count
        guard activeCount < maxConcurrentDownloads else { return }

        let slots = maxConcurrentDownloads - activeCount
        let queued = tasks.filter { $0.status == .queued }.prefix(slots)

        for task in queued {
            startTask(task.id)
        }
    }

    private func startTask(_ taskId: UUID) {
        guard runningTaskHandles[taskId] == nil else { return }
        guard let idx = tasks.firstIndex(where: { $0.id == taskId }) else { return }
        guard let url = URL(string: tasks[idx].url) else {
            tasks[idx].status = .failed
            tasks[idx].errorMessage = "Invalid URL"
            persistDebounced()
            return
        }

        let snapshot = tasks[idx]
        let cookies = transientCookies[taskId] ?? []
        let useMedia = MediaDownloadEngine.shouldUseMediaEngine(url: url, mode: snapshot.mode)

        tasks[idx].status = .downloading
        tasks[idx].engineUsed = useMedia ? .media : .segment
        tasks[idx].errorMessage = nil
        speedLimitStore.set(tasks[idx].speedLimitKBps, for: taskId)
        persistDebounced()
        onDownloadStarted?(taskId)

        let handle = Task { [weak self] in
            guard let self else { return }
            do {
                let outputURL: URL
                if useMedia {
                    outputURL = try await self.mediaEngine.download(task: snapshot, cookies: cookies) { [weak self] update in
                        Task { @MainActor in
                            self?.applyMediaProgress(taskId: taskId, update: update)
                        }
                    }
                } else {
                    outputURL = try await self.segmentEngine.download(
                        task: snapshot,
                        segmentCount: snapshot.segmentCount,
                        cookies: cookies,
                        speedLimitKBpsProvider: { [weak self] in
                            self?.currentSpeedLimitKBps(for: taskId) ?? 0
                        }
                    ) { [weak self] update in
                        Task { @MainActor in
                            self?.applySegmentProgress(taskId: taskId, update: update)
                        }
                    }
                }
                self.markCompleted(taskId: taskId, outputURL: outputURL)
            } catch SegmentDownloadError.paused, MediaDownloadError.paused, is CancellationError {
                self.markPaused(taskId: taskId)
            } catch {
                self.markFailed(taskId: taskId, message: error.localizedDescription)
            }
        }

        runningTaskHandles[taskId] = handle
    }

    public static func computeSmoothedSpeed(previous: Double?, instant: Double, alpha: Double = 0.25) -> Double {
        guard instant > 0 else { return previous ?? 0 }
        guard let previous, previous > 0 else { return instant }
        return alpha * instant + (1.0 - alpha) * previous
    }

    public static func computeETA(totalBytes: Int64?, downloadedBytes: Int64, smoothedSpeed: Double) -> Int? {
        guard let totalBytes, totalBytes > 0, smoothedSpeed > 0 else { return nil }
        let remaining = max(0, totalBytes - downloadedBytes)
        if remaining == 0 { return 0 }
        return max(1, Int((Double(remaining) / smoothedSpeed).rounded()))
    }

    private func applySegmentProgress(taskId: UUID, update: SegmentProgressUpdate) {
        guard let idx = tasks.firstIndex(where: { $0.id == taskId }), tasks[idx].status == .downloading else { return }
        tasks[idx].segments = update.segments
        tasks[idx].downloadedBytes = update.downloadedBytes
        if let total = update.totalBytes {
            tasks[idx].totalBytes = total
            if total > 0 {
                tasks[idx].progressFraction = min(1.0, Double(update.downloadedBytes) / Double(total))
            }
        }
        let smoothed = Self.computeSmoothedSpeed(previous: smoothedSpeeds[taskId], instant: update.speedBytesPerSec)
        smoothedSpeeds[taskId] = smoothed
        let now = Date()
        let shouldUpdateText = lastDisplayTick[taskId].map { now.timeIntervalSince($0) >= 0.6 } ?? true
        if shouldUpdateText {
            lastDisplayTick[taskId] = now
            tasks[idx].speedBytesPerSec = smoothed
            tasks[idx].etaSeconds = Self.computeETA(
                totalBytes: tasks[idx].totalBytes,
                downloadedBytes: tasks[idx].downloadedBytes,
                smoothedSpeed: smoothed
            )
        }
        if let etag = update.etag { tasks[idx].etag = etag }
    }

    private func applyMediaProgress(taskId: UUID, update: MediaProgressUpdate) {
        guard let idx = tasks.firstIndex(where: { $0.id == taskId }),
              (tasks[idx].status == .downloading || tasks[idx].status == .merging) else { return }
        if update.isMerging {
            tasks[idx].status = .merging
            tasks[idx].progressFraction = 0.99
            tasks[idx].speedBytesPerSec = 0
            tasks[idx].etaSeconds = 0
            return
        }
        tasks[idx].progressFraction = min(1.0, max(0, update.percent / 100.0))
        if let total = update.totalBytes {
            tasks[idx].totalBytes = total
        }
        if let downloaded = update.downloadedBytes {
            tasks[idx].downloadedBytes = downloaded
        } else if let total = tasks[idx].totalBytes {
            tasks[idx].downloadedBytes = Int64(Double(total) * tasks[idx].progressFraction)
        }
        if let instantSpeed = update.speedBytesPerSec, instantSpeed > 0 {
            let smoothed = Self.computeSmoothedSpeed(previous: smoothedSpeeds[taskId], instant: instantSpeed)
            smoothedSpeeds[taskId] = smoothed
        }
        let now = Date()
        let shouldUpdateText = lastDisplayTick[taskId].map { now.timeIntervalSince($0) >= 0.6 } ?? true
        if shouldUpdateText {
            lastDisplayTick[taskId] = now
            let displaySpeed = smoothedSpeeds[taskId] ?? 0
            if displaySpeed > 0 {
                tasks[idx].speedBytesPerSec = displaySpeed
            }
            if let computedETA = Self.computeETA(
                totalBytes: tasks[idx].totalBytes,
                downloadedBytes: tasks[idx].downloadedBytes,
                smoothedSpeed: displaySpeed
            ) {
                tasks[idx].etaSeconds = computedETA
            } else {
                tasks[idx].etaSeconds = update.etaSeconds
            }
        }
    }

    private func markCompleted(taskId: UUID, outputURL: URL) {
        runningTaskHandles.removeValue(forKey: taskId)
        transientCookies.removeValue(forKey: taskId)
        smoothedSpeeds.removeValue(forKey: taskId)
        lastDisplayTick.removeValue(forKey: taskId)
        if let idx = tasks.firstIndex(where: { $0.id == taskId }) {
            tasks[idx].status = .completed
            tasks[idx].finalFilePath = outputURL.path
            tasks[idx].filename = outputURL.lastPathComponent
            tasks[idx].progressFraction = 1.0
            tasks[idx].speedBytesPerSec = 0
            tasks[idx].etaSeconds = 0
            tasks[idx].completedAt = Date()
            if let attrs = try? FileManager.default.attributesOfItem(atPath: outputURL.path),
               let size = attrs[.size] as? Int64 {
                tasks[idx].totalBytes = size
                tasks[idx].downloadedBytes = size
            }
        }
        persistDebounced()
        scheduleQueue()
    }

    private func markPaused(taskId: UUID) {
        runningTaskHandles.removeValue(forKey: taskId)
        if let idx = tasks.firstIndex(where: { $0.id == taskId }), tasks[idx].status != .completed {
            tasks[idx].status = .paused
            tasks[idx].speedBytesPerSec = 0
            tasks[idx].etaSeconds = nil
        }
        persistDebounced()
        scheduleQueue()
    }

    private func markFailed(taskId: UUID, message: String) {
        runningTaskHandles.removeValue(forKey: taskId)
        if let idx = tasks.firstIndex(where: { $0.id == taskId }) {
            tasks[idx].status = .failed
            tasks[idx].errorMessage = message
            tasks[idx].speedBytesPerSec = 0
            tasks[idx].etaSeconds = nil
        }
        persistDebounced()
        scheduleQueue()
    }

    private func persistDebounced() {
        saveDebounceTask?.cancel()
        let snapshot = tasks
        saveDebounceTask = Task {
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            try? await store.save(snapshot)
        }
    }
}
