import AppKit
import Carbon.HIToolbox
import CoreGraphics
import ImageIO
import XCTest

@testable import VoiceInputCore

/// Pure-logic coverage for the ⌃A quick screenshot: selection math, Retina pixel
/// mapping, toolbar placement, naming/PNG output and hotkey modifier matching.
final class QuickScreenshotTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let shanghai = TimeZone(identifier: "Asia/Shanghai")!

    // MARK: - drag normalization

    func testNormalizedRectHandlesEveryDragDirection() {
        let origin = CGPoint(x: 100, y: 100)
        let expected = CGRect(x: 100, y: 100, width: 40, height: 30)
        XCTAssertEqual(ScreenshotGeometry.normalizedRect(from: origin, to: CGPoint(x: 140, y: 130)), expected)
        XCTAssertEqual(ScreenshotGeometry.normalizedRect(from: origin, to: CGPoint(x: 60, y: 70)), CGRect(x: 60, y: 70, width: 40, height: 30))
        XCTAssertEqual(ScreenshotGeometry.normalizedRect(from: CGPoint(x: 140, y: 130), to: origin), expected)
        XCTAssertEqual(ScreenshotGeometry.normalizedRect(from: origin, to: CGPoint(x: 60, y: 130)), CGRect(x: 60, y: 100, width: 40, height: 30))
    }

    func testNormalizedRectOfZeroDragIsEmptyNotNegative() {
        let p = CGPoint(x: 10, y: 20)
        let rect = ScreenshotGeometry.normalizedRect(from: p, to: p)
        XCTAssertEqual(rect, CGRect(x: 10, y: 20, width: 0, height: 0))
        XCTAssertGreaterThanOrEqual(rect.width, 0)
        XCTAssertGreaterThanOrEqual(rect.height, 0)
    }

    // MARK: - clamp / move

    func testClampKeepsAnAlreadyFittingRectUnchanged() {
        let rect = CGRect(x: 10, y: 10, width: 20, height: 30)
        XCTAssertEqual(ScreenshotGeometry.clamp(rect, in: CGRect(x: 0, y: 0, width: 100, height: 100)), rect)
    }

    func testClampPullsOversizedAndOutOfBoundsSelectionBackInside() {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        XCTAssertEqual(ScreenshotGeometry.clamp(CGRect(x: 90, y: 90, width: 50, height: 50), in: bounds), CGRect(x: 50, y: 50, width: 50, height: 50))
        XCTAssertEqual(ScreenshotGeometry.clamp(CGRect(x: -20, y: -20, width: 10, height: 10), in: bounds), CGRect(x: 0, y: 0, width: 10, height: 10))
        // Larger than the screen: capped to the screen.
        XCTAssertEqual(ScreenshotGeometry.clamp(CGRect(x: -50, y: -50, width: 400, height: 400), in: bounds), bounds)
    }

    func testMovePreservesSizeAndStaysOnScreen() {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let rect = CGRect(x: 10, y: 20, width: 50, height: 40)
        XCTAssertEqual(ScreenshotGeometry.move(rect, by: CGSize(width: 7, height: -3), in: bounds), CGRect(x: 17, y: 17, width: 50, height: 40))
        let pushed = ScreenshotGeometry.move(rect, by: CGSize(width: 500, height: 500), in: bounds)
        XCTAssertEqual(pushed.size, rect.size)
        XCTAssertEqual(pushed, CGRect(x: 150, y: 160, width: 50, height: 40))
    }

    // MARK: - handle hit-testing

    func testHandleDetectsCornersEdgesInteriorAndOutside() {
        let rect = CGRect(x: 100, y: 100, width: 200, height: 100)
        let g = ScreenshotGeometry.self
        XCTAssertEqual(g.handle(for: rect, at: CGPoint(x: 100, y: 200), tolerance: 8), .topLeft)
        XCTAssertEqual(g.handle(for: rect, at: CGPoint(x: 300, y: 200), tolerance: 8), .topRight)
        XCTAssertEqual(g.handle(for: rect, at: CGPoint(x: 100, y: 100), tolerance: 8), .bottomLeft)
        XCTAssertEqual(g.handle(for: rect, at: CGPoint(x: 300, y: 100), tolerance: 8), .bottomRight)
        XCTAssertEqual(g.handle(for: rect, at: CGPoint(x: 200, y: 200), tolerance: 8), .top)
        XCTAssertEqual(g.handle(for: rect, at: CGPoint(x: 200, y: 100), tolerance: 8), .bottom)
        XCTAssertEqual(g.handle(for: rect, at: CGPoint(x: 100, y: 150), tolerance: 8), .left)
        XCTAssertEqual(g.handle(for: rect, at: CGPoint(x: 300, y: 150), tolerance: 8), .right)
        XCTAssertEqual(g.handle(for: rect, at: CGPoint(x: 200, y: 150), tolerance: 8), .move)
        XCTAssertEqual(g.handle(for: rect, at: CGPoint(x: 400, y: 150), tolerance: 8), .none)
        XCTAssertEqual(g.handle(for: .zero, at: CGPoint(x: 100, y: 100), tolerance: 8), .none)
    }

    func testResizingByEachHandleMovesTheExpectedEdge() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let rect = CGRect(x: 100, y: 100, width: 200, height: 100)
        XCTAssertEqual(ScreenshotGeometry.resize(rect, by: .right, to: CGPoint(x: 400, y: 999), in: bounds), CGRect(x: 100, y: 100, width: 300, height: 100))
        // Only minX and maxY follow the pointer; the opposite edges stay anchored.
        XCTAssertEqual(ScreenshotGeometry.resize(rect, by: .topLeft, to: CGPoint(x: 60, y: 140), in: bounds), CGRect(x: 60, y: 100, width: 240, height: 40))
        // Dragging the left edge past the right edge flips the rect instead of inverting.
        XCTAssertEqual(ScreenshotGeometry.resize(rect, by: .left, to: CGPoint(x: 350, y: 150), in: bounds), CGRect(x: 300, y: 100, width: 50, height: 100))
        // Collapsing an edge to zero height still yields one usable pixel row.
        let flat = ScreenshotGeometry.resize(rect, by: .bottom, to: CGPoint(x: 200, y: 200), in: bounds)
        XCTAssertEqual(flat.height, ScreenshotGeometry.minSelectionSide)
        XCTAssertEqual(ScreenshotGeometry.resize(rect, by: .move, to: CGPoint(x: 0, y: 0), in: bounds), rect)
    }

    func testResizeClampsToTheScreen() {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let rect = CGRect(x: 100, y: 100, width: 50, height: 50)
        let out = ScreenshotGeometry.resize(rect, by: .right, to: CGPoint(x: 900, y: 100), in: bounds)
        XCTAssertEqual(out.maxX, 200)
        XCTAssertEqual(out.minY, 100)
        XCTAssertEqual(out.height, 50)
    }

    // MARK: - coordinate space conversion

    func testFlippedLocalAndGlobalRoundTrip() {
        // Secondary display stacked above the main one.
        let screenFrame = CGRect(x: 0, y: 1080, width: 1920, height: 1080)
        let global = CGRect(x: 300, y: 1200, width: 640, height: 360)
        let local = ScreenshotGeometry.flippedLocalRect(global, screenFrame: screenFrame)
        XCTAssertEqual(local.origin.x, 300)
        // The selection's top edge sits 600pt below this screen's own top edge.
        XCTAssertEqual(local.origin.y, 2160 - 1560)
        XCTAssertEqual(ScreenshotGeometry.globalRect(fromFlippedLocal: local, screenFrame: screenFrame), global)

        let point = CGPoint(x: 100, y: 2000)
        let flipped = ScreenshotGeometry.flippedLocalPoint(point, screenFrame: screenFrame)
        XCTAssertEqual(flipped, CGPoint(x: 100, y: 160))
        XCTAssertEqual(ScreenshotGeometry.globalPoint(fromFlippedLocal: flipped, screenFrame: screenFrame), point)
    }

    func testPixelsPerPointUsesTheCapturedImageSize() {
        let main = CGRect(x: 0, y: 0, width: 1512, height: 982)
        XCTAssertEqual(ScreenshotGeometry.pixelsPerPoint(screenFrame: main, imageSize: CGSize(width: 3024, height: 1964)), CGSize(width: 2, height: 2))
        // Scaled ("looks like") resolution: non-integer ratio, so backingScale would be wrong.
        let scaled = ScreenshotGeometry.pixelsPerPoint(screenFrame: CGRect(x: 0, y: 0, width: 2000, height: 1250), imageSize: CGSize(width: 3024, height: 1964))
        XCTAssertEqual(scaled.width, 1.512, accuracy: 0.0001)
        // Degenerate input must not produce NaN/0 scaling.
        XCTAssertEqual(ScreenshotGeometry.pixelsPerPoint(screenFrame: .zero, imageSize: .zero), CGSize(width: 1, height: 1))
    }

    func testPixelRectMapsRetinaSelectionTopDown() {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let image = CGSize(width: 3840, height: 2160)
        // AppKit selection: x 100...400, y 200...600 (bottom-up). From the screen top that is 480pt down.
        let selection = CGRect(x: 100, y: 200, width: 300, height: 400)
        XCTAssertEqual(ScreenshotGeometry.pixelRect(selection: selection, screenFrame: screen, imageSize: image), CGRect(x: 200, y: 960, width: 600, height: 800))
    }

    func testPixelRectSnapsFractionalSelectionsToWholePixels() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let image = CGSize(width: 2000, height: 2000)
        let rect = try! XCTUnwrap(ScreenshotGeometry.pixelRect(
            selection: CGRect(x: 100.5, y: 200.25, width: 33.3, height: 44.7),
            screenFrame: screen,
            imageSize: image
        ))
        XCTAssertEqual(rect, CGRect(x: 201, y: 1510, width: 67, height: 90))
        // Integral edges are what keeps the crop from resampling (blur).
        let edges = [rect.minX, rect.minY, rect.maxX, rect.maxY]
        XCTAssertEqual(edges, edges.map { $0.rounded() }, "crop edges must land on pixel borders")
    }

    func testPixelRectHandlesDegenerateAndOffScreenSelections() {
        let screen = CGRect(x: 0, y: 0, width: 100, height: 100)
        let image = CGSize(width: 200, height: 200)
        // A zero-drag has no pixel to crop.
        XCTAssertNil(ScreenshotGeometry.pixelRect(selection: CGRect(x: 10, y: 10, width: 0, height: 12), screenFrame: screen, imageSize: image))
        // A sub-point drag still lands on exactly one pixel column, never zero.
        XCTAssertEqual(ScreenshotGeometry.pixelRect(selection: CGRect(x: 10, y: 10, width: 0.2, height: 0.2), screenFrame: screen, imageSize: image), CGRect(x: 20, y: 179, width: 1, height: 1))
        // Fully above the screen: nothing to crop.
        XCTAssertNil(ScreenshotGeometry.pixelRect(selection: CGRect(x: 10, y: 400, width: 20, height: 20), screenFrame: screen, imageSize: image))
        // Partly off-screen: clamped to the visible pixels.
        XCTAssertEqual(ScreenshotGeometry.pixelRect(selection: CGRect(x: -20, y: -20, width: 40, height: 40), screenFrame: screen, imageSize: image), CGRect(x: 0, y: 160, width: 40, height: 40))
    }

    func testSnappedToPixelsKeepsAtLeastOnePixelPerSide() {
        // Ceil the far edge: a sub-pixel sliver still lands on one whole pixel.
        XCTAssertEqual(ScreenshotGeometry.snappedToPixels(CGRect(x: 0, y: 0, width: 0.4, height: 9), limit: CGSize(width: 10, height: 10)), CGRect(x: 0, y: 0, width: 1, height: 9))
        XCTAssertNil(ScreenshotGeometry.snappedToPixels(CGRect(x: 4, y: 4, width: 0, height: 5), limit: CGSize(width: 10, height: 10)))
        XCTAssertNil(ScreenshotGeometry.snappedToPixels(CGRect(x: 20, y: 0, width: 5, height: 5), limit: CGSize(width: 10, height: 10)))
        XCTAssertEqual(ScreenshotGeometry.snappedToPixels(CGRect(x: 5, y: 5, width: 100, height: 100), limit: CGSize(width: 10, height: 10)), CGRect(x: 5, y: 5, width: 5, height: 5))
    }

    // MARK: - toolbar placement

    func testToolbarSitsBelowTheSelectionWhenThereIsRoom() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let rect = ScreenshotGeometry.toolbarRect(selection: CGRect(x: 100, y: 800, width: 300, height: 150), size: CGSize(width: 200, height: 40), bounds: bounds)
        XCTAssertEqual(rect, CGRect(x: 150, y: 752, width: 200, height: 40))
        XCTAssertLessThan(rect.maxY, 800, "toolbar must not overlap the selection")
    }

    func testToolbarFlipsAboveASelectionTouchingTheBottomEdge() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let rect = ScreenshotGeometry.toolbarRect(selection: CGRect(x: 100, y: 20, width: 300, height: 150), size: CGSize(width: 200, height: 40), bounds: bounds)
        XCTAssertEqual(rect, CGRect(x: 150, y: 178, width: 200, height: 40))
        XCTAssertGreaterThan(rect.minY, 170, "toolbar sits above the selection")
    }

    func testToolbarStaysInsideTheScreenOnBothAxes() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let size = CGSize(width: 200, height: 40)
        let right = ScreenshotGeometry.toolbarRect(selection: CGRect(x: 900, y: 500, width: 90, height: 100), size: size, bounds: bounds)
        XCTAssertEqual(right.maxX, 992)
        XCTAssertGreaterThanOrEqual(right.minX, 8)

        // Selection on a secondary display whose frame does not start at the origin.
        let second = CGRect(x: 1920, y: 0, width: 2560, height: 1440)
        let onSecond = ScreenshotGeometry.toolbarRect(selection: CGRect(x: 1930, y: 10, width: 100, height: 100), size: size, bounds: second)
        XCTAssertTrue(second.contains(onSecond), "toolbar stays on the screen holding the selection")
        XCTAssertGreaterThanOrEqual(onSecond.minX, second.minX + 8)

        // Pathological: a toolbar wider than the screen still pins to the margin instead
        // of drifting off-screen.
        let tiny = ScreenshotGeometry.toolbarRect(selection: CGRect(x: 0, y: 0, width: 20, height: 20), size: CGSize(width: 500, height: 40), bounds: CGRect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertEqual(tiny, CGRect(x: 8, y: 28, width: 500, height: 40))
    }

    func testSizeTextReportsPixelDimensions() {
        XCTAssertEqual(ScreenshotGeometry.sizeText(pixelRect: CGRect(x: 0, y: 0, width: 1920, height: 1080)), "1920 × 1080")
        XCTAssertEqual(ScreenshotGeometry.sizeText(pixelRect: CGRect(x: 0, y: 0, width: 600.0, height: 800.0)), "600 × 800")
        XCTAssertEqual(ScreenshotGeometry.sizeText(pixelRect: nil), "")
    }

    // MARK: - hotkey modifier matching

    func testControlAConstants() {
        XCTAssertEqual(ScreenshotHotkey.keyCode, 0, "kVK_ANSI_A")
        XCTAssertEqual(ScreenshotHotkey.nibKeyCode, 0)
        XCTAssertEqual(ScreenshotHotkey.carbonModifiers, UInt32(controlKey))
        XCTAssertEqual(ScreenshotHotkey.carbonModifiers, 4096, "Carbon controlKey is bit 12")
    }

    func testMatchesControlAOnlyForBareControl() {
        func match(_ flags: NSEvent.ModifierFlags, key: UInt16 = ScreenshotHotkey.nibKeyCode) -> Bool {
            ScreenshotHotkey.matchesControlA(keyCode: key, modifiers: flags)
        }
        XCTAssertTrue(match([.control]))
        XCTAssertTrue(match([.control, .capsLock]))
        // Device-dependent bits (left/right key, pressed-flag) must not block the hotkey.
        XCTAssertTrue(match(NSEvent.ModifierFlags(rawValue: UInt(NSEvent.ModifierFlags.control.rawValue) | 0x0000_0100)))
        XCTAssertFalse(match([]), "plain A is typing")
        XCTAssertFalse(match([.command]), "plain Cmd+A is Select All")
        XCTAssertFalse(match([.control, .shift]))
        XCTAssertFalse(match([.control, .option]))
        XCTAssertFalse(match([.control, .command]))
        XCTAssertFalse(match([.control, .function]))
        XCTAssertFalse(match([.control], key: 1), "⌃S is not the screenshot key")
    }

    // MARK: - naming and destinations

    func testFileNameUsesLocalTimestamp() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let date = calendar.date(from: DateComponents(year: 2026, month: 1, day: 2, hour: 3, minute: 4, second: 5))!
        XCTAssertEqual(ScreenshotNaming.fileName(date: date, timeZone: utc, calendar: calendar), "Screenshot-20260102-030405.png")
    }

    func testFileNameZeroPadsAndHonorsTimeZone() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let late = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 59, second: 59))!
        XCTAssertEqual(ScreenshotNaming.fileName(date: late, timeZone: utc, calendar: calendar), "Screenshot-20261231-235959.png")
        // Same instant, east of UTC: the stamp follows the user's clock, not UTC.
        XCTAssertEqual(ScreenshotNaming.fileName(date: late, timeZone: shanghai, calendar: calendar), "Screenshot-20270101-075959.png")
    }

    func testUniqueURLSkipsExistingSequenceNumbers() {
        let url = URL(fileURLWithPath: "/tmp/Screenshot-20260102-030405.png")
        XCTAssertEqual(ScreenshotNaming.uniqueURL(url, exists: { _ in false }), url)
        var taken: Set<String> = [url.path]
        let first = ScreenshotNaming.uniqueURL(url, exists: { taken.contains($0.path) })
        XCTAssertEqual(first.lastPathComponent, "Screenshot-20260102-030405-1.png")
        taken.insert(first.path)
        let second = ScreenshotNaming.uniqueURL(url, exists: { taken.contains($0.path) })
        XCTAssertEqual(second.lastPathComponent, "Screenshot-20260102-030405-2.png")
        XCTAssertEqual(second.deletingLastPathComponent(), url.deletingLastPathComponent())
    }

    func testDisplayPathAbbreviatesHome() {
        let url = URL(fileURLWithPath: "/Users/scott/Desktop/Screenshot-20260102-030405.png")
        XCTAssertEqual(ScreenshotNaming.displayPath(url, home: "/Users/scott"), "~/Desktop/Screenshot-20260102-030405.png")
        XCTAssertEqual(ScreenshotNaming.displayPath(url, home: "/Users/scott/"), "~/Desktop/Screenshot-20260102-030405.png")
        XCTAssertEqual(ScreenshotNaming.displayPath(URL(fileURLWithPath: "/tmp/x.png"), home: "/Users/scott"), "/tmp/x.png")
    }

    func testSaveDirectoryIsExistingAndWritableish() {
        let dir = ScreenshotDestination.directory()
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path))
        XCTAssertTrue(dir.path.hasPrefix(NSHomeDirectory()))
    }

    // MARK: - PNG output

    func testPNGDataHasSignatureAndRoundTripsThroughDisk() throws {
        let image = twoToneImage(width: 120, height: 60)
        guard let data = ScreenshotPNG.data(from: image) else { return XCTFail("PNG encode failed") }
        XCTAssertGreaterThan(data.count, 60)
        XCTAssertEqual(Array(data.prefix(4)), [0x89, 0x50, 0x4E, 0x47])

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("quick-screenshot-test-\(UUID().uuidString)")
            .appendingPathExtension("png")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(ScreenshotPNG.write(image, to: url))
        let decoded = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let pixel = try XCTUnwrap(CGImageSourceCreateImageAtIndex(decoded, 0, nil))
        XCTAssertEqual(pixel.width, 120)
        XCTAssertEqual(pixel.height, 60)
    }

    func testCropRejectsRectsOutsideTheImage() {
        let image = twoToneImage(width: 100, height: 100)
        XCTAssertNotNil(ScreenshotPNG.crop(image, to: CGRect(x: 0, y: 0, width: 100, height: 100)))
        XCTAssertNil(ScreenshotPNG.crop(image, to: CGRect(x: 90, y: 0, width: 20, height: 20)))
        XCTAssertNil(ScreenshotPNG.crop(image, to: CGRect(x: -1, y: 0, width: 10, height: 10)))
        XCTAssertNil(ScreenshotPNG.crop(image, to: CGRect(x: 0, y: 0, width: 0, height: 10)))
    }

    /// End-to-end: a selection at the visual top of a Retina screen must crop the top
    /// pixels of the captured image — this is what "不模糊、不错位" means in practice.
    func testSelectionCropsThePixelsTheUserActuallySees() throws {
        let screen = CGRect(x: 0, y: 0, width: 200, height: 100)
        let captured = twoToneImage(width: 400, height: 200) // 2× backing, red on top
        for (label, selection, expectRed) in [
            ("top of screen", CGRect(x: 20, y: 80, width: 40, height: 20), true),
            ("bottom of screen", CGRect(x: 20, y: 0, width: 40, height: 20), false),
        ] {
            let pixels = try XCTUnwrap(
                ScreenshotGeometry.pixelRect(selection: selection, screenFrame: screen, imageSize: CGSize(width: 400, height: 200)),
                label
            )
            XCTAssertEqual(pixels.size, CGSize(width: 80, height: 40), label)
            let crop = try XCTUnwrap(ScreenshotPNG.crop(captured, to: pixels), label)
            let color = try XCTUnwrap(pixelColor(of: crop, x: 40, y: 20), label)
            XCTAssertEqual(color.red > 200, expectRed, "\(label): got \(color)")
            XCTAssertEqual(color.blue > 200, !expectRed, "\(label): got \(color)")
        }
    }

    /// Same check for a display stacked above the primary one, where the global origin
    /// is offset by the primary screen's height.
    func testSelectionOnSecondaryDisplayMapsToThatDisplayOnly() throws {
        let screen = CGRect(x: 0, y: 1080, width: 1920, height: 1080)
        let captured = twoToneImage(width: 3840, height: 2160)
        let selection = CGRect(x: 100, y: 2140, width: 100, height: 20)
        let pixels = try XCTUnwrap(ScreenshotGeometry.pixelRect(selection: selection, screenFrame: screen, imageSize: CGSize(width: 3840, height: 2160)))
        XCTAssertEqual(pixels, CGRect(x: 200, y: 0, width: 200, height: 40))
        let crop = try XCTUnwrap(ScreenshotPNG.crop(captured, to: pixels))
        let color = try XCTUnwrap(pixelColor(of: crop, x: 100, y: 20))
        XCTAssertGreaterThan(color.red, 200)
    }

    func testDrawUprightInFlippedContextKeepsTopRowAtTop() throws {
        let source = twoToneImage(width: 20, height: 20)
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: 20,
            height: 20,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        // Simulate AppKit's isFlipped == true view coordinate transform.
        ctx.translateBy(x: 0, y: 20)
        ctx.scaleBy(x: 1, y: -1)
        ScreenshotPNG.drawUprightInFlippedContext(source, in: CGRect(x: 0, y: 0, width: 20, height: 20), on: ctx)
        let rendered = try XCTUnwrap(ctx.makeImage())
        let top = try XCTUnwrap(pixelColor(of: rendered, x: 10, y: 2))
        let bottom = try XCTUnwrap(pixelColor(of: rendered, x: 10, y: 17))
        XCTAssertGreaterThan(top.red, 200)
        XCTAssertLessThan(top.blue, 50)
        XCTAssertGreaterThan(bottom.blue, 200)
        XCTAssertLessThan(bottom.red, 50)
    }

    // MARK: - Native Vision OCR

    func testOCRAssembleLinesSortsTopToBottomAndMergesSameVisualRow() {
        let blocks = [
            // Bottom row (lower midY)
            OCRTextBlock(text: "第二行内容", boundingBox: CGRect(x: 0.10, y: 0.20, width: 0.40, height: 0.08)),
            // Top row right column
            OCRTextBlock(text: "2026", boundingBox: CGRect(x: 0.55, y: 0.71, width: 0.20, height: 0.08)),
            // Top row left column (slightly different y within same line tolerance)
            OCRTextBlock(text: "标题", boundingBox: CGRect(x: 0.10, y: 0.70, width: 0.25, height: 0.08)),
            // Blank noise ignored
            OCRTextBlock(text: "   ", boundingBox: CGRect(x: 0.10, y: 0.50, width: 0.10, height: 0.05)),
        ]
        XCTAssertEqual(ScreenshotOCR.assembleLines(from: blocks), "标题 2026\n第二行内容")
    }

    func testNativeVisionOCRRecognizesRenderedTextImage() throws {
        let image = try renderTextImage(lines: ["Hello OCR 2026", "语音输入测试"])
        let recognized = try ScreenshotOCR.recognizeText(in: image)
        XCTAssertTrue(recognized.contains("Hello"), "got: \(recognized)")
        XCTAssertTrue(recognized.contains("2026"), "got: \(recognized)")
        XCTAssertTrue(recognized.contains("语音"), "got: \(recognized)")
    }

    // MARK: - helpers

    private func renderTextImage(lines: [String]) throws -> CGImage {
        let width = 640
        let height = 220
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 42, weight: .semibold),
            .foregroundColor: NSColor.black,
        ]
        for (idx, line) in lines.enumerated() {
            let y = CGFloat(height - 76 - idx * 72)
            (line as NSString).draw(at: NSPoint(x: 32, y: y), withAttributes: attrs)
        }
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(rep.cgImage)
    }

    /// Image whose visually upper half is red and lower half blue.
    private func twoToneImage(width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let half = CGFloat(height) / 2
        let full = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(full)
        // The context origin is bottom-left, so filling the upper half of the context
        // paints the image's top rows — the rows `cropping(to: y: 0)` returns.
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: half, width: CGFloat(width), height: half))
        return context.makeImage()!
    }

    /// Color of one pixel, `y` counted from the image's top row (CGImage space).
    private func pixelColor(of image: CGImage, x: Int, y: Int) -> (red: Int, green: Int, blue: Int)? {
        let bytesPerRow = image.width * 4
        var buffer = [UInt8](repeating: 0, count: bytesPerRow * image.height)
        guard let context = CGContext(
            data: &buffer,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
        // CGBitmapContext backing memory is stored top-row first (row 0 = visual top).
        let index = y * bytesPerRow + x * 4
        guard index >= 0, index + 2 < buffer.count else { return nil }
        return (Int(buffer[index]), Int(buffer[index + 1]), Int(buffer[index + 2]))
    }
}
