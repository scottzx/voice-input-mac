import AppKit
import Carbon.HIToolbox
import VoiceInputCore

/// Live ⌃A capture session: a dim frozen frame of every screen, a region the user drags,
/// resizes and moves, plus a floating toolbar bound to ⏎/⌘C/C, O/⌘O, S/⌘S, ⇧⌘S and Esc.
/// All coordinate math lives in `ScreenshotGeometry`; this file is presentation only.
@MainActor
final class ScreenshotSession {
    /// Region in AppKit global coordinates. Nil until a drag produces a region.
    var selection: CGRect? {
        didSet {
            guard selection != oldValue else { return }
            views.forEach { $0.refresh() }
        }
    }
    /// True once the drag is released: shows the toolbar and enables move/resize.
    var editing = false {
        didSet { views.forEach { $0.refresh() } }
    }

    var onMessage: (@MainActor (String, Bool) -> Void)?
    var onFinished: (@MainActor () -> Void)?

    /// Under this a drag is a stray click, and there is nothing worth cropping.
    static let minDragPoints: CGFloat = 2

    private let shots: [ScreenShot]
    private var windows: [OverlayWindow] = []
    private var views: [SelectionView] = []
    private var finished = false

    init(shots: [ScreenShot]) {
        self.shots = shots
    }

    func present() {
        for shot in shots {
            let window = OverlayWindow(
                contentRect: shot.frame,
                styleMask: .borderless,
                backing: .buffered,
                defer: false
            )
            window.level = .screenSaver
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.isReleasedWhenClosed = false
            window.acceptsMouseMovedEvents = true
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let view = SelectionView(frame: NSRect(origin: .zero, size: shot.frame.size), session: self, shot: shot)
            window.contentView = view
            window.orderFrontRegardless()
            windows.append(window)
            views.append(view)
        }
        NSApp.activate(ignoringOtherApps: true)
        // Key window = the screen under the pointer, so Esc/⏎ land where the user is looking.
        let mouse = NSEvent.mouseLocation
        guard let target = views.first(where: { $0.window?.frame.contains(mouse) ?? false }) ?? views.first else {
            return
        }
        target.window?.makeKeyAndOrderFront(nil)
        target.window?.makeFirstResponder(target)
    }

    func cancel() {
        finish()
    }

    func copyToClipboard() {
        guard let image = croppedImage() else {
            onMessage?("没有可复制的选区", true)
            finish()
            return
        }
        let copied = ScreenshotClipboard.copy(image)
        onMessage?(copied ? "已复制截图到剪贴板" : "剪贴板写入失败", !copied)
        finish()
    }

    func ocrToClipboard() {
        guard let image = croppedImage() else {
            onMessage?("没有可识别的选区", true)
            finish()
            return
        }
        let report = onMessage
        report?("正在识别文字…", false)
        finish()
        Task.detached(priority: .userInitiated) {
            do {
                let text = try ScreenshotOCR.recognizeText(in: image)
                await MainActor.run {
                    guard !text.isEmpty else {
                        report?("未识别到文字", true)
                        return
                    }
                    let copied = ScreenshotClipboard.copyText(text)
                    if copied {
                        report?("已识别并复制 \(text.count) 字", false)
                    } else {
                        report?("剪贴板写入失败", true)
                    }
                }
            } catch {
                await MainActor.run {
                    report?("文字识别失败：\(error.localizedDescription)", true)
                }
            }
        }
    }

    func save(showingPanel: Bool) {
        guard let image = croppedImage() else {
            onMessage?("没有可保存的选区", true)
            finish()
            return
        }
        finish()
        if showingPanel {
            promptAndWrite(image)
        } else {
            quickWrite(image)
        }
    }

    /// Pixel rect of a selection inside its own display's capture.
    func pixelRect(for rect: CGRect) -> CGRect? {
        guard let shot = shot(for: rect) else { return nil }
        return ScreenshotGeometry.pixelRect(
            selection: rect,
            screenFrame: shot.frame,
            imageSize: CGSize(width: shot.image.width, height: shot.image.height)
        )
    }

    func croppedImage() -> CGImage? {
        guard let selection, let shot = shot(for: selection),
              let pixels = pixelRect(for: selection) else {
            return nil
        }
        return ScreenshotPNG.crop(shot.image, to: pixels)
    }

    /// The display holding most of the region — the only one whose pixels are valid.
    private func shot(for rect: CGRect) -> ScreenShot? {
        shots.max { overlap($0.frame, rect) < overlap($1.frame, rect) }
    }

    private func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let box = a.intersection(b)
        return box.isNull ? 0 : box.width * box.height
    }

    private func quickWrite(_ image: CGImage) {
        let url = ScreenshotNaming.uniqueURL(
            ScreenshotDestination.directory().appendingPathComponent(ScreenshotNaming.fileName(date: Date()))
        )
        guard ScreenshotPNG.write(image, to: url) else {
            onMessage?("保存失败：\(ScreenshotNaming.displayPath(url))", true)
            return
        }
        onMessage?("已保存到 \(ScreenshotNaming.displayPath(url))", false)
    }

    private func promptAndWrite(_ image: CGImage) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ScreenshotNaming.fileName(date: Date())
        panel.directoryURL = ScreenshotDestination.directory()
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard ScreenshotPNG.write(image, to: url) else {
            onMessage?("写入失败：\(url.path)", true)
            return
        }
        onMessage?("已保存到 \(ScreenshotNaming.displayPath(url))", false)
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        let closing = windows
        windows.removeAll()
        views.removeAll()
        closing.forEach { $0.orderOut(nil) }
        onFinished?()
        // Drop the views on the next tick: the current mouse/key event is still unwinding
        // through them, and releasing them here would deallocate a view mid-handler.
        Task { @MainActor in
            closing.forEach { $0.contentView = nil }
        }
    }
}

/// Borderless windows are not key by default; the overlay needs key status for Esc/⏎.
@MainActor
final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

/// One screen's slice of the session: dim mask, crosshair, region, handles, toolbar.
@MainActor
final class SelectionView: NSView {
    private let session: ScreenshotSession
    private let shot: ScreenShot

    private enum Drag {
        case none
        case selecting(from: CGPoint)
        case moving(anchor: CGRect, from: CGPoint)
        case resizing(handle: SelectionHandle, anchor: CGRect)
    }

    private enum Key {
        static let escape = UInt16(kVK_Escape)
        static let returnKey = UInt16(kVK_Return)
        static let keypadEnter = UInt16(kVK_ANSI_KeypadEnter)
        static let c = UInt16(kVK_ANSI_C)
        static let o = UInt16(kVK_ANSI_O)
        static let s = UInt16(kVK_ANSI_S)
    }

    private var drag: Drag = .none
    private var pointer: CGPoint?
    private var cursor: NSCursor?
    private var toolbarSize = CGSize(width: 300, height: 34)
    private lazy var toolbar: NSView = buildToolbar()

    private static let barHeight: CGFloat = 34
    private static let buttonHeight: CGFloat = 22
    private static let buttonGap: CGFloat = 6

    init(frame: NSRect, session: ScreenshotSession, shot: ScreenShot) {
        self.session = session
        self.shot = shot
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Top-left origin for selection geometry; `CGImage` draws go through `drawUprightInFlippedContext`.
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func refresh() {
        needsDisplay = true
        layoutToolbar()
    }

    // MARK: - drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let imageRect = NSRect(origin: .zero, size: bounds.size)
        // Freeze the desktop, dim it, then punch the region back to full brightness.
        ScreenshotPNG.drawUprightInFlippedContext(shot.image, in: imageRect, on: ctx)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.45).cgColor)
        ctx.fill(bounds)

        if let selection = session.selection {
            let hole = ScreenshotGeometry.flippedLocalRect(selection, screenFrame: shot.frame)
            ctx.saveGState()
            ctx.clip(to: hole)
            ScreenshotPNG.drawUprightInFlippedContext(shot.image, in: imageRect, on: ctx)
            ctx.restoreGState()
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1.5)
            ctx.stroke(hole.insetBy(dx: 0.75, dy: 0.75))
            drawSizeLabel(hole: hole, selection: selection)
            if session.editing {
                drawHandles(ctx, hole: hole)
            }
        }
        if !session.editing {
            drawCrosshair(ctx)
        }
    }

    private func drawCrosshair(_ ctx: CGContext) {
        guard let pointer else { return }
        let local = ScreenshotGeometry.flippedLocalPoint(pointer, screenFrame: shot.frame)
        guard local.x >= 0, local.y >= 0, local.x <= bounds.maxX, local.y <= bounds.maxY else { return }
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.85).cgColor)
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: 0, y: local.y))
        ctx.addLine(to: CGPoint(x: bounds.maxX, y: local.y))
        ctx.move(to: CGPoint(x: local.x, y: 0))
        ctx.addLine(to: CGPoint(x: local.x, y: bounds.maxY))
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawHandles(_ ctx: CGContext, hole: CGRect) {
        let side: CGFloat = 7
        let points = [
            CGPoint(x: hole.minX, y: hole.minY), CGPoint(x: hole.midX, y: hole.minY),
            CGPoint(x: hole.maxX, y: hole.minY), CGPoint(x: hole.maxX, y: hole.midY),
            CGPoint(x: hole.maxX, y: hole.maxY), CGPoint(x: hole.midX, y: hole.maxY),
            CGPoint(x: hole.minX, y: hole.maxY), CGPoint(x: hole.minX, y: hole.midY),
        ]
        ctx.saveGState()
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.setStrokeColor(NSColor.darkGray.cgColor)
        ctx.setLineWidth(1)
        for point in points {
            let box = CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side)
            ctx.fill(box)
            ctx.stroke(box)
        }
        ctx.restoreGState()
    }

    /// Live pixel readout, in the region's top-left corner (or above it when too tight).
    private func drawSizeLabel(hole: CGRect, selection: CGRect) {
        let text = ScreenshotGeometry.sizeText(pixelRect: session.pixelRect(for: selection))
        guard !text.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let textSize = (text as NSString).size(withAttributes: attributes)
        let box = CGSize(width: textSize.width + 14, height: textSize.height + 8)
        var origin = CGPoint(x: hole.minX, y: hole.minY - box.height - 3)
        if origin.y < 0 {
            origin = CGPoint(x: hole.minX, y: hole.minY + 3)
        }
        let pill = NSRect(origin: origin, size: box)
        NSColor.black.withAlphaComponent(0.78).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 5, yRadius: 5).fill()
        (text as NSString).draw(at: CGPoint(x: pill.minX + 7, y: pill.minY + 4), withAttributes: attributes)
    }

    // MARK: - toolbar

    private func buildToolbar() -> NSView {
        let bar = NSVisualEffectView()
        bar.material = .hudWindow
        bar.blendingMode = .withinWindow
        bar.state = .active
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 9
        bar.layer?.masksToBounds = true
        let saveHint = "直接保存到 \(ScreenshotNaming.displayPath(ScreenshotDestination.directory()))（S / ⌘S）"
        let specs: [(title: String, action: Selector, hint: String)] = [
            ("复制", #selector(toolbarCopy), "复制截图到剪贴板（⏎ / ⌘C / C）"),
            ("OCR", #selector(toolbarOCR), "识别图中文字并复制到剪贴板（O / ⌘O）"),
            ("保存", #selector(toolbarSave), saveHint),
            ("另存为…", #selector(toolbarSaveAs), "选择保存位置（⇧⌘S）"),
            ("取消", #selector(toolbarCancel), "取消截图（Esc）"),
        ]
        var x: CGFloat = 8
        for spec in specs {
            let button = NSButton(title: spec.title, target: self, action: spec.action)
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.font = .systemFont(ofSize: 11, weight: .medium)
            button.toolTip = spec.hint
            button.sizeToFit()
            let width = max(48, ceil(button.fittingSize.width))
            button.frame = NSRect(
                x: x,
                y: (Self.barHeight - Self.buttonHeight) / 2,
                width: width,
                height: Self.buttonHeight
            )
            bar.addSubview(button)
            x += width + Self.buttonGap
        }
        toolbarSize = CGSize(width: x - Self.buttonGap + 8, height: Self.barHeight)
        bar.frame = NSRect(origin: .zero, size: toolbarSize)
        bar.isHidden = true
        addSubview(bar)
        return bar
    }

    private func layoutToolbar() {
        guard session.editing, let selection = session.selection, ownsSelection else {
            toolbar.isHidden = true
            return
        }
        toolbar.isHidden = false
        let global = ScreenshotGeometry.toolbarRect(selection: selection, size: toolbarSize, bounds: shot.frame)
        toolbar.frame = ScreenshotGeometry.flippedLocalRect(global, screenFrame: shot.frame)
    }

    /// Only the screen holding the region's centre draws the toolbar.
    private var ownsSelection: Bool {
        guard let selection = session.selection else { return false }
        return shot.frame.contains(CGPoint(x: selection.midX, y: selection.midY))
    }

    @objc private func toolbarCopy() { enqueue { $0.copyToClipboard() } }
    @objc private func toolbarOCR() { enqueue { $0.ocrToClipboard() } }
    @objc private func toolbarSave() { enqueue { $0.save(showingPanel: false) } }
    @objc private func toolbarSaveAs() { enqueue { $0.save(showingPanel: true) } }
    @objc private func toolbarCancel() { enqueue { $0.cancel() } }

    /// Tear-down releases these views, so never unwind the session inside an event.
    private func enqueue(_ action: @escaping @MainActor (ScreenshotSession) -> Void) {
        let session = self.session
        Task { @MainActor in
            action(session)
        }
    }

    // MARK: - mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseDown(with event: NSEvent) {
        let point = global(event)
        pointer = point
        if session.editing, let anchor = session.selection {
            let handle = ScreenshotGeometry.handle(for: anchor, at: point)
            switch handle {
            case .none:
                break // outside the region: start a brand new one
            case .move:
                drag = .moving(anchor: anchor, from: point)
                return
            default:
                drag = .resizing(handle: handle, anchor: anchor)
                return
            }
        }
        drag = .selecting(from: point)
        session.editing = false
        session.selection = CGRect(x: point.x, y: point.y, width: 0, height: 0)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = global(event)
        pointer = point
        // Edits stay on the display the drag started on.
        switch drag {
        case .none:
            return
        case let .selecting(from):
            session.selection = ScreenshotGeometry.clamp(
                ScreenshotGeometry.normalizedRect(from: from, to: point),
                in: shot.frame
            )
        case let .moving(anchor, from):
            session.selection = ScreenshotGeometry.move(
                anchor,
                by: CGSize(width: point.x - from.x, height: point.y - from.y),
                in: shot.frame
            )
        case let .resizing(handle, anchor):
            session.selection = ScreenshotGeometry.resize(anchor, by: handle, to: point, in: shot.frame)
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { drag = .none }
        guard case .selecting = drag, let selection = session.selection else { return }
        guard selection.width >= ScreenshotSession.minDragPoints,
              selection.height >= ScreenshotSession.minDragPoints else {
            session.cancel() // a click, not a region
            return
        }
        session.editing = true
    }

    override func mouseMoved(with event: NSEvent) {
        let point = global(event)
        // Deliberately no super call: this view drives the cursor itself (see updateCursor).
        if let last = pointer, abs(last.x - point.x) < 0.5, abs(last.y - point.y) < 0.5 { return }
        pointer = point
        updateCursor(at: point)
        needsDisplay = true
    }

    private func updateCursor(at point: CGPoint) {
        let next: NSCursor
        if session.editing, let selection = session.selection {
            switch ScreenshotGeometry.handle(for: selection, at: point) {
            case .move: next = .openHand
            case .left, .right: next = .resizeLeftRight
            case .top, .bottom: next = .resizeUpDown
            default: next = .crosshair
            }
        } else {
            next = .crosshair
        }
        guard cursor != next else { return }
        cursor = next
        next.set()
    }

    private func global(_ event: NSEvent) -> CGPoint {
        ScreenshotGeometry.globalPoint(
            fromFlippedLocal: convert(event.locationInWindow, from: nil),
            screenFrame: shot.frame
        )
    }

    // MARK: - keyboard

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        let bare = flags.isEmpty
        switch event.keyCode {
        case Key.escape:
            enqueue { $0.cancel() }
        case Key.returnKey, Key.keypadEnter:
            enqueue { $0.copyToClipboard() }
        case Key.c where bare || flags == .command || flags == .control:
            enqueue { $0.copyToClipboard() }
        case Key.o where bare || flags == .command:
            enqueue { $0.ocrToClipboard() }
        case Key.s where flags.contains([.shift, .command]):
            enqueue { $0.save(showingPanel: true) }
        case Key.s where bare || flags == .command:
            enqueue { $0.save(showingPanel: false) }
        default:
            super.keyDown(with: event)
        }
    }
}
