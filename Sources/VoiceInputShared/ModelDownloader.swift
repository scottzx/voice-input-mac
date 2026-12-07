import Foundation
@_exported import ModelHubKit

/// 兼容封装：复用 `ModelHubKit` 提供的魔搭 CDN 下载、SHA256 校验与共享存储。
public final class ModelDownloader: @unchecked Sendable {
    public static let shared = ModelDownloader()

    public static let defaultDownloadURL = SharedModelCatalog.senseVoiceSmall.downloadURL
    public static let defaultExpectedSHA256 = SharedModelCatalog.senseVoiceSmall.expectedSHA256

    public static let defaultPolishFileName = SharedModelCatalog.qwen3PersonalStyle.fileName
    public static let defaultPolishDownloadURL = SharedModelCatalog.qwen3PersonalStyle.downloadURL
    public static let defaultPolishExpectedSHA256 = SharedModelCatalog.qwen3PersonalStyle.expectedSHA256

    public init() {}

    /// 下载推荐的 SenseVoice 模型并保存至默认共享目录（macOS `~/.transcribe_models/`）
    @discardableResult
    public func downloadRecommendedModel(
        progress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws -> URL {
        let destination = ModelLocator.defaultSharedModelURL()
        return try await download(
            from: Self.defaultDownloadURL,
            to: destination,
            expectedSHA256: Self.defaultExpectedSHA256,
            displayName: SharedModelCatalog.senseVoiceSmall.displayName,
            progress: progress
        )
    }

    /// 从魔搭 CDN 下载推荐的个人风格 Qwen3-0.6B 润色模型并校验 SHA256
    @discardableResult
    public func downloadRecommendedPolishModel(
        to destination: URL = ModelLocator.defaultSharedModelURL(fileName: ModelDownloader.defaultPolishFileName),
        progress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws -> URL {
        return try await download(
            from: Self.defaultPolishDownloadURL,
            to: destination,
            expectedSHA256: Self.defaultPolishExpectedSHA256,
            displayName: SharedModelCatalog.qwen3PersonalStyle.displayName,
            progress: progress
        )
    }

    /// 从指定 URL 下载模型文件并原子落盘至 `destinationURL`
    public func download(
        from url: URL,
        to destinationURL: URL,
        expectedSHA256: String? = nil,
        displayName: String = "模型",
        progress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws -> URL {
        let store = SharedModelStore(explicitRootDirectory: destinationURL.deletingLastPathComponent())
        let downloader = SharedModelDownloader()
        return try await downloader.download(
            from: url,
            fileName: destinationURL.lastPathComponent,
            into: store,
            expectedSHA256: expectedSHA256,
            displayName: displayName,
            progress: progress
        )
    }
}
