import Foundation
import XCTest
@testable import PliwLoaderCore

@MainActor
final class LocalBridgeServerTests: XCTestCase {
    private var tempDir: URL!
    private var queueManager: DownloadQueueManager!
    private var handler: BridgeRequestHandler!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PliwLoaderBridgeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let defaults = UserDefaults(suiteName: "PliwLoaderBridgeTests-\(UUID().uuidString)")!
        let store = DownloadStore(storageURL: tempDir.appendingPathComponent("tasks.json"))
        let segEngine = SegmentDownloadEngine(partialDirectory: tempDir.appendingPathComponent("partial"))
        let toolchain = BinaryToolchainManager(userBinDirectory: tempDir.appendingPathComponent("bin"), bundledBinDirectory: nil, allowSystemPaths: false)
        queueManager = DownloadQueueManager(store: store, segmentEngine: segEngine, toolchain: toolchain, defaults: defaults)
        queueManager.maxConcurrentDownloads = 0 // keep tasks queued during bridge tests
        handler = BridgeRequestHandler(queueManager: queueManager, appVersion: "1.0.0")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testHealthEndpointReturnsOKAndVersion() async throws {
        let req = BridgeHTTPRequest(method: "GET", path: "/v1/health", headers: ["origin": "chrome-extension://abcdef"])
        let resp = await handler.handle(req)
        XCTAssertEqual(resp.statusCode, 200)
        let json = try JSONSerialization.jsonObject(with: resp.body) as? [String: Any]
        XCTAssertEqual(json?["status"] as? String, "ok")
        XCTAssertEqual(json?["app"] as? String, "PliwLoader")
        XCTAssertEqual(json?["version"] as? String, "1.0.0")
    }

    func testEnqueueEndpointPromptsByDefaultAndQueuesWhenPromptDisabled() async throws {
        // Default confirmBeforeDownload == true -> awaits confirmation
        let body1 = """
        {"url": "https://example.com/movie.mp4", "title": "My Movie", "mode": "video"}
        """
        let req1 = BridgeHTTPRequest(
            method: "POST",
            path: "/v1/enqueue",
            headers: ["origin": "chrome-extension://abcdef"],
            body: Data(body1.utf8)
        )
        let resp1 = await handler.handle(req1)
        XCTAssertEqual(resp1.statusCode, 200)
        let json1 = try JSONSerialization.jsonObject(with: resp1.body) as? [String: Any]
        XCTAssertEqual(json1?["status"] as? String, "awaiting_confirmation")
        XCTAssertEqual(queueManager.pendingConfirmationRequest?.url, "https://example.com/movie.mp4")

        // When promptUser == false -> enqueues directly
        let body2 = """
        {"url": "https://example.com/file.zip", "filename": "file.zip", "mode": "file", "promptUser": false}
        """
        let req2 = BridgeHTTPRequest(
            method: "POST",
            path: "/v1/enqueue",
            headers: ["origin": "chrome-extension://abcdef"],
            body: Data(body2.utf8)
        )
        let resp2 = await handler.handle(req2)
        XCTAssertEqual(resp2.statusCode, 200)
        let json2 = try JSONSerialization.jsonObject(with: resp2.body) as? [String: Any]
        XCTAssertEqual(json2?["status"] as? String, "queued")
        XCTAssertNotNil(json2?["taskId"] as? String)
        XCTAssertEqual(queueManager.tasks.count, 1)
    }

    func testTasksEndpointReturnsCurrentTasks() async throws {
        queueManager.enqueue(urlString: "https://example.com/song.mp3", filename: "song.mp3", mode: .audio)
        let req = BridgeHTTPRequest(method: "GET", path: "/v1/tasks", headers: ["origin": "chrome-extension://abcdef"])
        let resp = await handler.handle(req)
        XCTAssertEqual(resp.statusCode, 200)
        let arr = try JSONSerialization.jsonObject(with: resp.body) as? [[String: Any]]
        XCTAssertEqual(arr?.count, 1)
        XCTAssertEqual(arr?.first?["filename"] as? String, "song.mp3")
    }

    func testCORSHeadersAllowedOnlyForChromeExtensionOrigin() async {
        let allowed = BridgeHTTPRequest(method: "OPTIONS", path: "/v1/enqueue", headers: ["origin": "chrome-extension://myext"])
        let respAllowed = await handler.handle(allowed)
        XCTAssertEqual(respAllowed.statusCode, 204)
        XCTAssertEqual(respAllowed.headers["Access-Control-Allow-Origin"], "chrome-extension://myext")

        let blocked = BridgeHTTPRequest(method: "GET", path: "/v1/health", headers: ["origin": "https://evil.example"])
        let respBlocked = await handler.handle(blocked)
        XCTAssertEqual(respBlocked.statusCode, 403)
    }

    func testSmoothedSpeedAndETACalculation() {
        let s1 = DownloadQueueManager.computeSmoothedSpeed(previous: nil, instant: 10_000_000)
        XCTAssertEqual(s1, 10_000_000, accuracy: 1)
        let s2 = DownloadQueueManager.computeSmoothedSpeed(previous: s1, instant: 2_000_000)
        // 0.25 * 2M + 0.75 * 10M = 8M
        XCTAssertEqual(s2, 8_000_000, accuracy: 1)
        let eta = DownloadQueueManager.computeETA(totalBytes: 200_000_000, downloadedBytes: 40_000_000, smoothedSpeed: s2)
        // 160M / 8M = 20s
        XCTAssertEqual(eta, 20)
    }
}
