@testable import VoiceInputShared
import XCTest

final class StableStreamingPrefixTests: XCTestCase {
    func testMonotonicGrowthAndTrailingPunctuationStripped() {
        var filter = StableStreamingPrefix()

        // First pass only seeds previousHypothesis, does not emit prematurely.
        XCTAssertNil(filter.ingest("今天天气。"))

        // Second pass confirms "今天天气", stripping trailing "。" from both passes.
        let e1 = filter.ingest("今天天气真不错。")
        XCTAssertEqual(e1, "今天天气")

        // Third pass confirms "今天天气真不错".
        let e2 = filter.ingest("今天天气真不错，我们去吃饭。")
        XCTAssertEqual(e2, "今天天气真不错")
        XCTAssertTrue(e2!.hasPrefix(e1!))

        // Jitter pass inserts a stray comma early -> must NOT delete or jump backwards!
        let jitter = filter.ingest("今天，天气真不错我们去吃饭")
        XCTAssertNil(jitter)
        XCTAssertEqual(filter.committed, "今天天气真不错")

        // Next pass stabilizes -> resumes clean monotonic forward append.
        _ = filter.ingest("今天天气真不错，我们去吃饭吧")
        let e3 = filter.ingest("今天天气真不错，我们去吃饭吧好不好")
        XCTAssertEqual(e3, "今天天气真不错，我们去吃饭吧")
        XCTAssertTrue(e3!.hasPrefix(e2!))
    }

    func testEarlyHomophoneRevisionStillNeverJumpsBackwards() {
        var filter = StableStreamingPrefix()
        XCTAssertNil(filter.ingest("我门今天"))
        XCTAssertEqual(filter.ingest("我门今天去"), "我门今天")

        // Later SenseVoice corrects "我门" -> "我们" while extending the sentence.
        XCTAssertNil(filter.ingest("我们今天去吃午饭"))
        let next = filter.ingest("我们今天去吃午饭吧")
        // Tail aligns at "天", so it appends "去吃午饭" monotonically without deleting "我门".
        XCTAssertEqual(next, "我门今天去吃午饭")
        XCTAssertTrue(next!.hasPrefix("我门今天"))
    }
}
