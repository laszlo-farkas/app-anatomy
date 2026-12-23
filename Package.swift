// swift-tools-version: 6.0
import PackageDescription

// A UI-independent test harness for the read-only inspection engine.
let package = Package(
    name: "AnatomyCore",
    platforms: [.macOS("26.0")],
    products: [.library(name: "AnatomyCore", targets: ["AnatomyCore"])],
    targets: [
        .target(name: "DownloadMetadataCore", path: "SharedDownloadMetadata"),
        .target(name: "AnatomyCore", dependencies: ["DownloadMetadataCore"], path: "AppAnatomy/Engine"),
        .testTarget(name: "AnatomyCoreTests", dependencies: ["AnatomyCore"], path: "AppAnatomyTests"),
        .target(name: "QuickLookCore", dependencies: ["DownloadMetadataCore"], path: "QuickLookPreview", exclude: ["Info.plist", "QuickLookPreview.entitlements", "PreviewViewController.swift"]),
        .testTarget(name: "QuickLookCoreTests", dependencies: ["QuickLookCore"], path: "QuickLookPreviewTests")
    ]
)
