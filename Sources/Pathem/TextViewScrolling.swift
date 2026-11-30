import AppKit

extension NSTextView {
    /// Make a hand-built text view follow its scroll view's width. A bare `NSTextView()`
    /// used as a document view keeps a zero-width frame, so its text is laid out into nothing.
    func followScrollViewWidth() {
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        minSize = NSSize(width: 0, height: 0)
        maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textContainer?.widthTracksTextView = true
        textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
    }
}

extension NSTextField {
    /// Let a label that can carry a long file name shrink and truncate in the middle instead of
    /// stretching its window: at the default compression resistance the intrinsic width of the
    /// whole name sets the window width.
    ///
    /// Pass `maxWidth` when the window sizes itself from `fittingSize` (which ignores compression
    /// resistance): the cap is what bounds that window.
    func truncateInsteadOfStretching(maxWidth: CGFloat? = nil) {
        lineBreakMode = .byTruncatingMiddle
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if let maxWidth {
            widthAnchor.constraint(lessThanOrEqualToConstant: maxWidth).isActive = true
        }
    }
}
