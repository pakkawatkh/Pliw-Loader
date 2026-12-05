import Foundation

public enum ToolchainError: Error, LocalizedError, Equatable {
    case toolchainMissing(missing: [String])
    case installFailed(String)

    public var errorDescription: String? {
        switch self {
        case .toolchainMissing(let missing):
            return "Missing required media tools: \(missing.joined(separator: ", "))"
        case .installFailed(let message):
            return "Failed to install toolchain: \(message)"
        }
    }
}

public struct ToolchainStatus: Equatable, Sendable {
    public let ytDlpPath: URL?
    public let ffmpegPath: URL?
    public let ytDlpSource: String?
    public let ffmpegSource: String?

    public var isReady: Bool {
        ytDlpPath != nil && ffmpegPath != nil
    }
}

public actor BinaryToolchainManager {
    public let userBinDirectory: URL
    public let bundledBinDirectory: URL?
    private let allowSystemPaths: Bool

    public static let ytDlpDownloadURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos")!

    public init(
        userBinDirectory: URL = BinaryToolchainManager.defaultUserBinDirectory(),
        bundledBinDirectory: URL? = Bundle.main.resourceURL?.appendingPathComponent("bin", isDirectory: true),
        allowSystemPaths: Bool = true
    ) {
        self.userBinDirectory = userBinDirectory
        self.bundledBinDirectory = bundledBinDirectory
        self.allowSystemPaths = allowSystemPaths
    }

    public static func defaultUserBinDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport
            .appendingPathComponent("PliwLoader", isDirectory: true)
            .appendingPathComponent("bin", isDirectory: true)
    }

    public func status() -> ToolchainStatus {
        let yt = resolveWithSource(binaryName: "yt-dlp")
        let ff = resolveWithSource(binaryName: "ffmpeg")
        return ToolchainStatus(
            ytDlpPath: yt?.0,
            ffmpegPath: ff?.0,
            ytDlpSource: yt?.1,
            ffmpegSource: ff?.1
        )
    }

    public func resolveYtDlp() -> URL? {
        resolveWithSource(binaryName: "yt-dlp")?.0
    }

    public func resolveFfmpeg() -> URL? {
        resolveWithSource(binaryName: "ffmpeg")?.0
    }

    public func resolveJSRuntime() -> (name: String, path: URL)? {
        let fm = FileManager.default
        let home = FileManager.default.homeDirectoryForCurrentUser

        // 1. Check user & bundled bin directories
        for runtime in ["deno", "node", "bun"] {
            let userCandidate = userBinDirectory.appendingPathComponent(runtime)
            if fm.isExecutableFile(atPath: userCandidate.path) {
                return (runtime, userCandidate)
            }
            if let bundled = bundledBinDirectory?.appendingPathComponent(runtime),
               fm.isExecutableFile(atPath: bundled.path) {
                return (runtime, bundled)
            }
        }

        guard allowSystemPaths else { return nil }

        // 2. Standard macOS Homebrew / system / user paths
        let candidates: [(String, URL)] = [
            ("deno", URL(fileURLWithPath: "/opt/homebrew/bin/deno")),
            ("deno", URL(fileURLWithPath: "/usr/local/bin/deno")),
            ("deno", home.appendingPathComponent(".deno/bin/deno")),
            ("node", URL(fileURLWithPath: "/opt/homebrew/bin/node")),
            ("node", URL(fileURLWithPath: "/usr/local/bin/node")),
            ("bun", URL(fileURLWithPath: "/opt/homebrew/bin/bun")),
            ("bun", home.appendingPathComponent(".bun/bin/bun"))
        ]
        for (name, url) in candidates where fm.isExecutableFile(atPath: url.path) {
            return (name, url)
        }

        // 3. NVM managed Node versions (~/.nvm/versions/node/*/bin/node, newest first)
        let nvmDir = home.appendingPathComponent(".nvm/versions/node", isDirectory: true)
        if let versions = try? fm.contentsOfDirectory(atPath: nvmDir.path) {
            for ver in versions.sorted(by: >) {
                let nodeBin = nvmDir.appendingPathComponent(ver).appendingPathComponent("bin/node")
                if fm.isExecutableFile(atPath: nodeBin.path) {
                    return ("node", nodeBin)
                }
            }
        }

        return nil
    }

    private func resolveWithSource(binaryName: String) -> (URL, String)? {
        let fm = FileManager.default

        let userCandidate = userBinDirectory.appendingPathComponent(binaryName)
        if fm.isExecutableFile(atPath: userCandidate.path) {
            return (userCandidate, "User Override")
        }

        if let bundledBinDirectory {
            let bundledCandidate = bundledBinDirectory.appendingPathComponent(binaryName)
            if fm.isExecutableFile(atPath: bundledCandidate.path) {
                return (bundledCandidate, "Bundled")
            }
        }

        if allowSystemPaths {
            for dir in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] {
                let candidate = URL(fileURLWithPath: dir).appendingPathComponent(binaryName)
                if fm.isExecutableFile(atPath: candidate.path) {
                    return (candidate, "System")
                }
            }
        }

        return nil
    }

    public func installOrUpdateYtDlp(onProgress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        try FileManager.default.createDirectory(at: userBinDirectory, withIntermediateDirectories: true)
        onProgress(0.1)
        let (tempURL, response) = try await URLSession.shared.download(from: Self.ytDlpDownloadURL)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ToolchainError.installFailed("HTTP error downloading yt-dlp")
        }
        onProgress(0.85)
        let destURL = userBinDirectory.appendingPathComponent("yt-dlp")
        if FileManager.default.fileExists(atPath: destURL.path) {
            try FileManager.default.removeItem(at: destURL)
        }
        try FileManager.default.moveItem(at: tempURL, to: destURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destURL.path)
        onProgress(1.0)
        return destURL
    }
}
