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

    private let engine = AVAudioEngine()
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
    private var isRunning = false
    private(set) var activeInputDescription: String = "未启动"
    private(set) var activeSampleRate: Double = 0

    private let idleLock = NSLock()
    private var idleTimer: DispatchSourceTimer?
    var idleTimeout: TimeInterval = 45
    var onIdleTimeout: (() -> Void)?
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
        NotificationCenter.default.removeObserver(self)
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

    func start(handler: @escaping ([Float]) -> Void) throws {
        if isRunning {
            sampleHandler = handler
            bumpIdleTimer()
            return
        }
        sampleHandler = handler

        try session.setCategory(
            .playAndRecord,
            mode: .spokenAudio,
            options: [.defaultToSpeaker, .allowBluetoothHFP, .mixWithOthers]
        )
        try session.setActive(true, options: [.notifyOthersOnDeactivation])

        let routeInputs = session.currentRoute.inputs.map(\.portName).joined(separator: ", ")
        activeInputDescription = routeInputs.isEmpty ? "系统默认麦克风" : routeInputs

        let input = engine.inputNode
        let hwFormat = input.inputFormat(forBus: 0)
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

        engine.prepare()
        try engine.start()
        isRunning = true
        onLog?("麦克风已启动：\(activeInputDescription) (\(Int(hwFormat.sampleRate))Hz, \(hwFormat.channelCount)ch)")
        bumpIdleTimer()
    }

    func stop() {
        guard isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        engine.reset()
        isRunning = false
        sampleHandler = nil
        activeSampleRate = 0
        activeInputDescription = "已停止"
        converterLock.lock()
        converter = nil
        converterSourceFormat = nil
        converterLock.unlock()
        stopIdleTimer()
    }

    func deactivateSession() {
        stop()
        try? session.setActive(false, options: [.notifyOthersOnDeactivation])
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
                engine.pause()
                onLog?("音频会话被系统中断，已暂停采集")
            }
        case .ended:
            let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt
            let shouldResume = optionsValue.map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? false
            if shouldResume, isRunning, sampleHandler != nil {
                try? session.setActive(true)
                try? engine.start()
                onLog?("音频中断结束，已恢复采集")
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

        // Only restart on physical device changes; never restart on `.categoryChange`
        // (which is fired by our own `setCategory` call and would loop).
        switch reason {
        case .newDeviceAvailable, .oldDeviceUnavailable:
            onLog?("检测到音频设备切换（reason=\(reason.rawValue)），正在重建采集通路")
            DispatchQueue.main.async { [weak self] in
                self?.restartTap()
            }
        default:
            break
        }
    }

    private func restartTap() {
        guard isRunning, let handler = sampleHandler else { return }
        stop()
        do {
            try start(handler: handler)
        } catch {
            onLog?("音频通路重建失败：\(error.localizedDescription)")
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
        activeConverter.convert(to: converted, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard error == nil, converted.frameLength > 0 else { return }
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
