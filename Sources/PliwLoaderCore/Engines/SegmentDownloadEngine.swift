import Foundation

public struct ProbeFileInfo: Equatable, Sendable {
    public let resolvedURL: URL
    public let filename: String
    public let contentLength: Int64?
    public let supportsRanges: Bool
    public let etag: String?
    public let mimeType: String?

    public init(
        resolvedURL: URL,
        filename: String,
        contentLength: Int64?,
        supportsRanges: Bool,
        etag: String?,
        mimeType: String?
    ) {
        self.resolvedURL = resolvedURL
        self.filename = filename
        self.contentLength = contentLength
        self.supportsRanges = supportsRanges
        self.etag = etag
        self.mimeType = mimeType
    }
}

public struct SegmentProgressUpdate: Sendable {
    public let taskId: UUID
    public let segments: [SegmentState]
    public let downloadedBytes: Int64
    public let totalBytes: Int64?
    public let speedBytesPerSec: Double
    public let etag: String?

    public init(
        taskId: UUID,
        segments: [SegmentState],
        downloadedBytes: Int64,
        totalBytes: Int64?,
        speedBytesPerSec: Double,
        etag: String?
    ) {
        self.taskId = taskId
        self.segments = segments
        self.downloadedBytes = downloadedBytes
        self.totalBytes = totalBytes
        self.speedBytesPerSec = speedBytesPerSec
        self.etag = etag
    }
}

public enum SegmentDownloadError: Error, LocalizedError, Equatable {
    case invalidURL(String)
    case httpError(Int)
    case paused
    case rangeNotSupportedFallback
    case serverFileChanged
    case ioError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let url): return "Invalid URL: \(url)"
        case .httpError(let code): return "HTTP error \(code)"
        case .paused: return "Download paused"
        case .rangeNotSupportedFallback: return "Server returned 200 OK instead of 206 Partial Content"
        case .serverFileChanged: return "Remote file changed on server"
        case .ioError(let msg): return "File I/O error: \(msg)"
        }
    }
}

private struct SegmentCheckpoint: Codable {
    var url: String
    var totalBytes: Int64
    var etag: String?
    var segments: [SegmentState]
}

private final class OffsetFileWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle

    init(fileURL: URL, expectedSize: Int64?) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: fileURL.path) {
            fm.createFile(atPath: fileURL.path, contents: nil)
        }
        self.handle = try FileHandle(forUpdating: fileURL)
        if let expectedSize, expectedSize > 0 {
            let currentSize = try handle.seekToEnd()
            if Int64(currentSize) < expectedSize {
                try handle.truncate(atOffset: UInt64(expectedSize))
            }
        }
    }

    func write(_ data: Data, at offset: Int64) throws {
        lock.lock()
        defer { lock.unlock() }
        try handle.seek(toOffset: UInt64(offset))
        try handle.write(contentsOf: data)
    }

    func truncateAndWriteSequential(_ data: Data, offset: Int64) throws {
        lock.lock()
        defer { lock.unlock() }
        if offset == 0 {
            try handle.truncate(atOffset: 0)
        }
        try handle.seek(toOffset: UInt64(offset))
        try handle.write(contentsOf: data)
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        try? handle.synchronize()
        try? handle.close()
    }
}

public actor SegmentDownloadEngine {
    public let partialDirectory: URL
    private let session: URLSession
    private let minMultiSegmentSize: Int64
    private let retryDelaysSeconds: [UInt64]
    private var activeTasks: [UUID: Task<URL, Error>] = [:]
    private var pausedTaskIds: Set<UUID> = []

    public init(
        partialDirectory: URL = SegmentDownloadEngine.defaultPartialDirectory(),
        session: URLSession? = nil,
        minMultiSegmentSize: Int64 = 1_048_576,
        retryDelaysSeconds: [UInt64] = [1, 3, 8]
    ) {
        self.partialDirectory = partialDirectory
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 60 * 60 * 24
            config.httpMaximumConnectionsPerHost = 16
            self.session = URLSession(configuration: config)
        }
        self.minMultiSegmentSize = minMultiSegmentSize
        self.retryDelaysSeconds = retryDelaysSeconds
    }

    public static func defaultPartialDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport
            .appendingPathComponent("PliwLoader", isDirectory: true)
            .appendingPathComponent("partial", isDirectory: true)
    }

    public func partFileURL(for taskId: UUID) -> URL {
        partialDirectory.appendingPathComponent("\(taskId.uuidString).pliwpart")
    }

    public func metaFileURL(for taskId: UUID) -> URL {
        partialDirectory.appendingPathComponent("\(taskId.uuidString).pliwmeta.json")
    }

    public func probe(
        url: URL,
        headers: [String: String] = [:],
        cookies: [BrowserCookie] = []
    ) async throws -> ProbeFileInfo {
        var headReq = makeRequest(url: url, method: "HEAD", headers: headers, cookies: cookies)
        if let (_, resp) = try? await session.data(for: headReq),
           let http = resp as? HTTPURLResponse,
           (200...299).contains(http.statusCode) {
            let length = parseContentLength(from: http)
            let acceptRanges = (http.value(forHTTPHeaderField: "Accept-Ranges") ?? "").lowercased().contains("bytes")
            let filename = Self.extractFilename(from: http, fallbackURL: http.url ?? url)
            let etag = http.value(forHTTPHeaderField: "ETag")
            let mime = http.value(forHTTPHeaderField: "Content-Type")
            if length != nil {
                return ProbeFileInfo(
                    resolvedURL: http.url ?? url,
                    filename: filename,
                    contentLength: length,
                    supportsRanges: acceptRanges,
                    etag: etag,
                    mimeType: mime
                )
            }
        }

        // Fallback: GET Range: bytes=0-0
        headReq = makeRequest(url: url, method: "GET", headers: headers, cookies: cookies)
        headReq.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        let (_, resp) = try await session.data(for: headReq)
        guard let http = resp as? HTTPURLResponse else {
            throw SegmentDownloadError.httpError(0)
        }
        guard (200...299).contains(http.statusCode) else {
            throw SegmentDownloadError.httpError(http.statusCode)
        }

        let supportsRanges = http.statusCode == 206 ||
            (http.value(forHTTPHeaderField: "Accept-Ranges") ?? "").lowercased().contains("bytes")
        let contentLength = parseContentRangeTotal(from: http) ?? parseContentLength(from: http)
        let filename = Self.extractFilename(from: http, fallbackURL: http.url ?? url)
        let etag = http.value(forHTTPHeaderField: "ETag")
        let mime = http.value(forHTTPHeaderField: "Content-Type")

        return ProbeFileInfo(
            resolvedURL: http.url ?? url,
            filename: filename,
            contentLength: contentLength,
            supportsRanges: supportsRanges,
            etag: etag,
            mimeType: mime
        )
    }

    public func download(
        task: DownloadTask,
        segmentCount: Int,
        cookies: [BrowserCookie] = [],
        speedLimitKBpsProvider: @escaping @Sendable () -> Int = { 0 },
        onProgress: @escaping @Sendable (SegmentProgressUpdate) -> Void
    ) async throws -> URL {
        pausedTaskIds.remove(task.id)
        try FileManager.default.createDirectory(at: partialDirectory, withIntermediateDirectories: true)

        let worker = Task<URL, Error> {
            try await self.executeDownload(
                task: task,
                segmentCount: max(1, min(16, segmentCount)),
                cookies: cookies,
                speedLimitKBpsProvider: speedLimitKBpsProvider,
                onProgress: onProgress
            )
        }
        activeTasks[task.id] = worker
        defer { activeTasks.removeValue(forKey: task.id) }
        return try await worker.value
    }

    public func pause(taskId: UUID) {
        pausedTaskIds.insert(taskId)
        activeTasks[taskId]?.cancel()
    }

    public func cancelAndCleanup(taskId: UUID) {
        pausedTaskIds.remove(taskId)
        activeTasks[taskId]?.cancel()
        activeTasks.removeValue(forKey: taskId)
        try? FileManager.default.removeItem(at: partFileURL(for: taskId))
        try? FileManager.default.removeItem(at: metaFileURL(for: taskId))
    }

    private func isPaused(_ taskId: UUID) -> Bool {
        pausedTaskIds.contains(taskId)
    }

    private func executeDownload(
        task: DownloadTask,
        segmentCount: Int,
        cookies: [BrowserCookie],
        speedLimitKBpsProvider: @escaping @Sendable () -> Int,
        onProgress: @escaping @Sendable (SegmentProgressUpdate) -> Void
    ) async throws -> URL {
        guard let url = URL(string: task.url) else {
            throw SegmentDownloadError.invalidURL(task.url)
        }

        let probeInfo = try await probe(url: url, headers: task.headers, cookies: cookies)
        let partURL = partFileURL(for: task.id)
        let metaURL = metaFileURL(for: task.id)

        let destinationDir = URL(fileURLWithPath: task.destinationDir, isDirectory: true)
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)

        let finalName = task.filename.isEmpty || task.filename == "download" ? probeInfo.filename : task.filename

        // Decide multi-segment vs single stream
        if let totalBytes = probeInfo.contentLength,
           probeInfo.supportsRanges,
           totalBytes >= minMultiSegmentSize,
           segmentCount > 1 {
            do {
                try await downloadMultiSegment(
                    taskId: task.id,
                    url: probeInfo.resolvedURL,
                    totalBytes: totalBytes,
                    etag: probeInfo.etag,
                    segmentCount: segmentCount,
                    headers: task.headers,
                    cookies: cookies,
                    partURL: partURL,
                    metaURL: metaURL,
                    speedLimitKBpsProvider: speedLimitKBpsProvider,
                    onProgress: onProgress
                )
            } catch SegmentDownloadError.rangeNotSupportedFallback {
                // Review Focus #1: Server returned 200 OK instead of 206; fall back cleanly
                try? FileManager.default.removeItem(at: metaURL)
                try await downloadSingleStream(
                    taskId: task.id,
                    url: probeInfo.resolvedURL,
                    expectedTotal: totalBytes,
                    etag: probeInfo.etag,
                    headers: task.headers,
                    cookies: cookies,
                    partURL: partURL,
                    speedLimitKBpsProvider: speedLimitKBpsProvider,
                    onProgress: onProgress
                )
            }
        } else {
            try await downloadSingleStream(
                taskId: task.id,
                url: probeInfo.resolvedURL,
                expectedTotal: probeInfo.contentLength,
                etag: probeInfo.etag,
                headers: task.headers,
                cookies: cookies,
                partURL: partURL,
                speedLimitKBpsProvider: speedLimitKBpsProvider,
                onProgress: onProgress
            )
        }

        let destURL = FilenameSanitizer.uniqueDestinationURL(directory: destinationDir, filename: finalName)
        try FileManager.default.moveItem(at: partURL, to: destURL)
        try? FileManager.default.removeItem(at: metaURL)
        return destURL
    }

    private func downloadMultiSegment(
        taskId: UUID,
        url: URL,
        totalBytes: Int64,
        etag: String?,
        segmentCount: Int,
        headers: [String: String],
        cookies: [BrowserCookie],
        partURL: URL,
        metaURL: URL,
        speedLimitKBpsProvider: @escaping @Sendable () -> Int,
        onProgress: @escaping @Sendable (SegmentProgressUpdate) -> Void
    ) async throws {
        var segments: [SegmentState]

        if let existing = loadCheckpoint(at: metaURL),
           FileManager.default.fileExists(atPath: partURL.path),
           existing.totalBytes == totalBytes,
           etagMatches(existing: existing.etag, remote: etag) {
            segments = existing.segments
        } else {
            // Review Focus #2: Fresh start or ETag/size changed -> reset partial state cleanly
            try? FileManager.default.removeItem(at: partURL)
            try? FileManager.default.removeItem(at: metaURL)
            segments = Self.buildSegments(totalBytes: totalBytes, count: segmentCount)
            saveCheckpoint(SegmentCheckpoint(url: url.absoluteString, totalBytes: totalBytes, etag: etag, segments: segments), to: metaURL)
        }

        let writer = try OffsetFileWriter(fileURL: partURL, expectedSize: totalBytes)
        defer { writer.close() }

        let coordinator = SegmentCoordinator(
            taskId: taskId,
            url: url.absoluteString,
            totalBytes: totalBytes,
            etag: etag,
            segments: segments,
            metaURL: metaURL,
            onProgress: onProgress
        )

        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for seg in segments where !seg.isCompleted {
                    group.addTask {
                        try await self.downloadSingleSegmentWithRetry(
                            taskId: taskId,
                            segmentIndex: seg.id,
                            url: url,
                            headers: headers,
                            cookies: cookies,
                            writer: writer,
                            coordinator: coordinator,
                            activeSegmentCount: max(1, segmentCount),
                            speedLimitKBpsProvider: speedLimitKBpsProvider
                        )
                    }
                }
                try await group.waitForAll()
            }
            await coordinator.flushCheckpoint()
            await coordinator.emitProgress(force: true)
        } catch {
            await coordinator.flushCheckpoint()
            if isPaused(taskId) || error is CancellationError {
                throw SegmentDownloadError.paused
            }
            throw error
        }
    }

    private func downloadSingleSegmentWithRetry(
        taskId: UUID,
        segmentIndex: Int,
        url: URL,
        headers: [String: String],
        cookies: [BrowserCookie],
        writer: OffsetFileWriter,
        coordinator: SegmentCoordinator,
        activeSegmentCount: Int,
        speedLimitKBpsProvider: @escaping @Sendable () -> Int
    ) async throws {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            let currentSeg = await coordinator.segment(at: segmentIndex)
            if currentSeg.isCompleted { return }

            do {
                var req = makeRequest(url: url, method: "GET", headers: headers, cookies: cookies)
                req.setValue("bytes=\(currentSeg.currentOffset)-\(currentSeg.endByte)", forHTTPHeaderField: "Range")

                let (bytes, response) = try await session.bytes(for: req)
                guard let http = response as? HTTPURLResponse else {
                    throw SegmentDownloadError.httpError(0)
                }

                if http.statusCode == 200 {
                    throw SegmentDownloadError.rangeNotSupportedFallback
                }
                guard http.statusCode == 206 else {
                    throw SegmentDownloadError.httpError(http.statusCode)
                }

                var writeOffset = currentSeg.currentOffset
                var buffer = Data()
                buffer.reserveCapacity(65_536)

                for try await byte in bytes {
                    try Task.checkCancellation()
                    buffer.append(byte)
                    if buffer.count >= 65_536 {
                        try writer.write(buffer, at: writeOffset)
                        let chunkBytes = Int64(buffer.count)
                        writeOffset += chunkBytes
                        await coordinator.recordBytes(chunkBytes, for: segmentIndex)
                        buffer.removeAll(keepingCapacity: true)
                        let limitKBps = speedLimitKBpsProvider()
                        if limitKBps > 0 {
                            let perSegBytesPerSec = max(1024.0, Double(limitKBps * 1024) / Double(activeSegmentCount))
                            let sleepSec = Double(chunkBytes) / perSegBytesPerSec
                            if sleepSec > 0.005 {
                                try await Task.sleep(nanoseconds: UInt64(min(sleepSec, 2.0) * 1_000_000_000))
                            }
                        }
                    }
                }
                if !buffer.isEmpty {
                    try writer.write(buffer, at: writeOffset)
                    await coordinator.recordBytes(Int64(buffer.count), for: segmentIndex)
                }
                await coordinator.markCompleted(segmentIndex)
                return
            } catch SegmentDownloadError.rangeNotSupportedFallback {
                throw SegmentDownloadError.rangeNotSupportedFallback
            } catch is CancellationError {
                throw SegmentDownloadError.paused
            } catch {
                if attempt < retryDelaysSeconds.count {
                    let delay = retryDelaysSeconds[attempt]
                    attempt += 1
                    try await Task.sleep(nanoseconds: delay * 1_000_000_000)
                } else {
                    throw error
                }
            }
        }
    }

    private func downloadSingleStream(
        taskId: UUID,
        url: URL,
        expectedTotal: Int64?,
        etag: String?,
        headers: [String: String],
        cookies: [BrowserCookie],
        partURL: URL,
        speedLimitKBpsProvider: @escaping @Sendable () -> Int,
        onProgress: @escaping @Sendable (SegmentProgressUpdate) -> Void
    ) async throws {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                let req = makeRequest(url: url, method: "GET", headers: headers, cookies: cookies)
                let (bytes, response) = try await session.bytes(for: req)
                guard let http = response as? HTTPURLResponse else {
                    throw SegmentDownloadError.httpError(0)
                }
                guard (200...299).contains(http.statusCode) else {
                    throw SegmentDownloadError.httpError(http.statusCode)
                }

                let total = expectedTotal ?? parseContentLength(from: http)
                let writer = try OffsetFileWriter(fileURL: partURL, expectedSize: nil)
                defer { writer.close() }

                var offset: Int64 = 0
                var buffer = Data()
                buffer.reserveCapacity(65_536)
                var lastEmit = Date()
                var bytesSinceLastEmit: Int64 = 0

                for try await byte in bytes {
                    try Task.checkCancellation()
                    buffer.append(byte)
                    if buffer.count >= 65_536 {
                        try writer.truncateAndWriteSequential(buffer, offset: offset)
                        let count = Int64(buffer.count)
                        offset += count
                        bytesSinceLastEmit += count
                        buffer.removeAll(keepingCapacity: true)

                        let limitKBps = speedLimitKBpsProvider()
                        if limitKBps > 0 {
                            let sleepSec = Double(count) / Double(limitKBps * 1024)
                            if sleepSec > 0.005 {
                                try await Task.sleep(nanoseconds: UInt64(min(sleepSec, 2.0) * 1_000_000_000))
                            }
                        }

                        let now = Date()
                        let elapsed = now.timeIntervalSince(lastEmit)
                        if elapsed >= 0.2 {
                            let speed = Double(bytesSinceLastEmit) / elapsed
                            let seg = SegmentState(id: 0, startByte: 0, endByte: max(0, (total ?? offset) - 1), downloadedBytes: offset, isCompleted: false)
                            onProgress(SegmentProgressUpdate(taskId: taskId, segments: [seg], downloadedBytes: offset, totalBytes: total, speedBytesPerSec: speed, etag: etag))
                            lastEmit = now
                            bytesSinceLastEmit = 0
                        }
                    }
                }
                if !buffer.isEmpty {
                    try writer.truncateAndWriteSequential(buffer, offset: offset)
                    offset += Int64(buffer.count)
                }

                let finalSeg = SegmentState(id: 0, startByte: 0, endByte: max(0, offset - 1), downloadedBytes: offset, isCompleted: true)
                onProgress(SegmentProgressUpdate(taskId: taskId, segments: [finalSeg], downloadedBytes: offset, totalBytes: total ?? offset, speedBytesPerSec: 0, etag: etag))
                return
            } catch is CancellationError {
                throw SegmentDownloadError.paused
            } catch {
                if isPaused(taskId) { throw SegmentDownloadError.paused }
                if attempt < retryDelaysSeconds.count {
                    let delay = retryDelaysSeconds[attempt]
                    attempt += 1
                    try await Task.sleep(nanoseconds: delay * 1_000_000_000)
                } else {
                    throw error
                }
            }
        }
    }

    // MARK: - Helpers

    public static func buildSegments(totalBytes: Int64, count: Int) -> [SegmentState] {
        let clamped = max(1, min(16, count))
        let chunkSize = totalBytes / Int64(clamped)
        var result: [SegmentState] = []
        for i in 0..<clamped {
            let start = Int64(i) * chunkSize
            let end = (i == clamped - 1) ? (totalBytes - 1) : (start + chunkSize - 1)
            result.append(SegmentState(id: i, startByte: start, endByte: end))
        }
        return result
    }

    private func makeRequest(
        url: URL,
        method: String,
        headers: [String: String],
        cookies: [BrowserCookie]
    ) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.cachePolicy = .reloadIgnoringLocalCacheData
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        if !cookies.isEmpty && req.value(forHTTPHeaderField: "Cookie") == nil {
            let cookieHeader = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        if req.value(forHTTPHeaderField: "User-Agent") == nil {
            req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) PliwLoader/1.0", forHTTPHeaderField: "User-Agent")
        }
        return req
    }

    private func parseContentLength(from response: HTTPURLResponse) -> Int64? {
        if let raw = response.value(forHTTPHeaderField: "Content-Length"), let val = Int64(raw), val > 0 {
            return val
        }
        if response.expectedContentLength > 0 {
            return response.expectedContentLength
        }
        return nil
    }

    private func parseContentRangeTotal(from response: HTTPURLResponse) -> Int64? {
        guard let cr = response.value(forHTTPHeaderField: "Content-Range"),
              let slash = cr.lastIndex(of: "/") else { return nil }
        let totalStr = String(cr[cr.index(after: slash)...]).trimmingCharacters(in: .whitespaces)
        return Int64(totalStr)
    }

    private func etagMatches(existing: String?, remote: String?) -> Bool {
        if let existing, let remote {
            return existing == remote
        }
        return true
    }

    private func loadCheckpoint(at url: URL) -> SegmentCheckpoint? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SegmentCheckpoint.self, from: data)
    }

    private func saveCheckpoint(_ cp: SegmentCheckpoint, to url: URL) {
        if let data = try? JSONEncoder().encode(cp) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public static func extractFilename(from response: HTTPURLResponse, fallbackURL: URL) -> String {
        if let disposition = response.value(forHTTPHeaderField: "Content-Disposition") {
            // Check filename*=UTF-8''...
            if let range = disposition.range(of: "filename*=", options: .caseInsensitive) {
                var raw = String(disposition[range.upperBound...])
                if let semi = raw.firstIndex(of: ";") {
                    raw = String(raw[..<semi])
                }
                raw = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                if let quoteRange = raw.range(of: "''") {
                    raw = String(raw[quoteRange.upperBound...])
                }
                if let decoded = raw.removingPercentEncoding, !decoded.isEmpty {
                    return FilenameSanitizer.sanitize(decoded)
                }
            }
            // Check filename="..."
            if let range = disposition.range(of: "filename=", options: .caseInsensitive) {
                var raw = String(disposition[range.upperBound...])
                if let semi = raw.firstIndex(of: ";") {
                    raw = String(raw[..<semi])
                }
                raw = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                if !raw.isEmpty {
                    return FilenameSanitizer.sanitize(raw)
                }
            }
        }
        let last = fallbackURL.lastPathComponent
        if !last.isEmpty && last != "/" {
            return FilenameSanitizer.sanitize(last)
        }
        return "download"
    }
}

private actor SegmentCoordinator {
    private let taskId: UUID
    private let url: String
    private let totalBytes: Int64
    private let etag: String?
    private var segments: [SegmentState]
    private let metaURL: URL
    private let onProgress: @Sendable (SegmentProgressUpdate) -> Void

    private var bytesSinceCheckpoint: Int64 = 0
    private var bytesSinceEmit: Int64 = 0
    private var lastEmitTime = Date()

    init(
        taskId: UUID,
        url: String,
        totalBytes: Int64,
        etag: String?,
        segments: [SegmentState],
        metaURL: URL,
        onProgress: @escaping @Sendable (SegmentProgressUpdate) -> Void
    ) {
        self.taskId = taskId
        self.url = url
        self.totalBytes = totalBytes
        self.etag = etag
        self.segments = segments
        self.metaURL = metaURL
        self.onProgress = onProgress
    }

    func segment(at index: Int) -> SegmentState {
        segments[index]
    }

    func recordBytes(_ count: Int64, for index: Int) {
        segments[index].downloadedBytes += count
        bytesSinceCheckpoint += count
        bytesSinceEmit += count

        if bytesSinceCheckpoint >= 524_288 {
            flushCheckpoint()
            bytesSinceCheckpoint = 0
        }
        emitProgress(force: false)
    }

    func markCompleted(_ index: Int) {
        segments[index].isCompleted = true
        flushCheckpoint()
        emitProgress(force: true)
    }

    func flushCheckpoint() {
        let cp = SegmentCheckpoint(url: url, totalBytes: totalBytes, etag: etag, segments: segments)
        if let data = try? JSONEncoder().encode(cp) {
            try? data.write(to: metaURL, options: .atomic)
        }
    }

    func emitProgress(force: Bool) {
        let now = Date()
        let elapsed = now.timeIntervalSince(lastEmitTime)
        if !force && elapsed < 0.15 { return }
        let speed = elapsed > 0 ? Double(bytesSinceEmit) / elapsed : 0
        let downloaded = segments.reduce(Int64(0)) { $0 + $1.downloadedBytes }
        onProgress(SegmentProgressUpdate(
            taskId: taskId,
            segments: segments,
            downloadedBytes: downloaded,
            totalBytes: totalBytes,
            speedBytesPerSec: speed,
            etag: etag
        ))
        lastEmitTime = now
        bytesSinceEmit = 0
    }
}
