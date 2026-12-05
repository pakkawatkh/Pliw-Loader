import AppKit
import PliwLoaderCore
import SwiftUI

struct TaskRowView: View {
    let task: DownloadTask
    @ObservedObject var queueManager: DownloadQueueManager
    @ObservedObject var l10n: L10n

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: iconName(for: task.category))
                    .font(.title2)
                    .foregroundStyle(statusColor)
                    .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(task.filename)
                            .font(.headline)
                            .lineLimit(1)
                        if let engine = task.engineUsed {
                            Text(engine == .media ? "yt-dlp" : "\(task.segmentCount)x")
                                .font(.caption2.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14))
                                .clipShape(Capsule())
                        }
                    }

                    Text(task.url)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                HStack(spacing: 6) {
                    if task.isActive {
                        Button {
                            queueManager.pause(taskId: task.id)
                        } label: {
                            Image(systemName: "pause.fill")
                        }
                        .buttonStyle(.bordered)
                        .help(l10n.t("หยุดชั่วคราว", "Pause"))
                    } else if task.isResumable {
                        Button {
                            queueManager.resume(taskId: task.id)
                        } label: {
                            Image(systemName: task.status == .failed ? "arrow.clockwise" : "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .help(l10n.t("โหลดต่อ", "Resume"))
                    } else if task.status == .completed, let path = task.finalFilePath {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                        } label: {
                            Image(systemName: "folder")
                        }
                        .buttonStyle(.bordered)
                        .help(l10n.t("เปิดใน Finder", "Reveal in Finder"))
                    }

                    Button(role: .destructive) {
                        queueManager.delete(taskId: task.id, deleteFiles: false)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help(l10n.t("ลบออกจากรายการ", "Remove"))
                }
            }

            // IDM-style multi-segment progress bar
            if !task.segments.isEmpty && task.segments.count > 1 && task.status != .completed {
                HStack(spacing: 2) {
                    ForEach(task.segments) { seg in
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(Color.secondary.opacity(0.18))
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(statusColor)
                                    .frame(width: max(0, geo.size.width * seg.progress))
                            }
                        }
                        .frame(height: 6)
                    }
                }
            } else {
                ProgressView(value: task.progressFraction, total: 1.0)
                    .tint(statusColor)
            }

            HStack(spacing: 12) {
                Text(statusLabel)
                    .font(.caption.bold())
                    .foregroundStyle(statusColor)

                if let total = task.totalBytes, total > 0 {
                    Text("\(L10n.formatBytes(task.downloadedBytes)) / \(L10n.formatBytes(total)) (\(Int(task.progressFraction * 100))%)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if task.downloadedBytes > 0 {
                    Text(L10n.formatBytes(task.downloadedBytes))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if task.status == .downloading {
                    if task.speedBytesPerSec > 0 {
                        Text(L10n.formatSpeed(task.speedBytesPerSec))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if let eta = task.etaSeconds, eta > 0 {
                        Text("ETA \(L10n.formatETA(eta))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let errorMessage = task.errorMessage, task.status == .failed {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 6)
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

    private var statusLabel: String {
        switch task.status {
        case .queued: return l10n.t("รอคิว", "Queued")
        case .probing: return l10n.t("กำลังตรวจสอบ...", "Probing...")
        case .downloading: return l10n.t("กำลังดาวน์โหลด", "Downloading")
        case .merging: return l10n.t("กำลังรวมภาพและเสียง...", "Merging...")
        case .paused: return l10n.t("หยุดชั่วคราว", "Paused")
        case .completed: return l10n.t("เสร็จสิ้น", "Completed")
        case .failed: return l10n.t("ผิดพลาด (กดเพื่อโหลดต่อ)", "Failed (Retry to resume)")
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
