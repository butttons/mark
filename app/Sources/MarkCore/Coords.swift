import CoreGraphics
import Foundation

// Quartz (top-left origin, shared with AX) <-> AppKit (bottom-left origin).
public func quartzToCocoa(_ r: CGRect, mainHeight: CGFloat) -> CGRect {
    CGRect(x: r.origin.x, y: mainHeight - r.origin.y - r.height,
           width: r.width, height: r.height)
}

public func cocoaToQuartz(_ r: CGRect, mainHeight: CGFloat) -> CGRect {
    CGRect(x: r.origin.x, y: mainHeight - r.origin.y - r.height,
           width: r.width, height: r.height)
}
