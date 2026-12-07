import AppKit
import PliwLoaderCore
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @ObservedObject var queueManager: DownloadQueueManager
    @ObservedObject var l10n: L10n
    @ObservedObject var updateManager: UpdateManager
    let bridgeIsRunning: Bool

    @State private var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)
    @State private var toolchainError: String?

    var body: some View {
        Form {
            Section(l10n.t("ทั่วไป & ภาษา", "General & Language")) {
                Picker(l10n.t("ภาษา / Language", "Language"), selection: $l10n.language) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
                .pickerStyle(.segmented)

                Toggle(l10n.t("เปิด Pliw Loader อัตโนมัติตอนเปิดเครื่อง", "Launch Pliw Loader at Login"), isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { enabled in
                        do {
                            if enabled {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                        } catch {
                            launchAtLogin = (SMAppService.mainApp.status == .enabled)
                        }
                    }

                Toggle(l10n.t("แสดงหน้าต่างยืนยันก่อนเริ่มโหลดเมื่อรับลิงก์จากเบราว์เซอร์", "Show confirmation dialog on browser handoff"), isOn: $queueManager.confirmBeforeDownload)
            }

            Section(l10n.t("โฟลเดอร์และการดาวน์โหลด", "Downloads & Folders")) {
                HStack {
                    Text(l10n.t("โฟลเดอร์หลัก", "Default Folder"))
                    Spacer()
                    Text(queueManager.defaultSaveDirectoryPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Button(l10n.t("เปลี่ยน...", "Choose...")) {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.canCreateDirectories = true
                        if panel.runModal() == .OK, let url = panel.url {
                            queueManager.defaultSaveDirectoryPath = url.path
                        }
                    }
                }

                Toggle(l10n.t("แยกโฟลเดอร์ย่อยตามประเภทไฟล์ (Video, Music, ...)", "Organize into category subfolders (Video, Music, ...)"), isOn: $queueManager.useCategorySubfolders)

                Stepper(
                    l10n.t("จำนวนท่อเชื่อมต่อเริ่มต้น: \(queueManager.defaultSegments)", "Default segments per file: \(queueManager.defaultSegments)"),
                    value: $queueManager.defaultSegments,
                    in: 1...16
                )

                Stepper(
                    l10n.t("ดาวน์โหลดพร้อมกันสูงสุด: \(queueManager.maxConcurrentDownloads)", "Max concurrent downloads: \(queueManager.maxConcurrentDownloads)"),
                    value: $queueManager.maxConcurrentDownloads,
                    in: 1...5
                )
            }

            Section(l10n.t("เอนจินวิดีโอและส่วนเสริมเบราว์เซอร์", "Media Toolchain & Browser Bridge")) {
                HStack {
                    Text("Localhost Bridge")
                    Spacer()
                    Label(
                        bridgeIsRunning ? "127.0.0.1:\(queueManager.bridgePort)" : l10n.t("ปิดอยู่", "Offline"),
                        systemImage: bridgeIsRunning ? "checkmark.circle.fill" : "xmark.circle.fill"
                    )
                    .foregroundStyle(bridgeIsRunning ? .green : .red)
                }

                HStack {
                    Text(l10n.t("เอนจินสื่อ (Media Engine)", "Media Engine"))
                    Spacer()
                    if let source = queueManager.toolchainStatus.ytDlpSource {
                        Text(source).font(.caption).foregroundStyle(.green)
                    } else {
                        Text(l10n.t("ยังไม่พบ", "Missing")).font(.caption).foregroundStyle(.orange)
                    }
                    Button(queueManager.isUpdatingYtDlp
                           ? l10n.t("กำลังอัปเดต...", "Updating...")
                           : l10n.t("อัปเดตเอนจินสื่อ", "Update Engine")) {
                        Task {
                            do {
                                toolchainError = nil
                                try await queueManager.updateYtDlp()
                            } catch {
                                toolchainError = error.localizedDescription
                            }
                        }
                    }
                    .disabled(queueManager.isUpdatingYtDlp)
                }

                HStack {
                    Text(l10n.t("ตัวประมวลผลวิดีโอ", "Video Processor"))
                    Spacer()
                    if let source = queueManager.toolchainStatus.ffmpegSource {
                        Text(source).font(.caption).foregroundStyle(.green)
                    } else {
                        Text(l10n.t("ยังไม่พบ", "Missing")).font(.caption).foregroundStyle(.orange)
                    }
                }

                if let toolchainError {
                    Text(toolchainError).font(.caption).foregroundStyle(.red)
                }
            }

            Section(l10n.t("อัปเดตแอป", "App Updates")) {
                HStack {
                    Text("Pliw Loader v\(updateManager.currentVersion)")
                    Spacer()
                    if let msg = updateManager.statusMessage {
                        Text(msg).font(.caption).foregroundStyle(.secondary)
                    }
                    if updateManager.updateAvailable {
                        Button(l10n.t("อัปเดตตอนนี้", "Install Update")) {
                            Task { await updateManager.installUpdate() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(updateManager.isUpdating)
                    } else {
                        Button(l10n.t("ตรวจหาอัปเดต", "Check for Updates")) {
                            Task { await updateManager.checkForUpdates() }
                        }
                        .disabled(updateManager.isChecking)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 540, height: 500)
        .onAppear {
            Task { await queueManager.refreshToolchainStatus() }
        }
    }
}
