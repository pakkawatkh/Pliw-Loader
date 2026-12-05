import Foundation

public enum AppLanguage: String, CaseIterable, Identifiable {
    case th
    case en

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .th: return "ไทย"
        case .en: return "English"
        }
    }
}

@MainActor
public final class L10n: ObservableObject {
    @Published public var language: AppLanguage {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: "pliwloader.language") }
    }

    public init() {
        let saved = UserDefaults.standard.string(forKey: "pliwloader.language")
        self.language = AppLanguage(rawValue: saved ?? "th") ?? .th
    }

    public func t(_ th: String, _ en: String) -> String {
        language == .th ? th : en
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    public static func formatSpeed(_ bytesPerSec: Double) -> String {
        guard bytesPerSec > 0 else { return "" }
        return "\(formatBytes(Int64(bytesPerSec)))/s"
    }

    public static func formatETA(_ seconds: Int?) -> String {
        guard let seconds, seconds > 0 else { return "" }
        let h = seconds / 3600
        let m = (seconds % 3600) / 60
        let s = seconds % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}
