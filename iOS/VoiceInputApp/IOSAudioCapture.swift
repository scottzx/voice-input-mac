import AVFoundation
import Foundation

/// Captures microphone audio, resamples to 16 kHz mono Float32 PCM for SenseVoice.
final class IOSAudioCapture: @unchecked Sendable {
    static let targetSampleRate: Double = 16_000

    private let engine = AVAudioEngine()
    private let session = AVAudioSession.sharedInstance()
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private let outputFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: targetSampleRate,
        channels: 1,
        interleaved: false
    )!

    private var sampleHandler: (([Float]) -> Void)?
    private var isRunning = false

    private let idleLock = NSLock()
    private var idleTimer: DispatchSourceTimer?
    var idleTimeout: TimeInterval = 180
    var onIdleTimeout: (() -> Void)?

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

    func start(handler: @escaping ([Float]) -> Void) throws {
        guard !isRunning else { return }
        sampleHandler = handler

        try session.setCategory(
            .playAndRecord,
            mode: .measurement,
            options: [.defaultToSpeaker, .allowBluetoothHFP, .mixWithOthers]
        )
        try session.setActive(true, options: [.notifyOthersOnDeactivation])

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        inputFormat = format
        converter = AVAudioConverter(from: format, to: outputFormat)

        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2_048, format: format) { [weak self] buffer, _ in
            self?.processInputBuffer(buffer)
        }

        engine.prepare()
        try engine.start()
        isRunning = true
        bumpIdleTimer()
    }

    func stop() {
        guard isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        engine.reset()
        isRunning = false
        sampleHandler = nil
        converter = nil
        stopIdleTimer()
    }

    func deactivateSession() {
        stop()
        try? session.setActive(false, options: [.notifyOthersOnDeactivation])
    }

    /// Resets the idle watchdog (call on IPC commands or detected speech).
    func noteExternalActivity() {
        bumpIdleTimer()
    }

    /// Signal voice/signal activity from processed PCM (RMS above silence).
    func noteAudioActivity(rms: Float, inSpeech: Bool) {
        if inSpeech || rms > 0.008 {
            bumpIdleTimer()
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
            }
        case .ended:
            let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt
            let shouldResume = optionsValue.map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? false
            if shouldResume, isRunning, sampleHandler != nil {
                try? session.setActive(true)
                try? engine.start()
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

        switch reason {
        case .newDeviceAvailable, .oldDeviceUnavailable, .categoryChange:
            restartTap()
        default:
            break
        }
    }

    private func restartTap() {
        guard let handler = sampleHandler else { return }
        stop()
        try? start(handler: handler)
    }

    // MARK: - Processing

    private func processInputBuffer(_ buffer: AVAudioPCMBuffer) {
        guard let converter, let inputFormat else { return }
        guard let handler = sampleHandler else { return }

        let ratio = outputFormat.sampleRate / inputFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let converted = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return }

        var error: NSError?
        let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
            outStatus.pointee = .haveData
            return buffer
        }
        converter.convert(to: converted, error: &error, withInputFrom: inputBlock)
        guard error == nil, converted.frameLength > 0 else { return }
        guard let channelData = converted.floatChannelData?[0] else { return }

        let count = Int(converted.frameLength)
        let samples = Array(UnsafeBufferPointer(start: channelData, count: count))
        handler(samples)
    }

    // MARK: - Idle timer

    private func bumpIdleTimer() {
        idleLock.lock()
        idleTimer?.cancel()
        idleTimer = nil
        guard onIdleTimeout != nil else {
            idleLock.unlock()
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + idleTimeout)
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
