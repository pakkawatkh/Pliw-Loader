import AppKit
import Foundation

struct PliwLoaderVersionManifest: Decodable {
    let latestVersion: String
    let releaseDate: String?
    let releaseNotes: String?
    let downloadUrl: String?
    let pageUrl: String?
    let zipUrl: String?

    private enum CodingKeys: String, CodingKey {
        case latestVersion, releaseDate, releaseNotes, downloadUrl, pageUrl, zipUrl, zipURL
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        latestVersion = try container.decode(String.self, forKey: .latestVersion)
        releaseDate = try container.decodeIfPresent(String.self, forKey: .releaseDate)
        releaseNotes = try container.decodeIfPresent(String.self, forKey: .releaseNotes)
        downloadUrl = try container.decodeIfPresent(String.self, forKey: .downloadUrl)
        pageUrl = try container.decodeIfPresent(String.self, forKey: .pageUrl)
        zipUrl = try container.decodeIfPresent(String.self, forKey: .zipUrl)
            ?? container.decodeIfPresent(String.self, forKey: .zipURL)
    }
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

    private func t(_ th: String, _ en: String) -> String {
        (UserDefaults.standard.string(forKey: "pliwloader.language") ?? "th") == "th" ? th : en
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
                statusMessage = t("ไม่สามารถตรวจหาอัปเดตได้ในขณะนี้", "Unable to check updates right now.")
                return
            }
            let manifest = try JSONDecoder().decode(PliwLoaderVersionManifest.self, from: data)
            latestVersion = manifest.latestVersion
            releaseNotes = manifest.releaseNotes
            if let custom = manifest.zipUrl, let url = URL(string: custom) {
                downloadURL = url
            } else {
                downloadURL = defaultZipURL
            }
            if isNewer(manifest.latestVersion, than: currentVersion) {
                updateAvailable = true
                statusMessage = t("พบเวอร์ชันใหม่ v\(manifest.latestVersion)", "v\(manifest.latestVersion) available")
            } else {
                updateAvailable = false
                statusMessage = t("เป็นเวอร์ชันล่าสุดแล้ว (v\(currentVersion))", "Up to date (v\(currentVersion))")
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
                statusMessage = t("ดาวน์โหลดไม่สำเร็จ", "Download failed")
                return
            }

            let tempExtract = FileManager.default.temporaryDirectory
                .appendingPathComponent("PliwLoader-Update-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tempExtract, withIntermediateDirectories: true)
            var handoffToScript = false
            defer {
                if !handoffToScript {
                    try? FileManager.default.removeItem(at: tempExtract)
                }
            }

            let unzip = Process()
            unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            unzip.arguments = ["-xk", downloadedZip.path, tempExtract.path]
            try unzip.run()
            unzip.waitUntilExit()
            guard unzip.terminationStatus == 0 else {
                statusMessage = t("แตกไฟล์ไม่สำเร็จ", "Unzip failed")
                return
            }

            let extractedApp = tempExtract.appendingPathComponent("PliwLoader.app")
            guard FileManager.default.fileExists(atPath: extractedApp.path) else {
                statusMessage = t("ไม่พบ PliwLoader.app ในแพ็กเกจ", "PliwLoader.app not found in archive")
                return
            }

            let targetApp = URL(fileURLWithPath: "/Applications/PliwLoader.app")
            let currentPID = ProcessInfo.processInfo.processIdentifier
            let scriptURL = tempExtract.appendingPathComponent("install_update.sh")
            let script = """
            #!/bin/bash
            set -e
            APP_PID=\(currentPID)
            while kill -0 "$APP_PID" 2>/dev/null; do
              sleep 0.2
            done
            SRC="\(extractedApp.path)"
            DST="\(targetApp.path)"
            BAK="\(tempExtract.path)/PliwLoader.app.bak"
            if [ -d "$DST" ]; then
              mv "$DST" "$BAK"
            fi
            if ! /usr/bin/ditto "$SRC" "$DST"; then
              if [ -d "$BAK" ]; then
                rm -rf "$DST"
                mv "$BAK" "$DST"
              fi
              rm -rf "\(tempExtract.path)"
              exit 1
            fi
            /usr/bin/xattr -d -r com.apple.quarantine "$DST" 2>/dev/null || true
            /usr/bin/open -n "$DST"
            rm -rf "\(tempExtract.path)"
            """
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

            let launcher = Process()
            launcher.executableURL = URL(fileURLWithPath: "/bin/bash")
            launcher.arguments = [scriptURL.path]
            try launcher.run()
            handoffToScript = true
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
