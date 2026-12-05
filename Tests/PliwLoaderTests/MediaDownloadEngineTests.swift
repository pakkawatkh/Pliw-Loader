import Foundation
import XCTest
@testable import PliwLoaderCore

final class MediaDownloadEngineTests: XCTestCase {
    func testShouldUseMediaEngineForMajorPlatformsAndStreams() {
        XCTAssertTrue(MediaDownloadEngine.shouldUseMediaEngine(url: URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!, mode: .auto))
        XCTAssertTrue(MediaDownloadEngine.shouldUseMediaEngine(url: URL(string: "https://www.tiktok.com/@user/video/12345")!, mode: .auto))
        XCTAssertTrue(MediaDownloadEngine.shouldUseMediaEngine(url: URL(string: "https://www.facebook.com/watch/?v=999")!, mode: .auto))
        XCTAssertTrue(MediaDownloadEngine.shouldUseMediaEngine(url: URL(string: "https://x.com/user/status/123")!, mode: .auto))
        XCTAssertTrue(MediaDownloadEngine.shouldUseMediaEngine(url: URL(string: "https://cdn.example.com/live/master.m3u8")!, mode: .auto))
        XCTAssertTrue(MediaDownloadEngine.shouldUseMediaEngine(url: URL(string: "https://example.com/file.mp4")!, mode: .audio))

        XCTAssertFalse(MediaDownloadEngine.shouldUseMediaEngine(url: URL(string: "https://example.com/releases/app.dmg")!, mode: .auto))
        XCTAssertFalse(MediaDownloadEngine.shouldUseMediaEngine(url: URL(string: "https://example.com/archive.zip")!, mode: .auto))
        XCTAssertFalse(MediaDownloadEngine.shouldUseMediaEngine(url: URL(string: "https://www.youtube.com/watch?v=123")!, mode: .file))
    }

    func testParseProbeJSONExtractsResolutionsAndAudio() throws {
        let json = """
        {
          "title": "Demo 4K Video",
          "thumbnail": "https://img.example.com/thumb.jpg",
          "duration": 185.5,
          "extractor_key": "Youtube",
          "formats": [
            {"format_id": "140", "vcodec": "none", "acodec": "mp4a", "ext": "m4a"},
            {"format_id": "137", "vcodec": "avc1", "height": 1080, "filesize": 50000000, "ext": "mp4"},
            {"format_id": "22", "vcodec": "avc1", "height": 720, "filesize": 25000000, "ext": "mp4"},
            {"format_id": "313", "vcodec": "vp9", "height": 2160, "filesize": 180000000, "ext": "webm"}
          ]
        }
        """
        let result = try MediaDownloadEngine.parseProbeJSON(Data(json.utf8))
        XCTAssertEqual(result.title, "Demo 4K Video")
        XCTAssertEqual(result.extractor, "Youtube")
        XCTAssertEqual(result.durationSeconds, 185.5)
        // Best + 2160p + 1080p + 720p + MP3 + M4A = 6 options
        XCTAssertEqual(result.formats.count, 6)
        XCTAssertEqual(result.formats[1].resolution, "2160p")
        XCTAssertTrue(result.formats[1].label.contains("4K"))
        XCTAssertEqual(result.formats[2].resolution, "1080p")
        XCTAssertEqual(result.formats[4].id, "audio-mp3")
        XCTAssertTrue(result.formats[4].isAudioOnly)
    }

    func testParseProgressLineExtractsPercentSpeedAndETA() {
        let line = "[download]  42.3% of  120.50MiB at    8.20MiB/s ETA 00:09"
        let parsed = MediaDownloadEngine.parseProgressLine(line)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed!.percent, 42.3, accuracy: 0.01)
        XCTAssertEqual(parsed!.totalBytes, Int64(120.50 * 1024 * 1024))
        XCTAssertEqual(parsed!.speedBytesPerSec!, 8.20 * 1024 * 1024, accuracy: 1024)
        XCTAssertEqual(parsed!.etaSeconds, 9)
    }

    func testParseStructuredProgressLineExtractsExactBytesSpeedAndETA() {
        let line = "PLIW_PROG: 35.5%|74448896|209715200|NA|12582912.5|11"
        let parsed = MediaDownloadEngine.parseStructuredProgressLine(line)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed!.percent, 35.5, accuracy: 0.01)
        XCTAssertEqual(parsed!.downloadedBytes, 74_448_896)
        XCTAssertEqual(parsed!.totalBytes, 209_715_200)
        XCTAssertEqual(parsed!.speedBytesPerSec!, 12_582_912.5, accuracy: 1)
        XCTAssertEqual(parsed!.etaSeconds, 11)
    }

    func testMissingToolchainThrowsTypedError() async {
        let emptyDir = FileManager.default.temporaryDirectory.appendingPathComponent("empty-bin-\(UUID().uuidString)")
        let toolchain = BinaryToolchainManager(userBinDirectory: emptyDir, bundledBinDirectory: nil, allowSystemPaths: false)
        let engine = MediaDownloadEngine(toolchain: toolchain)

        do {
            _ = try await engine.probe(url: URL(string: "https://www.youtube.com/watch?v=test")!)
            XCTFail("Expected ToolchainError.toolchainMissing")
        } catch let error as ToolchainError {
            XCTAssertEqual(error, .toolchainMissing(missing: ["yt-dlp"]))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
