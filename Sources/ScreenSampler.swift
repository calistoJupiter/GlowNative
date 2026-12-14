import Foundation
import CoreGraphics
import ScreenCaptureKit

struct ScreenSampler {
    let filter: SCContentFilter
    let configuration: SCStreamConfiguration

    static func mainDisplay() async throws -> ScreenSampler {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else { throw GlowError.noDisplay }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.width = 320
        configuration.height = max(90, Int(320 * Double(display.height) / Double(max(1, display.width))))
        configuration.showsCursor = false
        return ScreenSampler(filter: filter, configuration: configuration)
    }

    func colors(layout: LEDLayout) async throws -> [RGB] {
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        return try Self.sample(image: image, layout: layout)
    }

    static func sample(image: CGImage, layout: LEDLayout) throws -> [RGB] {
        guard layout.valid else { throw GlowError.setup }
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let ok = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let ctx = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8,
                    bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { throw GlowError.noDisplay }
        func zone(_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> RGB {
            var r = 0, g = 0, b = 0, n = 0
            for yy in max(0, y)..<min(h, y + max(1, height)) {
                for xx in max(0, x)..<min(w, x + max(1, width)) {
                    let i = (yy * w + xx) * 4
                    r += Int(pixels[i]); g += Int(pixels[i + 1]); b += Int(pixels[i + 2]); n += 1
                }
            }
            guard n > 0 else { return .black }
            return RGB(r: UInt8(r / n), g: UInt8(g / n), b: UInt8(b / n))
        }
        let dx = max(1, w / 12), dy = max(1, h / 12)
        func side(_ n: Int, x: Int) -> [RGB] {
            (0..<n).map { i in
                let y = i * h / n
                return zone(x, y, dx, max(1, (i + 1) * h / n - y))
            }
        }
        let left = side(layout.left, x: 0)
        let right = side(layout.right, x: w - dx)
        let top = (0..<layout.top).map { i -> RGB in
            let x = i * w / layout.top
            return zone(x, 0, max(1, (i + 1) * w / layout.top - x), dy)
        }
        if layout.startsRight {
            return Array(right.reversed()) + Array(top.reversed()) + left
        }
        return Array(left.reversed()) + top + right
    }
}
