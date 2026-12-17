#if DEBUG
import CryptoKit
import Foundation
import os

/// Development-only utterance recorder compiled exclusively in DEBUG builds.
///
/// Writes each completed VAD segment (`16kHz mono Float32 PCM`) alongside its ASR metadata to:
/// - macOS: `~/Library/Application Support/VoiceInputMac/dev-capture/YYYY-MM-DD/<utteranceId>/{audio.wav, meta.json}`
/// - iOS (host app only): `<AppContainer>/Library/Application Support/VoiceInputiOS/dev-capture/YYYY-MM-DD/<utteranceId>/{audio.wav, meta.json}`
///
/// All I/O runs asynchronously on a low-priority serial queue and catches every error so capture
/// failures never affect the dictation pipeline.
public final class DevAudioCapture: @unchecked Sendable {
    public struct Metadata: Codable, Equatable, Sendable {
        public let utteranceId: String
        public let timestampUTC: String
        public let durationSeconds: Double
        public let rawASR: String
        public let engine: String
        public let backend: String
        public let modelFileName: String
        public let modelSHA256: String
        public let appVersion: String
        public let buildConfiguration: String
        public let sampleRate: Int
        public let channels: Int
        public let platform: String
    }

    public struct PauseProbeMetadata: Codable, Equatable, Sendable {
        public let probeId: String
        public let utteranceId: String?
        public let nextUtteranceId: String?
        public let timestampUTC: String
        public let durationSeconds: Double
        public let utteranceDurationMs: Int
        public let silenceMs: Int
        public let outcome: String
        public let suggestedLabel: String
        public let resumeGapMs: Int?
        public let nextSpeechGapMs: Int?
        public let utteranceRawASR: String?
        public let appVersion: String
        public let buildConfiguration: String
        public let sampleRate: Int
        public let channels: Int
        public let platform: String
    }

    public static let sampleRate: Int = 16_000
    public static let retentionDays: Int = 7
    static let managedDirectoryMarker = ".dev-capture-managed"

    public let rootDirectory: URL
    private let retentionDays: Int
    private let ioQueue = DispatchQueue(label: "voice.input.dev-capture", qos: .utility)
    private let logger = Logger(subsystem: "work.1agents.VoiceInput", category: "DevAudioCapture")

    // Accessed only on `ioQueue`.
    private var modelHashCache: [String: (fileSize: UInt64, modifiedAt: TimeInterval, sha256: String)] = [:]

    /// Shared instance for the running host app (macOS or iOS), initialized once with startup cleanup.
    public static let shared: DevAudioCapture = DevAudioCapture()

    /// Returns `.shared` for normal macOS / iOS host apps, or `nil` inside app extensions (`.appex`)
    /// and unit-test runners (`XCTest`) so extensions and automated tests never write to user data.
    public static func defaultIfHostApp() -> DevAudioCapture? {
        if Bundle.main.bundlePath.hasSuffix(".appex") {
            return nil
        }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return nil
        }
        return .shared
    }

    public static func defaultRootDirectory(
        home: URL = PlatformPaths.defaultHomeDirectory
    ) -> URL {
        #if os(macOS)
        return home
            .appendingPathComponent("Library/Application Support/VoiceInputMac/dev-capture", isDirectory: true)
        #else
        return home
            .appendingPathComponent("VoiceInputiOS/dev-capture", isDirectory: true)
        #endif
    }

    public init(
        rootDirectory: URL = DevAudioCapture.defaultRootDirectory(),
        retentionDays: Int = DevAudioCapture.retentionDays,
        pruneOnStartup: Bool = true
    ) {
        self.rootDirectory = rootDirectory
        self.retentionDays = max(1, retentionDays)
        if pruneOnStartup {
            ioQueue.async { [weak self] in
                self?.pruneExpiredDirectoriesLocked(now: Date())
            }
        }
    }

    /// Asynchronously persists `audio.wav` (16-bit PCM, 16kHz mono) and `meta.json`.
    /// Never throws; errors are logged and ignored so dictation is unaffected.
    public func record(
        pcm: [Float],
        utteranceId: String,
        durationSeconds: Double,
        rawASR: String,
        backend: String,
        modelPath: String?,
        engine: String = "transcribe.cpp",
        now: Date = Date(),
        onError: ((Error) -> Void)? = nil
    ) {
        guard !pcm.isEmpty else { return }
        ioQueue.async { [weak self] in
            guard let self else { return }
            do {
                try self.writeUtteranceLocked(
                    pcm: pcm,
                    utteranceId: utteranceId,
                    durationSeconds: durationSeconds,
                    rawASR: rawASR,
                    backend: backend,
                    modelPath: modelPath,
                    engine: engine,
                    now: now
                )
            } catch {
                self.logger.error("dev-capture write failed: \(error.localizedDescription, privacy: .public)")
                onError?(error)
            }
        }
    }

    /// Asynchronously persists a 288 ms silence probe snapshot (`audio.wav` + `meta.json`) under
    /// `YYYY-MM-DD/pause-probes/<probeId>/` for offline Smart Turn threshold calibration.
    /// Never throws; errors are logged and ignored so dictation is unaffected.
    public func recordPauseProbe(
        probe: SileroVAD.DebugPauseProbe,
        outcome: SileroVAD.DebugPauseOutcome,
        utteranceId: String?,
        nextUtteranceId: String? = nil,
        resumeGapMs: Int? = nil,
        nextSpeechGapMs: Int? = nil,
        utteranceRawASR: String? = nil,
        onError: ((Error) -> Void)? = nil
    ) {
        guard !probe.trailingPCM.isEmpty else { return }
        ioQueue.async { [weak self] in
            guard let self else { return }
            do {
                try self.writePauseProbeLocked(
                    probe: probe,
                    outcome: outcome,
                    utteranceId: utteranceId,
                    nextUtteranceId: nextUtteranceId,
                    resumeGapMs: resumeGapMs,
                    nextSpeechGapMs: nextSpeechGapMs,
                    utteranceRawASR: utteranceRawASR
                )
            } catch {
                self.logger.error("dev-capture pause-probe write failed: \(error.localizedDescription, privacy: .public)")
                onError?(error)
            }
        }
    }

    /// Removes expired `YYYY-MM-DD` directories created by this module older than `retentionDays`.
    public func pruneExpiredDirectories(now: Date = Date()) {
        ioQueue.sync {
            pruneExpiredDirectoriesLocked(now: now)
        }
    }

    /// Blocks until all previously enqueued capture operations have finished (for tests).
    public func waitForPendingWrites() {
        ioQueue.sync {}
    }

    // MARK: - Internals (ioQueue only)

    private func writeUtteranceLocked(
        pcm: [Float],
        utteranceId: String,
        durationSeconds: Double,
        rawASR: String,
        backend: String,
        modelPath: String?,
        engine: String,
        now: Date
    ) throws {
        let fm = FileManager.default
        let dayString = Self.utcDayString(for: now)
        let safeId = Self.sanitizedUtteranceId(utteranceId)
        let dayDir = rootDirectory.appendingPathComponent(dayString, isDirectory: true)
        let utteranceDir = dayDir.appendingPathComponent(safeId, isDirectory: true)

        try fm.createDirectory(at: utteranceDir, withIntermediateDirectories: true)

        let markerURL = dayDir.appendingPathComponent(Self.managedDirectoryMarker)
        if !fm.fileExists(atPath: markerURL.path) {
            try Data("voice-input-dev-capture\n".utf8).write(to: markerURL, options: .atomic)
        }

        let wavData = Self.encodeWAV16kMonoPCM16(pcm)
        let wavURL = utteranceDir.appendingPathComponent("audio.wav")
        try wavData.write(to: wavURL, options: .atomic)

        let (modelFileName, modelSHA256) = resolveModelInfoLocked(modelPath: modelPath)
        let meta = Metadata(
            utteranceId: safeId,
            timestampUTC: Self.iso8601UTCString(for: now),
            durationSeconds: (durationSeconds * 1000.0).rounded() / 1000.0,
            rawASR: rawASR,
            engine: engine,
            backend: backend.isEmpty ? "unknown" : backend,
            modelFileName: modelFileName,
            modelSHA256: modelSHA256,
            appVersion: Self.currentAppVersion(),
            buildConfiguration: "Debug",
            sampleRate: Self.sampleRate,
            channels: 1,
            platform: Self.currentPlatform()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let metaData = try encoder.encode(meta)
        let metaURL = utteranceDir.appendingPathComponent("meta.json")
        try metaData.write(to: metaURL, options: .atomic)
    }

    private func writePauseProbeLocked(
        probe: SileroVAD.DebugPauseProbe,
        outcome: SileroVAD.DebugPauseOutcome,
        utteranceId: String?,
        nextUtteranceId: String?,
        resumeGapMs: Int?,
        nextSpeechGapMs: Int?,
        utteranceRawASR: String?
    ) throws {
        let fm = FileManager.default
        let dayString = Self.utcDayString(for: probe.capturedAt)
        let safeId = Self.sanitizedUtteranceId(probe.probeId)
        let dayDir = rootDirectory.appendingPathComponent(dayString, isDirectory: true)
        let probeDir = dayDir
            .appendingPathComponent("pause-probes", isDirectory: true)
            .appendingPathComponent(safeId, isDirectory: true)

        try fm.createDirectory(at: probeDir, withIntermediateDirectories: true)

        let markerURL = dayDir.appendingPathComponent(Self.managedDirectoryMarker)
        if !fm.fileExists(atPath: markerURL.path) {
            try Data("voice-input-dev-capture\n".utf8).write(to: markerURL, options: .atomic)
        }

        let wavData = Self.encodeWAV16kMonoPCM16(probe.trailingPCM)
        let wavURL = probeDir.appendingPathComponent("audio.wav")
        try wavData.write(to: wavURL, options: .atomic)

        let durSeconds = Double(probe.trailingPCM.count) / Double(Self.sampleRate)
        let meta = PauseProbeMetadata(
            probeId: safeId,
            utteranceId: utteranceId.map(Self.sanitizedUtteranceId),
            nextUtteranceId: nextUtteranceId.map(Self.sanitizedUtteranceId),
            timestampUTC: Self.iso8601UTCString(for: probe.capturedAt),
            durationSeconds: (durSeconds * 1000.0).rounded() / 1000.0,
            utteranceDurationMs: probe.utteranceDurationMs,
            silenceMs: probe.silenceMs,
            outcome: outcome.rawValue,
            suggestedLabel: outcome.suggestedLabel,
            resumeGapMs: resumeGapMs,
            nextSpeechGapMs: nextSpeechGapMs,
            utteranceRawASR: utteranceRawASR,
            appVersion: Self.currentAppVersion(),
            buildConfiguration: "Debug",
            sampleRate: Self.sampleRate,
            channels: 1,
            platform: Self.currentPlatform()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let metaData = try encoder.encode(meta)
        let metaURL = probeDir.appendingPathComponent("meta.json")
        try metaData.write(to: metaURL, options: .atomic)
    }

    private func pruneExpiredDirectoriesLocked(now: Date) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootDirectory.path) else { return }
        guard let entries = try? fm.contentsOfDirectory(
            at: rootDirectory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let todayStart = calendar.startOfDay(for: now)
        guard let cutoffDate = calendar.date(byAdding: .day, value: -retentionDays, to: todayStart) else {
            return
        }

        for entry in entries {
            guard let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true,
                  values.isSymbolicLink != true else {
                continue
            }
            let name = entry.lastPathComponent
            guard let entryDate = Self.parseUTCDayString(name),
                  entryDate < cutoffDate else {
                continue
            }
            // Only remove directories explicitly created and marked by this module.
            let markerURL = entry.appendingPathComponent(Self.managedDirectoryMarker)
            guard fm.fileExists(atPath: markerURL.path) else {
                continue
            }
            do {
                try fm.removeItem(at: entry)
            } catch {
                logger.error("dev-capture prune failed for \(name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func resolveModelInfoLocked(modelPath: String?) -> (fileName: String, sha256: String) {
        guard let modelPath, !modelPath.isEmpty else {
            return ("unknown", "")
        }
        let originalURL = URL(fileURLWithPath: modelPath)
        let fileName = originalURL.lastPathComponent
        let resolvedURL = originalURL.resolvingSymlinksInPath()

        guard let attrs = try? FileManager.default.attributesOfItem(atPath: resolvedURL.path),
              let fileSize = (attrs[.size] as? NSNumber)?.uint64Value,
              let modDate = attrs[.modificationDate] as? Date else {
            return (fileName, "")
        }
        let mtime = modDate.timeIntervalSince1970
        if let cached = modelHashCache[resolvedURL.path],
           cached.fileSize == fileSize,
           cached.modifiedAt == mtime {
            return (fileName, cached.sha256)
        }

        guard let hash = Self.computeSHA256Hex(fileURL: resolvedURL) else {
            return (fileName, "")
        }
        modelHashCache[resolvedURL.path] = (fileSize, mtime, hash)
        return (fileName, hash)
    }

    // MARK: - Pure helpers

    static func encodeWAV16kMonoPCM16(_ pcm: [Float]) -> Data {
        let numChannels: UInt16 = 1
        let sampleRateU32: UInt32 = UInt32(sampleRate)
        let bitsPerSample: UInt16 = 16
        let byteRate: UInt32 = sampleRateU32 * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign: UInt16 = numChannels * (bitsPerSample / 8)
        let dataSize: UInt32 = UInt32(pcm.count * MemoryLayout<Int16>.size)
        let chunkSize: UInt32 = 36 + dataSize

        var data = Data()
        data.reserveCapacity(44 + Int(dataSize))

        func appendASCII(_ s: String) {
            data.append(contentsOf: s.utf8)
        }
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        appendASCII("RIFF")
        appendLE(chunkSize)
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendLE(UInt32(16))       // PCM fmt chunk size
        appendLE(UInt16(1))        // AudioFormat = 1 (PCM)
        appendLE(numChannels)
        appendLE(sampleRateU32)
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(bitsPerSample)
        appendASCII("data")
        appendLE(dataSize)

        for sample in pcm {
            let clamped = max(-1.0 as Float, min(1.0 as Float, sample))
            let scaled = (clamped * 32767.0).rounded()
            let int16Sample = Int16(clamping: Int(scaled))
            appendLE(int16Sample)
        }
        return data
    }

    static func computeSHA256Hex(fileURL: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            guard let chunk = try? handle.read(upToCount: 1_048_576), !chunk.isEmpty else {
                break
            }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func utcDayString(for date: Date) -> String {
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: date)
    }

    static func parseUTCDayString(_ string: String) -> Date? {
        guard string.count == 10 else { return nil }
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyy-MM-dd"
        fmt.isLenient = false
        guard let parsed = fmt.date(from: string),
              fmt.string(from: parsed) == string else {
            return nil
        }
        return parsed
    }

    static func iso8601UTCString(for date: Date) -> String {
        let fmt = ISO8601DateFormatter()
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fmt.string(from: date)
    }

    static func sanitizedUtteranceId(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = String(trimmed.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        return cleaned.isEmpty ? UUID().uuidString : cleaned
    }

    private static func currentAppVersion() -> String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        switch (short, build) {
        case let (s?, b?) where !s.isEmpty && !b.isEmpty:
            return "\(s) (\(b))"
        case let (s?, _) where !s.isEmpty:
            return s
        default:
            return "dev"
        }
    }

    private static func currentPlatform() -> String {
        #if os(macOS)
        return "macOS"
        #elseif os(iOS)
        return "iOS"
        #else
        return "unknown"
        #endif
    }
}
#endif
