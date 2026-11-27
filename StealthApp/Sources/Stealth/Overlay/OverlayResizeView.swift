import AppKit

/// An in-window 12 pt border and 28 pt corners make borderless panels easy to grab.
/// The content keeps its normal hit testing everywhere else, including text selection.
final class OverlayResizeView: NSView {
    struct Edge: OptionSet {
        let rawValue: Int
        static let left = Self(rawValue: 1), right = Self(rawValue: 2)
        static let bottom = Self(rawValue: 4), top = Self(rawValue: 8)
    }
    static let border: CGFloat = 12
    static let corner: CGFloat = 28

    init(content: NSView) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.masksToBounds = true
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var mouseDownCanMoveWindow: Bool { false }

    func edges(at point: NSPoint) -> Edge {
        guard bounds.contains(point) else { return [] }
        let left = point.x < Self.corner, right = point.x > bounds.maxX - Self.corner
        let bottom = point.y < Self.corner, top = point.y > bounds.maxY - Self.corner
        if (left || right) && (bottom || top) {
            return (left ? Edge.left : .right).union(bottom ? .bottom : .top)
        }
        if point.x < Self.border { return .left }
        if point.x > bounds.maxX - Self.border { return .right }
        if point.y < Self.border { return .bottom }
        if point.y > bounds.maxY - Self.border { return .top }
        return []
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        let edge = edges(at: local)
        // The answer list's scroller sits at the right edge. While there is something to
        // scroll, it keeps its knob; the corners and the rest of the edge still resize.
        if edge == .right, let hit = super.hitTest(point), let scroller = Self.edgeScroller(near: hit, at: point, in: self) {
            return scroller
        }
        if !edge.isEmpty { return self }
        return super.hitTest(point)
    }
    /// An overlay scroller that has faded out does not claim hits itself, so look it up from the
    /// scroll view under the point and hand it the click whenever that list can scroll.
    private static func edgeScroller(near hit: NSView, at point: NSPoint, in root: NSView) -> NSScroller? {
        let scrollView = (hit as? NSScrollView) ?? hit.enclosingScrollView
        guard let scrollView, let scroller = scrollView.verticalScroller, !scroller.isHidden,
              let document = scrollView.documentView,
              document.frame.height > scrollView.contentView.bounds.height + 1 else { return nil }
        let local = root.convert(point, from: root.superview)
        return scroller.convert(scroller.bounds, to: root).contains(local) ? scroller : nil
    }
    override func resetCursorRects() {
        let b = Self.border, c = Self.corner, w = bounds.width, h = bounds.height
        addCursorRect(NSRect(x: 0, y: c, width: b, height: h - 2*c), cursor: .resizeLeftRight)
        // The right edge is set per pointer move (see rightEdgeCursor): over a scrollable answer
        // list it belongs to the scroller.
        addCursorRect(NSRect(x: c, y: 0, width: w - 2*c, height: b), cursor: .resizeUpDown)
        addCursorRect(NSRect(x: c, y: h-b, width: w - 2*c, height: b), cursor: .resizeUpDown)
        for (x, y, symbol) in [(CGFloat(0), CGFloat(0), "arrow.up.right.and.arrow.down.left"),
                                (w-c, h-c, "arrow.up.right.and.arrow.down.left"),
                                (CGFloat(0), h-c, "arrow.up.left.and.arrow.down.right"),
                                (w-c, CGFloat(0), "arrow.up.left.and.arrow.down.right")] {
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!
            let cursor = NSCursor(image: image, hotSpot: NSPoint(x: image.size.width/2, y: image.size.height/2))
            addCursorRect(NSRect(x: x, y: y, width: c, height: c), cursor: cursor)
        }
    }
    private var rightEdgeTracking: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let rightEdgeTracking { removeTrackingArea(rightEdgeTracking) }
        let strip = NSRect(x: bounds.maxX - Self.border, y: Self.corner, width: Self.border, height: max(0, bounds.height - 2 * Self.corner))
        let area = NSTrackingArea(rect: strip, options: [.cursorUpdate, .mouseMoved, .activeAlways], owner: self)
        addTrackingArea(area)
        rightEdgeTracking = area
    }
    override func cursorUpdate(with event: NSEvent) { rightEdgeCursor(event) }
    override func mouseMoved(with event: NSEvent) { rightEdgeCursor(event); super.mouseMoved(with: event) }
    private func rightEdgeCursor(_ event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        guard edges(at: local) == .right else { return }
        let point = superview.map { convert(local, to: $0) } ?? local
        if hitTest(point) is NSScroller { NSCursor.arrow.set() } else { NSCursor.resizeLeftRight.set() }
    }
    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let edge = edges(at: convert(event.locationInWindow, from: nil))
        guard !edge.isEmpty else { super.mouseDown(with: event); return }
        (window as? OverlayWindow)?.cancelHeightAnimation()
        let original = window.frame, start = NSEvent.mouseLocation
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp],
                                          until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            if next.type == .leftMouseUp { break }
            let current = NSEvent.mouseLocation
            let frame = Self.resized(original, by: NSPoint(x: current.x-start.x, y: current.y-start.y),
                                     edges: edge, minimum: window.minSize, maximum: window.maxSize)
            window.setFrame(frame, display: true)
        }
        window.invalidateCursorRects(for: self)
        (window as? OverlayWindow)?.userFinishedResize(vertical: edge.contains(.top) || edge.contains(.bottom))
    }
    static func resized(_ frame: NSRect, by delta: NSPoint, edges: Edge, minimum: NSSize, maximum: NSSize) -> NSRect {
        var result = frame
        if edges.contains(.left) || edges.contains(.right) {
            result.size.width = min(max(frame.width + (edges.contains(.left) ? -delta.x : delta.x), minimum.width), maximum.width)
            if edges.contains(.left) { result.origin.x = frame.maxX - result.width }
        }
        if edges.contains(.bottom) || edges.contains(.top) {
            result.size.height = min(max(frame.height + (edges.contains(.bottom) ? -delta.y : delta.y), minimum.height), maximum.height)
            if edges.contains(.bottom) { result.origin.y = frame.maxY - result.height }
        }
        return result
    }
}
