import AppKit
import AVFoundation
import SwiftUI

final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 120
    }

    func image(for path: String) -> NSImage? {
        cache.object(forKey: path as NSString)
    }

    func set(_ image: NSImage, for path: String) {
        cache.setObject(image, forKey: path as NSString)
    }
}

struct FilePreviewThumbnail: View {
    let filePath: String?
    let fallbackIcon: String
    let tintColor: Color
    let width: CGFloat
    let height: CGFloat

    @State private var thumbnail: NSImage?

    private static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "mkv", "webm", "avi", "ts"]
    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "gif", "heic"]

    var body: some View {
        ZStack {
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color.primary.opacity(0.14), lineWidth: 0.5)
                    )
                    .overlay {
                        if isVideoFile {
                            Image(systemName: "play.fill")
                                .font(.system(size: max(9, height * 0.28)))
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.6), radius: 2)
                        }
                    }
            } else {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(tintColor.opacity(0.12))
                    .frame(width: width, height: height)
                    .overlay {
                        Image(systemName: fallbackIcon)
                            .font(.system(size: max(12, height * 0.45)))
                            .foregroundStyle(tintColor)
                    }
            }
        }
        .task(id: filePath) {
            await loadThumbnail()
        }
    }

    private var isVideoFile: Bool {
        guard let filePath else { return false }
        let ext = (filePath as NSString).pathExtension.lowercased()
        return Self.videoExtensions.contains(ext)
    }

    private func loadThumbnail() async {
        guard let filePath, FileManager.default.fileExists(atPath: filePath) else {
            thumbnail = nil
            return
        }
        if let cached = ThumbnailCache.shared.image(for: filePath) {
            thumbnail = cached
            return
        }

        let ext = (filePath as NSString).pathExtension.lowercased()
        let url = URL(fileURLWithPath: filePath)

        if Self.videoExtensions.contains(ext) {
            let cgImg: CGImage? = await Task.detached(priority: .utility) {
                let asset = AVURLAsset(url: url)
                let gen = AVAssetImageGenerator(asset: asset)
                gen.appliesPreferredTrackTransform = true
                gen.maximumSize = CGSize(width: 400, height: 400)
                let time = CMTime(seconds: 0.5, preferredTimescale: 600)
                if let img = try? gen.copyCGImage(at: time, actualTime: nil) {
                    return img
                }
                return try? gen.copyCGImage(at: .zero, actualTime: nil)
            }.value

            if let cgImg {
                let generated = NSImage(cgImage: cgImg, size: NSSize(width: cgImg.width, height: cgImg.height))
                ThumbnailCache.shared.set(generated, for: filePath)
                thumbnail = generated
                return
            }
        } else if Self.imageExtensions.contains(ext) {
            if let img = NSImage(contentsOf: url) {
                ThumbnailCache.shared.set(img, for: filePath)
                thumbnail = img
                return
            }
        }

        // Fallback to native macOS Finder file icon for non-video completed files
        let icon = NSWorkspace.shared.icon(forFile: filePath)
        ThumbnailCache.shared.set(icon, for: filePath)
        thumbnail = icon
    }
}

struct CircularDownloadRing: View {
    let progress: Double
    let tintColor: Color
    let size: CGFloat
    let showPercentText: Bool

    var body: some View {
        ZStack {
            Circle()
                .stroke(tintColor.opacity(0.18), lineWidth: max(2.5, size * 0.1))
            Circle()
                .trim(from: 0, to: min(1.0, max(0.02, progress)))
                .stroke(
                    tintColor,
                    style: StrokeStyle(lineWidth: max(2.5, size * 0.1), lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.22), value: progress)

            if showPercentText {
                Text("\(Int(progress * 100))%")
                    .font(.system(size: max(8, size * 0.26), weight: .bold).monospacedDigit())
                    .foregroundStyle(tintColor)
            } else {
                Image(systemName: "arrow.down")
                    .font(.system(size: max(8, size * 0.34), weight: .bold))
                    .foregroundStyle(tintColor)
            }
        }
        .frame(width: size, height: size)
    }
}
