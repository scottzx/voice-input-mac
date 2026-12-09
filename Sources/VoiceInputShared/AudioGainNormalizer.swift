import Foundation

/// Pre-ASR adaptive gain normalizer tailored for soft / breathy ("气口轻声") dictation.
///
/// Removes sub-80 Hz DC/rumble bias, estimates active speech RMS from the upper-energy frames,
/// and smoothly lifts quiet speech into SenseVoice's optimal `-21 dBFS` feature range with a
/// soft-knee limiter so loud transients never clip.
public enum AudioGainNormalizer {
    public struct Config: Sendable, Equatable {
        /// Target active-speech RMS (~ -21 dBFS) for SenseVoice mel-filterbank features.
        public var targetRMS: Float
        /// Only amplify when active speech RMS is below this threshold (leave normal speech untouched).
        public var boostBelowRMS: Float
        /// Ignore ultra-quiet digital silence below this floor so empty hiss is never amplified.
        public var minActiveRMS: Float
        /// Maximum linear gain (~ +23 dB at 14.0x) to keep whisper boost clean without blowing up noise.
        public var maxGain: Float
        /// Soft limiter knee threshold.
        public var limiterKnee: Float

        public init(
            targetRMS: Float = 0.09,
            boostBelowRMS: Float = 0.065,
            minActiveRMS: Float = 0.0005,
            maxGain: Float = 14.0,
            limiterKnee: Float = 0.85
        ) {
            self.targetRMS = targetRMS
            self.boostBelowRMS = boostBelowRMS
            self.minActiveRMS = minActiveRMS
            self.maxGain = maxGain
            self.limiterKnee = limiterKnee
        }
    }

    /// Normalizes a 16 kHz mono Float32 utterance for ASR inference.
    public static func normalizeForASR(_ pcm: [Float], config: Config = Config()) -> [Float] {
        guard !pcm.isEmpty else { return pcm }

        // 1. 1st-order high-pass filter (~80 Hz at 16 kHz) to strip DC offset and sub-speech rumble
        //    so active-speech RMS reflects actual voice rather than fan hum or mic DC bias.
        let alpha: Float = 0.969 // exp(-2*pi*80/16000)
        var filtered = [Float](repeating: 0, count: pcm.count)
        var prevX: Float = pcm[0]
        var prevY: Float = 0
        for i in 0..<pcm.count {
            let x = pcm[i]
            let y = alpha * (prevY + x - prevX)
            filtered[i] = y
            prevX = x
            prevY = y
        }

        // 2. Compute per-frame (20ms = 320 samples) RMS and take the 75th-percentile active level
        //    so leading/trailing pre-roll silence doesn't skew the gain estimate.
        let frameSize = 320
        var frameRMS: [Float] = []
        frameRMS.reserveCapacity(max(1, filtered.count / frameSize))
        var offset = 0
        while offset < filtered.count {
            let end = min(offset + frameSize, filtered.count)
            var sumSq: Float = 0
            for i in offset..<end {
                let s = filtered[i]
                sumSq += s * s
            }
            frameRMS.append(sqrt(sumSq / Float(end - offset)))
            offset = end
        }
        frameRMS.sort()
        let activeIdx = min(frameRMS.count - 1, Int(Float(frameRMS.count) * 0.75))
        let activeRMS = frameRMS[activeIdx]

        guard activeRMS >= config.minActiveRMS, activeRMS < config.boostBelowRMS else {
            return filtered
        }

        let gain = min(config.maxGain, max(1.0, config.targetRMS / activeRMS))
        guard gain > 1.05 else { return filtered }

        // 3. Apply linear boost + smooth tanh soft-knee limiter above `limiterKnee` (ceiling 0.96).
        let knee = config.limiterKnee
        let headroom = max(0.05, 0.96 - knee)
        for i in 0..<filtered.count {
            let boosted = filtered[i] * gain
            let mag = abs(boosted)
            if mag > knee {
                let excess = (mag - knee) / headroom
                let limited = knee + headroom * tanh(excess)
                filtered[i] = boosted >= 0 ? limited : -limited
            } else {
                filtered[i] = boosted
            }
        }
        return filtered
    }
}
