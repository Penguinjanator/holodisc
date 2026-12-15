// swift-tools-version: 6.0
import Foundation
import PackageDescription

// In the monorepo, link the sibling `packages/feedback-swift` package for the native
// Send Feedback sheet. In standalone open-source checkouts, build with zero external
// dependencies and route Send Feedback to GitHub Issues.
let monorepoFeedbackPath = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("../../../packages/feedback-swift/Package.swift")
    .standardizedFileURL.path
let hasMonorepoFeedback = FileManager.default.fileExists(atPath: monorepoFeedbackPath)

var packageDependencies: [Package.Dependency] = []
var macTargetDependencies: [Target.Dependency] = [
    "HoloDiscCore", "HoloDiscLiveActivityModel", "HoloDiscInstallerSupport",
]
var macSwiftSettings: [SwiftSetting] = []
var testTargetDependencies: [Target.Dependency] = [
    "HoloDiscCore", "HoloDiscLiveActivityModel", "CHoloDiscFast", "HoloDiscInstallerSupport",
]
var testTargetSwiftSettings: [SwiftSetting] = []

if hasMonorepoFeedback {
    packageDependencies.append(.package(path: "../../../packages/feedback-swift"))
    macTargetDependencies.append(.product(name: "CosmoFeedbackCore", package: "feedback-swift"))
    macTargetDependencies.append(.product(name: "CosmoFeedbackUI", package: "feedback-swift"))
    macSwiftSettings.append(.define("HOLODISC_MONOREPO_FEEDBACK"))
    testTargetDependencies.append(.product(name: "CosmoFeedbackCore", package: "feedback-swift"))
}

// In the monorepo, link `packages/holodisc-format-swift` into tests so wire compatibility
// with Wishbox is verified continuously while keeping standalone OSS builds zero-dependency.
let monorepoFormatPath = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("../../../packages/holodisc-format-swift/Package.swift")
    .standardizedFileURL.path
if FileManager.default.fileExists(atPath: monorepoFormatPath) {
    packageDependencies.append(.package(path: "../../../packages/holodisc-format-swift"))
    testTargetDependencies.append(.product(name: "HoloDiscFormat", package: "holodisc-format-swift"))
    testTargetSwiftSettings.append(.define("HOLODISC_MONOREPO_FORMAT"))
}

let package = Package(
    name: "HoloDisc",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "HoloDiscMac", targets: ["HoloDiscMac"]),
        .executable(name: "HoloDiscLiveActivity", targets: ["HoloDiscLiveActivity"]),
        .executable(name: "HoloDiscInstaller", targets: ["HoloDiscInstaller"]),
        .executable(name: "holodisc-mcp", targets: ["HoloDiscMCP"]),
        .library(name: "HoloDiscCore", targets: ["HoloDiscCore"]),
        .library(name: "HoloDiscLiveActivityModel", targets: ["HoloDiscLiveActivityModel"]),
        .library(name: "HoloDiscStudio", targets: ["HoloDiscStudio"]),
    ],
    dependencies: packageDependencies,
    targets: [
        .target(
            name: "HoloDiscLiveActivityModel"
        ),
        .target(
            name: "CSCSIBurner",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
            ]
        ),
        .target(
            name: "CHoloDiscFast",
            cSettings: [
                .unsafeFlags(["-O3"]),
            ]
        ),
        .target(
            name: "HoloDiscCore",
            dependencies: ["CSCSIBurner", "CHoloDiscFast", "HoloDiscLiveActivityModel"],
            resources: [
                .copy("Resources/StarterMeshes"),
                .copy("Resources/DrivePhoto.js"),
                .copy("Resources/DriveTest.js"),
            ],
            linkerSettings: [
                .linkedFramework("CoreText"),
                .linkedFramework("ModelIO"),
                .linkedFramework("Metal"),
                .linkedFramework("ImageIO"),
                .linkedFramework("JavaScriptCore"),
                .linkedFramework("Security"),
                .linkedFramework("CoreML"),
            ]
        ),
        .target(
            name: "HoloDiscStudio",
            dependencies: macTargetDependencies,
            path: "Sources/HoloDiscMac",
            resources: [
                .copy("Resources/AppIcons"),
            ],
            swiftSettings: macSwiftSettings,
            linkerSettings: [
                .linkedFramework("MetalKit"),
                .linkedFramework("AppKit"),
                .linkedFramework("AuthenticationServices"),
                .linkedFramework("Network"),
                .linkedFramework("UserNotifications"),
            ]
        ),
        .executableTarget(
            name: "HoloDiscMac",
            dependencies: ["HoloDiscStudio"],
            path: "Sources/HoloDiscMacEntry"
        ),
        .executableTarget(
            name: "HoloDiscLiveActivity",
            dependencies: ["HoloDiscLiveActivityModel"],
            swiftSettings: [
                .unsafeFlags(["-application-extension"]),
            ],
            linkerSettings: [
                .linkedFramework("SwiftUI"),
                .linkedFramework("WidgetKit"),
                .unsafeFlags(["-Xlinker", "-application_extension"]),
            ]
        ),
        .target(name: "HoloDiscInstallerSupport"),
        .executableTarget(
            name: "HoloDiscInstaller",
            dependencies: ["HoloDiscInstallerSupport"],
            linkerSettings: [
                .linkedFramework("AppKit"),
            ]
        ),
        .executableTarget(
            name: "HoloDiscMCP",
            dependencies: ["HoloDiscCore"]
        ),
        .testTarget(
            name: "HoloDiscTests",
            dependencies: testTargetDependencies,
            swiftSettings: testTargetSwiftSettings
        ),
    ],
    swiftLanguageModes: [.v6]
)
