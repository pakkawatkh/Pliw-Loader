import Foundation
import XCTest
@testable import PliwLoaderCore

final class SegmentDownloadEngineTests: XCTestCase {
    private var tempDir: URL!
    private var partialDir: URL!
    private var destDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PliwLoaderSegTests-\(UUID().uuidString)", isDirectory: true)
        partialDir = tempDir.appendingPathComponent("partial", isDirectory: true)
        destDir = tempDir.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: partialDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        MockRangeURLProtocol.reset()
    }

    override func tearDownWithError() throws {
        MockRangeURLProtocol.reset()
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockRangeURLProtocol.self]
        return URLSession(configuration: config)
    }

    func testMultiSegmentDownloadMatchesExactBytes() async throws {
        let payload = Data((0..<(256 * 1024)).map { UInt8($0 % 251) })
        MockRangeURLProtocol.configure(payload: payload, etag: "\"v1\"", supportsRanges: true)
        let engine = SegmentDownloadEngine(
            partialDirectory: partialDir,
            session: makeMockSession(),
            minMultiSegmentSize: 32_768,
            retryDelaysSeconds: [0]
        )

        let task = DownloadTask(
            url: "https://mock.pliw.test/sample.bin",
            filename: "sample.bin",
            destinationDir: destDir.path,
            mode: .file,
            segmentCount: 4
        )

        let outURL = try await engine.download(task: task, segmentCount: 4) { _ in }
        let downloaded = try Data(contentsOf: outURL)
        XCTAssertEqual(downloaded, payload)
        XCTAssertGreaterThanOrEqual(MockRangeURLProtocol.recordedRanges().count, 4)
        let metaURL = await engine.metaFileURL(for: task.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: metaURL.path))
    }

    func testPauseAndResumeContinuesFromSavedOffsets() async throws {
        let payload = Data((0..<(256 * 1024)).map { UInt8(($0 * 7) % 253) })
        MockRangeURLProtocol.configure(payload: payload, etag: "\"v1\"", supportsRanges: true)
        let engine = SegmentDownloadEngine(
            partialDirectory: partialDir,
            session: makeMockSession(),
            minMultiSegmentSize: 32_768,
            retryDelaysSeconds: [0]
        )

        let task = DownloadTask(
            url: "https://mock.pliw.test/resume.bin",
            filename: "resume.bin",
            destinationDir: destDir.path,
            mode: .file,
            segmentCount: 2
        )

        let partURL = await engine.partFileURL(for: task.id)
        let metaURL = await engine.metaFileURL(for: task.id)
        var partialData = Data(count: payload.count)
        let half = payload.count / 2
        let seg1Done = half / 2
        partialData.replaceSubrange(0..<half, with: payload[0..<half])
        partialData.replaceSubrange(half..<(half + seg1Done), with: payload[half..<(half + seg1Done)])
        try partialData.write(to: partURL)

        let checkpointJSON = """
        {
          "url": "\(task.url)",
          "totalBytes": \(payload.count),
          "etag": "\\"v1\\"",
          "segments": [
            {"id": 0, "startByte": 0, "endByte": \(half - 1), "downloadedBytes": \(half), "isCompleted": true},
            {"id": 1, "startByte": \(half), "endByte": \(payload.count - 1), "downloadedBytes": \(seg1Done), "isCompleted": false}
          ]
        }
        """
        try Data(checkpointJSON.utf8).write(to: metaURL)

        let outURL = try await engine.download(task: task, segmentCount: 2) { _ in }
        let downloaded = try Data(contentsOf: outURL)
        XCTAssertEqual(downloaded, payload)
        XCTAssertTrue(MockRangeURLProtocol.recordedRanges().contains("bytes=\(half + seg1Done)-\(payload.count - 1)"))
    }

    func testFallbackToSingleStreamWhenServerReturns200InsteadOf206() async throws {
        let payload = Data((0..<(128 * 1024)).map { UInt8(($0 * 13) % 251) })
        MockRangeURLProtocol.configure(payload: payload, etag: "\"v1\"", supportsRanges: true, ignoreRangeOnGet: true)
        let engine = SegmentDownloadEngine(
            partialDirectory: partialDir,
            session: makeMockSession(),
            minMultiSegmentSize: 32_768,
            retryDelaysSeconds: [0]
        )

        let task = DownloadTask(
            url: "https://mock.pliw.test/fallback.bin",
            filename: "fallback.bin",
            destinationDir: destDir.path,
            mode: .file,
            segmentCount: 4
        )

        let outURL = try await engine.download(task: task, segmentCount: 4) { _ in }
        let downloaded = try Data(contentsOf: outURL)
        XCTAssertEqual(downloaded, payload)
    }

    func testETagMismatchResetsAndRedownloadsCleanly() async throws {
        let oldPayload = Data(repeating: 0xAA, count: 128 * 1024)
        let newPayload = Data((0..<(128 * 1024)).map { UInt8(($0 + 42) % 251) })
        MockRangeURLProtocol.configure(payload: newPayload, etag: "\"v2-new\"", supportsRanges: true)
        let engine = SegmentDownloadEngine(
            partialDirectory: partialDir,
            session: makeMockSession(),
            minMultiSegmentSize: 32_768,
            retryDelaysSeconds: [0]
        )

        let task = DownloadTask(
            url: "https://mock.pliw.test/changed.bin",
            filename: "changed.bin",
            destinationDir: destDir.path,
            mode: .file,
            segmentCount: 2
        )

        let partURL = await engine.partFileURL(for: task.id)
        let metaURL = await engine.metaFileURL(for: task.id)
        try oldPayload.write(to: partURL)
        let half = oldPayload.count / 2
        let staleJSON = """
        {
          "url": "\(task.url)",
          "totalBytes": \(oldPayload.count),
          "etag": "\\"v1-old\\"",
          "segments": [
            {"id": 0, "startByte": 0, "endByte": \(half - 1), "downloadedBytes": \(half), "isCompleted": true},
            {"id": 1, "startByte": \(half), "endByte": \(oldPayload.count - 1), "downloadedBytes": 0, "isCompleted": false}
          ]
        }
        """
        try Data(staleJSON.utf8).write(to: metaURL)

        let outURL = try await engine.download(task: task, segmentCount: 2) { _ in }
        let downloaded = try Data(contentsOf: outURL)
        XCTAssertEqual(downloaded, newPayload)
    }
}

private final class MockRangeURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var payload = Data()
    private static var etag = "\"v1\""
    private static var supportsRanges = true
    private static var ignoreRangeOnGet = false
    private static var ranges: [String] = []

    static func configure(payload: Data, etag: String, supportsRanges: Bool, ignoreRangeOnGet: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        self.payload = payload
        self.etag = etag
        self.supportsRanges = supportsRanges
        self.ignoreRangeOnGet = ignoreRangeOnGet
        self.ranges = []
    }

    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        self.payload = Data()
        self.ranges = []
    }

    static func recordedRanges() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return ranges
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let data = Self.payload
        let etag = Self.etag
        let supportsRanges = Self.supportsRanges
        let ignoreRangeOnGet = Self.ignoreRangeOnGet
        if let rangeHeader = request.value(forHTTPHeaderField: "Range") {
            Self.ranges.append(rangeHeader)
        }
        Self.lock.unlock()

        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        let method = request.httpMethod ?? "GET"
        let rangeHeader = request.value(forHTTPHeaderField: "Range")

        if method == "HEAD" {
            var headers = [
                "Content-Length": "\(data.count)",
                "ETag": etag
            ]
            if supportsRanges { headers["Accept-Ranges"] = "bytes" }
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        } else if let rangeHeader, supportsRanges, !ignoreRangeOnGet, rangeHeader.hasPrefix("bytes=") {
            let spec = rangeHeader.dropFirst(6)
            let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
            let start = Int(parts[0]) ?? 0
            let end = (parts.count > 1 && !parts[1].isEmpty) ? min(Int(parts[1]) ?? (data.count - 1), data.count - 1) : (data.count - 1)
            let slice = Data(data[start...end])
            let headers = [
                "Content-Length": "\(slice.count)",
                "Content-Range": "bytes \(start)-\(end)/\(data.count)",
                "ETag": etag,
                "Accept-Ranges": "bytes"
            ]
            let resp = HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: slice)
            client?.urlProtocolDidFinishLoading(self)
        } else {
            let headers = [
                "Content-Length": "\(data.count)",
                "ETag": etag
            ]
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
