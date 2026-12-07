import Foundation
import llama

public struct LocalLLMMessage: Equatable, Sendable {
    public var role: String
    public var content: String

    public init(role: String, content: String) {
        self.role = role
        self.content = content
    }
}

public struct LocalLLMRequest: Equatable, Sendable {
    public var messages: [LocalLLMMessage]
    public var maxTokens: Int
    public var temperature: Float
    public var repeatPenalty: Float
    public var enableThinking: Bool

    public init(
        messages: [LocalLLMMessage],
        maxTokens: Int = 256,
        temperature: Float = 0.0,
        repeatPenalty: Float = 1.05,
        enableThinking: Bool = false
    ) {
        self.messages = messages
        self.maxTokens = maxTokens
        self.temperature = temperature
        self.repeatPenalty = repeatPenalty
        self.enableThinking = enableThinking
    }
}

public struct LocalLLMStatus: Equatable, Sendable {
    public let isLoaded: Bool
    public let modelPath: String?
    public let contextSize: Int

    public init(isLoaded: Bool, modelPath: String? = nil, contextSize: Int = 0) {
        self.isLoaded = isLoaded
        self.modelPath = modelPath
        self.contextSize = contextSize
    }

    public var description: String {
        guard isLoaded, let modelPath else { return "未加载" }
        return "已加载 · \(URL(fileURLWithPath: modelPath).lastPathComponent)"
    }
}

public enum LocalLLMError: Error, Equatable, LocalizedError {
    case modelMissing
    case loadFailed(String)
    case contextFailed
    case notLoaded
    case promptTooLong(tokens: Int, contextSize: Int)
    case tokenizationFailed
    case decodeFailed(Int32)
    case emptyOutput

    public var errorDescription: String? {
        switch self {
        case .modelMissing:
            return "找不到可用的本地 GGUF 润色模型。"
        case .loadFailed(let detail):
            return "本地模型加载失败：\(detail)"
        case .contextFailed:
            return "无法创建本地推理上下文（内存可能不足）。"
        case .notLoaded:
            return "本地模型尚未加载。"
        case .promptTooLong(let tokens, let contextSize):
            return "输入过长（\(tokens) tokens），超过本地上下文上限（\(contextSize)）。"
        case .tokenizationFailed:
            return "本地模型分词失败。"
        case .decodeFailed(let code):
            return "本地模型推理失败（错误码 \(code)）。"
        case .emptyOutput:
            return "本地模型输出为空。"
        }
    }
}

/// In-process llama.cpp Metal inference engine shared across macOS and iOS.
///
/// Serializes all C-API calls on a dedicated worker queue and caches the KV prefix
/// across requests so repeated calls sharing the same system prompt skip redundant
/// prompt prefill.
public final class LlamaEngine: @unchecked Sendable {
    public static let defaultContextSize = 1024
    #if os(iOS)
    public static let defaultPreferCPUOnly = true
    #else
    public static let defaultPreferCPUOnly = false
    #endif

    private static let backendInitOnce: Void = {
        llama_log_set({ _, _, _ in }, nil)
        llama_backend_init()
    }()

    private struct LoadedState {
        let modelPath: String
        let contextSize: Int
        let model: OpaquePointer
        let context: OpaquePointer
        let vocab: OpaquePointer
        let chatTemplate: String?
        var cachedTokens: [llama_token]
    }

    private let preferCPUOnly: Bool
    private let workQueue = DispatchQueue(label: "voice.input.local-llm.engine", qos: .userInitiated)
    private let stateLock = NSLock()
    private var loaded: LoadedState?
    private var statusSnapshot = LocalLLMStatus(isLoaded: false)

    public init(preferCPUOnly: Bool = LlamaEngine.defaultPreferCPUOnly) {
        self.preferCPUOnly = preferCPUOnly
    }

    deinit {
        unloadSync()
    }

    public var status: LocalLLMStatus {
        stateLock.lock()
        defer { stateLock.unlock() }
        return statusSnapshot
    }

    public func ensureLoaded(
        modelPath: String,
        contextSize: Int = LlamaEngine.defaultContextSize
    ) async throws {
        let normalizedPath = URL(fileURLWithPath: modelPath).standardizedFileURL.path
        let clampedCtx = max(512, contextSize)

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            workQueue.async { [weak self] in
                guard let self else {
                    cont.resume(throwing: LocalLLMError.notLoaded)
                    return
                }
                do {
                    try self.ensureLoadedSync(modelPath: normalizedPath, contextSize: clampedCtx)
                    cont.resume(returning: ())
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    public func unload() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            workQueue.async { [weak self] in
                self?.unloadSync()
                cont.resume(returning: ())
            }
        }
    }

    public func unloadNow() {
        workQueue.sync {
            self.unloadSync()
        }
    }

    public func complete(_ request: LocalLLMRequest) async throws -> String {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
            workQueue.async { [weak self] in
                guard let self else {
                    cont.resume(throwing: LocalLLMError.notLoaded)
                    return
                }
                do {
                    let result = try self.completeSync(request)
                    cont.resume(returning: result)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    /// Formats messages into a prompt string. Exposed internally for unit tests.
    static func formatChatMLPrompt(messages: [LocalLLMMessage], enableThinking: Bool) -> String {
        var out = ""
        for msg in messages {
            out += "<|im_start|>\(msg.role)\n\(msg.content)<|im_end|>\n"
        }
        out += "<|im_start|>assistant\n"
        if !enableThinking {
            out += "<think>\n\n</think>\n\n"
        }
        return out
    }

    // MARK: - Private (workQueue only)

    private func ensureLoadedSync(modelPath: String, contextSize: Int) throws {
        _ = Self.backendInitOnce

        guard FileManager.default.isReadableFile(atPath: modelPath) else {
            throw LocalLLMError.modelMissing
        }

        if let current = loaded,
           current.modelPath == modelPath,
           current.contextSize == contextSize {
            return
        }

        unloadSync()

        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = preferCPUOnly ? 0 : -1

        let loadedModel: OpaquePointer?
        if preferCPUOnly {
            // Attach ONLY CPU + host-memory ACCEL (Apple Accelerate/AMX BLAS), explicitly
            // excluding Metal GPU so iOS background execution never hits GPU restrictions.
            var cpuDevices: [ggml_backend_dev_t?] = []
            if let accel = ggml_backend_dev_by_type(GGML_BACKEND_DEVICE_TYPE_ACCEL) {
                cpuDevices.append(accel)
            }
            if let cpu = ggml_backend_dev_by_type(GGML_BACKEND_DEVICE_TYPE_CPU) {
                cpuDevices.append(cpu)
            }
            cpuDevices.append(nil)
            loadedModel = cpuDevices.withUnsafeMutableBufferPointer { buf in
                modelParams.devices = buf.baseAddress
                return llama_model_load_from_file(modelPath, modelParams)
            }
        } else {
            loadedModel = llama_model_load_from_file(modelPath, modelParams)
        }

        guard let model = loadedModel else {
            throw LocalLLMError.loadFailed(URL(fileURLWithPath: modelPath).lastPathComponent)
        }

        var ctxParams = llama_context_default_params()
        ctxParams.n_ctx = UInt32(contextSize)
        #if os(iOS)
        let batchCap = 256
        #else
        let batchCap = 512
        #endif
        let batchSize = UInt32(min(batchCap, contextSize))
        ctxParams.n_batch = batchSize
        ctxParams.n_ubatch = batchSize
        ctxParams.n_seq_max = 1
        if preferCPUOnly {
            ctxParams.offload_kqv = false
            ctxParams.op_offload = false
        }
        let pCoreEstimate = preferCPUOnly ? 4 : max(2, min(6, ProcessInfo.processInfo.activeProcessorCount - 2))
        let threads = Int32(min(pCoreEstimate, max(2, ProcessInfo.processInfo.activeProcessorCount)))
        ctxParams.n_threads = threads
        ctxParams.n_threads_batch = threads

        guard let context = llama_init_from_model(model, ctxParams) else {
            llama_model_free(model)
            throw LocalLLMError.contextFailed
        }

        guard let vocab = llama_model_get_vocab(model) else {
            llama_free(context)
            llama_model_free(model)
            throw LocalLLMError.contextFailed
        }

        let template: String? = llama_model_chat_template(model, nil).map { String(cString: $0) }
        let actualCtx = Int(llama_n_ctx(context))

        loaded = LoadedState(
            modelPath: modelPath,
            contextSize: actualCtx,
            model: model,
            context: context,
            vocab: vocab,
            chatTemplate: template,
            cachedTokens: []
        )
        updateStatus(LocalLLMStatus(isLoaded: true, modelPath: modelPath, contextSize: actualCtx))
    }

    private func unloadSync() {
        if let current = loaded {
            llama_free(current.context)
            llama_model_free(current.model)
            loaded = nil
        }
        updateStatus(LocalLLMStatus(isLoaded: false))
    }

    private func updateStatus(_ status: LocalLLMStatus) {
        stateLock.lock()
        statusSnapshot = status
        stateLock.unlock()
    }

    private func completeSync(_ request: LocalLLMRequest) throws -> String {
        guard var state = loaded else {
            throw LocalLLMError.notLoaded
        }

        let prompt = buildPrompt(
            messages: request.messages,
            template: state.chatTemplate,
            enableThinking: request.enableThinking
        )
        let promptTokens = try tokenize(prompt, vocab: state.vocab)
        guard !promptTokens.isEmpty else {
            throw LocalLLMError.tokenizationFailed
        }

        let ctxLimit = state.contextSize
        guard promptTokens.count < ctxLimit - 4 else {
            throw LocalLLMError.promptTooLong(tokens: promptTokens.count, contextSize: ctxLimit)
        }

        let maxGenTokens = min(max(1, request.maxTokens), ctxLimit - promptTokens.count - 1)
        let memory = llama_get_memory(state.context)

        // Reuse the shared KV-cache prefix (e.g. fixed system prompt) and only decode the delta.
        let commonPrefix = sharedPrefixCount(state.cachedTokens, promptTokens)
        if commonPrefix == 0 {
            llama_memory_clear(memory, false)
        } else {
            if !llama_memory_seq_rm(memory, 0, llama_pos(commonPrefix), -1) {
                llama_memory_clear(memory, false)
                state.cachedTokens = []
            }
        }
        let decodeStart = state.cachedTokens.isEmpty ? 0 : commonPrefix

        guard let batch = llama_batch_ext_init(state.context) else {
            throw LocalLLMError.decodeFailed(-1)
        }
        defer { llama_batch_ext_free(batch) }

        let nBatch = max(1, Int(llama_n_batch(state.context)))
        var offset = decodeStart
        while offset < promptTokens.count {
            let chunkEnd = min(offset + nBatch, promptTokens.count)
            llama_batch_ext_clear(batch)
            for i in offset..<chunkEnd {
                let idx = llama_batch_ext_add_token(batch, 0, promptTokens[i])
                var pos = llama_pos(i)
                _ = llama_batch_ext_set_pos(batch, idx, &pos)
                if i == promptTokens.count - 1 {
                    _ = llama_batch_ext_set_output_logits(batch, idx, true)
                }
            }
            let rc = llama_process(state.context, LLAMA_PROCESS_TYPE_DECODE, batch)
            if rc != 0 {
                llama_memory_clear(memory, false)
                state.cachedTokens = []
                loaded = state
                throw LocalLLMError.decodeFailed(rc)
            }
            offset = chunkEnd
        }

        let sampler = makeSampler(
            vocab: state.vocab,
            temperature: request.temperature,
            repeatPenalty: request.repeatPenalty
        )
        defer { llama_sampler_free(sampler) }

        var generatedTokens: [llama_token] = []
        generatedTokens.reserveCapacity(maxGenTokens)
        var outputBytes: [UInt8] = []
        outputBytes.reserveCapacity(maxGenTokens * 3)
        var currentPos = promptTokens.count

        for _ in 0..<maxGenTokens {
            let nextToken = llama_sampler_sample(sampler, state.context, -1)
            if llama_vocab_is_eog(state.vocab, nextToken) {
                break
            }
            generatedTokens.append(nextToken)
            appendPieceBytes(for: nextToken, vocab: state.vocab, into: &outputBytes)

            if currentPos + 1 >= ctxLimit {
                break
            }
            llama_batch_ext_clear(batch)
            let idx = llama_batch_ext_add_token(batch, 0, nextToken)
            var pos = llama_pos(currentPos)
            _ = llama_batch_ext_set_pos(batch, idx, &pos)
            _ = llama_batch_ext_set_output_logits(batch, idx, true)
            let rc = llama_process(state.context, LLAMA_PROCESS_TYPE_DECODE, batch)
            if rc != 0 {
                llama_memory_clear(memory, false)
                state.cachedTokens = []
                loaded = state
                throw LocalLLMError.decodeFailed(rc)
            }
            currentPos += 1
        }

        // Track every token currently resident in KV cache so the next call reuses the common prefix.
        state.cachedTokens = promptTokens + generatedTokens
        loaded = state

        let text = String(decoding: outputBytes, as: UTF8.self)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LocalLLMError.emptyOutput
        }
        return text
    }

    private func buildPrompt(
        messages: [LocalLLMMessage],
        template: String?,
        enableThinking: Bool
    ) -> String {
        if let template, !template.isEmpty, !template.contains("<|im_start|>") {
            if let formatted = applyBuiltInTemplate(template, messages: messages) {
                return formatted
            }
        }
        let supportsThinking = template?.contains("<think>") ?? false
        let suppressThinking = !enableThinking && (supportsThinking || template == nil)
        return Self.formatChatMLPrompt(messages: messages, enableThinking: !suppressThinking)
    }

    private func applyBuiltInTemplate(_ template: String, messages: [LocalLLMMessage]) -> String? {
        let roleCStrings = messages.map { strdup($0.role) }
        let contentCStrings = messages.map { strdup($0.content) }
        defer {
            roleCStrings.forEach { free($0) }
            contentCStrings.forEach { free($0) }
        }
        var cMessages: [llama_chat_message] = []
        cMessages.reserveCapacity(messages.count)
        for i in 0..<messages.count {
            cMessages.append(llama_chat_message(role: roleCStrings[i], content: contentCStrings[i]))
        }
        let estimated = max(256, messages.reduce(0) { $0 + $1.content.utf8.count } * 2 + 128)
        var buffer = [CChar](repeating: 0, count: estimated)
        let needed = template.withCString { tmplPtr in
            cMessages.withUnsafeBufferPointer { msgBuf in
                llama_chat_apply_template(tmplPtr, msgBuf.baseAddress, msgBuf.count, true, &buffer, Int32(buffer.count))
            }
        }
        guard needed > 0 else { return nil }
        if Int(needed) >= buffer.count {
            buffer = [CChar](repeating: 0, count: Int(needed) + 1)
            let second = template.withCString { tmplPtr in
                cMessages.withUnsafeBufferPointer { msgBuf in
                    llama_chat_apply_template(tmplPtr, msgBuf.baseAddress, msgBuf.count, true, &buffer, Int32(buffer.count))
                }
            }
            guard second > 0 else { return nil }
            let bytes = buffer.prefix(Int(second)).map { UInt8(bitPattern: $0) }
            return String(decoding: bytes, as: UTF8.self)
        }
        let bytes = buffer.prefix(Int(needed)).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func tokenize(_ text: String, vocab: OpaquePointer) throws -> [llama_token] {
        let utf8 = Array(text.utf8)
        return try utf8.withUnsafeBufferPointer { buf in
            let ptr = buf.baseAddress?.withMemoryRebound(to: CChar.self, capacity: utf8.count) { $0 }
            let count = llama_tokenize(vocab, ptr, Int32(utf8.count), nil, 0, true, true)
            let needed = count < 0 ? Int(-count) : Int(count)
            guard needed > 0 else { throw LocalLLMError.tokenizationFailed }
            var tokens = [llama_token](repeating: 0, count: needed)
            let written = llama_tokenize(vocab, ptr, Int32(utf8.count), &tokens, Int32(needed), true, true)
            guard written > 0 else { throw LocalLLMError.tokenizationFailed }
            if Int(written) < tokens.count {
                tokens.removeLast(tokens.count - Int(written))
            }
            return tokens
        }
    }

    private func makeSampler(
        vocab: OpaquePointer,
        temperature: Float,
        repeatPenalty: Float
    ) -> UnsafeMutablePointer<llama_sampler> {
        var params = llama_sampler_chain_default_params()
        params.no_perf = true
        let chain = llama_sampler_chain_init(params)!
        if temperature > 0.001 || repeatPenalty > 1.001 {
            llama_sampler_chain_add(chain, llama_sampler_init_top_k(40))
        }
        if repeatPenalty > 1.001 {
            let nVocab = llama_vocab_n_tokens(vocab)
            llama_sampler_chain_add(chain, llama_sampler_init_penalties(nVocab, 64, repeatPenalty, 0.0, 0.0))
        }
        if temperature <= 0.001 {
            llama_sampler_chain_add(chain, llama_sampler_init_greedy())
        } else {
            llama_sampler_chain_add(chain, llama_sampler_init_top_p(0.95, 1))
            llama_sampler_chain_add(chain, llama_sampler_init_temp(temperature))
            llama_sampler_chain_add(chain, llama_sampler_init_dist(UInt32.random(in: 1...UInt32.max)))
        }
        return chain
    }

    private func appendPieceBytes(for token: llama_token, vocab: OpaquePointer, into output: inout [UInt8]) {
        var buffer = [CChar](repeating: 0, count: 64)
        let n = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        if n > 0 {
            for i in 0..<Int(n) {
                output.append(UInt8(bitPattern: buffer[i]))
            }
        } else if n < 0 {
            let needed = Int(-n)
            var larger = [CChar](repeating: 0, count: needed)
            let n2 = llama_token_to_piece(vocab, token, &larger, Int32(needed), 0, false)
            if n2 > 0 {
                for i in 0..<Int(n2) {
                    output.append(UInt8(bitPattern: larger[i]))
                }
            }
        }
    }

    private func sharedPrefixCount(_ cached: [llama_token], _ incoming: [llama_token]) -> Int {
        // Always leave at least the last prompt token uncached so logits are computed fresh.
        let limit = min(cached.count, max(0, incoming.count - 1))
        var i = 0
        while i < limit && cached[i] == incoming[i] {
            i += 1
        }
        return i
    }
}
