import Foundation
import XCTest
@testable import VoiceInputCore

final class LocalBridgeServerTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-bridge-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testHealthAuthAndLongPollEventFlow() async throws {
        final class SessionBox: @unchecked Sendable {
            var current: String?
            var audioSource: String?
            var receivedSamples: [Float] = []
        }
        let discoveryURL = tempDir.appendingPathComponent("bridge.json")
        let server = LocalBridgeServer(discoveryURL: discoveryURL)
        let sessionBox = SessionBox()

        let handlers = LocalBridgeHandlers(
            health: {
                BridgeHealthSnapshot(
                    pid: ProcessInfo.processInfo.processIdentifier,
                    phase: sessionBox.current == nil ? "idle" : "listening",
                    statusLine: sessionBox.current == nil ? "空闲" : "等待输入",
                    modelReady: true,
                    modelPath: "/tmp/sensevoice.gguf",
                    backendName: "Metal",
                    micGranted: true,
                    activeSessionId: sessionBox.current,
                    currentInputLabel: "系统默认",
                    selectedInputUID: "",
                    inputDevices: [BridgeInputDevice(uid: "mic-1", name: "Built-in Mic", isDefault: true)],
                    autoPolish: true,
                    polisherConfigured: true
                )
            },
            startDictation: { _, audioSource in
                let sid = "sess-1"
                sessionBox.current = sid
                sessionBox.audioSource = audioSource
                let seq = await server.broker.beginSession(sid, phase: "listening", statusLine: "等待输入")
                return BridgeStartResult(ok: true, sessionId: sid, seq: seq)
            },
            pushAudio: { sid, samples in
                guard sessionBox.current == sid else { return BridgeActionResult(ok: false, error: "bad session") }
                sessionBox.receivedSamples.append(contentsOf: samples)
                return BridgeActionResult(ok: true)
            },
            stopDictation: { sid in
                if sessionBox.current == sid {
                    sessionBox.current = nil
                    await server.broker.endSession(sid, reason: "user")
                }
                return BridgeActionResult(ok: true)
            },
            cancelDictation: { sid in
                if sessionBox.current == sid {
                    sessionBox.current = nil
                    await server.broker.endSession(sid, reason: "cancelled")
                }
                return BridgeActionResult(ok: true)
            },
            setDevice: { _ in BridgeActionResult(ok: true) },
            openSettings: { BridgeActionResult(ok: true) }
        )

        try server.start(handlers: handlers)
        defer { server.stop() }

        let discoveryData = try Data(contentsOf: discoveryURL)
        let discovery = try JSONDecoder().decode(BridgeDiscoveryInfo.self, from: discoveryData)
        XCTAssertGreaterThan(discovery.port, 0)
        XCTAssertEqual(discovery.token, server.authToken)
        XCTAssertEqual(discovery.pid, ProcessInfo.processInfo.processIdentifier)

        let attrs = try FileManager.default.attributesOfItem(atPath: discoveryURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o600)

        let baseURL = URL(string: "http://127.0.0.1:\(discovery.port)")!

        // 1. Unauthorized request must be rejected with 401.
        let (_, unauthResp) = try await URLSession.shared.data(from: baseURL.appendingPathComponent("v1/health"))
        XCTAssertEqual((unauthResp as? HTTPURLResponse)?.statusCode, 401)

        // 2. Authorized health check succeeds.
        var healthReq = URLRequest(url: baseURL.appendingPathComponent("v1/health"))
        healthReq.setValue("Bearer \(discovery.token)", forHTTPHeaderField: "Authorization")
        let (healthData, healthResp) = try await URLSession.shared.data(for: healthReq)
        XCTAssertEqual((healthResp as? HTTPURLResponse)?.statusCode, 200)
        let health = try JSONDecoder().decode(BridgeHealthSnapshot.self, from: healthData)
        XCTAssertTrue(health.ok)
        XCTAssertTrue(health.modelReady)
        XCTAssertEqual(health.backendName, "Metal")

        // 3. Start dictation session in client-audio mode.
        var startReq = URLRequest(url: baseURL.appendingPathComponent("v1/dictation/start"))
        startReq.httpMethod = "POST"
        startReq.setValue("Bearer \(discovery.token)", forHTTPHeaderField: "Authorization")
        startReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        startReq.httpBody = Data("{\"clientId\":\"test\",\"audioSource\":\"client\"}".utf8)
        let (startData, startResp) = try await URLSession.shared.data(for: startReq)
        XCTAssertEqual((startResp as? HTTPURLResponse)?.statusCode, 200)
        let started = try JSONDecoder().decode(BridgeStartResult.self, from: startData)
        XCTAssertTrue(started.ok)
        XCTAssertEqual(sessionBox.audioSource, "client")
        let sid = try XCTUnwrap(started.sessionId)
        let initialSeq = try XCTUnwrap(started.seq)

        // 3b. Push 16kHz PCM16 LE samples.
        let pcmBytes = Data([0x00, 0x40, 0x00, 0xC0]) // +16384 (+0.5), -16384 (-0.5)
        var audioReq = URLRequest(url: baseURL.appendingPathComponent("v1/dictation/audio"))
        audioReq.httpMethod = "POST"
        audioReq.setValue("Bearer \(discovery.token)", forHTTPHeaderField: "Authorization")
        audioReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        audioReq.httpBody = Data("{\"sessionId\":\"\(sid)\",\"pcm16Base64\":\"\(pcmBytes.base64EncodedString())\"}".utf8)
        let (_, audioResp) = try await URLSession.shared.data(for: audioReq)
        XCTAssertEqual((audioResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(sessionBox.receivedSamples.count, 2)
        XCTAssertEqual(sessionBox.receivedSamples[0], 0.5, accuracy: 0.001)
        XCTAssertEqual(sessionBox.receivedSamples[1], -0.5, accuracy: 0.001)

        // 4. Long-poll wakes immediately when an utterance arrives.
        let pollTask = Task { () -> BridgePollResponse in
            var pollReq = URLRequest(url: URL(string: "http://127.0.0.1:\(discovery.port)/v1/events?sessionId=\(sid)&after=\(initialSeq)&waitMs=5000")!)
            pollReq.setValue("Bearer \(discovery.token)", forHTTPHeaderField: "Authorization")
            let (data, resp) = try await URLSession.shared.data(for: pollReq)
            XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(BridgePollResponse.self, from: data)
        }

        try await Task.sleep(nanoseconds: 80_000_000)
        await server.broker.emitUtterance(
            sessionId: sid,
            utteranceId: "u-1",
            stage: "partial",
            text: "你好",
            glue: "",
            rawASR: "你好",
            usedLLM: false
        )

        let poll1 = try await pollTask.value
        XCTAssertTrue(poll1.ok)
        XCTAssertTrue(poll1.active)
        XCTAssertEqual(poll1.events.count, 1)
        XCTAssertEqual(poll1.events[0].type, "utterance")
        XCTAssertEqual(poll1.events[0].utteranceId, "u-1")
        XCTAssertEqual(poll1.events[0].stage, "partial")
        XCTAssertEqual(poll1.events[0].text, "你好")

        // 5. Stop dictation emits stopped event and clears active flag.
        var stopReq = URLRequest(url: baseURL.appendingPathComponent("v1/dictation/stop"))
        stopReq.httpMethod = "POST"
        stopReq.setValue("Bearer \(discovery.token)", forHTTPHeaderField: "Authorization")
        stopReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        stopReq.httpBody = Data("{\"sessionId\":\"\(sid)\"}".utf8)
        let (_, stopResp) = try await URLSession.shared.data(for: stopReq)
        XCTAssertEqual((stopResp as? HTTPURLResponse)?.statusCode, 200)

        var poll2Req = URLRequest(url: URL(string: "http://127.0.0.1:\(discovery.port)/v1/events?sessionId=\(sid)&after=\(poll1.seq)&waitMs=1000")!)
        poll2Req.setValue("Bearer \(discovery.token)", forHTTPHeaderField: "Authorization")
        let (poll2Data, _) = try await URLSession.shared.data(for: poll2Req)
        let poll2 = try JSONDecoder().decode(BridgePollResponse.self, from: poll2Data)
        XCTAssertFalse(poll2.active)
        XCTAssertEqual(poll2.events.last?.type, "stopped")
        XCTAssertEqual(poll2.events.last?.reason, "user")

        // 6. Stopping server removes owned discovery file.
        server.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: discoveryURL.path))
    }
}
