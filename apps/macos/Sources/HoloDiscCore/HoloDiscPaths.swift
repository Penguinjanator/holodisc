import Foundation

/// Where HoloDisc keeps its user data: projects, autosave, generated 3-D
/// assets, depth generations and downloaded Core ML models.
///
/// `HOLODISC_SUPPORT_DIR` relocates the whole tree, so a scripted launch
/// (`build_and_run.sh --verify`) or a test never reads or writes the real
/// `~/Library/Application Support/HoloDisc`.
public enum HoloDiscPaths {
    public static let overrideEnvironmentKey = "HOLODISC_SUPPORT_DIR"

    /// The relocated data directory, when the environment names one.
    public static func overrideDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        guard let raw = environment[overrideEnvironmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath, isDirectory: true)
    }

    /// True when this process runs against a relocated data directory.
    public static var isOverridden: Bool { overrideDirectory() != nil }

    /// `~/Library/Application Support/HoloDisc`, or the override.
    public static func applicationSupport(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let override = overrideDirectory(environment: environment) { return override }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        #if HOLODISC_NIGHTLY
        return base.appending(path: "HoloDisc Nightly", directoryHint: .isDirectory)
        #else
        return base.appending(path: "HoloDisc", directoryHint: .isDirectory)
        #endif
    }

    /// Models downloaded from Meshy (`.obj` / `.usdz`).
    public static var meshyCache: URL { applicationSupport().appending(path: "MeshyCache", directoryHint: .isDirectory) }
    /// One folder per Depth Pro 2 generation (source image, depth map, settings).
    public static var depthCache: URL { applicationSupport().appending(path: "DepthCache", directoryHint: .isDirectory) }
    /// Downloaded and compiled Depth Pro 2 Core ML packages.
    public static var depthModels: URL {
        applicationSupport().appending(path: "Models/DepthPro2", directoryHint: .isDirectory)
    }
    /// Liner notes and tracklists written for mixtape blueprints.
    public static var mixtapes: URL { applicationSupport().appending(path: "Mixtapes", directoryHint: .isDirectory) }
    /// Owner-only (`0600`) local credential storage for user-provided API keys and OAuth tokens.
    public static func credentialsFile(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        applicationSupport(environment: environment).appending(path: "credentials.json")
    }
}
