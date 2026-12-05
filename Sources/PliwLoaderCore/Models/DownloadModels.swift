import Foundation

public enum DownloadMode: String, Codable, CaseIterable, Sendable {
    case auto
    case file
    case video
    case audio
}

public enum DownloadStatus: String, Codable, CaseIterable, Sendable {
    case queued
    case probing
    case downloading
    case merging
    case paused
    case completed
    case failed
}

public enum DownloadCategory: String, Codable, CaseIterable, Sendable {
    case video
    case audio
    case documents
    case archives
    case programs
    case other

    public var subfolderName: String {
        switch self {
        case .video: return "Video"
        case .audio: return "Music"
        case .documents: return "Documents"
        case .archives: return "Compressed"
        case .programs: return "Programs"
        case .other: return "General"
        }
    }

    public static func detect(filename: String, mode: DownloadMode = .auto) -> DownloadCategory {
        if mode == .video { return .video }
        if mode == .audio { return .audio }
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "mp4", "mkv", "mov", "webm", "avi", "flv", "m4v", "ts":
            return .video
        case "mp3", "m4a", "wav", "flac", "aac", "ogg", "opus":
            return .audio
        case "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "md", "csv", "epub":
            return .documents
        case "zip", "rar", "7z", "tar", "gz", "bz2", "xz", "tgz":
            return .archives
        case "dmg", "pkg", "app", "iso", "exe", "msi", "deb":
            return .programs
        default:
            return .other
        }
    }
}

public enum DownloadEngineKind: String, Codable, Sendable {
    case segment
    case media
}

public struct SegmentState: Codable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let startByte: Int64
    public let endByte: Int64
    public var downloadedBytes: Int64
    public var isCompleted: Bool

    public var totalBytes: Int64 {
        max(0, endByte - startByte + 1)
    }

    public var currentOffset: Int64 {
        startByte + downloadedBytes
    }

    public var progress: Double {
        guard totalBytes > 0 else { return isCompleted ? 1.0 : 0.0 }
        return min(1.0, Double(downloadedBytes) / Double(totalBytes))
    }

    public init(id: Int, startByte: Int64, endByte: Int64, downloadedBytes: Int64 = 0, isCompleted: Bool = false) {
        self.id = id
        self.startByte = startByte
        self.endByte = endByte
        self.downloadedBytes = downloadedBytes
        self.isCompleted = isCompleted
    }
}

public struct BrowserCookie: Codable, Equatable, Sendable {
    public let domain: String
    public let path: String
    public let secure: Bool
    public let expirationDate: Double?
    public let name: String
    public let value: String

    public init(domain: String, path: String = "/", secure: Bool = false, expirationDate: Double? = nil, name: String, value: String) {
        self.domain = domain
        self.path = path
        self.secure = secure
        self.expirationDate = expirationDate
        self.name = name
        self.value = value
    }

    public func toNetscapeLine() -> String {
        let includeSubdomains = domain.hasPrefix(".") ? "TRUE" : "FALSE"
        let secureFlag = secure ? "TRUE" : "FALSE"
        let expiry = Int(expirationDate ?? 0)
        return "\(domain)\t\(includeSubdomains)\t\(path)\t\(secureFlag)\t\(expiry)\t\(name)\t\(value)"
    }
}

public struct DownloadTask: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var url: String
    public var title: String
    public var filename: String
    public var destinationDir: String
    public var finalFilePath: String?
    public var mode: DownloadMode
    public var formatId: String?
    public var audioFormat: String?
    public var status: DownloadStatus
    public var totalBytes: Int64?
    public var downloadedBytes: Int64
    public var progressFraction: Double
    public var speedBytesPerSec: Double
    public var etaSeconds: Int?
    public var segments: [SegmentState]
    public var segmentCount: Int
    public var speedLimitKBps: Int
    public var etag: String?
    public var headers: [String: String]
    public var pageUrl: String?
    public var category: DownloadCategory
    public var engineUsed: DownloadEngineKind?
    public var errorMessage: String?
    public var createdAt: Date
    public var completedAt: Date?

    public init(
        id: UUID = UUID(),
        url: String,
        title: String? = nil,
        filename: String = "download",
        destinationDir: String,
        finalFilePath: String? = nil,
        mode: DownloadMode = .auto,
        formatId: String? = nil,
        audioFormat: String? = nil,
        status: DownloadStatus = .queued,
        totalBytes: Int64? = nil,
        downloadedBytes: Int64 = 0,
        progressFraction: Double = 0,
        speedBytesPerSec: Double = 0,
        etaSeconds: Int? = nil,
        segments: [SegmentState] = [],
        segmentCount: Int = 8,
        speedLimitKBps: Int = 0,
        etag: String? = nil,
        headers: [String: String] = [:],
        pageUrl: String? = nil,
        category: DownloadCategory? = nil,
        engineUsed: DownloadEngineKind? = nil,
        errorMessage: String? = nil,
        createdAt: Date = Date(),
        completedAt: Date? = nil
    ) {
        self.id = id
        self.url = url
        self.title = title ?? filename
        self.filename = filename
        self.destinationDir = destinationDir
        self.finalFilePath = finalFilePath
        self.mode = mode
        self.formatId = formatId
        self.audioFormat = audioFormat
        self.status = status
        self.totalBytes = totalBytes
        self.downloadedBytes = downloadedBytes
        self.progressFraction = progressFraction
        self.speedBytesPerSec = speedBytesPerSec
        self.etaSeconds = etaSeconds
        self.segments = segments
        self.segmentCount = max(1, min(16, segmentCount))
        self.speedLimitKBps = max(0, speedLimitKBps)
        self.etag = etag
        self.headers = headers
        self.pageUrl = pageUrl
        self.category = category ?? DownloadCategory.detect(filename: filename, mode: mode)
        self.engineUsed = engineUsed
        self.errorMessage = errorMessage
        self.createdAt = createdAt
        self.completedAt = completedAt
    }

    public var isResumable: Bool {
        status == .paused || status == .failed
    }

    public var isActive: Bool {
        status == .queued || status == .probing || status == .downloading || status == .merging
    }
}

public struct IncomingDownloadRequest: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var url: String
    public var title: String?
    public var filename: String?
    public var mode: DownloadMode
    public var formatId: String?
    public var audioFormat: String?
    public var headers: [String: String]
    public var cookies: [BrowserCookie]
    public var pageUrl: String?
    public var segmentCount: Int?

    public init(
        id: UUID = UUID(),
        url: String,
        title: String? = nil,
        filename: String? = nil,
        mode: DownloadMode = .auto,
        formatId: String? = nil,
        audioFormat: String? = nil,
        headers: [String: String] = [:],
        cookies: [BrowserCookie] = [],
        pageUrl: String? = nil,
        segmentCount: Int? = nil
    ) {
        self.id = id
        self.url = url
        self.title = title
        self.filename = filename
        self.mode = mode
        self.formatId = formatId
        self.audioFormat = audioFormat
        self.headers = headers
        self.cookies = cookies
        self.pageUrl = pageUrl
        self.segmentCount = segmentCount
    }
}
