import Foundation
import XCTest
@testable import PliwLoaderCore

final class DownloadStoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PliwLoaderStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testDownloadTaskRoundTripPersistence() async throws {
        let storeURL = tempDir.appendingPathComponent("tasks.json")
        let store = DownloadStore(storageURL: storeURL)

        let segments = [
            SegmentState(id: 0, startByte: 0, endByte: 999, downloadedBytes: 500, isCompleted: false),
            SegmentState(id: 1, startByte: 1000, endByte: 1999, downloadedBytes: 1000, isCompleted: true)
        ]
        let pausedTask = DownloadTask(
            url: "https://example.com/archive.zip",
            title: "Archive",
            filename: "archive.zip",
            destinationDir: tempDir.path,
            mode: .file,
            status: .paused,
            totalBytes: 2000,
            downloadedBytes: 1500,
            progressFraction: 0.75,
            segments: segments,
            segmentCount: 2,
            etag: "\"abc123\"",
            headers: ["Referer": "https://example.com", "Cookie": "secret=1"]
        )
        let completedTask = DownloadTask(
            url: "https://youtube.com/watch?v=test",
            title: "Sample Video",
            filename: "Sample Video.mp4",
            destinationDir: tempDir.path,
            finalFilePath: tempDir.appendingPathComponent("Sample Video.mp4").path,
            mode: .video,
            status: .completed,
            totalBytes: 5_000_000,
            downloadedBytes: 5_000_000,
            progressFraction: 1.0,
            engineUsed: .media
        )

        try await store.save([pausedTask, completedTask])
        let loaded = try await store.load()

        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(loaded[0].id, pausedTask.id)
        XCTAssertEqual(loaded[0].segments, segments)
        XCTAssertEqual(loaded[0].etag, "\"abc123\"")
        // Transient Cookie header must never be persisted
        XCTAssertNil(loaded[0].headers["Cookie"])
        XCTAssertEqual(loaded[0].headers["Referer"], "https://example.com")
        XCTAssertEqual(loaded[1].status, .completed)
        XCTAssertEqual(loaded[1].category, .video)
    }

    func testFilenameSanitizerRemovesIllegalCharacters() {
        let cleaned = FilenameSanitizer.sanitize("My: Video / Part? 1*.mp4")
        XCTAssertFalse(cleaned.contains("/"))
        XCTAssertFalse(cleaned.contains(":"))
        XCTAssertFalse(cleaned.contains("?"))
        XCTAssertFalse(cleaned.contains("*"))
        XCTAssertTrue(cleaned.hasSuffix(".mp4"))
    }

    func testUniqueDestinationURLAppendsCounter() throws {
        let first = tempDir.appendingPathComponent("clip.mp4")
        try Data("a".utf8).write(to: first)

        let second = FilenameSanitizer.uniqueDestinationURL(directory: tempDir, filename: "clip.mp4")
        XCTAssertEqual(second.lastPathComponent, "clip (1).mp4")

        try Data("b".utf8).write(to: second)
        let third = FilenameSanitizer.uniqueDestinationURL(directory: tempDir, filename: "clip.mp4")
        XCTAssertEqual(third.lastPathComponent, "clip (2).mp4")
    }
}
