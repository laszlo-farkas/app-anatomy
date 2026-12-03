import Foundation
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// A complete application built on disk, for the integration tests every anatomy engine shares.
///
/// The point of a fixture rather than an installed application is that the shapes that matter
/// are the ones nobody ships on purpose, and the ones that are present cannot be relied upon to
/// stay present. This one has a framework the main executable links, a framework signed by
/// nobody, a helper application, an XPC service, an app extension, a login item, a privacy
/// manifest inside an embedded SDK rather than at the top, an unresolved dependency and a
/// dependency cycle — all at once, so one build serves every case.
struct AnatomyFixtureApplication {
    let fixture: BundleFixture
    var url: URL { fixture.root }

    static let bundleIdentifier = "com.example.Fixture"
    static let teamIdentifier = "ABCDE12345"
    static let vendorTeamIdentifier = "ZZZZZ99999"
    static let applicationGroup = "group.com.example.shared"
    static let keychainGroup = "ABCDE12345.com.example.shared"

    init() throws {
        fixture = try BundleFixture(name: "Fixture.app")
        try fixture.infoPlist([
            "CFBundleIdentifier": Self.bundleIdentifier,
            "CFBundleName": "Fixture",
            "CFBundleExecutable": "Fixture",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.4",
            "CFBundleVersion": "1400",
            "NSCameraUsageDescription": "To scan documents.",
        ])

        // The main executable, linking both frameworks and one name that leads nowhere.
        var main = MachOFixture(cpu: 0x0100000c, subtype: 0, fileType: 2)
        main.add(MachOFixture.rpath("@executable_path/../Frameworks"))
        main.add(MachOFixture.dylib("@rpath/Alpha.framework/Versions/A/Alpha"))
        main.add(MachOFixture.dylib("@rpath/Beta.framework/Versions/A/Beta"))
        main.add(MachOFixture.dylib("@rpath/Missing.framework/Versions/A/Missing"))
        main.add(MachOFixture.dylib("/usr/lib/libSystem.B.dylib"))
        main.add(MachOFixture.buildVersion(platform: 1, minimum: 14 << 16, sdk: 14 << 16))
        try fixture.file("Contents/MacOS/Fixture", contents: main.data(), executable: true)

        // Alpha links Beta and Beta links Alpha: a cycle, which a real dependency graph can
        // contain and which the model has to survive.
        try framework("Alpha", links: ["@rpath/Beta.framework/Versions/A/Beta"])
        try framework("Beta", links: ["@rpath/Alpha.framework/Versions/A/Alpha"])

        // An embedded SDK carrying its own privacy manifest, which is the case the privacy
        // relationships exist to tell apart from the application's own declarations.
        try framework("Analytics", links: [])
        try fixture.file("Contents/Frameworks/Analytics.framework/Versions/A/Resources/PrivacyInfo.xcprivacy",
                         contents: try manifest())

        try fixture.nestedBundle("Contents/Library/LoginItems/Fixture Launcher.app",
                                 identifier: "\(Self.bundleIdentifier).launcher", executable: "Fixture Launcher")
        try fixture.nestedBundle("Contents/Helpers/Fixture Helper.app",
                                 identifier: "\(Self.bundleIdentifier).helper", executable: "Fixture Helper")
        try fixture.nestedBundle("Contents/XPCServices/Sync.xpc",
                                 identifier: "\(Self.bundleIdentifier).sync", executable: "Sync")
        try fixture.nestedBundle("Contents/PlugIns/Share.appex",
                                 identifier: "\(Self.bundleIdentifier).share", executable: "Share",
                                 extra: ["NSExtension": ["NSExtensionPointIdentifier": "com.apple.share-services"]])

        try fixture.file("Contents/Resources/Assets.car")
        try fixture.file("Contents/Resources/icon.icns")
    }

    func remove() { fixture.remove() }

    private func framework(_ name: String, links: [String]) throws {
        var binary = MachOFixture(cpu: 0x0100000c, subtype: 0, fileType: 6)
        binary.add(MachOFixture.rpath("@executable_path/../Frameworks"))
        for link in links { binary.add(MachOFixture.dylib(link)) }
        binary.add(MachOFixture.buildVersion(platform: 1, minimum: 14 << 16, sdk: 14 << 16))
        let relative = "Contents/Frameworks/\(name).framework"
        let info: [String: Any] = ["CFBundleIdentifier": "com.example.\(name.lowercased())",
                                   "CFBundleName": name, "CFBundleExecutable": name,
                                   "CFBundlePackageType": "FMWK"]
        try fixture.file("\(relative)/Versions/A/Resources/Info.plist",
                         contents: try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0))
        try fixture.file("\(relative)/Versions/A/\(name)", contents: binary.data(), executable: true)
        try fixture.symlink("\(relative)/Versions/Current", to: "A")
        try fixture.symlink("\(relative)/\(name)", to: "Versions/Current/\(name)")
        try fixture.symlink("\(relative)/Resources", to: "Versions/Current/Resources")
    }

    private func manifest() throws -> Data {
        let contents: [String: Any] = [
            "NSPrivacyTracking": true,
            "NSPrivacyTrackingDomains": ["analytics.example.com"],
            "NSPrivacyCollectedDataTypes": [[
                "NSPrivacyCollectedDataType": "NSPrivacyCollectedDataTypeDeviceID",
                "NSPrivacyCollectedDataTypeLinked": true,
                "NSPrivacyCollectedDataTypeTracking": true,
                "NSPrivacyCollectedDataTypePurposes": ["NSPrivacyCollectedDataTypePurposeAnalytics"],
            ]],
            "NSPrivacyAccessedAPITypes": [[
                "NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryUserDefaults",
                "NSPrivacyAccessedAPITypeReasons": ["CA92.1"],
            ]],
        ]
        return try PropertyListSerialization.data(fromPropertyList: contents, format: .xml, options: 0)
    }

    /// The file scan and the bundle analysis, which every contributor test starts from.
    func inputs() async throws -> ApplicationAnatomyEngine.Inputs {
        var inputs = ApplicationAnatomyEngine.Inputs()
        let report = try AnatomyEngine().inspect(at: url)
        inputs.bundle = await BundleAnalyzer().analyze(report: report, signature: nil)
        inputs.machO = try MachOBundleAnalyzer().analyze(
            entry: url.appendingPathComponent("Contents/MacOS/Fixture"),
            components: report.root.components)
        inputs.privacy = try PrivacyInspector().inspect(at: url)
        return inputs
    }
}
