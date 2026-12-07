import CryptoKit
import Foundation
import SwiftUI
import UIKit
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
    private let sharedStore: SharedModelStore
    private let legacyDirectories: [URL]
    private var verifiedCache: [String: (size: Int64, modified: Date, sha: String)] = [:]

    init() {
        self.sharedStore = SharedModelStore(
            appGroupID: SharedModelStore.defaultAppGroupID,
            fallbackDirectory: VoiceInputAppGroup.modelsDirectoryURL
        )
        self.legacyDirectories = [VoiceInputAppGroup.modelsDirectoryURL]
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
        sharedStore.modelsDirectory
    }

    var storageScopeDescription: String {
        sharedStore.usesSharedAppGroup
            ? "跨应用共享模型库（\(sharedStore.appGroupID)），与一芥伙伴等 App 免重复下载。"
            : "当前使用应用专属模型目录（\(VoiceInputAppGroup.suiteName)），开通 \(sharedStore.appGroupID) 后自动无损迁移并跨应用共享。"
    }

    var asrModelURL: URL {
        sharedStore.fileURL(for: IOSModelKind.asr.fileName)
    }

    var llmModelURL: URL {
        sharedStore.fileURL(for: Self.polishLLMFileName)
    }

    var allModelsReady: Bool {
        asrStatus.isReady
    }

    func refreshAllStatuses() {
        _ = sharedStore.migrateIfNeeded(
            fileName: SharedModelCatalog.senseVoiceSmall.fileName,
            from: legacyDirectories,
            expectedSHA256: SharedModelCatalog.senseVoiceSmall.expectedSHA256
        )
        let llmExpected = normalizedSHA(llmExpectedSHA256)
        _ = sharedStore.migrateIfNeeded(
            fileName: Self.polishLLMFileName,
            from: legacyDirectories,
            expectedSHA256: llmExpected.isEmpty ? nil : llmExpected
        )
        asrStatus = inspect(kind: .asr, expectedSHA256: ModelDownloader.defaultExpectedSHA256)
        llmStatus = inspect(kind: .polishLLM, expectedSHA256: llmExpected.isEmpty ? nil : llmExpected)
    }

    func downloadASRModel() async throws {
        refreshAllStatuses()
        if asrStatus.isReady { return }
        try await performDownload(
            from: ModelDownloader.defaultDownloadURL,
            to: asrModelURL,
            expectedSHA256: ModelDownloader.defaultExpectedSHA256,
            label: "SenseVoice"
        )
        refreshAllStatuses()
    }

    func downloadLLMModel() async throws {
        refreshAllStatuses()
        if llmStatus.isReady { return }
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
        try sharedStore.prepareDirectories()
        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessing { sourceURL.stopAccessingSecurityScopedResource() } }

        let staged = sharedStore.stagingDirectory.appendingPathComponent(UUID().uuidString + ".gguf")
        try FileManager.default.copyItem(at: sourceURL, to: staged)
        _ = try sharedStore.publishStagedFile(at: staged, fileName: Self.polishLLMFileName, expectedSHA256: nil)
        refreshAllStatuses()
    }

    func deleteModel(_ kind: IOSModelKind) throws {
        try sharedStore.removeFile(named: kind.fileName)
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
        UIApplication.shared.isIdleTimerDisabled = true
        downloadProgress = 0
        downloadStatusLine = "准备下载 \(label)…"
        defer {
            UIApplication.shared.isIdleTimerDisabled = false
            isDownloading = false
            downloadProgress = 0
            downloadStatusLine = ""
        }
        let sharedDownloader = SharedModelDownloader()
        _ = try await sharedDownloader.download(
            from: url,
            fileName: destination.lastPathComponent,
            into: sharedStore,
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
        let sizeLabel = Self.byteCountLabel(size)
        // Fast non-blocking check on MainActor: verify exact expected catalog size when known;
        // full SHA256 is verified during download/publish and asynchronously in background.
        let expectedBytes: Int64? = {
            switch kind {
            case .asr: return SharedModelCatalog.senseVoiceSmall.expectedSizeBytes
            case .polishLLM:
                return expectedSHA256?.caseInsensitiveCompare(SharedModelCatalog.qwen3PersonalStyle.expectedSHA256) == .orderedSame
                    ? SharedModelCatalog.qwen3PersonalStyle.expectedSizeBytes
                    : nil
            }
        }()
        let key = url.path
        let modified = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? .distantPast
        let alreadyVerified: Bool = {
            guard let expectedSHA256, !expectedSHA256.isEmpty else { return true }
            if let size, let cached = verifiedCache[key],
               cached.size == size,
               cached.modified == modified,
               cached.sha.caseInsensitiveCompare(expectedSHA256) == .orderedSame {
                return true
            }
            return false
        }()

        if let expectedBytes, let size, size != expectedBytes {
            return IOSModelStatus(
                isReady: false,
                fileURL: url,
                byteCount: size,
                sha256Verified: false,
                statusMessage: "文件大小不匹配 · \(sizeLabel)"
            )
        }

        if !alreadyVerified, let expectedSHA256, !expectedSHA256.isEmpty, let size {
            Task.detached(priority: .utility) { [weak self] in
                let ok = (try? SharedModelStore.verifyChecksum(fileURL: url, expectedSHA256: expectedSHA256)) ?? false
                await MainActor.run {
                    guard let self else { return }
                    if ok {
                        self.verifiedCache[key] = (size: size, modified: modified, sha: expectedSHA256)
                    } else {
                        let failed = IOSModelStatus(
                            isReady: false,
                            fileURL: url,
                            byteCount: size,
                            sha256Verified: false,
                            statusMessage: "校验失败 · \(sizeLabel)"
                        )
                        switch kind {
                        case .asr: self.asrStatus = failed
                        case .polishLLM: self.llmStatus = failed
                        }
                    }
                }
            }
        }

        return IOSModelStatus(
            isReady: true,
            fileURL: url,
            byteCount: size,
            sha256Verified: alreadyVerified,
            statusMessage: "已就绪 · \(sizeLabel)"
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
