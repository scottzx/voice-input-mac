import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation
import os

public final class AudioCapture {
    public static let sampleRate: Double = 16_000
    private static let logger = Logger(subsystem: "work.1agents.VoiceInputMac", category: "AudioCapture")

    public enum CaptureError: Error, LocalizedError {
        case noInput
        case deviceMissing(String)
        case converter
        case engine(String)

        public var errorDescription: String? {
            switch self {
            case .noInput: return "没有可用的麦克风"
            case .deviceMissing: return "找不到上次选择的麦克风，请在设置里重新选择"
            case .converter: return "无法把麦克风采样转换成 16 kHz"
            case .engine(let message): return message
            }
        }
    }

    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var converterSourceFormat: AVAudioFormat?
    private let outFormat: AVAudioFormat
    private var handler: (([Float]) -> Void)?
    private let lock = NSLock()
    private var tapBufferCount: Int = 0
    private var converterErrorCount: Int = 0
    private var configObserver: NSObjectProtocol?
    public var onConfigurationChange: (() -> Void)?

    public init() {
        outFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.sampleRate,
            channels: 1,
            interleaved: false
        )!
    }

    public var isRunning: Bool { engine.isRunning }

    public var deliveredBufferCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return tapBufferCount
    }

    public func start(deviceUID: String? = nil, handler: @escaping ([Float]) -> Void) throws {
        stop()
        lock.lock()
        self.handler = handler
        self.tapBufferCount = 0
        self.converterErrorCount = 0
        lock.unlock()

        try selectInput(uid: deviceUID)

        let input = engine.inputNode
        let inFormat = input.inputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else {
            throw CaptureError.noInput
        }
        guard let initialConverter = AVAudioConverter(from: inFormat, to: outFormat) else {
            throw CaptureError.converter
        }
        lock.lock()
        self.converter = initialConverter
        self.converterSourceFormat = inFormat
        lock.unlock()

        let outFormat = self.outFormat
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            guard let self, buffer.frameLength > 0 else { return }

            let activeConverter: AVAudioConverter?
            let currentHandler: (([Float]) -> Void)?
            self.lock.lock()
            if self.converter == nil || self.converterSourceFormat != buffer.format {
                self.converter = AVAudioConverter(from: buffer.format, to: outFormat)
                self.converterSourceFormat = buffer.format
                Self.logger.notice("rebuilt converter for format sr=\(buffer.format.sampleRate, privacy: .public) ch=\(buffer.format.channelCount, privacy: .public)")
            }
            activeConverter = self.converter
            currentHandler = self.handler
            self.lock.unlock()

            guard let activeConverter, let currentHandler else { return }
            let ratio = outFormat.sampleRate / buffer.format.sampleRate
            let outFrames = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up) + 64)
            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: outFrames) else {
                return
            }
            var error: NSError?
            var consumed = false
            let status = activeConverter.convert(to: outBuffer, error: &error) { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return buffer
            }
            if error != nil || status == .error {
                self.lock.lock()
                self.converterErrorCount += 1
                let errCount = self.converterErrorCount
                self.converter?.reset()
                if errCount % 5 == 0 {
                    self.converter = AVAudioConverter(from: buffer.format, to: outFormat)
                    self.converterSourceFormat = buffer.format
                }
                self.lock.unlock()
                if errCount <= 5 || errCount % 50 == 0 {
                    Self.logger.error("converter error #\(errCount, privacy: .public) status=\(status.rawValue, privacy: .public) err=\(error?.localizedDescription ?? "nil", privacy: .public)")
                }
                return
            }
            guard let channel = outBuffer.floatChannelData?[0] else { return }
            let count = Int(outBuffer.frameLength)
            if count <= 0 { return }

            self.lock.lock()
            self.tapBufferCount += 1
            let bufNum = self.tapBufferCount
            self.lock.unlock()
            if bufNum == 1 {
                Self.logger.notice("first tap buffer delivered inFrames=\(buffer.frameLength, privacy: .public) outFrames=\(count, privacy: .public) sr=\(buffer.format.sampleRate, privacy: .public)")
            }

            let samples = Array(UnsafeBufferPointer(start: channel, count: count))
            currentHandler(samples)
        }

        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw CaptureError.engine(error.localizedDescription)
        }
        Self.logger.notice("started capture deviceUID=\(deviceUID ?? "<default>", privacy: .public) sr=\(inFormat.sampleRate, privacy: .public) ch=\(inFormat.channelCount, privacy: .public)")
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Self.logger.notice("AVAudioEngineConfigurationChange received engineRunning=\(self.engine.isRunning, privacy: .public)")
            self.onConfigurationChange?()
        }
    }

    private func selectInput(uid: String?) throws {
        guard let uid, !uid.isEmpty else { return }
        guard let device = AudioInputs.resolve(uid: uid) else {
            throw CaptureError.deviceMissing(uid)
        }
        _ = engine.inputNode
        engine.prepare()
        guard let audioUnit = engine.inputNode.audioUnit else {
            throw CaptureError.engine("无法访问音频输入单元")
        }
        var deviceID = device.deviceID
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &deviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else {
            throw CaptureError.engine("无法使用麦克风「\(device.name)」（错误 \(status)）")
        }
    }

    public func stop() {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
            self.configObserver = nil
        }
        let wasRunning = engine.isRunning
        if wasRunning {
            engine.stop()
        }
        engine.inputNode.removeTap(onBus: 0)
        lock.lock()
        let buffers = tapBufferCount
        converter = nil
        converterSourceFormat = nil
        handler = nil
        lock.unlock()
        engine.reset()
        if wasRunning || buffers > 0 {
            Self.logger.notice("stopped capture wasRunning=\(wasRunning, privacy: .public) buffers=\(buffers, privacy: .public)")
        }
    }

    public static func requestMicrophoneAccess() async -> Bool {
        await withCheckedContinuation { continuation in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                continuation.resume(returning: granted)
            }
        }
    }
}
