import CryptoKit
import Foundation
import SwiftUI
import VoiceInputShared

enum IOSModelKind: String, CaseIterable, Identifiable {
    case asr
    case polishLLM

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .asr: return "SenseVoice 识别"
        case .polishLLM: return "Qwen3 润色"
        }
    }

    var fileName: String {
        switch self {
        case .asr: return ModelLocator.defaultFileName
        case .polishLLM: return IOSModelManager.polishLLMFileName
        }
    }
}

struct IOSModelStatus: Equatable {
    var isReady: Bool
    var fileURL: URL?
    var byteCount: Int64?
    var sha256Verified: Bool
    var statusMessage: String
}

@MainActor
final class IOSModelManager: ObservableObject {
    nonisolated static let polishLLMFileName = ModelDownloader.defaultPolishFileName

    private enum DefaultsKey {
        static let llmDownloadURL = "ios.llm.downloadURL"
        static let llmExpectedSHA256 = "ios.llm.expectedSHA256"
    }

    @Published private(set) var asrStatus = IOSModelStatus(
        isReady: false,
        fileURL: nil,
        byteCount: nil,
        sha256Verified: false,
        statusMessage: "未安装"
    )
    @Published private(set) var llmStatus = IOSModelStatus(
        isReady: false,
        fileURL: nil,
        byteCount: nil,
        sha256Verified: false,
        statusMessage: "未安装"
    )
    @Published var downloadProgress: Double = 0
    @Published var downloadStatusLine: String = ""
    @Published var isDownloading = false

    @Published var llmDownloadURLString: String {
        didSet { persistLLMSettings() }
    }
    @Published var llmExpectedSHA256: String {
        didSet { persistLLMSettings() }
    }

    private let defaults = VoiceInputAppGroup.sharedDefaults
    private let downloader = ModelDownloader()

    init() {
        let savedURL = defaults.string(forKey: DefaultsKey.llmDownloadURL)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let savedSHA = defaults.string(forKey: DefaultsKey.llmExpectedSHA256)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        llmDownloadURLString = savedURL.isEmpty ? ModelDownloader.defaultPolishDownloadURL.absoluteString : savedURL
        llmExpectedSHA256 = savedURL.isEmpty && savedSHA.isEmpty ? ModelDownloader.defaultPolishExpectedSHA256 : savedSHA
        refreshAllStatuses()
    }

    func resetLLMToDefaultMirror() {
        llmDownloadURLString = ModelDownloader.defaultPolishDownloadURL.absoluteString
        llmExpectedSHA256 = ModelDownloader.defaultPolishExpectedSHA256
    }

    var modelsDirectory: URL {
        VoiceInputAppGroup.modelsDirectoryURL
    }

    var asrModelURL: URL {
        modelsDirectory.appendingPathComponent(IOSModelKind.asr.fileName)
    }

    var llmModelURL: URL {
        modelsDirectory.appendingPathComponent(Self.polishLLMFileName)
    }

    var allModelsReady: Bool {
        asrStatus.isReady
    }

    func refreshAllStatuses() {
        asrStatus = inspect(kind: .asr, expectedSHA256: ModelDownloader.defaultExpectedSHA256)
        let llmExpected = normalizedSHA(llmExpectedSHA256)
        llmStatus = inspect(kind: .polishLLM, expectedSHA256: llmExpected.isEmpty ? nil : llmExpected)
    }

    func downloadASRModel() async throws {
        try await performDownload(
            from: ModelDownloader.defaultDownloadURL,
            to: asrModelURL,
            expectedSHA256: ModelDownloader.defaultExpectedSHA256,
            label: "SenseVoice"
        )
        refreshAllStatuses()
    }

    func downloadLLMModel() async throws {
        guard let url = URL(string: llmDownloadURLString.trimmingCharacters(in: .whitespacesAndNewlines)),
              !llmDownloadURLString.isEmpty else {
            throw IOSModelError.missingLLMDownloadURL
        }
        let expected = normalizedSHA(llmExpectedSHA256)
        try await performDownload(
            from: url,
            to: llmModelURL,
            expectedSHA256: expected.isEmpty ? nil : expected,
            label: "Qwen3 润色"
        )
        refreshAllStatuses()
    }

    func importLLM(from sourceURL: URL) throws {
        try FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessing { sourceURL.stopAccessingSecurityScopedResource() } }

        if FileManager.default.fileExists(atPath: llmModelURL.path) {
            try FileManager.default.removeItem(at: llmModelURL)
        }
        try FileManager.default.copyItem(at: sourceURL, to: llmModelURL)
        refreshAllStatuses()
    }

    func deleteModel(_ kind: IOSModelKind) throws {
        let url = url(for: kind)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        refreshAllStatuses()
    }

    func reverify(_ kind: IOSModelKind) {
        refreshAllStatuses()
    }

    // MARK: - Private

    private func url(for kind: IOSModelKind) -> URL {
        switch kind {
        case .asr: return asrModelURL
        case .polishLLM: return llmModelURL
        }
    }

    private func performDownload(
        from url: URL,
        to destination: URL,
        expectedSHA256: String?,
        label: String
    ) async throws {
        isDownloading = true
        downloadProgress = 0
        downloadStatusLine = "准备下载 \(label)…"
        defer {
            isDownloading = false
            downloadProgress = 0
            downloadStatusLine = ""
        }
        _ = try await downloader.download(
            from: url,
            to: destination,
            expectedSHA256: expectedSHA256,
            displayName: label
        ) { [weak self] fraction, status in
            Task { @MainActor in
                self?.downloadProgress = fraction
                self?.downloadStatusLine = status
            }
        }
    }

    private func inspect(kind: IOSModelKind, expectedSHA256: String?) -> IOSModelStatus {
        let url = url(for: kind)
        guard ModelLocator.isUsableModel(url) else {
            return IOSModelStatus(
                isReady: false,
                fileURL: nil,
                byteCount: nil,
                sha256Verified: false,
                statusMessage: "未安装"
            )
        }
        let size = fileByteCount(url)
        let verified: Bool
        if let expectedSHA256, !expectedSHA256.isEmpty {
            verified = verifyChecksum(fileURL: url, expectedSHA256: expectedSHA256)
        } else {
            verified = true
        }
        let sizeLabel = Self.byteCountLabel(size)
        let message = verified ? "已就绪 · \(sizeLabel)" : "校验失败 · \(sizeLabel)"
        return IOSModelStatus(
            isReady: verified,
            fileURL: url,
            byteCount: size,
            sha256Verified: verified,
            statusMessage: message
        )
    }

    private func persistLLMSettings() {
        defaults.set(llmDownloadURLString, forKey: DefaultsKey.llmDownloadURL)
        defaults.set(llmExpectedSHA256, forKey: DefaultsKey.llmExpectedSHA256)
    }

    private func normalizedSHA(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func fileByteCount(_ url: URL) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else { return nil }
        return size.int64Value
    }

    static func byteCountLabel(_ bytes: Int64?) -> String {
        guard let bytes else { return "—" }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private func verifyChecksum(fileURL: URL, expectedSHA256: String) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return false }
        defer { try? handle.close() }
        var hasher = SHA256()
        let bufferSize = 1024 * 1024
        while autoreleasepool(invoking: {
            let data = handle.readData(ofLength: bufferSize)
            if data.isEmpty { return false }
            hasher.update(data: data)
            return true
        }) {}
        let computed = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return computed.caseInsensitiveCompare(expectedSHA256) == .orderedSame
    }
}

enum IOSModelError: LocalizedError {
    case missingLLMDownloadURL

    var errorDescription: String? {
        switch self {
        case .missingLLMDownloadURL:
            return "请先在设置中填写 Qwen3 模型的下载地址。"
        }
    }
}
