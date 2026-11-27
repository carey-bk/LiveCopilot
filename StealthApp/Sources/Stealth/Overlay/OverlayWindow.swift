import AppKit
import SwiftUI

/// A floating, always-on-top panel that requests exclusion from screen capture.
///
/// The stealth properties:
///  - Per-window sharing preference; verify the actual meeting output.
///  - `.floating` level + joins all Spaces → stays above fullscreen calls.
///  - non-activating panel → clicking it never steals focus from the meeting.
final class OverlayWindow: NSPanel {
    private let captureProtection = WindowCaptureProtection()
    private var inputCaptureProtection: OverlayInputCaptureProtection?
    private var cursorProtection: OverlayCursorProtection?
    private var captureProtectionReady = false
    private var excludesCapture = false
    private var captureGeometryRefresh: DispatchWorkItem?
    var onCaptureProtectionChanged: ((WindowCaptureProtection.Status) -> Void)?
    var captureProtectionStatus: WindowCaptureProtection.Status { captureProtection.status }
    private(set) var autoHeight = true
    private(set) var edgeHide = false
    private(set) var edgeHidden = false
    var guidanceActive = false { didSet { hover.reset() } }
    var setupWindowVisible = false { didSet { hover.reset() } }
    var onManualHeight: (() -> Void)?
    private var desiredHeight: CGFloat = 280
    private var reportedMinimum: CGFloat?
    private var edgeTimer: Timer?
    private var hover = OverlayHoverState()
    private var holdUntil: TimeInterval = 0
    private var awaitingFirstPointerEntry = false
    /// Streaming answers grow the window a line at a time. The frame eases toward the goal
    /// instead of jumping, and a new goal mid-flight retargets from the current height.
    private var heightAnimation: Timer?
    private var heightGoal: CGFloat?
    private var lastHeightTick: TimeInterval = 0
    private var shadowRefreshWork: DispatchWorkItem?
    private var screenObserver: NSObjectProtocol?
    private var transition = UUID()
    private var targetScreen: NSScreen?
    init<Content: View>(rootView: Content) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 280),
            styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless, .resizable],
            backing: .buffered,
            defer: false
        )

        // Resize bounds.
        minSize = NSSize(width: 400, height: 240)
        maxSize = NSSize(width: 700, height: 1000)

        // Capture exclusion is opt-in and applied from saved preferences.
        sharingType = .readOnly

        // --- Always-on-top across every Space, including over fullscreen apps ---
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        // --- Don't steal focus from the call ---
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false

        // --- Transparent chrome; SwiftUI draws the translucent card ---
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true

        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = [] // This window owns its bounds; an empty SwiftUI view must not cap them.
        contentView = OverlayResizeView(content: hosting)

        positionTopRight()
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.targetScreen = nil
                self.fitHeight(animated: false)
                self.refreshCaptureProtection()
            }
        }
        captureProtectionReady = true
        refreshCaptureProtection()
        inputCaptureProtection = OverlayInputCaptureProtection(overlay: self)
        cursorProtection = OverlayCursorProtection(window: self)
        inputCaptureProtection?.setEnabled(excludesCapture)
        cursorProtection?.setEnabled(excludesCapture)
    }

    func setCaptureExcluded(_ enabled: Bool) {
        excludesCapture = enabled
        refreshCaptureProtection()
        inputCaptureProtection?.setEnabled(enabled)
        cursorProtection?.setEnabled(enabled)
    }

    private func refreshCaptureProtection(covering size: CGSize? = nil) {
        guard captureProtectionReady else { return }
        let status = captureProtection.apply(to: self, enabled: excludesCapture, covering: size)
        onCaptureProtectionChanged?(status)
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        if excludesCapture {
            // Cover an enlarged surface before AppKit paints its newly exposed edge.
            refreshCaptureProtection(covering: CGSize(width: max(frame.width, frameRect.width),
                                                      height: max(frame.height, frameRect.height)))
        }
        super.setFrame(frameRect, display: flag)
        if excludesCapture {
            refreshCaptureProtection()
            refreshCaptureAfterGeometryCommit()
        }
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool, animate: Bool) {
        if excludesCapture {
            refreshCaptureProtection(covering: CGSize(width: max(frame.width, frameRect.width),
                                                      height: max(frame.height, frameRect.height)))
        }
        // Avoid an intermediate animation surface escaping the exclusion region.
        super.setFrame(frameRect, display: flag, animate: excludesCapture ? false : animate)
        if excludesCapture {
            refreshCaptureProtection()
            refreshCaptureAfterGeometryCommit()
        }
    }

    // The server can still use the old bounds during setFrame. Reapply after
    // AppKit commits geometry, otherwise an enlarged edge can escape the region.
    private func refreshCaptureAfterGeometryCommit() {
        guard captureProtectionReady, excludesCapture else { return }
        captureGeometryRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.captureGeometryRefresh = nil
            self?.refreshCaptureProtection()
        }
        captureGeometryRefresh = work
        DispatchQueue.main.async(execute: work)
    }

    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        if place != .out { refreshCaptureProtection() }
        super.order(place, relativeTo: otherWin)
    }

    override func orderFrontRegardless() {
        refreshCaptureProtection()
        super.orderFrontRegardless()
    }

    /// Borderless panels can't normally become key; allow it so text is selectable if needed.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Opens at the top right of the display the user is working on: the one under the pointer
    /// (where the app was just launched from), not whichever display AppKit calls main.
    func positionTopRight() {
        guard let screen = Self.screenUnderPointer ?? NSScreen.main else { return }
        targetScreen = screen
        let visible = screen.visibleFrame
        let margin: CGFloat = 24
        let origin = NSPoint(
            x: visible.maxX - frame.width - margin,
            y: visible.maxY - frame.height - margin
        )
        setFrameOrigin(origin)
    }

    private static var screenUnderPointer: NSScreen? {
        let point = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
    }

    /// The display holding most of the window, whether or not it is on screen.
    private var screenHoldingFrame: NSScreen? {
        NSScreen.screens.max { a, b in
            let x = a.frame.intersection(frame), y = b.frame.intersection(frame)
            return x.width * x.height < y.width * y.height
        }
    }

    /// Moving to another display keeps the window's distance from the top of the screen,
    /// rather than its absolute height, which could land mid-screen or low on a taller display.
    private func moveToScreen(_ destination: NSScreen) {
        guard let origin = screenHoldingFrame ?? displayScreen, origin != destination else { return }
        let fromTop = max(12, origin.visibleFrame.maxY - frame.maxY)
        let top = destination.visibleFrame.maxY - min(fromTop, max(12, destination.visibleFrame.height - frame.height))
        setFrameOrigin(NSPoint(x: frame.minX, y: top - frame.height))
    }

    func configure(autoHeight: Bool, edgeHide: Bool) {
        let heightChanged = self.autoHeight != autoHeight
        self.autoHeight = autoHeight
        if self.edgeHide != edgeHide {
            self.edgeHide = edgeHide
            isMovableByWindowBackground = !edgeHide
            hover.reset()
            if edgeHide {
                targetScreen = screenHoldingFrame ?? NSScreen.main
                fitHeight(animated: false)
                tuckAway(animated: false)
                let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.pollEdge() }
                }
                timer.tolerance = 0.035
                RunLoop.main.add(timer, forMode: .common)
                edgeTimer = timer
            } else {
                edgeTimer?.invalidate(); edgeTimer = nil
                reveal()
            }
        }
        if heightChanged { fitHeight(animated: true) }
    }

    func contentHeightChanged(_ height: CGFloat) {
        guard height.isFinite, height > 0, abs(desiredHeight - height) > 1 else { return }
        desiredHeight = height
        // Every report only moves the goal; the eased frame follows it smoothly.
        if autoHeight { fitHeight(animated: true) }
    }

    /// Whether automatic height will show a window of this total height without clipping, so
    /// the answers need not scroll to keep the newest line visible while the window grows.
    func growsToFit(height: CGFloat) -> Bool {
        guard autoHeight, height.isFinite, let display = displayScreen else { return false }
        let fitted = OverlayLayout.fitted(frame, height: max(minSize.height, height),
                                         visible: display.visibleFrame, docked: edgeHide, minimumHeight: minSize.height)
        return fitted.height >= height - 1
    }
    func minimumContentHeightChanged(_ height: CGFloat) {
        guard height.isFinite, let screen = displayScreen else { return }
        let minimum = min(max(240, height), screen.visibleFrame.height - 24)
        guard abs(minSize.height - minimum) > 1 else { return }
        let previous = reportedMinimum
        reportedMinimum = minimum
        minSize.height = minimum
        // A manually sized window keeps its answer viewport: when live controls or
        // transcript chrome appear above the answers, the window grows by the same amount
        // instead of squeezing the answers underneath.
        if !autoHeight, let previous {
            fitHeight(animated: false, height: frame.height + (minimum - previous))
        } else if let previous {
            // Chrome such as a multi-line question grew or shrank. Apply the same delta to the
            // content height now rather than letting the answers absorb it until the throttled
            // content report lands.
            desiredHeight += minimum - previous
            fitHeight(animated: false)
        } else {
            fitHeight(animated: false)
        }
    }

    private var displayScreen: NSScreen? {
        if !edgeHide, let screen { return screen }
        if let targetScreen, NSScreen.screens.contains(where: { $0 == targetScreen }) { return targetScreen }
        return screen ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func fitHeight(animated: Bool, height manualHeight: CGFloat? = nil) {
        guard let display = displayScreen else { return }
        let target = manualHeight ?? (autoHeight ? desiredHeight : frame.height)
        let fitted = OverlayLayout.fitted(frame, height: max(minSize.height, target),
                                         visible: display.visibleFrame, docked: edgeHide, minimumHeight: minSize.height)
        if animated && isVisible && !edgeHidden && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            && abs(fitted.height - frame.height) > 1 {
            heightGoal = fitted.height
            startHeightAnimation()
            return
        }
        cancelHeightAnimation()
        guard fitted != frame else { return }
        // Keep the top edge stable. Hidden content can grow without revealing the window.
        // Overlapping NSWindow frame animations can leave the hosting view at an
        // obsolete height while streaming/revealing. Apply geometry atomically.
        setFrame(fitted, display: isVisible)
        contentView?.layoutSubtreeIfNeeded()
        scheduleShadowInvalidation()
    }

    // NSWindow's own frame animation is disabled under capture exclusion and overlapping
    // animations desynchronize the hosting view, so each tick applies one atomic frame.
    private func startHeightAnimation() {
        guard heightAnimation == nil else { return }
        lastHeightTick = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.stepHeightAnimation() }
        }
        RunLoop.main.add(timer, forMode: .common)
        heightAnimation = timer
    }

    func cancelHeightAnimation() {
        heightAnimation?.invalidate(); heightAnimation = nil
        heightGoal = nil
    }

    private func stepHeightAnimation() {
        guard let goal = heightGoal, let display = displayScreen, isVisible, !edgeHidden else {
            cancelHeightAnimation(); return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let dt = min(0.05, max(0.001, now - lastHeightTick))
        lastHeightTick = now
        // Whole points: AppKit rounds window frames, so finer steps would never land.
        let next = OverlayLayout.easedHeight(from: frame.height, to: goal, elapsed: dt, scale: 1)
        let fitted = OverlayLayout.fitted(frame, height: next, visible: display.visibleFrame,
                                         docked: edgeHide, minimumHeight: minSize.height)
        // Reached the goal, or the screen edge stopped the window short of it.
        guard fitted != frame else { cancelHeightAnimation(); return }
        let before = frame
        setFrame(fitted, display: true)
        if frame == before {
            // AppKit did not take the step (rounding or a constraint): finish in one move.
            cancelHeightAnimation(); fitHeight(animated: false); return
        }
        contentView?.layoutSubtreeIfNeeded()
        scheduleShadowInvalidation()
        if abs(frame.height - goal) < 0.5 { cancelHeightAnimation() }
    }

    /// Debounce shadow re-rasterization during streaming height growth so WindowServer does not
    /// recompute alpha-mask shadows on every 120 ms resize tick over live video calls.
    private func scheduleShadowInvalidation() {
        guard hasShadow, isVisible else { return }
        shadowRefreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.shadowRefreshWork = nil
            if self.hasShadow && self.isVisible { self.invalidateShadow() }
        }
        shadowRefreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    func userFinishedResize(vertical: Bool) {
        if vertical { autoHeight = false; onManualHeight?() }
        if !edgeHide { targetScreen = screen }
        fitHeight(animated: false)
    }

    /// A docked window stays on the right edge, but its header still slides it up and down,
    /// so it can always be moved out of the way or back up from low on the screen.
    func dragAlongEdge(from event: NSEvent) {
        cancelHeightAnimation()
        let original = frame, start = NSEvent.mouseLocation
        while let next = nextEvent(matching: [.leftMouseDragged, .leftMouseUp],
                                   until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            if next.type == .leftMouseUp { break }
            guard let display = displayScreen else { continue }
            let moved = OverlayLayout.verticallyDragged(original, by: NSEvent.mouseLocation.y - start.y,
                                                        visible: display.visibleFrame)
            if moved != frame { setFrame(moved, display: true) }
        }
        // Releasing just outside the frame must not tuck the window away immediately.
        holdUntil = ProcessInfo.processInfo.systemUptime + 1.2
        fitHeight(animated: false)
    }

    private func pollEdge() {
        let typing = isKeyWindow && (firstResponder as? NSTextView)?.isEditable == true
        updatePointer(NSEvent.mouseLocation, now: ProcessInfo.processInfo.systemUptime,
                      interacting: typing || NSEvent.pressedMouseButtons != 0 || attachedSheet != nil)
    }

    func updatePointer(_ point: NSPoint, now: TimeInterval, interacting: Bool) {
        guard edgeHide, !setupWindowVisible else { return }
        if edgeHidden || !isVisible {
            let hit = NSScreen.screens.first { OverlayLayout.atRightEdge(point, screen: $0.frame, visible: $0.visibleFrame) }
            if hover.shouldReveal(atEdge: hit != nil, now: now), let hit {
                moveToScreen(hit)
                targetScreen = hit
                reveal()
            }
        } else {
            let inside = frame.insetBy(dx: -12, dy: -12).contains(point)
            if awaitingFirstPointerEntry {
                // The guide can close with the pointer far from this window. Keep
                // the destination visible until the user has actually reached it.
                guard inside else { return }
                awaitingFirstPointerEntry = false
                hover.reset()
            }
            guard !guidanceActive else { return }
            if hover.shouldHide(inside: inside, interacting: interacting || now < holdUntil, now: now) {
                tuckAway()
            }
        }
    }

    func reveal() {
        transition = UUID()
        let wasHidden = edgeHidden || !isVisible
        edgeHidden = false; hover.reset()
        holdUntil = ProcessInfo.processInfo.systemUptime + 1.2
        fitHeight(animated: false)
        alphaValue = 1
        orderFrontRegardless()
        if wasHidden && edgeHide && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                animator().alphaValue = 1
            }
        }
    }

    /// Shows the window and keeps a docked window out until the pointer has reached it once:
    /// after onboarding, at launch and on a Dock click, the pointer starts somewhere else.
    func revealUntilVisited() {
        awaitingFirstPointerEntry = true
        reveal()
    }

    func tuckAway(animated: Bool = true) {
        awaitingFirstPointerEntry = false
        let id = UUID(); transition = id
        edgeHidden = edgeHide; hover.reset()
        // Release the editor before hiding, so the next edge reveal does not retain stale focus.
        makeFirstResponder(nil)
        guard animated && isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            orderOut(nil); alphaValue = 1; return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.transition == id else { return }
                self.orderOut(nil); self.alphaValue = 1
            }
        }
    }

    /// Automatic answers should not interrupt the user's chosen tucked-away state.
    func showForAnswer(automatic: Bool = true) { if !automatic || !edgeHide { reveal() } }

    func stopWatching() {
        cursorProtection?.stop()
        inputCaptureProtection?.stop()
        captureGeometryRefresh?.cancel(); captureGeometryRefresh = nil
        edgeTimer?.invalidate(); edgeTimer = nil
        cancelHeightAnimation()
        shadowRefreshWork?.cancel(); shadowRefreshWork = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver); self.screenObserver = nil }
    }
    override func close() { stopWatching(); super.close() }

    func toggleVisibility() {
        if isVisible && !edgeHidden { tuckAway() } else { reveal() }
    }
}
