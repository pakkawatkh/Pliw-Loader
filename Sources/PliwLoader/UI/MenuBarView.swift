import AppKit
import PliwLoaderCore
import SwiftUI

struct MenuBarView: View {
    @ObservedObject var queueManager: DownloadQueueManager
    @ObservedObject var l10n: L10n
    let onOpenMainWindow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("PliwLoader")
                    .font(.headline)
                Spacer()
                if queueManager.activeDownloadCount > 0 {
                    Text(L10n.formatSpeed(queueManager.totalSpeedBytesPerSec))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Color.accentColor)
                } else {
                    Text(l10n.t("พร้อมทำงาน", "Ready"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            Button(l10n.t("วางลิงก์จากคลิปบอร์ดเพื่อดาวน์โหลด", "Paste URL & Download")) {
                if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   clip.hasPrefix("http://") || clip.hasPrefix("https://") {
                    _ = queueManager.receiveFromBrowser(IncomingDownloadRequest(url: clip), forcePrompt: true)
                    onOpenMainWindow()
                } else {
                    onOpenMainWindow()
                }
            }

            Button(l10n.t("เปิดหน้าต่าง PliwLoader", "Open PliwLoader")) {
                onOpenMainWindow()
            }

            if queueManager.activeDownloadCount > 0 {
                Button(l10n.t("หยุดทั้งหมด", "Pause All")) {
                    queueManager.pauseAll()
                }
            }

            Divider()

            Button(l10n.t("ออกจาก PliwLoader", "Quit PliwLoader")) {
                NSApp.terminate(nil)
            }
        }
        .padding(10)
        .frame(width: 240)
    }
}
