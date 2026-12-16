import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Element-crop screenshots. AX frames are Quartz points (origin top-left of
// main display); CGWindowListCreateImage speaks the same space, so the frame
// is passed straight through. The CGDisplay path is a fallback only.
//
// The daemon registers its overlay windows here so capture can hide them
// for one frame — otherwise the yellow rect photographs itself.
public enum HighlightHider {
    public static var setHidden: ((Bool) -> Void)?
    // When true, show requests are ignored so multi-capture sequences
    // (element crop + context shot) stay hidden throughout — otherwise the
    // overlays flash hide/show/hide on every click.
    public static var suppressed = false
    public static func withOverlaysHidden<T>(_ body: () -> T?) -> T? {
        setHidden?(true)
        defer { if !suppressed { setHidden?(false) } }
        // One runloop turn so the compositor actually drops our windows.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        return body()
    }
}

// Screen Recording TCC. Without it EVERY capture API returns black —
// a black PNG is worse than no PNG (burns tokens, lies to the agent),
// so callers must check hasAccess first and skip the screenshot.
public enum ScreenCap {
    public static func hasAccess() -> Bool {
        CGPreflightScreenCaptureAccess()
    }
    @discardableResult
    public static func requestAccess() -> Bool {
        CGRequestScreenCaptureAccess()
    }
}
public enum Shots {
    // Ground truth for "the window the user clicked": frontmost layer-0
    // on-screen window of the target process containing the point. Bounds
    // are already Quartz global space, same as AX frames. kCGWindowName
    // needs Screen Recording TCC (we require it for shots anyway); apps
    // that expose no title yield "" — absence, not a guess.
    public static func window(atQuartz point: CGPoint, pid: pid_t) -> (title: String, bounds: CGRect)? {
        let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for info in list {
            guard let owner = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, owner == pid,
                  let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue, layer == 0,
                  let b = info[kCGWindowBounds as String] as? [String: NSNumber],
                  let x = b["X"]?.doubleValue, let y = b["Y"]?.doubleValue,
                  let w = b["Width"]?.doubleValue, let h = b["Height"]?.doubleValue
            else { continue }
            let bounds = CGRect(x: x, y: y, width: w, height: h)
            guard bounds.contains(point) else { continue }
            return (info[kCGWindowName as String] as? String ?? "", bounds)
        }
        return nil
    }

    // Frontmost on-screen layer-0 window of the target process (front-to-back
    // order from CGWindowList). Bounds are Quartz global space, matching AX.
    public static func frontWindow(pid: pid_t) -> (title: String, bounds: CGRect)? {
        let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for info in list {
            guard let owner = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, owner == pid,
                  let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue, layer == 0,
                  let b = info[kCGWindowBounds as String] as? [String: NSNumber],
                  let x = b["X"]?.doubleValue, let y = b["Y"]?.doubleValue,
                  let w = b["Width"]?.doubleValue, let h = b["Height"]?.doubleValue,
                  w >= 2, h >= 2
            else { continue }
            let bounds = CGRect(x: x, y: y, width: w, height: h)
            return (info[kCGWindowName as String] as? String ?? "", bounds)
        }
        return nil
    }

    public struct Crop {
        public var image: CGImage
        public var displayID: CGDirectDisplayID
    }

    // Window-list capture first, NOT CGDisplayCreateImage. The display path
    // reads the compositor's wallpaper layer in some configurations (notably
    // when the target app draws via certain GPU paths) — the "screenshots
    // of my wallpaper" bug. CGWindowListCreateImage captures the composited
    // on-screen windows instead. Our own overlay windows are
    // ignoresMouseEvents-transparent and drawn below .screenSaver content,
    // and clicks on our bubble/HUD are rejected by pid before we get here,
    // so they cannot leak into the crop.
    public static func captureQuartzRect(_ r: CGRect) -> Crop? {
        // Window-list capture uses the SAME Quartz space as the AX frame, no
        // conversion needed. bestResolution keeps Retina pixels.
        // WITHOUT the yellow overlay hidden, the crop images the overlay
        // itself (.screenSaver level) — the compositor returns the topmost
        // surface, which is our rect. So: hide, capture, reshow.
        HighlightHider.withOverlaysHidden {
            let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
            if let img = CGWindowListCreateImage(
                CGRect(x: r.origin.x, y: r.origin.y, width: r.width, height: r.height),
                opts, kCGNullWindowID, [.bestResolution]),
               img.width >= 2, img.height >= 2 {
                return Crop(image: img, displayID: CGMainDisplayID())
            }
            return nil
        } ?? fallbackDisplayCapture(r)
    }

    static func fallbackDisplayCapture(_ r: CGRect) -> Crop? {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return nil }

        let center = CGPoint(x: r.midX, y: r.midY)
        let ordered = ids.sorted { a, b in
            let (ba, bb) = (CGDisplayBounds(a), CGDisplayBounds(b))
            let da = ba.contains(center) ? 0 : 1
            let db = bb.contains(center) ? 0 : 1
            return da < db
        }
        for id in ordered {
            let bounds = CGDisplayBounds(id)
            guard bounds.intersects(r),
                  let full = CGDisplayCreateImage(id) else { continue }
            let scale = CGFloat(full.width) / bounds.width
            let local = CGRect(
                x: (r.origin.x - bounds.origin.x) * scale,
                y: (r.origin.y - bounds.origin.y) * scale,
                width: r.width * scale, height: r.height * scale)
                .intersection(CGRect(x: 0, y: 0, width: full.width, height: full.height))
            guard !local.isNull, local.width >= 2, local.height >= 2,
                  let slice = full.cropping(to: local) else { continue }
            return Crop(image: slice, displayID: id)
        }
        return nil
    }

    @discardableResult
    public static func savePNG(_ image: CGImage, to url: URL) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest)
    }

    // Vision-token economy: a full-window Retina crop can be 3000+ px on
    // a side. Cap the longest side; never upscale.
    public static func downscaled(_ image: CGImage, maxDimension: CGFloat) -> CGImage {
        let longest = CGFloat(max(image.width, image.height))
        let scale = min(1, maxDimension / longest)
        guard scale < 1 else { return image }
        let w = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let h = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? image
    }

    public static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    // Screen Recording TCC failures return all-black frames. Sample a small
    // downsample so callers can reject them instead of feeding agents a black PNG.
    public static func isBlack(_ img: CGImage) -> Bool {
        let w = 16, h = 16
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        return pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(
                    data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            for i in stride(from: 0, to: w * h * 4, by: 4) {
                if max(raw[i], max(raw[i + 1], raw[i + 2])) > 8 { return false }
            }
            return true
        }
    }
}
