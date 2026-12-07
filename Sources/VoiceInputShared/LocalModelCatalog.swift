import Foundation

/// Finds GGUF files that are suitable for text polishing and excludes the
/// speech-recognition models that share the same download directory.
public enum LocalModelCatalog {
    private static let asrMarkers = [
        "sensevoice", "whisper", "paraformer", "funasr", "silero", "vad",
        "qwen3asr", "parakeet", "moonshine",
    ]

    public static func defaultDirectories(
        home: URL = PlatformPaths.defaultHomeDirectory
    ) -> [URL] {
        [
            home.appendingPathComponent(".transcribe_models"),
            home.appendingPathComponent("Library/Application Support/VoiceInputMac/models"),
            home.appendingPathComponent(".voice_input_mac/models"),
            home.appendingPathComponent(".cache/voice-input-mac/models"),
        ]
    }

    public static func discover(
        in directories: [URL] = LocalModelCatalog.defaultDirectories(),
        fileManager: FileManager = .default
    ) -> [URL] {
        var found: [URL] = []
        var seen = Set<String>()
        for directory in directories {
            guard let enumerator = fileManager.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }
            for case let url as URL in enumerator where url.pathExtension.lowercased() == "gguf" {
                let path = url.standardizedFileURL.path
                guard seen.insert(path).inserted, isPolishModel(url, fileManager: fileManager) else { continue }
                found.append(url.standardizedFileURL)
            }
        }
        return found.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    public static func isPolishModel(
        _ url: URL,
        fileManager: FileManager = .default
    ) -> Bool {
        guard url.pathExtension.lowercased() == "gguf",
              ModelLocator.isUsableModel(url, fm: fileManager) else { return false }
        let name = url.lastPathComponent.lowercased().filter { $0.isLetter || $0.isNumber }
        return !asrMarkers.contains { name.contains($0) }
    }
}
