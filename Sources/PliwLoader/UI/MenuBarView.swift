import AppKit
import PliwLoaderCore
import SwiftUI

struct MenuBarView: View {
    @ObservedObject var queueManager: DownloadQueueManager
    @ObservedObject var l10n: L10n
    let onOpenMainWindow: () -> Void

    @State private var quickURL: String = ""

    private var recentTasks: [DownloadTask] {
        Array(queueManager.tasks.prefix(4))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 1. Branded Header + Live Speed Badge
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.06, green: 0.65, blue: 0.96), Color(red: 0.14, green: 0.39, blue: 0.94)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Image(systemName: "arrow.down")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Pliw Loader")
                        .font(.system(size: 14, weight: .bold))
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 6, height: 6)
                        Text(queueManager.activeDownloadCount > 0
                             ? l10n.t("กำลังโหลด \(queueManager.activeDownloadCount) รายการ", "\(queueManager.activeDownloadCount) active")
                             : l10n.t("พร้อมรับลิงก์จากเบราว์เซอร์", "Browser bridge ready"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if queueManager.activeDownloadCount > 0 {
                    Text(L10n.formatSpeed(queueManager.totalSpeedBytesPerSec))
                        .font(.caption.bold().monospacedDigit())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.16))
                        .foregroundStyle(Color.accentColor)
                        .clipShape(Capsule())
                }
            }

            // 2. Live Speed Sparkline Card
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(l10n.t("ความเร็วรวมแบบเรียลไทม์", "Live Throughput"))
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                    Spacer()
                    if queueManager.activeDownloadCount > 0 {
                        Button(l10n.t("หยุดทั้งหมด", "Pause All")) {
                            queueManager.pauseAll()
                        }
                        .buttonStyle(.borderless)
                        .font(.caption2.bold())
                        .foregroundStyle(.orange)
                    } else if queueManager.tasks.contains(where: { $0.isResumable }) {
                        Button(l10n.t("โหลดต่อทั้งหมด", "Resume All")) {
                            queueManager.resumeAll()
                        }
                        .buttonStyle(.borderless)
                        .font(.caption2.bold())
                        .foregroundStyle(Color.accentColor)
                    }
                }

                SpeedSparklineView(samples: queueManager.speedHistory)
                    .frame(height: 36)
            }
            .padding(10)
            .background(Color.primary.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            // 3. Quick URL Drop / Paste Bar
            HStack(spacing: 6) {
                TextField(l10n.t("วางลิงก์วิดีโอ เพลง หรือไฟล์...", "Paste video, music, or file URL..."), text: $quickURL)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .onSubmit { submitQuickURL() }

                Button {
                    if quickURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       clip.hasPrefix("http://") || clip.hasPrefix("https://") {
                        quickURL = clip
                    }
                    submitQuickURL()
                } label: {
                    Image(systemName: quickURL.isEmpty ? "doc.on.clipboard" : "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .help(l10n.t("วางและดาวน์โหลด", "Paste & Download"))
            }

            // 4. Recent Downloads Preview
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(l10n.t("รายการล่าสุด", "Recent Downloads"))
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(queueManager.tasks.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if recentTasks.isEmpty {
                    Text(l10n.t("ยังไม่มีรายการ — วางลิงก์ด้านบนหรือกดปุ่มบน Chrome", "No downloads yet — paste a URL above or use Chrome"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 10)
                } else {
                    ForEach(recentTasks) { task in
                        HStack(spacing: 8) {
                            if task.status == .completed {
                                FilePreviewThumbnail(
                                    filePath: task.finalFilePath,
                                    fallbackIcon: "checkmark.circle.fill",
                                    tintColor: .green,
                                    width: 38,
                                    height: 26
                                )
                            } else {
                                CircularDownloadRing(
                                    progress: task.progressFraction,
                                    tintColor: task.isActive ? Color.accentColor : .orange,
                                    size: 26,
                                    showPercentText: false
                                )
                                .frame(width: 38, height: 26)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(task.filename)
                                    .font(.caption.bold())
                                    .lineLimit(1)
                                if task.isActive {
                                    Text("\(Int(task.progressFraction * 100))% · \(task.speedBytesPerSec > 0 ? L10n.formatSpeed(task.speedBytesPerSec) : l10n.t("กำลังโหลด...", "Downloading..."))")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text(task.totalBytes.map { L10n.formatBytes($0) } ?? task.status.rawValue.capitalized)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }

                            Spacer()

                            if task.isActive {
                                Button { queueManager.pause(taskId: task.id) } label: {
                                    Image(systemName: "pause.fill").font(.caption2)
                                }
                                .buttonStyle(.borderless)
                                .help(l10n.t("หยุดชั่วคราว", "Pause"))

                                Button(role: .destructive) { queueManager.delete(taskId: task.id, deleteFiles: true) } label: {
                                    Image(systemName: "xmark").font(.caption2).foregroundStyle(.red)
                                }
                                .buttonStyle(.borderless)
                                .help(l10n.t("ยกเลิก", "Cancel"))
                            } else if task.isResumable {
                                Button { queueManager.resume(taskId: task.id) } label: {
                                    Image(systemName: "play.fill").font(.caption2)
                                }
                                .buttonStyle(.borderless)
                            } else if task.status == .completed, let path = task.finalFilePath {
                                Button {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                                } label: {
                                    Image(systemName: "folder").font(.caption2)
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.04))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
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
                    }
                }
            }

            Divider()

            // 5. Footer Controls
            HStack {
                Button {
                    onOpenMainWindow()
                } label: {
                    Label(l10n.t("เปิดหน้าต่างหลัก", "Open Pliw Loader"), systemImage: "macwindow")
                        .font(.caption.bold())
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button(l10n.t("ออก", "Quit")) {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 336)
    }

    private func submitQuickURL() {
        let trimmed = quickURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") else { return }
        quickURL = ""
        _ = queueManager.receiveFromBrowser(IncomingDownloadRequest(url: trimmed), forcePrompt: true)
    }
}

private struct SpeedSparklineView: View {
    let samples: [Double]

    var body: some View {
        GeometryReader { geo in
            let maxVal = max(samples.max() ?? 1, 1024 * 100)
            let w = geo.size.width
            let h = geo.size.height
            let count = max(samples.count, 2)
            let stepX = w / CGFloat(count - 1)

            ZStack {
                // Area fill
                Path { path in
                    path.move(to: CGPoint(x: 0, y: h))
                    for (idx, val) in samples.enumerated() {
                        let x = CGFloat(idx) * stepX
                        let y = h - (CGFloat(val / maxVal) * (h - 4)) - 2
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                    path.addLine(to: CGPoint(x: w, y: h))
                    path.closeSubpath()
                }
                .fill(
                    LinearGradient(
                        colors: [Color.accentColor.opacity(0.32), Color.accentColor.opacity(0.02)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                // Line stroke
                Path { path in
                    for (idx, val) in samples.enumerated() {
                        let x = CGFloat(idx) * stepX
                        let y = h - (CGFloat(val / maxVal) * (h - 4)) - 2
                        if idx == 0 {
                            path.move(to: CGPoint(x: x, y: y))
                        } else {
                            path.addLine(to: CGPoint(x: x, y: y))
                        }
                    }
                }
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
        }
    }
}
