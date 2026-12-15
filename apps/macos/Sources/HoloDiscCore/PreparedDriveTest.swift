import Foundation
import JavaScriptCore

/// One JavaScript VM per preparation. Never send JS values or borrowed memory to another task.
final class DriveTestGenerator {
    static let batchClusters = 16
    static let clusters = DriveTestImage.Kind.calibration.clusters
    private let context: JSContext
    private let generate: JSValue
    private static let unavailable = BurnError.sourceUnreadable("Could not prepare the five-ring test.")

    init(stock: BluRayMediaPreset) throws {
        guard let script = Bundle.main.url(forResource: "DriveTest", withExtension: "js")
            ?? Bundle.module.url(forResource: "DriveTest", withExtension: "js"),
              let context = JSContext() else { throw Self.unavailable }
        context.evaluateScript(try String(contentsOf: script, encoding: .utf8))
        guard context.exception == nil,
              let factory = context.objectForKeyedSubscript("makeDriveTest"),
              let generate = factory.call(withArguments: [stock.rawValue]),
              context.exception == nil, generate.isObject else { throw Self.unavailable }
        self.context = context
        self.generate = generate
    }

    func batch(at start: Int) throws -> Data {
        try autoreleasepool {
            let ctx = context.jsGlobalContextRef
            let count = Self.batchClusters * BD.payloadBytesPerCluster
            guard (0..<Self.clusters).contains(start), start.isMultiple(of: Self.batchClusters),
                  let value = generate.call(withArguments: [start]), context.exception == nil,
                  JSValueGetTypedArrayType(ctx, value.jsValueRef, nil) == kJSTypedArrayTypeUint8Array,
                  let object = JSValueToObject(ctx, value.jsValueRef, nil),
                  JSObjectGetTypedArrayByteLength(ctx, object, nil) == count,
                  JSObjectGetTypedArrayByteOffset(ctx, object, nil) == 0,
                  let bytes = JSObjectGetTypedArrayBytesPtr(ctx, object, nil)
            else { throw Self.unavailable }
            // The pointer is valid only until the next JavaScriptCore call.
            return withExtendedLifetime(value) { Data(bytes: bytes, count: count) }
        }
    }
}

/// Lease the private image until confirmation is declined or the writer finishes.
/// User-selected ISO files never enter this cleanup path.
public final class PreparedDriveTest: Sendable {
    public let image: DriveTestImage
    private let directory: URL

    private init(image: DriveTestImage, directory: URL) {
        self.image = image
        self.directory = directory
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    static func checkedStock(key: DriveCalibrationKey, availableBytes: Int64) throws -> BluRayMediaPreset {
        guard let stock = BluRayMediaPreset.matching(mediaID: key.mediaID) else {
            throw BurnError.notReady("No verified preset for this disc.")
        }
        guard availableBytes >= Int64(DriveTestGenerator.clusters * BD.payloadBytesPerCluster) + (1 << 30) else {
            throw BurnError.notReady("Free up 9 GiB to prepare the five-ring test.")
        }
        return stock
    }

    public static func prepare(key: DriveCalibrationKey, driveID: UInt64, progress: Progress) throws -> PreparedDriveTest {
        try Task.checkCancellation()
        let manager = FileManager.default
        let root = manager.temporaryDirectory
        let capacity = try manager.attributesOfFileSystem(forPath: root.path)[.systemFreeSize] as? NSNumber
        let stock = try checkedStock(key: key, availableBytes: capacity?.int64Value ?? 0)
        let clusters = DriveTestGenerator.clusters
        let directory = root.appendingPathComponent("HoloDisc-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let url = directory.appendingPathComponent("Five-ring test.iso")
            guard manager.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw BurnError.sourceUnreadable("Could not create the temporary test file.")
            }
            let generator = try DriveTestGenerator(stock: stock)
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            progress.totalUnitCount = Int64(clusters)
            let step = DriveTestGenerator.batchClusters
            for start in stride(from: 0, to: clusters, by: step) {
                try Task.checkCancellation()
                try autoreleasepool {
                    try file.write(contentsOf: generator.batch(at: start))
                    progress.completedUnitCount = Int64(start + step)
                }
            }
            try Task.checkCancellation()
            try file.synchronize()
            let image = try DriveTestImage(url: url, key: key, driveID: driveID)
            guard image.kind == .calibration, image.stock == stock, image.verificationTrim == nil else {
                throw BurnError.sourceUnreadable("The test image does not match the detected disc.")
            }
            return PreparedDriveTest(image: image, directory: directory)
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
    }
}
