import AVFoundation
import Foundation

/// Captures microphone audio on iOS and resamples it to 16 kHz mono Float32 PCM for SenseVoice.
final class IOSAudioCapture: @unchecked Sendable {
    static let targetSampleRate: Double = 16_000

    enum CaptureError: Error, LocalizedError {
        case invalidInputFormat(sampleRate: Double, channels: UInt32)
        case converterUnavailable

        var errorDescription: String? {
            switch self {
            case .invalidInputFormat(let rate, let ch):
                return "麦克风输入格式无效（\(Int(rate)) Hz, \(ch) ch），请检查系统麦克风权限。"
            case .converterUnavailable:
                return "无法初始化 16 kHz 音频重采样器。"
            }
        }
    }

    private var engine: AVAudioEngine?
    private let session = AVAudioSession.sharedInstance()
    private let converterLock = NSLock()
    private var converter: AVAudioConverter?
    private var converterSourceFormat: AVAudioFormat?
    private let outputFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: targetSampleRate,
        channels: 1,
        interleaved: false
    )!

    private var sampleHandler: (([Float]) -> Void)?
    /// True while the microphone is actually engaged (engine running + audio session active).
    private(set) var isRunning = false
    private var engineConfigObserver: NSObjectProtocol?
    private var restartWorkItem: DispatchWorkItem?
    private var lastRestartAt: Date = .distantPast
    private(set) var activeInputDescription: String = "未启动"
    private(set) var activeSampleRate: Double = 0

    private let idleLock = NSLock()
    private var idleTimer: DispatchSourceTimer?
    private let startLock = NSLock()
    private var isStarting = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    var idleTimeout: TimeInterval = 45
    var onIdleTimeout: (() -> Void)?
    var onRouteUpdated: ((String, Double) -> Void)?
    var onLog: ((String) -> Void)?

    init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: session
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRouteChange(_:)),
            name: AVAudioSession.routeChangeNotification,
            object: session
        )
    }

    deinit {
        if let engineConfigObserver {
            NotificationCenter.default.removeObserver(engineConfigObserver)
        }
        NotificationCenter.default.removeObserver(self)
        restartWorkItem?.cancel()
        stopIdleTimer()
    }

    static func requestMicrophoneAccess() async -> Bool {
        if #available(iOS 17.0, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .granted:
                return true
            case .denied:
                return false
            case .undetermined:
                return await AVAudioApplication.requestRecordPermission()
            @unknown default:
                return false
            }
        } else {
            let session = AVAudioSession.sharedInstance()
            return await withCheckedContinuation { continuation in
                switch session.recordPermission {
                case .granted:
                    continuation.resume(returning: true)
                case .denied:
                    continuation.resume(returning: false)
                case .undetermined:
                    session.requestRecordPermission { granted in
                        continuation.resume(returning: granted)
                    }
                @unknown default:
                    continuation.resume(returning: false)
                }
            }
        }
    }

    /// Starts microphone capture asynchronously, retrying transient iOS CoreAudio format/route
    /// races (notably `-10868` `kAudioUnitErr_FormatNotSupported` when AirPods/Bluetooth HFP or
    /// hardware sample rates settle right after `AVAudioSession.setActive(true)`).
    func start(handler: @escaping ([Float]) -> Void) async throws {
        if isRunning {
            sampleHandler = handler
            bumpIdleTimer()
            return
        }
        // Serialize concurrent starts: two AVAudioEngines on the same input node would capture
        // the microphone twice and garble the transcription.
        await beginStart()
        defer { endStart() }
        if isRunning {
            sampleHandler = handler
            bumpIdleTimer()
            return
        }
        sampleHandler = handler

        let retryDelaysNs: [UInt64] = [0, 140_000_000, 260_000_000]
        var lastError: Error?

        for (attempt, delayNs) in retryDelaysNs.enumerated() {
            if delayNs > 0 {
                try? await Task.sleep(nanoseconds: delayNs)
                guard sampleHandler != nil else { return }
            }
            let preferredMode: AVAudioSession.Mode = (attempt == retryDelaysNs.count - 1) ? .default : .spokenAudio
            do {
                try startOnce(mode: preferredMode)
                return
            } catch {
                lastError = error
                teardownEngine()
                let isRecoverable = Self.isRecoverableStartError(error)
                if attempt + 1 < retryDelaysNs.count, isRecoverable {
                    let nsErr = error as NSError
                    onLog?("音频通路格式切换中（\(nsErr.code)），正在自动重试（\(attempt + 2)/\(retryDelaysNs.count)）…")
                    continue
                }
                sampleHandler = nil
                throw error
            }
        }

        sampleHandler = nil
        if let lastError {
            throw lastError
        }
    }

    private func startOnce(mode: AVAudioSession.Mode) throws {
        teardownEngine()

        try session.setCategory(
            .playAndRecord,
            mode: mode,
            options: [.defaultToSpeaker, .allowBluetoothHFP, .mixWithOthers]
        )
        try session.setActive(true, options: [.notifyOthersOnDeactivation])

        let routeInputs = session.currentRoute.inputs.map(\.portName).joined(separator: ", ")
        activeInputDescription = routeInputs.isEmpty ? "系统默认麦克风" : routeInputs

        // Always create a fresh AVAudioEngine so AURemoteIO never holds a stale cached
        // hardware format across route switches (e.g. AirPods 16/24kHz <-> Built-in 48kHz).
        let freshEngine = AVAudioEngine()
        let input = freshEngine.inputNode
        let outBusFormat = input.outputFormat(forBus: 0)
        let inBusFormat = input.inputFormat(forBus: 0)
        let hwFormat = (outBusFormat.sampleRate > 0 && outBusFormat.channelCount > 0) ? outBusFormat : inBusFormat
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            throw CaptureError.invalidInputFormat(sampleRate: hwFormat.sampleRate, channels: hwFormat.channelCount)
        }
        activeSampleRate = hwFormat.sampleRate

        converterLock.lock()
        converter = AVAudioConverter(from: hwFormat, to: outputFormat)
        converterSourceFormat = hwFormat
        converterLock.unlock()

        guard converter != nil else {
            throw CaptureError.converterUnavailable
        }

        input.removeTap(onBus: 0)
        // Passing `nil` lets AVAudioEngine match the live hardware bus format safely.
        input.installTap(onBus: 0, bufferSize: 1_024, format: nil) { [weak self] buffer, _ in
            self?.processInputBuffer(buffer)
        }

        freshEngine.prepare()
        do {
            try freshEngine.start()
        } catch {
            input.removeTap(onBus: 0)
            freshEngine.stop()
            freshEngine.reset()
            throw error
        }

        engine = freshEngine
        engineConfigObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: freshEngine,
            queue: .main
        ) { [weak self] _ in
            self?.scheduleRestart(reason: "AVAudioEngineConfigurationChange")
        }

        isRunning = true
        onRouteUpdated?(activeInputDescription, activeSampleRate)
        onLog?("麦克风已启动：\(activeInputDescription) (\(Int(hwFormat.sampleRate))Hz, \(hwFormat.channelCount)ch)")
        bumpIdleTimer()
    }

    private func teardownEngine() {
        if let engineConfigObserver {
            NotificationCenter.default.removeObserver(engineConfigObserver)
            self.engineConfigObserver = nil
        }
        if let current = engine {
            current.inputNode.removeTap(onBus: 0)
            current.stop()
            current.reset()
            engine = nil
        }
        converterLock.lock()
        converter = nil
        converterSourceFormat = nil
        converterLock.unlock()
    }

    private static func isRecoverableStartError(_ error: Error) -> Bool {
        if case CaptureError.invalidInputFormat = error {
            return true
        }
        let nsErr = error as NSError
        // -10868: kAudioUnitErr_FormatNotSupported (classic BT HFP / route switch race)
        // -10875: kAudioUnitErr_FailedInitialization
        // -10863: kAudioUnitErr_CannotDoInCurrentContext
        // 561017449 ('!rec'): AVAudioSessionErrorCodeCannotStartRecording
        // 561145187 ('!act'): AVAudioSessionErrorCodeCannotInterruptOthers / activation race
        return [-10868, -10875, -10863, 561017449, 561145187].contains(nsErr.code)
    }

    func stop() {
        restartWorkItem?.cancel()
        restartWorkItem = nil
        let hadEngine = isRunning || engine != nil
        teardownEngine()
        isRunning = false
        sampleHandler = nil
        activeSampleRate = 0
        if hadEngine {
            activeInputDescription = "已停止"
        }
        stopIdleTimer()
    }

    func deactivateSession() {
        stop()
        try? session.setActive(false, options: [.notifyOthersOnDeactivation])
    }

    /// Waits for the in-flight `start()` (if any) to finish before starting the engine.
    private func beginStart() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            startLock.lock()
            if isStarting {
                startWaiters.append(cont)
                startLock.unlock()
            } else {
                isStarting = true
                startLock.unlock()
                cont.resume()
            }
        }
    }

    /// Releases the start gate to the next waiter (or resets it).
    private func endStart() {
        startLock.lock()
        if startWaiters.isEmpty {
            isStarting = false
            startLock.unlock()
        } else {
            let next = startWaiters.removeFirst()
            startLock.unlock()
            next.resume()
        }
    }

    /// Resets the idle watchdog to the default standby timeout (call on explicit user actions).
    func noteExternalActivity() {
        bumpIdleTimer(after: idleTimeout)
    }

    /// Only extend the idle watchdog on actual VAD-confirmed speech (never ambient room noise).
    func noteAudioActivity(rms: Float, inSpeech: Bool) {
        if inSpeech {
            bumpIdleTimer(after: idleTimeout)
        }
    }

    // MARK: - Notifications

    @objc private func handleInterruption(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }

        switch type {
        case .began:
            if isRunning {
                engine?.pause()
                onLog?("音频会话被系统中断，已暂停采集")
            }
        case .ended:
            let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt
            let shouldResume = optionsValue.map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? false
            if shouldResume, isRunning, sampleHandler != nil {
                onLog?("音频中断结束，正在恢复采集")
                scheduleRestart(reason: "interruptionEnded")
            }
        @unknown default:
            break
        }
    }

    @objc private func handleRouteChange(_ notification: Notification) {
        guard isRunning, sampleHandler != nil else { return }
        guard let userInfo = notification.userInfo,
              let reasonValue = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else { return }

        // Only restart on physical/route changes; never restart on `.categoryChange`
        // (which is fired by our own `setCategory` call and would loop).
        switch reason {
        case .newDeviceAvailable, .oldDeviceUnavailable, .override, .wakeFromSleep:
            onLog?("检测到音频设备切换（reason=\(reason.rawValue)），正在重建采集通路")
            scheduleRestart(reason: "routeChange(\(reason.rawValue))")
        default:
            break
        }
    }

    private func scheduleRestart(reason: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRunning, self.sampleHandler != nil else { return }
            self.restartWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.restartWorkItem = nil
                guard self.isRunning, let handler = self.sampleHandler else { return }
                let now = Date()
                if now.timeIntervalSince(self.lastRestartAt) < 0.8 {
                    return
                }
                self.lastRestartAt = now
                self.isRunning = false
                self.teardownEngine()
                Task { @MainActor [weak self] in
                    guard let self, self.sampleHandler != nil else { return }
                    do {
                        try await self.start(handler: handler)
                    } catch {
                        self.onLog?("音频通路重建失败（\(reason)）：\(error.localizedDescription)")
                    }
                }
            }
            self.restartWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
        }
    }

    // MARK: - Processing

    private func processInputBuffer(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0, let handler = sampleHandler else { return }

        let activeConverter: AVAudioConverter?
        converterLock.lock()
        if converter == nil || converterSourceFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: outputFormat)
            converterSourceFormat = buffer.format
        }
        activeConverter = converter
        converterLock.unlock()

        guard let activeConverter else { return }

        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up) + 64)
        guard let converted = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return }

        var error: NSError?
        var consumed = false
        let status = activeConverter.convert(to: converted, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        if error != nil || status == .error {
            converterLock.lock()
            converter?.reset()
            converterLock.unlock()
            return
        }
        guard converted.frameLength > 0 else { return }
        guard let channelData = converted.floatChannelData?[0] else { return }

        let count = Int(converted.frameLength)
        let samples = Array(UnsafeBufferPointer(start: channelData, count: count))
        handler(samples)
    }

    // MARK: - Idle timer

    private func bumpIdleTimer(after seconds: TimeInterval? = nil) {
        let delay = seconds ?? idleTimeout
        idleLock.lock()
        idleTimer?.cancel()
        idleTimer = nil
        guard onIdleTimeout != nil else {
            idleLock.unlock()
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + delay)
        timer.setEventHandler { [weak self] in
            self?.onIdleTimeout?()
        }
        timer.resume()
        idleTimer = timer
        idleLock.unlock()
    }

    private func stopIdleTimer() {
        idleLock.lock()
        idleTimer?.cancel()
        idleTimer = nil
        idleLock.unlock()
    }
}
