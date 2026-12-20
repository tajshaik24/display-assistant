import CoreGraphics

/// Where a display sits in the arrangement set in System Settings > Displays, in the words people use:
/// "the left monitor", "the top one".
public enum DisplayPosition: String, Sendable, CaseIterable {
    case left, right, middle, top, bottom

    /// Describes each display's place among the others, from their frames in global display coordinates
    /// (`CGDisplayBounds`: origin at the main display's top-left corner, y growing downwards).
    ///
    /// Each display is placed along whichever axis it is furthest from the others' centre: a laptop below two
    /// monitors is at the bottom, and those monitors are left and right. Displays between the outermost ones
    /// on that axis are in the middle. A display on its own has no position, so it gets nil.
    public static func positions(of frames: [CGRect]) -> [DisplayPosition?] {
        guard frames.count > 1 else { return frames.map { _ in nil } }
        return frames.indices.map { i in
            let others = frames.indices.filter { $0 != i }.map { frames[$0] }
            let centre = CGPoint(
                x: others.map(\.midX).reduce(0, +) / CGFloat(others.count),
                y: others.map(\.midY).reduce(0, +) / CGFloat(others.count)
            )
            let frame = frames[i]
            // Measured in the display's own widths and heights, so a tall display stacked on a wide one
            // still reads as above it.
            let dx = (frame.midX - centre.x) / max(frame.width, 1)
            let dy = (frame.midY - centre.y) / max(frame.height, 1)
            if abs(dx) >= abs(dy) {
                let xs = frames.map(\.midX)
                if frame.midX <= xs.min()! { return .left }
                if frame.midX >= xs.max()! { return .right }
                return .middle
            } else {
                let ys = frames.map(\.midY)
                if frame.midY <= ys.min()! { return .top }
                if frame.midY >= ys.max()! { return .bottom }
                return .middle
            }
        }
    }
}
