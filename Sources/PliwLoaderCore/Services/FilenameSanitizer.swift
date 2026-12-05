import Foundation

public struct FilenameSanitizer {
    private static let illegalCharacters = CharacterSet(charactersIn: "/:\\?%*|\"<>")

    public static func sanitize(_ raw: String, fallback: String = "download") -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }

        let cleanedScalars = trimmed.unicodeScalars.map { scalar -> Character in
            if illegalCharacters.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) {
                return "_"
            }
            return Character(scalar)
        }
        var result = String(cleanedScalars)
        // Collapse repeated spaces and underscores
        while result.contains("  ") {
            result = result.replacingOccurrences(of: "  ", with: " ")
        }
        result = result.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if result.isEmpty {
            return fallback
        }
        if result.count > 200 {
            let ext = (result as NSString).pathExtension
            let stem = (result as NSString).deletingPathExtension
            let maxStem = max(1, 200 - (ext.isEmpty ? 0 : ext.count + 1))
            let truncatedStem = String(stem.prefix(maxStem))
            return ext.isEmpty ? truncatedStem : "\(truncatedStem).\(ext)"
        }
        return result
    }

    public static func uniqueDestinationURL(
        directory: URL,
        filename: String,
        fileManager: FileManager = .default
    ) -> URL {
        let safeName = sanitize(filename)
        var candidate = directory.appendingPathComponent(safeName)
        if !fileManager.fileExists(atPath: candidate.path) {
            return candidate
        }

        let ext = (safeName as NSString).pathExtension
        let stem = (safeName as NSString).deletingPathExtension
        var counter = 1
        while fileManager.fileExists(atPath: candidate.path) {
            let numbered = ext.isEmpty ? "\(stem) (\(counter))" : "\(stem) (\(counter)).\(ext)"
            candidate = directory.appendingPathComponent(numbered)
            counter += 1
        }
        return candidate
    }
}
