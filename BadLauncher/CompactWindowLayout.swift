import CoreGraphics

enum CompactWindowLayout {
    private static let aspectRatio: CGFloat = 4.0 / 3.0

    // Zero means automatic. Custom limits retain the normal settings minimum;
    // only the available screen area may require a smaller window.
    static func normalizedMaximumWidth(_ value: Int) -> Int {
        value <= 0 ? 0 : max(800, value)
    }

    static func normalizedMaximumHeight(_ value: Int) -> Int {
        value <= 0 ? 0 : max(600, value)
    }

    /// Default & minimum Windowed Mode size (matches Apple Applications popover width, ~49% of 16:9 reference width)
    static func minimumSize(in visibleFrame: CGRect, preferred: CGSize) -> CGSize {
        let referenceWidth = min(visibleFrame.width, visibleFrame.height * 16.0 / 9.0)
        let targetWidth = min(max(referenceWidth * 0.49, 640), fittingWidth(in: visibleFrame))
        return CGSize(width: targetWidth, height: targetWidth / aspectRatio)
    }

    /// Maximum Windowed Mode size (~57% of 16:9 reference width, or user-configured cap)
    static func maximumSize(in visibleFrame: CGRect,
                            maximumWidth: Int = 0,
                            maximumHeight: Int = 0) -> CGSize {
        let referenceWidth = min(visibleFrame.width, visibleFrame.height * 16.0 / 9.0)
        var width = min(referenceWidth * 0.57, fittingWidth(in: visibleFrame))
        let widthLimit = normalizedMaximumWidth(maximumWidth)
        let heightLimit = normalizedMaximumHeight(maximumHeight)
        if widthLimit > 0 { width = min(width, CGFloat(widthLimit)) }
        if heightLimit > 0 { width = min(width, CGFloat(heightLimit) * aspectRatio) }
        return CGSize(width: width, height: width / aspectRatio)
    }

    static func frame(in visibleFrame: CGRect, minimum: CGSize,
                      maximumWidth: Int = 0, maximumHeight: Int = 0) -> CGRect {
        let minSize = minimumSize(in: visibleFrame, preferred: minimum)
        let maxSize = maximumSize(in: visibleFrame, maximumWidth: maximumWidth, maximumHeight: maximumHeight)
        let width = min(minSize.width, maxSize.width)
        let height = width / aspectRatio
        return CGRect(x: visibleFrame.midX - width / 2,
                      y: visibleFrame.midY - height / 2,
                      width: width, height: height)
    }

    private static func fittingWidth(in frame: CGRect) -> CGFloat {
        max(0, min(frame.width, frame.height * aspectRatio))
    }
}
