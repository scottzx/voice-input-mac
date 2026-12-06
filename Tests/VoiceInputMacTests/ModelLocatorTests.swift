import XCTest
@testable import VoiceInputCore

final class ModelLocatorTests: XCTestCase {
    func testFindsEnvOverride() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = dir.appendingPathComponent("SenseVoiceSmall-Q8_0.gguf")
        try Data(repeating: 1, count: 2_000_000).write(to: model)
        let found = ModelLocator.locate(env: ["VOICE_INPUT_MODEL": model.path], home: dir)
        XCTAssertEqual(found?.path, model.path)
    }

    func testRejectsTinyPlaceholder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = dir.appendingPathComponent("SenseVoiceSmall-Q8_0.gguf")
        try Data("placeholder\n".utf8).write(to: model)
        XCTAssertFalse(ModelLocator.isUsableModel(model))
        let found = ModelLocator.locate(env: ["VOICE_INPUT_MODEL": model.path], home: dir)
        XCTAssertNil(found)
    }

    func testUserOverrideWins() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let bundled = dir.appendingPathComponent("bundled")
        let customDir = dir.appendingPathComponent("custom")
        try FileManager.default.createDirectory(at: bundled, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: customDir, withIntermediateDirectories: true)
        let bundledModel = bundled.appendingPathComponent("SenseVoiceSmall-Q8_0.gguf")
        let customModel = customDir.appendingPathComponent("Other-Q8_0.gguf")
        try Data(repeating: 1, count: 2_000_000).write(to: bundledModel)
        try Data(repeating: 2, count: 2_000_000).write(to: customModel)
        let found = ModelLocator.locate(env: [:], home: dir, extraRoots: [bundled], userOverride: customModel)
        XCTAssertEqual(found?.path, customModel.path)
    }

    func testUnusableOverrideFallsBackToBundled() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let bundled = dir.appendingPathComponent("bundled")
        try FileManager.default.createDirectory(at: bundled, withIntermediateDirectories: true)
        let bundledModel = bundled.appendingPathComponent("SenseVoiceSmall-Q8_0.gguf")
        let broken = dir.appendingPathComponent("broken.gguf")
        try Data(repeating: 1, count: 2_000_000).write(to: bundledModel)
        try Data("placeholder\n".utf8).write(to: broken)
        let found = ModelLocator.locate(env: [:], home: dir, extraRoots: [bundled], userOverride: broken)
        XCTAssertEqual(found?.path, bundledModel.path)
    }

    func testFindsSharedTranscribeModels() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sharedDir = dir.appendingPathComponent(".transcribe_models")
        try FileManager.default.createDirectory(at: sharedDir, withIntermediateDirectories: true)
        let sharedModel = sharedDir.appendingPathComponent("SenseVoiceSmall-Q8_0.gguf")
        try Data(repeating: 1, count: 2_000_000).write(to: sharedModel)
        let found = ModelLocator.locate(env: [:], home: dir)
        XCTAssertEqual(found?.path, sharedModel.path)
    }

    func testExtraRootsWinOverSharedModels() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let bundled = dir.appendingPathComponent("appModels")
        let shared = dir.appendingPathComponent(".transcribe_models")
        try FileManager.default.createDirectory(at: bundled, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        let bundledModel = bundled.appendingPathComponent("SenseVoiceSmall-Q8_0.gguf")
        let sharedModel = shared.appendingPathComponent("SenseVoiceSmall-Q8_0.gguf")
        try Data(repeating: 1, count: 2_000_000).write(to: bundledModel)
        try Data(repeating: 2, count: 2_000_000).write(to: sharedModel)
        let found = ModelLocator.locate(env: [:], home: dir, extraRoots: [bundled])
        XCTAssertEqual(found?.path, bundledModel.path)
    }

    func testTranscribeCppEnvRootIsSearched() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let models = dir.appendingPathComponent("models")
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        let model = models.appendingPathComponent("SenseVoiceSmall-Q8_0.gguf")
        try Data(repeating: 1, count: 2_000_000).write(to: model)
        let found = ModelLocator.locate(env: ["TRANSCRIBE_CPP": dir.path], home: dir)
        XCTAssertEqual(found?.path, model.path)
    }

    func testEmptyTranscribeCppEnvFallsBackToSharedModel() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let shared = dir.appendingPathComponent(".transcribe_models")
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        let sharedModel = shared.appendingPathComponent("SenseVoiceSmall-Q8_0.gguf")
        try Data(repeating: 1, count: 2_000_000).write(to: sharedModel)
        let found = ModelLocator.locate(env: ["TRANSCRIBE_CPP": ""], home: dir)
        XCTAssertEqual(found?.path, sharedModel.path)
    }

    func testDefaultTranscribeRootsFollowWorkspaceRelayout() throws {
        let home = URL(fileURLWithPath: "/Users/tester")
        let roots = ModelLocator.defaultTranscribeRoots(home: home).map(\.path)
        XCTAssertEqual(roots.count, 4)
        XCTAssertTrue(roots.contains { $0.hasSuffix("/vendor/transcribe.cpp") }, "\(roots)")
        // 仓库搬家后指向 1agents/_archive/1agents_app 的相对候选
        XCTAssertTrue(
            roots.contains { !$0.hasPrefix(home.path) && $0.hasSuffix("_archive/1agents_app/reference_repo/transcribe.cpp") },
            "\(roots)"
        )
        XCTAssertTrue(
            roots.contains {
                $0.hasPrefix(home.path)
                    && $0.hasSuffix("/Documents/01-开发项目/1agents/_archive/1agents_app/reference_repo/transcribe.cpp")
            },
            "\(roots)"
        )
        XCTAssertTrue(
            roots.contains { $0.hasSuffix("/Documents/01-开发项目/一芥产品/voice_type/transcribe.cpp") },
            "\(roots)"
        )
        // 搬家前的旧路径不再作为候选
        XCTAssertFalse(roots.contains { $0.contains("1agents/1agents_app/reference_repo") }, "\(roots)")
    }
}
