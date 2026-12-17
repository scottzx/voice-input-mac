import Darwin
import Foundation
import LocalLLMKit
@testable import VoiceInputShared
import XCTest

final class Qwen3ASRBenchmarkTests: XCTestCase {
    private struct Clip {
        let name: String
        let path: String
        let reference: String
    }

    func testCompareSenseVoiceAndQwen3ASR() async throws {
        guard ProcessInfo.processInfo.environment["RUN_QWEN3_ASR_BENCH"] == "1" else {
            throw XCTSkip("Set RUN_QWEN3_ASR_BENCH=1 to execute the SenseVoice vs Qwen3-ASR benchmark")
        }

        let modelsDir = URL(fileURLWithPath: "/Users/scott/.transcribe_models")
        let senseVoiceURL = modelsDir.appendingPathComponent("SenseVoiceSmall-Q8_0.gguf")
        let qwenASRURL = modelsDir.appendingPathComponent("Qwen3-ASR-0.6B-Q8_0.gguf")
        let polishURL = modelsDir.appendingPathComponent("Qwen3-0.6B-style-ep2.Q4_K_M.gguf")

        guard FileManager.default.isReadableFile(atPath: senseVoiceURL.path),
              FileManager.default.isReadableFile(atPath: qwenASRURL.path),
              FileManager.default.isReadableFile(atPath: polishURL.path) else {
            throw XCTSkip("Required GGUF models missing in \(modelsDir.path)")
        }

        let clips: [Clip] = [
            Clip(name: "01_real_fixture", path: "/tmp/asr_bench/01_real_fixture.wav", reference: "(真实人声样本)"),
            Clip(name: "02_short_zh", path: "/tmp/asr_bench/02_short_zh.wav", reference: "嗯，那个，你帮我查一下明天去上海的航班，大概几点起飞？"),
            Clip(name: "03_mid_bilingual_tech", path: "/tmp/asr_bench/03_mid_bilingual_tech.wav", reference: "我们现在用 Qwen3 ASR 0.6B 替换 SenseVoice，通过 Metal 和 Apple Accelerate 做本地离线推理，顺便测一下 WebSocket 和 JSON 的延迟。"),
            Clip(name: "04_mid_terms_names", path: "/tmp/asr_bench/04_mid_terms_names.wav", reference: "帮我把 GitHub 上面那个 PR 合并到 main 分支，然后通知张晓峰把 Xcode 里的 Provisioning Profile 更新一下，下午三点半之前发 TestFlight。"),
            Clip(name: "05_long_15s", path: "/tmp/asr_bench/05_long_15s.wav", reference: "我觉得这个方案整体还是挺靠谱的，特别是我们在 iPhone 15 Pro 上实测双模型常驻内存才五百多兆，语音识别大概三百毫秒，润色七百毫秒。如果再把 Qwen3 ASR 接进来，中文口语、中英夹杂还有专业术语的准确率应该能再上一个台阶，你觉得要不要把一芥伙伴和语音输入法的默认识别引擎统一升级一下？"),
            Clip(name: "06_accent_tw", path: "/tmp/asr_bench/06_accent_tw.wav", reference: "呃其实这个需求我觉得可以分两步走，第一步先把离线识别和润色做顺手，第二步再把设置页面和灵动岛的排版整理一下。"),
        ]

        var loadedClips: [(Clip, [Float], Double)] = []
        for clip in clips {
            guard let pcm = loadWAV16kMono(path: clip.path) else { continue }
            loadedClips.append((clip, pcm, Double(pcm.count) / 16_000.0))
        }
        XCTAssertFalse(loadedClips.isEmpty, "No benchmark WAVs loaded from /tmp/asr_bench")

        // Load Qwen3-0.6B-style polisher (Metal on Mac)
        let llm = LlamaEngine(preferCPUOnly: false)
        try await llm.ensureLoaded(modelPath: polishURL.path)
        defer { llm.unloadNow() }
        let polisher = TextPolisher(
            config: PolisherConfig(enabled: true, mode: .local, localModelPath: polishURL.path, localPromptStyle: .auto),
            localBackend: llm
        )
        // Warm up KV prefix
        _ = try await polisher.polishWithGuardrails("嗯那个测试一下")

        print("=== BENCHMARK START (baseline phys_footprint with Qwen3-style loaded = \(physFootprintMB()) MB) ===")

        try await runSuite(
            label: "SenseVoice-Q8_0 (Metal)",
            modelURL: senseVoiceURL,
            preferCPUOnly: false,
            clips: loadedClips,
            polisher: polisher
        )
        try await runSuite(
            label: "SenseVoice-Q8_0 (CPU+AMX)",
            modelURL: senseVoiceURL,
            preferCPUOnly: true,
            clips: loadedClips,
            polisher: nil
        )
        try await runSuite(
            label: "Qwen3-ASR-0.6B-Q8_0 (Metal)",
            modelURL: qwenASRURL,
            preferCPUOnly: false,
            clips: loadedClips,
            polisher: polisher
        )
        try await runSuite(
            label: "Qwen3-ASR-0.6B-Q8_0 (CPU+AMX)",
            modelURL: qwenASRURL,
            preferCPUOnly: true,
            clips: loadedClips,
            polisher: nil
        )
        print("=== BENCHMARK END ===")
    }

    private func runSuite(
        label: String,
        modelURL: URL,
        preferCPUOnly: Bool,
        clips: [(Clip, [Float], Double)],
        polisher: TextPolisher?
    ) async throws {
        let memBefore = physFootprintMB()
        let tLoad = Date()
        let transcriber = Transcriber(preferCPUOnly: preferCPUOnly)
        try transcriber.load(modelURL: modelURL)
        let loadMs = Int(Date().timeIntervalSince(tLoad) * 1000)
        let memAfter = physFootprintMB()
        defer { transcriber.unload() }

        print("\n--- [\(label)] backend=\(transcriber.backendName) load=\(loadMs)ms mem=\(memBefore)MB->\(memAfter)MB (delta=+\(memAfter - memBefore)MB) ---")
        for (clip, pcm, sec) in clips {
            let tASR = Date()
            let asrText = try transcriber.transcribe(pcm)
            let asrMs = Int(Date().timeIntervalSince(tASR) * 1000)
            let rtf = Double(asrMs) / 1000.0 / max(sec, 0.001)
            print(String(format: "  [%@] dur=%.2fs asr=%dms (RTF=%.3f) | RAW: %@", clip.name, sec, asrMs, rtf, asrText))
            if let polisher, !asrText.isEmpty {
                let tPol = Date()
                let res = try await polisher.polishWithGuardrails(asrText)
                let polMs = Int(Date().timeIntervalSince(tPol) * 1000)
                print(String(format: "    +POLISH=%dms usedLLM=%@ | OUT: %@", polMs, res.usedLLM ? "true" : "false", res.text))
            }
        }
    }

    private func loadWAV16kMono(path: String) -> [Float]? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), data.count > 44 else {
            return nil
        }
        // Scan for "data" subchunk so non-44-byte WAV headers (e.g. FLLR from afconvert) decode cleanly.
        var offset = 12
        while offset + 8 <= data.count {
            let chunkID = String(data: data[offset..<(offset + 4)], encoding: .ascii)
            let chunkSize = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self) })
            offset += 8
            if chunkID == "data" {
                let byteEnd = min(data.count, offset + chunkSize)
                let sampleCount = (byteEnd - offset) / 2
                var pcm = [Float](repeating: 0, count: sampleCount)
                data.withUnsafeBytes { raw in
                    for i in 0..<sampleCount {
                        let s = raw.loadUnaligned(fromByteOffset: offset + i * 2, as: Int16.self)
                        pcm[i] = Float(s) / 32768.0
                    }
                }
                return pcm
            }
            offset += chunkSize + (chunkSize % 2)
        }
        return nil
    }

    private func physFootprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kerr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 0 }
        return Int(info.phys_footprint / (1024 * 1024))
    }

    func testM0HotwordCERComparison() throws {
        guard ProcessInfo.processInfo.environment["RUN_QWEN3_ASR_BENCH"] == "1" else {
            throw XCTSkip("Set RUN_QWEN3_ASR_BENCH=1 to execute the M0 hotword CER benchmark")
        }

        let senseVoiceURL = URL(fileURLWithPath: "/Users/scott/.transcribe_models/SenseVoiceSmall-Q8_0.gguf")
        guard FileManager.default.isReadableFile(atPath: senseVoiceURL.path) else {
            throw XCTSkip("SenseVoice model missing at \(senseVoiceURL.path)")
        }

        let clips: [Clip] = [
            Clip(name: "01_real_fixture", path: "/tmp/asr_bench/01_real_fixture.wav", reference: ""),
            Clip(name: "02_short_zh", path: "/tmp/asr_bench/02_short_zh.wav", reference: "嗯，那个，你帮我查一下明天去上海的航班，大概几点起飞？"),
            Clip(name: "03_mid_bilingual_tech", path: "/tmp/asr_bench/03_mid_bilingual_tech.wav", reference: "我们现在用 Qwen3 ASR 0.6B 替换 SenseVoice，通过 Metal 和 Apple Accelerate 做本地离线推理，顺便测一下 WebSocket 和 JSON 的延迟。"),
            Clip(name: "04_mid_terms_names", path: "/tmp/asr_bench/04_mid_terms_names.wav", reference: "帮我把 GitHub 上面那个 PR 合并到 main 分支，然后通知张晓峰把 Xcode 里的 Provisioning Profile 更新一下，下午三点半之前发 TestFlight。"),
            Clip(name: "05_long_15s", path: "/tmp/asr_bench/05_long_15s.wav", reference: "我觉得这个方案整体还是挺靠谱的，特别是我们在 iPhone 15 Pro 上实测双模型常驻内存才五百多兆，语音识别大概三百毫秒，润色七百毫秒。如果再把 Qwen3 ASR 接进来，中文口语、中英夹杂还有专业术语的准确率应该能再上一个台阶，你觉得要不要把一芥伙伴和语音输入法的默认识别引擎统一升级一下？"),
            Clip(name: "06_accent_tw", path: "/tmp/asr_bench/06_accent_tw.wav", reference: "呃其实这个需求我觉得可以分两步走，第一步先把离线识别和润色做顺手，第二步再把设置页面和灵动岛的排版整理一下。"),
        ]

        let oldCategories: [HotwordPresetCategory] = [.appleAndDevices, .devAndAI, .brandAndProduct]
        let oldRules = HotwordDictionary.builtInRules(for: oldCategories)
        let newRules = PolisherConfig().effectiveHotwordRules

        for (label, cpuOnly) in [("SenseVoice-Q8_0 (Metal)", false), ("SenseVoice-Q8_0 (CPU+AMX)", true)] {
            let transcriber = Transcriber(preferCPUOnly: cpuOnly)
            try transcriber.load(modelURL: senseVoiceURL)
            defer { transcriber.unload() }

            var rawTotalEd = 0
            var oldTotalEd = 0
            var newTotalEd = 0
            var totalRefLen = 0

            print("\n=== M0 CER BENCHMARK [\(label)] ===")
            for clip in clips {
                guard let pcm = loadWAV16kMono(path: clip.path) else {
                    XCTFail("Missing benchmark clip: \(clip.path)")
                    continue
                }
                let raw = try transcriber.transcribe(pcm)
                let afterOld = HotwordDictionary.apply(raw, rules: oldRules)
                let afterNew = HotwordDictionary.apply(raw, rules: newRules)

                if clip.reference.isEmpty {
                    print("  [\(clip.name)] (no reference) RAW: \(raw)")
                    print("    AFTER_M0: \(afterNew)")
                    continue
                }
                let refNorm = normalizeForCER(clip.reference)
                let rawEd = levenshtein(refNorm, normalizeForCER(raw))
                let oldEd = levenshtein(refNorm, normalizeForCER(afterOld))
                let newEd = levenshtein(refNorm, normalizeForCER(afterNew))
                rawTotalEd += rawEd
                oldTotalEd += oldEd
                newTotalEd += newEd
                totalRefLen += refNorm.count

                let rawCER = Double(rawEd) / Double(refNorm.count) * 100.0
                let oldCER = Double(oldEd) / Double(refNorm.count) * 100.0
                let newCER = Double(newEd) / Double(refNorm.count) * 100.0
                print(String(
                    format: "  [%@] refLen=%d | RAW=%.2f%% (%d) | OLD_DICT=%.2f%% (%d) | M0=%.2f%% (%d)",
                    clip.name, refNorm.count, rawCER, rawEd, oldCER, oldEd, newCER, newEd
                ))
                print("    RAW:      \(raw)")
                print("    AFTER_M0: \(afterNew)")
            }

            let rawWeighted = Double(rawTotalEd) / Double(totalRefLen) * 100.0
            let oldWeighted = Double(oldTotalEd) / Double(totalRefLen) * 100.0
            let newWeighted = Double(newTotalEd) / Double(totalRefLen) * 100.0
            print(String(
                format: "  WEIGHTED (%d chars): RAW=%.2f%% (%d) -> OLD_DICT=%.2f%% (%d) -> M0=%.2f%% (%d)",
                totalRefLen, rawWeighted, rawTotalEd, oldWeighted, oldTotalEd, newWeighted, newTotalEd
            ))
            fflush(stdout)
            XCTAssertLessThanOrEqual(newWeighted, 4.0, "M0 weighted CER should be <= 4.0%")
        }
    }

    private func normalizeForCER(_ text: String) -> [Character] {
        let stripSet = CharacterSet.whitespacesAndNewlines
            .union(.punctuationCharacters)
            .union(CharacterSet(charactersIn: "，。！？、；：“”‘’（）()《》【】[]—…"))
        return Array(text.lowercased().unicodeScalars.filter { !stripSet.contains($0) }.map(Character.init))
    }

    private func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var dp = Array(0...b.count)
        for i in 1...a.count {
            var prev = dp[0]
            dp[0] = i
            for j in 1...b.count {
                let saved = dp[j]
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                dp[j] = min(dp[j] + 1, dp[j - 1] + 1, prev + cost)
                prev = saved
            }
        }
        return dp[b.count]
    }
}
