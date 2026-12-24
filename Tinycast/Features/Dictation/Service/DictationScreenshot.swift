import CoreGraphics
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// One display as it looked, and how many pixels each point of it takes.
struct DictationScreenshot: Sendable {
    /// More than this only makes a paste slower to upload.
    private static let longestSide: CGFloat = 2_000
    private static let edge: CGFloat = 2

    let image: CGImage
    let scale: CGFloat

    /// Leaves out the ink and the recording window, which float above everything else.
    @concurrent
    static func take(of displayID: CGDirectDisplayID, scale: CGFloat) async throws -> DictationScreenshot? {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { return nil }
        let own = content.windows.filter {
            $0.owningApplication?.processID == getpid() && $0.windowLayer > 0
        }
        let configuration = SCStreamConfiguration()
        configuration.width = Int(CGFloat(display.width) * scale)
        configuration.height = Int(CGFloat(display.height) * scale)
        configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: display, excludingWindows: own),
            configuration: configuration)
        return DictationScreenshot(image: image, scale: scale)
    }

    /// Cuts out the area around the sketch and draws it on, as a PNG.
    @concurrent
    func png(with sketch: DictationSketch, ink: CGColor) async -> Data? {
        let display = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        let area = sketch.area(in: display)
        guard !area.isEmpty,
            let part = image.cropping(to: area.applying(CGAffineTransform(scaleX: scale, y: scale)))
        else { return nil }
        let final = min(scale, Self.longestSide / max(area.width, area.height))
        let width = Int((area.width * final).rounded())
        let height = Int((area.height * final).rounded())
        guard width > 0, height > 0,
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(part, in: CGRect(x: 0, y: 0, width: width, height: height))
        // The sketch counts down from the top; the bitmap counts up from the bottom.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: final, y: -final)
        context.translateBy(x: -area.minX, y: -area.minY)
        let strokes = sketch.strokes.map(DictationInk.dots)
        // The page behind can be any colour, so the ink gets a white edge here.
        for (color, margin) in [(CGColor(gray: 1, alpha: 1), Self.edge), (ink, 0)] {
            context.setFillColor(color)
            for dots in strokes {
                context.addPath(DictationInk.outline(of: dots, margin: margin))
                context.fillPath(using: .winding)
            }
        }
        return context.makeImage().flatMap { Self.encode($0, scale: final) }
    }

    /// The resolution makes a Retina screenshot land in a document at the size it had on screen.
    private static func encode(_ image: CGImage, scale: CGFloat) -> Data? {
        let data = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        let resolution = 72 * scale
        CGImageDestinationAddImage(
            destination, image,
            [kCGImagePropertyDPIWidth: resolution, kCGImagePropertyDPIHeight: resolution] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
