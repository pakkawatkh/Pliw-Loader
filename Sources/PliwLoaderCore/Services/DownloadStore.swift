import Foundation

public actor DownloadStore {
    public let storageURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(storageURL: URL) {
        self.storageURL = storageURL
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
    }

    public static func defaultStorageURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport
            .appendingPathComponent("PliwLoader", isDirectory: true)
            .appendingPathComponent("tasks.json")
    }

    public func load() throws -> [DownloadTask] {
        guard FileManager.default.fileExists(atPath: storageURL.path) else {
            return []
        }
        let data = try Data(contentsOf: storageURL)
        return try decoder.decode([DownloadTask].self, from: data)
    }

    public func save(_ tasks: [DownloadTask]) throws {
        let parent = storageURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        // Defense in depth: strip Cookie header if ever accidentally present
        let sanitized = tasks.map { task -> DownloadTask in
            var copy = task
            copy.headers.removeValue(forKey: "Cookie")
            copy.headers.removeValue(forKey: "cookie")
            return copy
        }
        let data = try encoder.encode(sanitized)
        try data.write(to: storageURL, options: .atomic)
    }
}
