import AppKit
import PliwLoaderCore
import SwiftUI

@MainActor
final class FloatingProgressWindowManager {
    private var panels: [UUID: NSPanel] = [:]
    private var confirmPanels: [UUID: NSPanel] = [:]

    func showConfirmPanel(
        for request: IncomingDownloadRequest,
        queueManager: DownloadQueueManager,
        l10n: L10n
    ) {
        if let existing = confirmPanels[request.id] {
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 250),
            styleMask: [.titled, .closable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "Pliw Loader"
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.center()

        let view = FloatingConfirmDownloadView(
            request: request,
            queueManager: queueManager,
            l10n: l10n,
            onDismiss: { [weak self, weak panel] in
                panel?.orderOut(nil)
                self?.confirmPanels.removeValue(forKey: request.id)
                if queueManager.pendingConfirmationRequest?.id == request.id {
                    queueManager.pendingConfirmationRequest = nil
                }
            }
        )
        panel.contentView = NSHostingView(rootView: view)
        confirmPanels[request.id] = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func showPanel(for taskId: UUID, queueManager: DownloadQueueManager, l10n: L10n) {
        if let existing = panels[taskId] {
            existing.orderFront(nil)
            return
        }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 448, height: 270),
            styleMask: [.titled, .closable, .miniaturizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "Pliw Loader"
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        if let screen = NSScreen.main?.visibleFrame {
            let offset = CGFloat(panels.count % 5) * 28
            let x = screen.maxX - 468 - offset
            let y = screen.maxY - 290 - offset
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }

        let view = FloatingProgressView(
            taskId: taskId,
            queueManager: queueManager,
            l10n: l10n,
            onClose: { [weak self, weak panel] in
                panel?.orderOut(nil)
                self?.panels.removeValue(forKey: taskId)
            }
        )
        panel.contentView = NSHostingView(rootView: view)
        panels[taskId] = panel
        panel.orderFront(nil)
    }
}

struct FloatingConfirmDownloadView: View {
    let request: IncomingDownloadRequest
    @ObservedObject var queueManager: DownloadQueueManager
    @ObservedObject var l10n: L10n
    let onDismiss: () -> Void

    @State private var filename: String = ""
    @State private var destinationDir: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(l10n.t("ข้อมูลไฟล์ที่จะดาวน์โหลด", "Download File Info"))
                        .font(.headline)
                    Text(qualitySummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(l10n.t("ชื่อไฟล์", "Filename"))
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                TextField("", text: $filename)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(l10n.t("บันทึกไปยังโฟลเดอร์", "Save To Folder"))
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    TextField("", text: $destinationDir)
                        .textFieldStyle(.roundedBorder)
                    Button(l10n.t("เลือก...", "Browse...")) {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.canCreateDirectories = true
                        panel.allowsMultipleSelection = false
                        if !destinationDir.isEmpty {
                            panel.directoryURL = URL(fileURLWithPath: destinationDir)
                        }
                        if panel.runModal() == .OK, let url = panel.url {
                            destinationDir = url.path
                        }
                    }
                }
            }

            if !request.cookies.isEmpty {
                Label(
                    l10n.t("แนบ Cookie ชั่วคราวแล้ว (\(request.cookies.count) รายการ)", "Transient cookies attached (\(request.cookies.count))"),
                    systemImage: "key.fill"
                )
                .font(.caption2)
                .foregroundStyle(.green)
            }

            Divider()

            HStack {
                Spacer()
                Button(l10n.t("ยกเลิก", "Cancel")) {
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(l10n.t("เริ่มดาวน์โหลด", "Start Download")) {
                    let chosenName = filename.trimmingCharacters(in: .whitespacesAndNewlines)
                    let chosenDir = destinationDir.trimmingCharacters(in: .whitespacesAndNewlines)
                    queueManager.enqueue(
                        urlString: request.url,
                        title: request.title ?? (chosenName.isEmpty ? nil : chosenName),
                        filename: chosenName.isEmpty ? request.filename : chosenName,
                        mode: request.mode,
                        formatId: request.formatId,
                        audioFormat: request.audioFormat,
                        headers: request.headers,
                        cookies: request.cookies,
                        pageUrl: request.pageUrl,
                        destinationDir: chosenDir.isEmpty ? nil : chosenDir,
                        segmentCount: request.segmentCount
                    )
                    onDismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 460)
        .onAppear {
            let initialName = request.filename ?? request.title ?? "download"
            filename = FilenameSanitizer.sanitize(initialName)
            let cat = DownloadCategory.detect(filename: filename, mode: request.mode)
            destinationDir = queueManager.resolvedDestinationDirectory(for: cat)
        }
    }

    private var qualitySummary: String {
        if request.mode == .audio {
            return l10n.t("เสียง (\(request.audioFormat?.uppercased() ?? "MP3"))", "Audio (\(request.audioFormat?.uppercased() ?? "MP3"))")
        }
        if let fmt = request.formatId, !fmt.isEmpty {
            if let range = fmt.range(of: #"height<=\d+"#, options: .regularExpression) {
                let h = fmt[range].replacingOccurrences(of: "height<=", with: "")
                return l10n.t("วิดีโอความละเอียด \(h)p", "Video \(h)p")
            }
            return l10n.t("วิดีโอ (คุณภาพสูงสุด)", "Video (Best Quality)")
        }
        return request.url
    }
}

struct FloatingProgressView: View {
    let taskId: UUID
    @ObservedObject var queueManager: DownloadQueueManager
    @ObservedObject var l10n: L10n
    let onClose: () -> Void

    @State private var limiterEnabled: Bool = false
    @State private var limitKBpsText: String = "1024"

    private var task: DownloadTask? {
        queueManager.tasks.first(where: { $0.id == taskId })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let task {
                // Header
                HStack(spacing: 8) {
                    Image(systemName: task.status == .completed ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                        .font(.title3)
                        .foregroundStyle(statusColor(for: task))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(task.filename)
                            .font(.headline)
                            .lineLimit(1)
                        Text(statusText(for: task))
                            .font(.caption)
                            .foregroundStyle(statusColor(for: task))
                            .lineLimit(1)
                    }
                    Spacer()
                    Text("\(Int(task.progressFraction * 100))%")
                        .font(.title3.bold().monospacedDigit())
                        .foregroundStyle(statusColor(for: task))
                        .frame(width: 56, alignment: .trailing)
                }
                .contentShape(Rectangle())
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

                // Segmented or smooth progress bar
                if !task.segments.isEmpty && task.segments.count > 1 && task.status != .completed {
                    HStack(spacing: 2) {
                        ForEach(task.segments) { seg in
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 2).fill(Color.secondary.opacity(0.2))
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(statusColor(for: task))
                                        .frame(width: max(0, geo.size.width * seg.progress))
                                }
                            }
                            .frame(height: 8)
                        }
                    }
                } else {
                    ProgressView(value: task.progressFraction, total: 1.0)
                        .tint(statusColor(for: task))
                        .animation(.easeOut(duration: 0.22), value: task.progressFraction)
                }

                // Fixed-width stats table (zero horizontal jitter!)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(l10n.t("ขนาดไฟล์:", "File size:"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 64, alignment: .leading)
                        Text(task.totalBytes.map { L10n.formatBytes($0) } ?? "—")
                            .font(.caption.monospacedDigit())
                            .lineLimit(1)
                            .frame(width: 108, alignment: .leading)

                        Text(l10n.t("ความเร็ว:", "Rate:"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 68, alignment: .leading)
                        Text(task.speedBytesPerSec > 0 ? L10n.formatSpeed(task.speedBytesPerSec) : "—")
                            .font(.caption.bold().monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    HStack(spacing: 6) {
                        Text(l10n.t("โหลดแล้ว:", "Loaded:"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 64, alignment: .leading)
                        Text(L10n.formatBytes(task.downloadedBytes))
                            .font(.caption.monospacedDigit())
                            .lineLimit(1)
                            .frame(width: 108, alignment: .leading)

                        Text(l10n.t("เวลาที่เหลือ:", "Time left:"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 68, alignment: .leading)
                        Text(etaText(for: task))
                            .font(.caption.bold().monospacedDigit())
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8))

                // Speed Limiter row
                HStack(spacing: 8) {
                    Toggle(l10n.t("จำกัดความเร็ว", "Speed Limiter"), isOn: $limiterEnabled)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                        .onChange(of: limiterEnabled) { enabled in
                            applySpeedLimit(enabled: enabled)
                        }

                    TextField("KB/s", text: $limitKBpsText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 72)
                        .disabled(!limiterEnabled)
                        .onSubmit { applySpeedLimit(enabled: limiterEnabled) }

                    Text("KB/s").font(.caption).foregroundStyle(.secondary)

                    Menu(l10n.t("เลือกเร็ว", "Presets")) {
                        Button("500 KB/s") { setPreset(500) }
                        Button("1 MB/s (1024 KB/s)") { setPreset(1024) }
                        Button("2 MB/s (2048 KB/s)") { setPreset(2048) }
                        Button("5 MB/s (5120 KB/s)") { setPreset(5120) }
                        Button("10 MB/s (10240 KB/s)") { setPreset(10240) }
                        Divider()
                        Button(l10n.t("ไม่จำกัดความเร็ว", "Unlimited")) {
                            limiterEnabled = false
                            queueManager.setSpeedLimit(taskId: taskId, limitKBps: 0)
                        }
                    }
                    .controlSize(.small)
                    .frame(width: 82)
                }

                if let err = task.errorMessage, task.status == .failed {
                    Text(err).font(.caption2).foregroundStyle(.red).lineLimit(1)
                }

                Divider()

                // Action Buttons
                HStack(spacing: 8) {
                    if task.isActive {
                        Button(l10n.t("หยุดชั่วคราว", "Pause")) {
                            queueManager.pause(taskId: taskId)
                        }
                        Button(l10n.t("ยกเลิก", "Cancel"), role: .destructive) {
                            queueManager.delete(taskId: taskId, deleteFiles: true)
                            onClose()
                        }
                        .foregroundStyle(.red)
                    } else if task.isResumable {
                        Button(l10n.t("โหลดต่อ", "Resume")) {
                            queueManager.resume(taskId: taskId)
                        }
                        .buttonStyle(.borderedProminent)
                        Button(l10n.t("ยกเลิก", "Cancel"), role: .destructive) {
                            queueManager.delete(taskId: taskId, deleteFiles: true)
                            onClose()
                        }
                        .foregroundStyle(.red)
                    } else if task.status == .completed, let path = task.finalFilePath {
                        Button(l10n.t("เปิดไฟล์", "Open")) {
                            NSWorkspace.shared.open(URL(fileURLWithPath: path))
                        }
                        .buttonStyle(.borderedProminent)
                        Button(l10n.t("เปิดโฟลเดอร์", "Open Folder")) {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                        }
                    }

                    Spacer()

                    Button(l10n.t("ซ่อนหน้าต่าง", "Hide")) {
                        onClose()
                    }
                }
            } else {
                Text(l10n.t("ไม่พบรายการดาวน์โหลดนี้แล้ว", "Download task removed"))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 448)
        .onAppear {
            if let existing = task?.speedLimitKBps, existing > 0 {
                limiterEnabled = true
                limitKBpsText = "\(existing)"
            }
        }
    }

    private func setPreset(_ kbps: Int) {
        limitKBpsText = "\(kbps)"
        limiterEnabled = true
        queueManager.setSpeedLimit(taskId: taskId, limitKBps: kbps)
    }

    private func applySpeedLimit(enabled: Bool) {
        if enabled, let val = Int(limitKBpsText.trimmingCharacters(in: .whitespaces)), val > 0 {
            queueManager.setSpeedLimit(taskId: taskId, limitKBps: val)
        } else {
            queueManager.setSpeedLimit(taskId: taskId, limitKBps: 0)
        }
    }

    private func statusColor(for task: DownloadTask) -> Color {
        switch task.status {
        case .completed: return .green
        case .downloading, .probing, .merging: return .accentColor
        case .paused: return .orange
        case .failed: return .red
        case .queued: return .secondary
        }
    }

    private func statusText(for task: DownloadTask) -> String {
        switch task.status {
        case .queued: return l10n.t("รอคิว...", "Queued...")
        case .probing: return l10n.t("กำลังตรวจสอบ...", "Probing...")
        case .downloading:
            if task.speedLimitKBps > 0 {
                return l10n.t("กำลังดาวน์โหลด (จำกัด \(task.speedLimitKBps) KB/s)", "Downloading (Limit \(task.speedLimitKBps) KB/s)")
            }
            return l10n.t("กำลังดาวน์โหลด...", "Downloading...")
        case .merging: return l10n.t("กำลังรวมภาพและเสียง...", "Merging video & audio...")
        case .paused: return l10n.t("หยุดชั่วคราว", "Paused")
        case .completed: return l10n.t("ดาวน์โหลดเสร็จสิ้น!", "Download Complete!")
        case .failed: return l10n.t("ผิดพลาด — กดโหลดต่อได้", "Failed — click Resume")
        }
    }

    private func etaText(for task: DownloadTask) -> String {
        guard task.status == .downloading, let sec = task.etaSeconds, sec > 0 else {
            return task.status == .completed ? l10n.t("เสร็จแล้ว", "Done") : "—"
        }
        let h = sec / 3600
        let m = (sec % 3600) / 60
        let s = sec % 60
        if h > 0 {
            return l10n.t("\(h) ชม. \(m) นาที", "\(h)h \(m)m")
        }
        if m > 0 {
            return l10n.t("\(m) นาที \(s) วินาที", "\(m)m \(s)s")
        }
        return l10n.t("\(s) วินาที", "\(s)s")
    }
}
