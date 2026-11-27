import Foundation

/// Screen coordinates are AppKit points, including negative origins on secondary displays.
enum OverlayLayout {
    /// Only content panes consume spare height; never put window controls in a
    /// scrolled or oversized hosting view. Header/footer measurements are fixed.
    static func panes(available: CGFloat, transcriptIdeal: CGFloat, answerIdeal: CGFloat, automatic: Bool) -> (transcript: CGFloat, answer: CGFloat) {
        let room = max(0, available)
        // Give captions their measured height before allocating the answer pane.
        // The old 45% cap clipped even a single line when the window had fitted
        // itself to exactly transcriptIdeal + the 28-point empty answer.
        let transcript = min(transcriptIdeal, max(0, room - 28))
        let answer = automatic ? min(max(28, answerIdeal), max(0, room - transcript)) : max(0, room - transcript)
        return (transcript, answer)
    }
    static func fitted(_ frame: CGRect, height: CGFloat, visible: CGRect, docked: Bool, minimumHeight: CGFloat = 240) -> CGRect {
        let inset = visible.insetBy(dx: 12, dy: 12)
        let width = min(frame.width, inset.width)
        let minimum = min(max(240, minimumHeight), inset.height)
        let top = min(max(frame.maxY, inset.minY + minimum), inset.maxY)
        // Grow down from the existing top edge to the bottom of the screen, then scroll,
        // instead of shifting the fixed voice/composer area upward.
        let height = min(max(minimum, height), top - inset.minY)
        let x = docked ? inset.maxX - width : min(max(frame.minX, inset.minX), inset.maxX - width)
        return CGRect(x: x, y: top - height, width: width, height: height)
    }
    /// One frame of an exponential ease toward `goal` (about 95% within 0.22 s), on whole
    /// backing pixels. It always makes progress and lands exactly on the goal.
    static func easedHeight(from current: CGFloat, to goal: CGFloat, elapsed: TimeInterval,
                            timeConstant: TimeInterval = 0.075, scale: CGFloat = 2) -> CGFloat {
        guard current.isFinite, goal.isFinite else { return goal }
        let pixel = 1 / max(1, scale)
        guard abs(goal - current) > pixel else { return goal }
        let progress = 1 - CGFloat(exp(-max(0, elapsed) / max(0.001, timeConstant)))
        var next = ((current + (goal - current) * progress) / pixel).rounded() * pixel
        if abs(next - current) < pixel { next = current + (goal > current ? pixel : -pixel) }
        if abs(goal - next) <= pixel || (goal - current) * (goal - next) < 0 { return goal }
        return next
    }
    /// The vertical position for a drag of a docked window: x stays on the edge, the window
    /// stays fully inside the visible frame.
    static func verticallyDragged(_ frame: CGRect, by deltaY: CGFloat, visible: CGRect) -> CGRect {
        let inset = visible.insetBy(dx: 12, dy: 12)
        let maxY = inset.maxY - frame.height
        let y = min(max(frame.minY + deltaY, inset.minY), max(inset.minY, maxY))
        return CGRect(x: frame.minX, y: y, width: frame.width, height: frame.height)
    }
    static func atRightEdge(_ point: CGPoint, screen: CGRect, visible: CGRect) -> Bool {
        // Do not capture the menu-bar or Dock corners; no keyboard/mouse event interception.
        point.x >= screen.maxX - 3 && point.x <= screen.maxX &&
        point.y >= visible.minY + 12 && point.y <= visible.maxY - 12
    }
}

/// Dwell and leave delays prevent flicker while crossing the edge or selecting text.
struct OverlayHoverState {
    private var edgeSince: TimeInterval?
    private var outsideSince: TimeInterval?
    mutating func reset() { edgeSince = nil; outsideSince = nil }
    mutating func shouldReveal(atEdge: Bool, now: TimeInterval) -> Bool {
        guard atEdge else { edgeSince = nil; return false }
        if edgeSince == nil { edgeSince = now }
        return now - edgeSince! >= 0.16
    }
    mutating func shouldHide(inside: Bool, interacting: Bool, now: TimeInterval) -> Bool {
        guard !inside && !interacting else { outsideSince = nil; return false }
        if outsideSince == nil { outsideSince = now }
        return now - outsideSince! >= 0.9
    }
}
