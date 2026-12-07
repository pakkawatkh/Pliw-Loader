import AppKit
import PliwLoaderCore
import SwiftUI

struct TaskRowView: View {
    let task: DownloadTask
    @ObservedObject var queueManager: DownloadQueueManager
    @ObservedObject var l10n: L10n

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Top Visual Preview / Circular Progress Area
            ZStack {
                if task.status == .completed {
                    FilePreviewThumbnail(
                        filePath: task.finalFilePath,
                        fallbackIcon: iconName(for: task.category),
                        tintColor: statusColor,
                        width: 176,
                        height: 108
                    )
                } else {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(statusColor.opacity(0.08))
                        .frame(width: 176, height: 108)
                        .overlay {
                            VStack(spacing: 6) {
                                CircularDownloadRing(
                                    progress: task.progressFraction,
                                    tintColor: statusColor,
                                    size: 46,
                                    showPercentText: true
                                )
                                if task.status == .downloading && task.speedBytesPerSec > 0 {
                                    Text(L10n.formatSpeed(task.speedBytesPerSec))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                }
            }
            .frame(width: 176, height: 108)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .topTrailing) {
                // Status icon only (no verbose status text)
                Image(systemName: statusIconName)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(4)
                    .background(statusColor.opacity(0.92))
                    .clipShape(Circle())
                    .padding(6)
            }
            .overlay(alignment: .bottomTrailing) {
                // Quick hover action buttons
                if isHovered || task.isActive || task.isResumable {
                    HStack(spacing: 4) {
                        if task.isActive {
                            iconActionButton(systemName: "pause.fill", tint: .primary, help: l10n.t("หยุดชั่วคราว", "Pause")) {
                                queueManager.pause(taskId: task.id)
                            }
                            iconActionButton(systemName: "xmark", tint: .red, help: l10n.t("ยกเลิก", "Cancel")) {
                                queueManager.delete(taskId: task.id, deleteFiles: true)
                            }
                        } else if task.isResumable {
                            iconActionButton(systemName: task.status == .failed ? "arrow.clockwise" : "play.fill", tint: .accentColor, help: l10n.t("โหลดต่อ", "Resume")) {
                                queueManager.resume(taskId: task.id)
                            }
                            iconActionButton(systemName: "xmark", tint: .red, help: l10n.t("ยกเลิก", "Cancel")) {
                                queueManager.delete(taskId: task.id, deleteFiles: true)
                            }
                        } else if task.status == .completed, let path = task.finalFilePath {
                            iconActionButton(systemName: "folder", tint: .primary, help: l10n.t("เปิดใน Finder", "Reveal in Finder")) {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                            }
                            iconActionButton(systemName: "trash", tint: .red, help: l10n.t("ลบออกจากรายการ", "Remove")) {
                                queueManager.delete(taskId: task.id, deleteFiles: false)
                            }
                        }
                    }
                    .padding(5)
                }
            }

            // Truncated filename (hover tooltip shows full filename) + compact file size
            VStack(alignment: .leading, spacing: 2) {
                Text(task.filename)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(task.filename)

                HStack(spacing: 6) {
                    if let total = task.totalBytes, total > 0 {
                        Text(task.status == .completed ? L10n.formatBytes(total) : "\(L10n.formatBytes(task.downloadedBytes)) / \(L10n.formatBytes(total))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else if task.downloadedBytes > 0 {
                        Text(L10n.formatBytes(task.downloadedBytes))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if task.status == .downloading, let eta = task.etaSeconds, eta > 0 {
                        Text(L10n.formatETA(eta))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 176, alignment: .leading)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isHovered ? Color.primary.opacity(0.06) : Color.primary.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(isHovered ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.08), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture(count: 2) {
            if task.status == .completed, let path = task.finalFilePath {
                NSWorkspace.shared.open(URL(fileURLWithPath: path))
            }
        }
        .onDrag {
            guard task.status == .completed,
                  let path = task.finalFilePath,
                  FileManager.default.fileExists(atPath: path) else {
                return NSItemProvider()
            }
            let fileURL = URL(fileURLWithPath: path)
            let provider = NSItemProvider(object: fileURL as NSURL)
            provider.suggestedName = fileURL.lastPathComponent
            return provider
        }
        .help(task.filename)
    }

    private func iconActionButton(systemName: String, tint: Color, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 22, height: 22)
                .background(.ultraThinMaterial)
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var statusColor: Color {
        switch task.status {
        case .completed: return .green
        case .downloading, .probing, .merging: return .accentColor
        case .paused: return .orange
        case .failed: return .red
        case .queued: return .secondary
        }
    }

    private var statusIconName: String {
        switch task.status {
        case .completed: return "checkmark"
        case .downloading, .probing, .merging: return "arrow.down"
        case .paused: return "pause.fill"
        case .failed: return "exclamationmark"
        case .queued: return "clock"
        }
    }

    private func iconName(for category: DownloadCategory) -> String {
        switch category {
        case .video: return "film.fill"
        case .audio: return "music.note"
        case .documents: return "doc.text.fill"
        case .archives: return "archivebox.fill"
        case .programs: return "shippingbox.fill"
        case .other: return "arrow.down.circle.fill"
        }
    }
}
