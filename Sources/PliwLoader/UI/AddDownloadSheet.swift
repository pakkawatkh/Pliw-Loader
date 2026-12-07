import AppKit
import PliwLoaderCore
import SwiftUI

struct AddDownloadSheet: View {
    @ObservedObject var queueManager: DownloadQueueManager
    @ObservedObject var l10n: L10n
    let initialRequest: IncomingDownloadRequest?
    let onDismiss: () -> Void

    @State private var urlText: String = ""
    @State private var filename: String = ""
    @State private var selectedMode: DownloadMode = .auto
    @State private var selectedFormatId: String = "bestvideo+bestaudio/best"
    @State private var destinationDir: String = ""
    @State private var segmentCount: Int = 8

    @State private var isProbing = false
    @State private var probeError: String?
    @State private var probeResult: UnifiedProbeResult?
    @State private var cookies: [BrowserCookie] = []
    @State private var headers: [String: String] = [:]
    @State private var pageUrl: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                Text(initialRequest != nil
                     ? l10n.t("ยืนยันการดาวน์โหลด (Pliw Loader)", "Confirm Download (Pliw Loader)")
                     : l10n.t("เพิ่มลิงก์ดาวน์โหลดใหม่", "Add New Download"))
                    .font(.title3.bold())
                Spacer()
            }

            // URL bar + Probe button
            HStack(spacing: 8) {
                TextField("https://...", text: $urlText)
                    .textFieldStyle(.roundedBorder)
                Button(l10n.t("ตรวจสอบลิงก์", "Probe")) {
                    Task { await runProbe() }
                }
                .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isProbing)
            }

            if isProbing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(l10n.t("กำลังดึงข้อมูลไฟล์/ความละเอียดวิดีโอ...", "Fetching file info & video formats..."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let probeError {
                Text(probeError)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }

            // Mode Picker
            Picker(l10n.t("ประเภท", "Mode"), selection: $selectedMode) {
                Text(l10n.t("อัตโนมัติ", "Auto")).tag(DownloadMode.auto)
                Text(l10n.t("วิดีโอ", "Video")).tag(DownloadMode.video)
                Text(l10n.t("เพลง (MP3)", "Audio (MP3)")).tag(DownloadMode.audio)
                Text(l10n.t("ไฟล์ตรง", "Direct File")).tag(DownloadMode.file)
            }
            .pickerStyle(.segmented)
            .onChange(of: selectedMode) { newMode in
                updateSuggestedFolder(for: newMode)
            }

            // Quality Picker when Media Probe succeeded
            if let media = probeResult?.mediaInfo, selectedMode != .file {
                VStack(alignment: .leading, spacing: 4) {
                    Text(l10n.t("คุณภาพ / รูปแบบ", "Quality / Format"))
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    Picker("", selection: $selectedFormatId) {
                        ForEach(media.formats) { opt in
                            Text(opt.label).tag(opt.id)
                        }
                    }
                    .labelsHidden()
                }
            }

            // Filename
            VStack(alignment: .leading, spacing: 4) {
                Text(l10n.t("ชื่อไฟล์", "Filename"))
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                TextField(l10n.t("ตั้งชื่อไฟล์อัตโนมัติ", "Auto-detected filename"), text: $filename)
                    .textFieldStyle(.roundedBorder)
            }

            // Destination Folder Picker (pre-filled with category subfolder)
            VStack(alignment: .leading, spacing: 4) {
                Text(l10n.t("บันทึกไปยังโฟลเดอร์", "Save To Folder"))
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    TextField("", text: $destinationDir)
                        .textFieldStyle(.roundedBorder)
                    Button(l10n.t("เลือก...", "Browse...")) {
                        chooseFolder()
                    }
                }
            }

            // Segment count slider for direct files
            if selectedMode == .file || (selectedMode == .auto && probeResult?.mediaInfo == nil) {
                HStack {
                    Text(l10n.t("จำนวนท่อเชื่อมต่อ: \(segmentCount)", "Connections: \(segmentCount)"))
                        .font(.caption)
                    Slider(value: Binding(
                        get: { Double(segmentCount) },
                        set: { segmentCount = Int($0) }
                    ), in: 1...16, step: 1)
                }
            }

            if !cookies.isEmpty {
                Label(
                    l10n.t("แนบ Cookie ชั่วคราวจากเบราว์เซอร์แล้ว (\(cookies.count) รายการ)", "Transient browser cookies attached (\(cookies.count))"),
                    systemImage: "key.fill"
                )
                .font(.caption)
                .foregroundStyle(.green)
            }

            Divider()

            HStack {
                if let size = probeResult?.fileInfo?.contentLength {
                    Text(l10n.t("ขนาดไฟล์: \(L10n.formatBytes(size))", "Size: \(L10n.formatBytes(size))"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(l10n.t("ยกเลิก", "Cancel")) {
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(l10n.t("เริ่มดาวน์โหลด", "Start Download")) {
                    startDownload()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            segmentCount = queueManager.defaultSegments
            if let req = initialRequest {
                urlText = req.url
                filename = req.filename ?? req.title ?? ""
                selectedMode = req.mode
                if let fmt = req.formatId { selectedFormatId = fmt }
                cookies = req.cookies
                headers = req.headers
                pageUrl = req.pageUrl
                updateSuggestedFolder(for: req.mode)
                Task { await runProbe() }
            } else {
                // Auto-fill clipboard if it looks like an HTTP(S) URL
                if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   clip.hasPrefix("http://") || clip.hasPrefix("https://") {
                    urlText = clip
                    Task { await runProbe() }
                }
                updateSuggestedFolder(for: .auto)
            }
        }
    }

    private func updateSuggestedFolder(for mode: DownloadMode) {
        let cat = DownloadCategory.detect(filename: filename, mode: mode)
        destinationDir = queueManager.resolvedDestinationDirectory(for: cat)
    }

    private func runProbe() async {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else { return }
        isProbing = true
        probeError = nil
        defer { isProbing = false }

        do {
            let res = try await queueManager.probe(url: url, mode: selectedMode, headers: headers, cookies: cookies)
            probeResult = res
            if filename.isEmpty || filename == "download" {
                filename = res.suggestedFilename
            }
            if selectedMode == .auto {
                selectedMode = res.suggestedMode
            }
            destinationDir = queueManager.resolvedDestinationDirectory(for: res.suggestedCategory)
            if let firstFmt = res.mediaInfo?.formats.first {
                if selectedMode == .audio {
                    selectedFormatId = "audio-mp3"
                } else {
                    selectedFormatId = firstFmt.id
                }
            }
        } catch {
            probeError = error.localizedDescription
        }
    }

    private func chooseFolder() {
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

    private func startDownload() {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let effectiveAudioFormat: String? = (selectedMode == .audio || selectedFormatId == "audio-mp3") ? "mp3" : (selectedFormatId == "audio-m4a" ? "m4a" : nil)
        queueManager.enqueue(
            urlString: trimmed,
            title: probeResult?.suggestedTitle ?? (filename.isEmpty ? nil : filename),
            filename: filename.isEmpty ? nil : filename,
            mode: selectedMode,
            formatId: selectedMode == .file ? nil : selectedFormatId,
            audioFormat: effectiveAudioFormat,
            headers: headers,
            cookies: cookies,
            pageUrl: pageUrl,
            destinationDir: destinationDir.isEmpty ? nil : destinationDir,
            segmentCount: segmentCount
        )
        onDismiss()
    }
}
