import CoreGraphics
import Foundation
import ImageIO
import JavaScriptCore

/// The app evaluates only its bundled analyzer. No image or script leaves the Mac.
public struct DrivePhoto: Sendable {
    public let bars: Int
    public let fittedTrimDegrees: Int
    public let confidence: Double
    public let contrast: Double

    public static func analyze(_ url: URL) throws -> Self {
        let invalid = BurnError.sourceUnreadable("Use a square crop of the full disc at least 640 pixels wide.")
        guard url.isFileURL,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              width == height, (640...16_384).contains(width) else { throw invalid }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1024,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              image.width == image.height, (640...1024).contains(image.width) else { throw invalid }
        let side = image.width
        guard let bitmap = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                     bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                     bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = bitmap.data else { throw invalid }
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        let pixels = withExtendedLifetime(bitmap) {
            Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: side * side))
        }
        return try analyze(pixels, side: side)
    }

    static func analyze(_ pixels: [UInt8], side: Int) throws -> Self {
        guard (640...1024).contains(side), pixels.count == side * side,
              let script = Bundle.main.url(forResource: "DrivePhoto", withExtension: "js")
                ?? Bundle.module.url(forResource: "DrivePhoto", withExtension: "js"),
              let context = JSContext() else { throw BurnError.sourceUnreadable("Photo analyzer unavailable.") }
        context.evaluateScript(try String(contentsOf: script, encoding: .utf8))
        guard context.exception == nil,
              let function = context.objectForKeyedSubscript("analyzeDrivePhoto"),
              let result = function.call(withArguments: [pixels, side, side]),
              context.exception == nil,
              let values = result.toDictionary() as? [String: NSNumber],
              let bars = values["bars"]?.intValue, (1...5).contains(bars),
              values["trimDegrees"]?.intValue == DriveCalibration.groupTrims[bars - 1],
              let fitted = values["fittedTrimDegrees"]?.intValue, (-12...6).contains(fitted),
              let confidence = values["confidence"]?.doubleValue, (0.3...1).contains(confidence),
              let contrast = values["contrast"]?.doubleValue, (0...1).contains(contrast) else {
            throw BurnError.sourceUnreadable("Center the disc and show all five spoke groups under even light.")
        }
        return Self(bars: bars, fittedTrimDegrees: fitted, confidence: confidence, contrast: contrast)
    }
}
