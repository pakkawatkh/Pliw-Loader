import AppKit
import PliwLoaderCore
import SwiftUI

final class PliwLoaderAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var shouldTerminate = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            self.attachWindowDelegates()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Minimize to Menu Bar instead of quitting so localhost bridge stays alive 24/7
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            bringMainWindowToFront()
        }
        return true
    }

    func attachWindowDelegates() {
        for window in NSApp.windows where !(window is NSPanel) {
            window.delegate = self
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Hide window instead of destroying it so it stays in Menu Bar
        sender.orderOut(nil)
        return false
    }

    func bringMainWindowToFront() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { !($0 is NSPanel) }) {
            window.makeKeyAndOrderFront(nil)
        }
    }
}

@main
struct PliwLoaderApp: App {
    @NSApplicationDelegateAdaptor(PliwLoaderAppDelegate.self) private var appDelegate
    @StateObject private var queueManager = DownloadQueueManager()
    @StateObject private var l10n = L10n()
    @StateObject private var updateManager = UpdateManager()
    @State private var bridgeServer: LocalBridgeServer?
    @State private var bridgeIsRunning = false
    private let floatingWindows = FloatingProgressWindowManager()

    var body: some Scene {
        WindowGroup("Pliw Loader") {
            MainWindowView(
                queueManager: queueManager,
                l10n: l10n,
                updateManager: updateManager,
                bridgeIsRunning: bridgeIsRunning
            )
            .onAppear {
                startBridgeIfNeeded()
                queueManager.onBrowserConfirmationRequested = {
                    if let req = queueManager.pendingConfirmationRequest {
                        floatingWindows.showConfirmPanel(for: req, queueManager: queueManager, l10n: l10n)
                    }
                }
                queueManager.onDownloadStarted = { taskId in
                    floatingWindows.showPanel(for: taskId, queueManager: queueManager, l10n: l10n)
                }
                appDelegate.attachWindowDelegates()
            }
        }
        .defaultSize(width: 900, height: 580)

        MenuBarExtra {
            MenuBarView(queueManager: queueManager, l10n: l10n) {
                appDelegate.bringMainWindowToFront()
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: queueManager.activeDownloadCount > 0 ? "arrow.down.circle.fill" : "arrow.down.circle")
                if queueManager.activeDownloadCount > 0 {
                    Text("\(queueManager.activeDownloadCount)")
                }
            }
        }
        .menuBarExtraStyle(.window)
    }

    private func startBridgeIfNeeded() {
        guard bridgeServer == nil else { return }
        let server = LocalBridgeServer(port: queueManager.bridgePort, queueManager: queueManager, appVersion: updateManager.currentVersion)
        do {
            try server.start()
            bridgeServer = server
            bridgeIsRunning = true
        } catch {
            bridgeIsRunning = false
        }
    }
}
