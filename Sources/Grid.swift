// What the headset's list shows of each window: a small picture of how it looks now, and its app's icon.
import AppKit
import ScreenCaptureKit
import UniformTypeIdentifiers
import VideoToolbox

enum Grid {
    /// The last picture that showed something, by window: one in the Dock or on another desktop can
    /// come out empty. Kept in memory only, and only while the window is there.
    private static var kept: [String: Data] = [:]
    private static let lock = NSLock()

    static func last(_ uuid: String) -> Data? { lock.withLock { kept[uuid] } }
    static func keep(_ uuid: String, _ jpeg: Data) { lock.withLock { kept[uuid] = jpeg } }
    static func forget(except uuids: Set<String>) { lock.withLock { kept = kept.filter { uuids.contains($0.key) } } }

    /// The windows as macOS will capture them.
    static func targets() async -> [CGWindowID: SCWindow] {
        guard CGPreflightScreenCaptureAccess(),
              let content = await Asking.about({ try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) }) else { return [:] }
        return Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// The whole window within width x height, or nil when there's nothing to see.
    static func picture(_ window: WindowInfo, _ target: SCWindow, width: Int, height: Int) async -> Data? {
        let size = window.frame.size
        let fit = min(Double(width) / size.width, Double(height) / size.height, 2)
        let c = SCStreamConfiguration()
        c.width = max(16, Int(size.width * fit)); c.height = max(16, Int(size.height * fit))
        c.colorSpaceName = CGColorSpace.sRGB
        c.captureResolution = .best
        c.showsCursor = false
        c.ignoreShadowsSingleWindow = true
        c.ignoreGlobalClipSingleWindow = true
        guard let image = await Asking.about({ try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: target), configuration: c) }),
              !empty(image) else { return nil }
        return encoded(image, .jpeg)
    }

    /// Whether it's all one color.
    static func empty(_ image: CGImage) -> Bool {
        let n = 32
        var pixels = [UInt32](repeating: 0, count: n * n)
        pixels.withUnsafeMutableBytes { bytes in
            let c = CGContext(data: bytes.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            c?.interpolationQuality = .low
            c?.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        }
        let first = pixels[n * n / 2 + n / 2]
        for y in 2..<n - 2 {  // (not its rounded corners)
            for x in 2..<n - 2 where pixels[y * n + x] != first { return false }
        }
        return true
    }

    static func icon(_ pid: pid_t, size: Int) -> Data? {
        guard let icon = NSRunningApplication(processIdentifier: pid)?.icon,
              let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        icon.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
        NSGraphicsContext.restoreGraphicsState()
        return c.makeImage().flatMap { encoded($0, .png) }
    }

    /// The test picture as it is now.
    static func pattern(width: Int, height: Int) -> Data? {
        var image: CGImage?
        let size = PatternSource.size, fit = min(Double(width) / size.width, Double(height) / size.height)
        let source = PatternSource(queue: .global(), noise: false) { VTCreateCGImageFromCVPixelBuffer($0, options: nil, imageOut: &image) }
        source.still(Int(size.width), Int(size.height))
        guard let image, let c = CGContext(data: nil, width: Int(size.width * fit), height: Int(size.height * fit), bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.interpolationQuality = .high
        c.draw(image, in: CGRect(x: 0, y: 0, width: c.width, height: c.height))
        return c.makeImage().flatMap { encoded($0, .jpeg) }
    }

    private static func encoded(_ image: CGImage, _ type: UTType) -> Data? {
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(out) ? data as Data : nil
    }
}
