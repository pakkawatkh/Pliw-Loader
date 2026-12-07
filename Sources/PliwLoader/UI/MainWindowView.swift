import AppKit
import PliwLoaderCore
import SwiftUI

enum SidebarFilter: Hashable {
    case all
    case active
    case completed
    case pausedOrFailed
    case category(DownloadCategory)
}

struct MainWindowView: View {
    @ObservedObject var queueManager: DownloadQueueManager
    @ObservedObject var l10n: L10n
    @ObservedObject var updateManager: UpdateManager
    let bridgeIsRunning: Bool

    @State private var selectedFilter: SidebarFilter = .all
    @State private var searchText: String = ""
    @State private var showAddSheet = false
    @State private var showSettingsSheet = false

    private var filteredTasks: [DownloadTask] {
        queueManager.tasks.filter { task in
            let matchesFilter: Bool
            switch selectedFilter {
            case .all: matchesFilter = true
            case .active: matchesFilter = task.isActive
            case .completed: matchesFilter = task.status == .completed
            case .pausedOrFailed: matchesFilter = task.status == .paused || task.status == .failed
            case .category(let cat): matchesFilter = task.category == cat
            }
            guard matchesFilter else { return false }
            if searchText.isEmpty { return true }
            return task.filename.localizedCaseInsensitiveContains(searchText) ||
                task.url.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selectedFilter) {
                Section(l10n.t("รายการดาวน์โหลด", "Downloads")) {
                    Label(l10n.t("ทั้งหมด (\(queueManager.tasks.count))", "All (\(queueManager.tasks.count))"), systemImage: "tray.full")
                        .tag(SidebarFilter.all)
                    Label(l10n.t("กำลังโหลด (\(queueManager.activeDownloadCount))", "Active (\(queueManager.activeDownloadCount))"), systemImage: "arrow.down.circle")
                        .tag(SidebarFilter.active)
                    Label(l10n.t("เสร็จสิ้น", "Completed"), systemImage: "checkmark.circle")
                        .tag(SidebarFilter.completed)
                    Label(l10n.t("หยุด / ผิดพลาด", "Paused / Failed"), systemImage: "pause.circle")
                        .tag(SidebarFilter.pausedOrFailed)
                }

                Section(l10n.t("หมวดหมู่", "Categories")) {
                    Label(l10n.t("วิดีโอ", "Video"), systemImage: "film").tag(SidebarFilter.category(.video))
                    Label(l10n.t("เพลง", "Music"), systemImage: "music.note").tag(SidebarFilter.category(.audio))
                    Label(l10n.t("เอกสาร", "Documents"), systemImage: "doc.text").tag(SidebarFilter.category(.documents))
                    Label(l10n.t("ไฟล์บีบอัด", "Compressed"), systemImage: "archivebox").tag(SidebarFilter.category(.archives))
                    Label(l10n.t("โปรแกรม", "Programs"), systemImage: "shippingbox").tag(SidebarFilter.category(.programs))
                    Label(l10n.t("ทั่วไป", "General"), systemImage: "folder").tag(SidebarFilter.category(.other))
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 185, ideal: 210)
        } detail: {
            VStack(spacing: 0) {
                if !queueManager.toolchainStatus.isReady {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(l10n.t("ยังไม่พบเอนจินสื่อสำหรับเว็บวิดีโอ — กดอัปเดตได้ใน Settings", "Media engine not found for video sites — install in Settings"))
                            .font(.caption)
                        Spacer()
                        Button(l10n.t("เปิด Settings", "Open Settings")) {
                            showSettingsSheet = true
                        }
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.orange.opacity(0.12))
                }

                if filteredTasks.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "arrow.down.doc.fill")
                            .font(.system(size: 44))
                            .foregroundStyle(.secondary.opacity(0.5))
                        Text(l10n.t("ยังไม่มีรายการดาวน์โหลด", "No Downloads Yet"))
                            .font(.title3.bold())
                        Text(l10n.t("วางลิงก์วิดีโอ เพลง หรือไฟล์ใดก็ได้ หรือกดปุ่มลอยบนเบราว์เซอร์", "Paste any video, music, or file URL, or click the floating button in Chrome."))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button(l10n.t("เพิ่มลิงก์ดาวน์โหลด", "Add URL")) {
                            showAddSheet = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 192, maximum: 204), spacing: 14)],
                            alignment: .leading,
                            spacing: 14
                        ) {
                            ForEach(filteredTasks) { task in
                                TaskRowView(task: task, queueManager: queueManager, l10n: l10n)
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .searchable(text: $searchText, prompt: l10n.t("ค้นหาไฟล์หรือลิงก์", "Search files or URLs"))
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        showAddSheet = true
                    } label: {
                        Label(l10n.t("เพิ่มลิงก์", "Add URL"), systemImage: "plus")
                    }

                    Button {
                        queueManager.resumeAll()
                    } label: {
                        Label(l10n.t("โหลดต่อทั้งหมด", "Resume All"), systemImage: "play.fill")
                    }

                    Button {
                        queueManager.pauseAll()
                    } label: {
                        Label(l10n.t("หยุดทั้งหมด", "Pause All"), systemImage: "pause.fill")
                    }

                    Button {
                        showSettingsSheet = true
                    } label: {
                        Label(l10n.t("ตั้งค่า", "Settings"), systemImage: "gearshape")
                    }
                }
            }
        }
        .frame(minWidth: 780, minHeight: 500)
        .sheet(isPresented: $showAddSheet) {
            AddDownloadSheet(queueManager: queueManager, l10n: l10n, initialRequest: nil) {
                showAddSheet = false
            }
        }
        .sheet(isPresented: $showSettingsSheet) {
            VStack(spacing: 0) {
                SettingsView(queueManager: queueManager, l10n: l10n, updateManager: updateManager, bridgeIsRunning: bridgeIsRunning)
                Divider()
                HStack {
                    Spacer()
                    Button(l10n.t("ปิด", "Done")) { showSettingsSheet = false }
                        .keyboardShortcut(.defaultAction)
                }
                .padding(12)
            }
        }
    }
}
