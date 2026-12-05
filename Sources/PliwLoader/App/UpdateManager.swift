import AppKit
import Foundation

struct PliwLoaderVersionManifest: Decodable {
    let latestVersion: String
    let releaseDate: String?
    let releaseNotes: String?
    let zipURL: String?
}

@MainActor
final class UpdateManager: ObservableObject {
    @Published var isChecking = false
    @Published var isUpdating = false
    @Published var updateAvailable = false
    @Published var latestVersion: String?
    @Published var releaseNotes: String?
    @Published var statusMessage: String?

    private let manifestURL = URL(string: "https://pakkawatkh.github.io/public/pliw-loader/version.json")!
    private let defaultZipURL = URL(string: "https://pakkawatkh.github.io/public/pliw-loader/PliwLoader.zip")!
    private var downloadURL: URL?

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    func checkForUpdates() async {
        isChecking = true
        statusMessage = nil
        defer { isChecking = false }

        do {
            var req = URLRequest(url: manifestURL)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                statusMessage = "Unable to check updates right now."
                return
            }
            let manifest = try JSONDecoder().decode(PliwLoaderVersionManifest.self, from: data)
            latestVersion = manifest.latestVersion
            releaseNotes = manifest.releaseNotes
            if let custom = manifest.zipURL, let url = URL(string: custom) {
                downloadURL = url
            } else {
                downloadURL = defaultZipURL
            }
            if isNewer(manifest.latestVersion, than: currentVersion) {
                updateAvailable = true
                statusMessage = "v\(manifest.latestVersion) available"
            } else {
                updateAvailable = false
                statusMessage = "Up to date (v\(currentVersion))"
            }
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func installUpdate() async {
        guard let zipURL = downloadURL ?? Optional(defaultZipURL) else { return }
        isUpdating = true
        defer { isUpdating = false }

        do {
            let (downloadedZip, resp) = try await URLSession.shared.download(from: zipURL)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                statusMessage = "Download failed"
                return
            }

            let tempExtract = FileManager.default.temporaryDirectory
                .appendingPathComponent("PliwLoader-Update-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tempExtract, withIntermediateDirectories: true)

            let unzip = Process()
            unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            unzip.arguments = ["-xk", downloadedZip.path, tempExtract.path]
            try unzip.run()
            unzip.waitUntilExit()
            guard unzip.terminationStatus == 0 else {
                statusMessage = "Unzip failed"
                return
            }

            let extractedApp = tempExtract.appendingPathComponent("PliwLoader.app")
            guard FileManager.default.fileExists(atPath: extractedApp.path) else {
                statusMessage = "PliwLoader.app not found in archive"
                return
            }

            let xattr = Process()
            xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
            xattr.arguments = ["-cr", extractedApp.path]
            try? xattr.run()
            xattr.waitUntilExit()

            let targetApp = URL(fileURLWithPath: "/Applications/PliwLoader.app")
            if FileManager.default.fileExists(atPath: targetApp.path) {
                try FileManager.default.removeItem(at: targetApp)
            }
            try FileManager.default.moveItem(at: extractedApp, to: targetApp)

            let relaunch = Process()
            relaunch.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            relaunch.arguments = ["-n", targetApp.path]
            try relaunch.run()
            NSApp.terminate(nil)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func isNewer(_ remote: String, than local: String) -> Bool {
        let r = remote.split(separator: ".").compactMap { Int($0) }
        let l = local.split(separator: ".").compactMap { Int($0) }
        let count = max(r.count, l.count)
        for i in 0..<count {
            let rv = i < r.count ? r[i] : 0
            let lv = i < l.count ? l[i] : 0
            if rv != lv { return rv > lv }
        }
        return false
    }
}
