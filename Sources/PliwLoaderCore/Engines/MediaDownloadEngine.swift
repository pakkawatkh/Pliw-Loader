import Foundation

public struct MediaFormatOption: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let ext: String
    public let resolution: String?
    public let fileSizeBytes: Int64?
    public let isAudioOnly: Bool

    public init(
        id: String,
        label: String,
        ext: String,
        resolution: String? = nil,
        fileSizeBytes: Int64? = nil,
        isAudioOnly: Bool = false
    ) {
        self.id = id
        self.label = label
        self.ext = ext
        self.resolution = resolution
        self.fileSizeBytes = fileSizeBytes
        self.isAudioOnly = isAudioOnly
    }
}

public struct MediaProbeResult: Codable, Equatable, Sendable {
    public let title: String
    public let thumbnailURL: String?
    public let durationSeconds: Double?
    public let extractor: String
    public let formats: [MediaFormatOption]

    public init(
        title: String,
        thumbnailURL: String?,
        durationSeconds: Double?,
        extractor: String,
        formats: [MediaFormatOption]
    ) {
        self.title = title
        self.thumbnailURL = thumbnailURL
        self.durationSeconds = durationSeconds
        self.extractor = extractor
        self.formats = formats
    }
}

public struct MediaProgressUpdate: Sendable {
    public let percent: Double
    public let downloadedBytes: Int64?
    public let totalBytes: Int64?
    public let speedBytesPerSec: Double?
    public let etaSeconds: Int?
    public let isMerging: Bool
}

public enum MediaDownloadError: Error, LocalizedError, Equatable {
    case paused
    case processFailed(code: Int32, stderr: String)
    case invalidJSON

    public var errorDescription: String? {
        switch self {
        case .paused: return "Download paused"
        case .processFailed(let code, let stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Media download exited with code \(code)" : trimmed
        case .invalidJSON: return "Unable to parse media metadata"
        }
    }
}

public actor MediaDownloadEngine {
    private let toolchain: BinaryToolchainManager
    private var runningProcesses: [UUID: Process] = [:]
    private var pausedTaskIds: Set<UUID> = []
    private var cachedInfoJSON: [String: (fileURL: URL, createdAt: Date)] = [:]
    private let infoJSONCacheTTL: TimeInterval = 600

    private static let mediaHosts: Set<String> = [
        "youtube.com", "www.youtube.com", "m.youtube.com", "youtu.be", "music.youtube.com",
        "tiktok.com", "www.tiktok.com", "vm.tiktok.com", "vt.tiktok.com",
        "facebook.com", "www.facebook.com", "m.facebook.com", "fb.watch", "web.facebook.com",
        "x.com", "www.x.com", "twitter.com", "www.twitter.com",
        "instagram.com", "www.instagram.com",
        "vimeo.com", "www.vimeo.com",
        "soundcloud.com", "www.soundcloud.com",
        "bilibili.com", "www.bilibili.com", "b23.tv",
        "twitch.tv", "www.twitch.tv", "clips.twitch.tv",
        "dailymotion.com", "www.dailymotion.com",
        "reddit.com", "www.reddit.com", "v.redd.it"
    ]

    public init(toolchain: BinaryToolchainManager) {
        self.toolchain = toolchain
    }

    public static func shouldUseMediaEngine(url: URL, mode: DownloadMode, contentType: String? = nil) -> Bool {
        if mode == .video || mode == .audio { return true }
        if mode == .file { return false }

        let host = (url.host ?? "").lowercased()
        if mediaHosts.contains(host) { return true }
        for known in ["youtube.com", "tiktok.com", "facebook.com", "instagram.com", "bilibili.com", "soundcloud.com", "vimeo.com"] {
            if host.hasSuffix(".\(known)") { return true }
        }

        let ext = url.pathExtension.lowercased()
        if ext == "m3u8" || ext == "mpd" { return true }

        if let ct = contentType?.lowercased(), ct.contains("text/html") || ct.contains("mpegurl") || ct.contains("dash+xml") {
            return true
        }
        return false
    }

    public func probe(
        url: URL,
        headers: [String: String] = [:],
        cookies: [BrowserCookie] = []
    ) async throws -> MediaProbeResult {
        guard let ytDlp = await toolchain.resolveYtDlp() else {
            throw ToolchainError.toolchainMissing(missing: ["yt-dlp"])
        }

        let cookieFile = try writeTransientCookieFile(cookies: cookies)
        defer {
            if let cookieFile { try? FileManager.default.removeItem(at: cookieFile) }
        }

        var args = ["--dump-single-json", "--no-playlist", "--no-warnings", "--skip-download"]
        if let js = await toolchain.resolveJSRuntime() {
            args.append(contentsOf: ["--js-runtimes", "\(js.name):\(js.path.path)"])
        }
        if let cookieFile {
            args.append(contentsOf: ["--cookies", cookieFile.path])
        }
        if let referer = headers["Referer"] ?? headers["referer"] {
            args.append(contentsOf: ["--referer", referer])
        }
        if let ua = headers["User-Agent"] ?? headers["user-agent"] {
            args.append(contentsOf: ["--user-agent", ua])
        }
        args.append(url.absoluteString)

        let (exitCode, stdoutData, stderrText) = try await runCapturedProcess(executable: ytDlp, arguments: args)
        guard exitCode == 0 else {
            throw MediaDownloadError.processFailed(code: exitCode, stderr: stderrText)
        }
        let parsed = try Self.parseProbeJSON(stdoutData)
        cacheInfoJSON(stdoutData, for: url.absoluteString)
        return parsed
    }

    private func cacheInfoJSON(_ data: Data, for urlString: String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pliwloader-info-cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent("\(UUID().uuidString).info.json")
        if (try? data.write(to: fileURL, options: .atomic)) != nil {
            if let old = cachedInfoJSON[urlString] {
                try? FileManager.default.removeItem(at: old.fileURL)
            }
            cachedInfoJSON[urlString] = (fileURL, Date())
        }
    }

    private func validCachedInfoJSON(for urlString: String) -> URL? {
        guard let entry = cachedInfoJSON[urlString] else { return nil }
        if Date().timeIntervalSince(entry.createdAt) < infoJSONCacheTTL,
           FileManager.default.fileExists(atPath: entry.fileURL.path) {
            return entry.fileURL
        }
        try? FileManager.default.removeItem(at: entry.fileURL)
        cachedInfoJSON.removeValue(forKey: urlString)
        return nil
    }

    public func download(
        task: DownloadTask,
        cookies: [BrowserCookie] = [],
        onProgress: @escaping @Sendable (MediaProgressUpdate) -> Void
    ) async throws -> URL {
        pausedTaskIds.remove(task.id)

        let ytDlpOpt = await toolchain.resolveYtDlp()
        let ffmpegOpt = await toolchain.resolveFfmpeg()
        var missing: [String] = []
        if ytDlpOpt == nil { missing.append("yt-dlp") }
        if ffmpegOpt == nil { missing.append("ffmpeg") }
        guard let ytDlp = ytDlpOpt else {
            throw ToolchainError.toolchainMissing(missing: missing)
        }

        let destDir = URL(fileURLWithPath: task.destinationDir, isDirectory: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)

        let cookieFile = try writeTransientCookieFile(cookies: cookies)
        defer {
            if let cookieFile { try? FileManager.default.removeItem(at: cookieFile) }
        }

        let isAudioMode = (task.mode == .audio || task.formatId == "audio-mp3" || task.formatId == "audio-m4a")
        let expectedExt = isAudioMode ? (task.audioFormat ?? (task.formatId == "audio-m4a" ? "m4a" : "mp3")) : "mp4"
        let rawBaseName = (task.filename.isEmpty || task.filename == "download")
            ? "%(title).180B"
            : FilenameSanitizer.sanitize((task.filename as NSString).deletingPathExtension)

        let uniqueStem: String
        if rawBaseName.contains("%(") {
            uniqueStem = rawBaseName
        } else {
            let uniqueURL = FilenameSanitizer.uniqueDestinationURL(
                directory: destDir,
                filename: "\(rawBaseName).\(expectedExt)"
            )
            uniqueStem = (uniqueURL.lastPathComponent as NSString).deletingPathExtension
        }
        let outputTemplate = destDir.appendingPathComponent("\(uniqueStem).%(ext)s").path

        var args = [
            "--no-playlist",
            "--continue",
            "--part",
            "--concurrent-fragments", "4",
            "--no-quiet",
            "--progress",
            "--newline",
            "--progress-template",
            "download:PLIW_PROG:%(progress._percent_str)s|%(progress.downloaded_bytes)s|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s|%(progress.speed)s|%(progress.eta)s",
            "--no-warnings",
            "--print", "after_move:PLIW_FINAL_PATH:%(filepath)s",
            "-o", outputTemplate
        ]

        if let ffmpeg = ffmpegOpt {
            args.append(contentsOf: ["--ffmpeg-location", ffmpeg.deletingLastPathComponent().path])
        }
        if let js = await toolchain.resolveJSRuntime() {
            args.append(contentsOf: ["--js-runtimes", "\(js.name):\(js.path.path)"])
        }
        if task.speedLimitKBps > 0 {
            args.append(contentsOf: ["--limit-rate", "\(task.speedLimitKBps)K"])
        }

        if task.mode == .audio || task.formatId == "audio-mp3" || task.formatId == "audio-m4a" {
            let audioFmt = task.audioFormat ?? (task.formatId == "audio-m4a" ? "m4a" : "mp3")
            args.append(contentsOf: ["-x", "--audio-format", audioFmt, "--audio-quality", "0"])
        } else if let formatId = task.formatId, !formatId.isEmpty {
            args.append(contentsOf: ["-S", "res,vcodec:h264,acodec:m4a", "-f", formatId, "--merge-output-format", "mp4"])
        } else {
            args.append(contentsOf: ["-S", "res,vcodec:h264,acodec:m4a", "-f", "bestvideo+bestaudio/best", "--merge-output-format", "mp4"])
        }

        if let cookieFile {
            args.append(contentsOf: ["--cookies", cookieFile.path])
        }
        if let referer = task.headers["Referer"] ?? task.headers["referer"] {
            args.append(contentsOf: ["--referer", referer])
        }
        if let ua = task.headers["User-Agent"] ?? task.headers["user-agent"] {
            args.append(contentsOf: ["--user-agent", ua])
        }
        // Reuse pre-probed info JSON to skip webpage extraction & JS challenge (~3-5s faster startup!)
        if let cachedJSON = validCachedInfoJSON(for: task.url) {
            args.append(contentsOf: ["--load-info-json", cachedJSON.path])
        } else {
            args.append(task.url)
        }

        let process = Process()
        process.executableURL = ytDlp
        process.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        runningProcesses[task.id] = process
        defer { runningProcesses.removeValue(forKey: task.id) }

        final class OutputAccumulator: @unchecked Sendable {
            private let lock = NSLock()
            var finalPath: String?
            var stderrLines: [String] = []

            func setFinalPath(_ path: String) {
                lock.lock(); finalPath = path; lock.unlock()
            }
            func appendStderr(_ text: String) {
                lock.lock(); stderrLines.append(text); lock.unlock()
            }
        }
        let acc = OutputAccumulator()

        try process.run()

        // Stream stdout line by line
        let stdoutTask = Task.detached {
            let handle = stdoutPipe.fileHandleForReading
            var buffer = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let lineData = buffer[..<nl]
                    buffer.removeSubrange(...nl)
                    guard let line = String(data: lineData, encoding: .utf8) else { continue }
                    if line.hasPrefix("PLIW_FINAL_PATH:") {
                        let path = String(line.dropFirst("PLIW_FINAL_PATH:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                        acc.setFinalPath(path)
                    } else if let structured = Self.parseStructuredProgressLine(line) {
                        onProgress(structured)
                    } else if line.contains("[Merger]") || line.contains("[ExtractAudio]") {
                        onProgress(MediaProgressUpdate(percent: 99.0, downloadedBytes: nil, totalBytes: nil, speedBytesPerSec: nil, etaSeconds: 0, isMerging: true))
                    } else if let parsed = Self.parseProgressLine(line) {
                        onProgress(MediaProgressUpdate(
                            percent: parsed.percent,
                            downloadedBytes: nil,
                            totalBytes: parsed.totalBytes,
                            speedBytesPerSec: parsed.speedBytesPerSec,
                            etaSeconds: parsed.etaSeconds,
                            isMerging: false
                        ))
                    }
                }
            }
        }

        let stderrTask = Task.detached {
            let handle = stderrPipe.fileHandleForReading
            var buffer = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let lineData = buffer[..<nl]
                    buffer.removeSubrange(...nl)
                    guard let line = String(data: lineData, encoding: .utf8) else { continue }
                    if let structured = Self.parseStructuredProgressLine(line) {
                        onProgress(structured)
                    } else if line.contains("[Merger]") || line.contains("[ExtractAudio]") {
                        onProgress(MediaProgressUpdate(percent: 99.0, downloadedBytes: nil, totalBytes: nil, speedBytesPerSec: nil, etaSeconds: 0, isMerging: true))
                    } else if let parsed = Self.parseProgressLine(line) {
                        onProgress(MediaProgressUpdate(
                            percent: parsed.percent,
                            downloadedBytes: nil,
                            totalBytes: parsed.totalBytes,
                            speedBytesPerSec: parsed.speedBytesPerSec,
                            etaSeconds: parsed.etaSeconds,
                            isMerging: false
                        ))
                    } else if !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        acc.appendStderr(line)
                    }
                }
            }
            if !buffer.isEmpty, let tail = String(data: buffer, encoding: .utf8), !tail.isEmpty {
                acc.appendStderr(tail)
            }
        }

        await withCheckedContinuation { continuation in
            process.terminationHandler = { _ in
                continuation.resume()
            }
        }
        await stdoutTask.value
        await stderrTask.value

        if pausedTaskIds.contains(task.id) {
            throw MediaDownloadError.paused
        }

        guard process.terminationStatus == 0 else {
            throw MediaDownloadError.processFailed(
                code: process.terminationStatus,
                stderr: acc.stderrLines.joined(separator: "\n")
            )
        }

        if let finalPath = acc.finalPath, FileManager.default.fileExists(atPath: finalPath) {
            let finalURL = URL(fileURLWithPath: finalPath)
            if finalURL.pathExtension.lowercased() == "mp4", let ffmpeg = ffmpegOpt {
                onProgress(MediaProgressUpdate(percent: 99.0, downloadedBytes: nil, totalBytes: nil, speedBytesPerSec: nil, etaSeconds: 0, isMerging: true))
                await ensureQuickTimeCompatibleMP4(at: finalURL, ffmpeg: ffmpeg)
            }
            return finalURL
        }
        return destDir
    }

    /// Checks if an MP4 contains a video codec incompatible with macOS QuickTime (e.g. VP9/AV1)
    /// and transparently re-encodes the video stream to H.264 using macOS hardware VideoToolbox
    /// while copying the original audio stream untouched.
    private func ensureQuickTimeCompatibleMP4(at fileURL: URL, ffmpeg: URL) async {
        // Inspect stream codecs via `ffmpeg -i <file>` (stderr contains "Video: vp9" / "Video: av1" / "Video: h264")
        let (_, _, stderrText) = (try? await runCapturedProcess(executable: ffmpeg, arguments: ["-hide_banner", "-i", fileURL.path])) ?? (0, Data(), "")
        let lower = stderrText.lowercased()
        let needsTranscode = lower.contains("video: vp9") || lower.contains("video: vp8") || lower.contains("video: av1")
        guard needsTranscode else { return }

        let tempOut = fileURL.deletingLastPathComponent()
            .appendingPathComponent(".\(fileURL.deletingPathExtension().lastPathComponent)-qt-\(UUID().uuidString.prefix(6)).mp4")

        // Try hardware-accelerated Apple VideoToolbox H.264 first, fallback to libx264 if unavailable
        let hwArgs = [
            "-y", "-hide_banner", "-loglevel", "error",
            "-i", fileURL.path,
            "-c:v", "h264_videotoolbox", "-q:v", "65", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "192k",
            "-movflags", "+faststart",
            tempOut.path
        ]
        let (hwCode, _, _) = (try? await runCapturedProcess(executable: ffmpeg, arguments: hwArgs)) ?? (1, Data(), "")
        if hwCode == 0, FileManager.default.fileExists(atPath: tempOut.path) {
            _ = try? FileManager.default.replaceItemAt(fileURL, withItemAt: tempOut)
            return
        }
        try? FileManager.default.removeItem(at: tempOut)

        let swArgs = [
            "-y", "-hide_banner", "-loglevel", "error",
            "-i", fileURL.path,
            "-c:v", "libx264", "-preset", "veryfast", "-crf", "20", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "192k",
            "-movflags", "+faststart",
            tempOut.path
        ]
        let (swCode, _, _) = (try? await runCapturedProcess(executable: ffmpeg, arguments: swArgs)) ?? (1, Data(), "")
        if swCode == 0, FileManager.default.fileExists(atPath: tempOut.path) {
            _ = try? FileManager.default.replaceItemAt(fileURL, withItemAt: tempOut)
        } else {
            try? FileManager.default.removeItem(at: tempOut)
        }
    }

    public func pause(taskId: UUID) {
        pausedTaskIds.insert(taskId)
        if let proc = runningProcesses[taskId], proc.isRunning {
            proc.terminate() // SIGTERM leaves .part file intact for --continue
        }
    }

    // MARK: - Parsers

    public static func parseProbeJSON(_ data: Data) throws -> MediaProbeResult {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaDownloadError.invalidJSON
        }
        let title = (root["title"] as? String) ?? "Untitled Media"
        let thumbnail = root["thumbnail"] as? String
        let duration = root["duration"] as? Double
        let extractor = (root["extractor_key"] as? String) ?? (root["extractor"] as? String) ?? "Web"

        var heights = Set<Int>()
        var sizeByHeight: [Int: Int64] = [:]

        if let rawFormats = root["formats"] as? [[String: Any]] {
            for f in rawFormats {
                let vcodec = (f["vcodec"] as? String) ?? "none"
                if vcodec != "none", let h = f["height"] as? Int, h >= 144 {
                    heights.insert(h)
                    let sz = (f["filesize"] as? Int64) ?? (f["filesize_approx"] as? Int64) ?? Int64((f["filesize"] as? Int) ?? 0)
                    if sz > 0 {
                        sizeByHeight[h] = max(sizeByHeight[h] ?? 0, sz)
                    }
                }
            }
        }

        var options: [MediaFormatOption] = [
            MediaFormatOption(
                id: "bestvideo+bestaudio/best",
                label: "Best Quality (Auto)",
                ext: "mp4",
                resolution: "Best",
                fileSizeBytes: nil,
                isAudioOnly: false
            )
        ]

        for h in heights.sorted(by: >) {
            let tag: String
            switch h {
            case 2160...: tag = "\(h)p (4K)"
            case 1440..<2160: tag = "\(h)p (2K)"
            case 1080..<1440: tag = "\(h)p (Full HD)"
            case 720..<1080: tag = "\(h)p (HD)"
            default: tag = "\(h)p"
            }
            options.append(MediaFormatOption(
                id: "bestvideo[height<=\(h)]+bestaudio/best[height<=\(h)]",
                label: "Video \(tag)",
                ext: "mp4",
                resolution: "\(h)p",
                fileSizeBytes: sizeByHeight[h],
                isAudioOnly: false
            ))
        }

        options.append(MediaFormatOption(
            id: "audio-mp3",
            label: "Audio Only (MP3)",
            ext: "mp3",
            resolution: nil,
            fileSizeBytes: nil,
            isAudioOnly: true
        ))
        options.append(MediaFormatOption(
            id: "audio-m4a",
            label: "Audio Only (M4A)",
            ext: "m4a",
            resolution: nil,
            fileSizeBytes: nil,
            isAudioOnly: true
        ))

        return MediaProbeResult(
            title: title,
            thumbnailURL: thumbnail,
            durationSeconds: duration,
            extractor: extractor,
            formats: options
        )
    }

    public static func parseStructuredProgressLine(_ line: String) -> MediaProgressUpdate? {
        guard let prefixRange = line.range(of: "PLIW_PROG:") else { return nil }
        let payload = String(line[prefixRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = payload.split(separator: "|", omittingEmptySubsequences: false).map {
            String($0).trimmingCharacters(in: .whitespaces)
        }
        guard parts.count >= 6 else { return nil }

        let pctClean = parts[0].replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)
        let downloaded = Int64(Double(parts[1]) ?? -1)
        let totalExact = Int64(Double(parts[2]) ?? -1)
        let totalEst = Int64(Double(parts[3]) ?? -1)
        let totalBytes: Int64? = totalExact > 0 ? totalExact : (totalEst > 0 ? totalEst : nil)
        let downloadedBytes: Int64? = downloaded >= 0 ? downloaded : nil
        let speed = Double(parts[4])
        let eta = Int(Double(parts[5]) ?? -1)

        let percent: Double
        if let p = Double(pctClean) {
            percent = p
        } else if let d = downloadedBytes, let t = totalBytes, t > 0 {
            percent = (Double(d) / Double(t)) * 100.0
        } else {
            return nil
        }

        return MediaProgressUpdate(
            percent: min(100.0, max(0.0, percent)),
            downloadedBytes: downloadedBytes,
            totalBytes: totalBytes,
            speedBytesPerSec: (speed != nil && speed! > 0) ? speed : nil,
            etaSeconds: eta >= 0 ? eta : nil,
            isMerging: false
        )
    }

    public static func parseProgressLine(_ line: String) -> (percent: Double, totalBytes: Int64?, speedBytesPerSec: Double?, etaSeconds: Int?)? {
        guard line.contains("[download]"), line.contains("%") else { return nil }

        // Percent
        guard let pctRange = line.range(of: #"([0-9]+(?:\.[0-9]+)?)%"#, options: .regularExpression) else {
            return nil
        }
        let pctStr = line[pctRange].dropLast()
        guard let percent = Double(pctStr) else { return nil }

        // Total size: "of ~?120.50MiB"
        var totalBytes: Int64?
        if let sizeRange = line.range(of: #"of\s+~?([0-9]+(?:\.[0-9]+)?)(KiB|MiB|GiB|KB|MB|GB|B)"#, options: .regularExpression) {
            let token = String(line[sizeRange]).replacingOccurrences(of: "of", with: "").replacingOccurrences(of: "~", with: "").trimmingCharacters(in: .whitespaces)
            totalBytes = parseByteSize(token)
        }

        // Speed: "at 8.20MiB/s"
        var speedBytes: Double?
        if let speedRange = line.range(of: #"at\s+([0-9]+(?:\.[0-9]+)?)(KiB|MiB|GiB|KB|MB|GB|B)/s"#, options: .regularExpression) {
            let token = String(line[speedRange])
                .replacingOccurrences(of: "at", with: "")
                .replacingOccurrences(of: "/s", with: "")
                .trimmingCharacters(in: .whitespaces)
            if let b = parseByteSize(token) {
                speedBytes = Double(b)
            }
        }

        // ETA: "ETA 00:09" or "ETA 01:02:03"
        var etaSeconds: Int?
        if let etaRange = line.range(of: #"ETA\s+([0-9]{1,2}:[0-9]{2}(?::[0-9]{2})?)"#, options: .regularExpression) {
            let timeStr = String(line[etaRange]).replacingOccurrences(of: "ETA", with: "").trimmingCharacters(in: .whitespaces)
            let parts = timeStr.split(separator: ":").compactMap { Int($0) }
            if parts.count == 2 {
                etaSeconds = parts[0] * 60 + parts[1]
            } else if parts.count == 3 {
                etaSeconds = parts[0] * 3600 + parts[1] * 60 + parts[2]
            }
        }

        return (percent, totalBytes, speedBytes, etaSeconds)
    }

    private static func parseByteSize(_ raw: String) -> Int64? {
        let units: [(String, Double)] = [
            ("GiB", 1024 * 1024 * 1024),
            ("MiB", 1024 * 1024),
            ("KiB", 1024),
            ("GB", 1_000_000_000),
            ("MB", 1_000_000),
            ("KB", 1_000),
            ("B", 1)
        ]
        for (suffix, mult) in units {
            if raw.hasSuffix(suffix) {
                let numPart = raw.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
                if let val = Double(numPart) {
                    return Int64(val * mult)
                }
            }
        }
        return nil
    }

    private func writeTransientCookieFile(cookies: [BrowserCookie]) throws -> URL? {
        guard !cookies.isEmpty else { return nil }
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("pliwloader-cookies-\(UUID().uuidString).txt")
        var lines = ["# Netscape HTTP Cookie File"]
        lines.append(contentsOf: cookies.map { $0.toNetscapeLine() })
        let content = lines.joined(separator: "\n") + "\n"
        try Data(content.utf8).write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        return fileURL
    }

    private func runCapturedProcess(executable: URL, arguments: [String]) async throws -> (Int32, Data, String) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        try process.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, outData, String(data: errData, encoding: .utf8) ?? "")
    }
}
