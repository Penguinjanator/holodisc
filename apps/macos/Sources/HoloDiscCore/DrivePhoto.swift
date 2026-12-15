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

    // A readable target outside the printed sweep has no group to save.
    public struct Trial: Sendable {
        public let degrees: Int
        public let summary: String
    }

    /// Keep a trial distinct from a measured group. It has no bars to save.
    public static func trial(_ url: URL) throws -> Trial {
        do {
            let photo = try analyze(url)
            return Trial(degrees: photo.fittedTrimDegrees,
                         summary: "Check group \(photo.bars) under a small white light. The rim is unverified.")
        } catch let report as OutsideSweep {
            guard let trial = report.trial else { throw report }
            return trial
        }
    }

    public struct OutsideSweep: LocalizedError {
        public let trial: Trial?
        public let message: String
        public var errorDescription: String? { message }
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
              context.exception == nil else {
            throw BurnError.sourceUnreadable("Center the disc and show all five spoke groups under even light.")
        }
        let report = result.toDictionary()
        if report?["status"] as? String == "outside-sweep", let message = report?["message"] as? String {
            var trial: Trial?
            if let values = report?["trial"] as? [String: NSNumber],
               let degrees = values["trimDegrees"]?.intValue, (-60...60).contains(degrees),
               let before = values["beforeDegrees"]?.doubleValue,
               let after = values["afterDegrees"]?.doubleValue, after >= 0, after < before {
                trial = Trial(degrees: degrees, summary: String(format:
                    "Estimated bend from 31.5 to 38.5 mm · %.2f° → %.2f°. The rim is unverified.", before, after))
            }
            throw OutsideSweep(trial: trial, message: message)
        }
        guard let values = report as? [String: NSNumber],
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

extension DrivePhoto {
    public struct Guidance: Decodable, Sendable {
        public struct Action: Decodable, Sendable {
            public let id: String
            public let label: String
        }
        public let prompt: String
        public let actions: [Action]
    }

    /// Evaluate only the bundled policy, once per user decision. Never evaluate report text.
    public static func guide(_ observation: String, report: String = "") -> Guidance? {
        guard let script = Bundle.main.url(forResource: "DrivePhoto", withExtension: "js")
                ?? Bundle.module.url(forResource: "DrivePhoto", withExtension: "js"),
              let source = try? String(contentsOf: script, encoding: .utf8),
              let context = JSContext() else { return nil }
        context.evaluateScript(source)
        guard context.exception == nil,
              let module = context.objectForKeyedSubscript("HoloDiscPhoto"),
              let result = module.invokeMethod("calibrationStep", withArguments: [observation, report]),
              context.exception == nil, let object = result.toDictionary(),
              let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return try? JSONDecoder().decode(Guidance.self, from: data)
    }
}
