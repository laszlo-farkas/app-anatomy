import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// The bundle inspection, tested against bundles built for the purpose.
///
/// Every case here is a shape a real application can have and most of them are shapes that are
/// awkward to find installed: a missing executable, a corrupt plist, a symlink loop, a folder
/// macOS gives no meaning to. Testing against whatever happens to be in /Applications would make
/// these tests pass or fail depending on the machine.
final class BundleAnatomyTests: XCTestCase {
    private var fixture: BundleFixture!

    override func tearDown() {
        fixture?.remove()
        fixture = nil
        super.tearDown()
    }

    /// Builds a bundle, scans it and explains it — the whole path the application takes.
    private func analyze(_ bundle: BundleFixture, signature: CodeSignature? = nil) async throws -> BundleAnatomy {
        let report = try AnatomyEngine().inspect(at: bundle.root)
        return await BundleAnalyzer().analyze(report: report, signature: signature)
    }

    // MARK: A normal application

    private func makeApplication() throws -> BundleFixture {
        let bundle = try BundleFixture(name: "Example.app")
        try bundle.infoPlist([
            "CFBundleIdentifier": "com.example.app",
            "CFBundleName": "Example",
            "CFBundleDisplayName": "Example App",
            "CFBundleExecutable": "Example",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "4.2.1",
            "CFBundleVersion": "1276",
            "LSMinimumSystemVersion": "14.0",
            "CFBundleDevelopmentRegion": "en",
            "CFBundleSignature": "????",
            "CFBundleIconFile": "AppIcon",
            "LSUIElement": "1",
            "LSEnvironment": ["EXAMPLE_MODE": "fast"],
            "SMPrivilegedExecutables": ["com.example.app.updater": "identifier \"x\""],
            "CFBundleURLTypes": [["CFBundleURLName": "Example Link", "CFBundleTypeRole": "Viewer",
                                  "CFBundleURLSchemes": ["example", "example-auth"]]],
            "CFBundleDocumentTypes": [["CFBundleTypeName": "Example Project", "CFBundleTypeRole": "Editor",
                                       "CFBundleTypeExtensions": ["example"],
                                       "LSItemContentTypes": ["com.example.project"]]],
            "UTExportedTypeDeclarations": [[
                "UTTypeIdentifier": "com.example.project",
                "UTTypeDescription": "Example Project",
                "UTTypeConformsTo": ["public.data"],
                "UTTypeTagSpecification": ["public.filename-extension": [".example", "exm"],
                                           "public.mime-type": "application/x-example"]]],
            "UTImportedTypeDeclarations": [[
                "UTTypeIdentifier": "public.json", "UTTypeConformsTo": "public.text"]],
        ])
        try bundle.file("Contents/MacOS/Example", contents: bundle.machO(), executable: true)
        try bundle.file("Contents/MacOS/Example Helper", contents: bundle.machO(), executable: true)
        try bundle.file("Contents/MacOS/com.example.app.updater", contents: bundle.machO(), executable: true)
        try bundle.nestedBundle("Contents/Frameworks/Sparkle.framework",
                                identifier: "org.sparkle-project.Sparkle", executable: "Sparkle",
                                versioned: true)
        try bundle.nestedBundle("Contents/Frameworks/Analytics.framework",
                                identifier: "com.vendor.Analytics", executable: "Analytics")
        try bundle.file("Contents/Frameworks/Analytics.framework/Resources/PrivacyInfo.xcprivacy",
                        contents: try PropertyListSerialization.data(fromPropertyList: [:], format: .xml, options: 0))
        try bundle.file("Contents/Frameworks/libExample.dylib", contents: bundle.machO(), executable: true)
        try bundle.nestedBundle("Contents/XPCServices/Helper.xpc", identifier: "com.example.app.helper",
                                executable: "Helper")
        try bundle.nestedBundle("Contents/PlugIns/Share.appex", identifier: "com.example.app.share",
                                executable: "Share",
                                extra: ["NSExtension": ["NSExtensionPointIdentifier": "com.apple.share-services"]])
        try bundle.nestedBundle("Contents/Library/LoginItems/Launcher.app",
                                identifier: "com.example.app.launcher", executable: "Launcher")
        try bundle.nestedBundle("Contents/Helpers/Updater.app", identifier: "com.other.updater",
                                executable: "Updater")
        try bundle.file("Contents/Resources/AppIcon.icns")
        try bundle.file("Contents/Resources/logo.png")
        try bundle.file("Contents/Resources/config.json")
        try bundle.file("Contents/Resources/app.js")
        try bundle.file("Contents/Resources/en.lproj/Localizable.strings")
        try bundle.file("Contents/Resources/hu.lproj/Localizable.strings")
        try bundle.file("Contents/Resources/Base.lproj/Main.storyboardc")
        try bundle.file("Contents/Resources/PrivacyInfo.xcprivacy",
                        contents: try PropertyListSerialization.data(fromPropertyList: [:], format: .xml, options: 0))
        return bundle
    }

    func testBundleTypeAndIdentity() async throws {
        fixture = try makeApplication()
        let anatomy = try await analyze(fixture)
        XCTAssertEqual(anatomy.kind, .application)
        XCTAssertEqual(anatomy.identity.bundleIdentifier, "com.example.app")
        XCTAssertEqual(anatomy.identity.displayName, "Example App")
        // Marketing version and build are separate answers and must not be conflated.
        XCTAssertEqual(anatomy.identity.version, "4.2.1")
        XCTAssertEqual(anatomy.identity.build, "1276")
        XCTAssertEqual(anatomy.metadata?.minimumSystemVersion, "14.0")
        XCTAssertEqual(anatomy.metadata?.developmentRegion, "en")
        XCTAssertEqual(anatomy.metadata?.iconName, "AppIcon")
        XCTAssertEqual(BundleKind.packageTypeName(anatomy.identity.packageType), "Application")
        XCTAssertEqual(anatomy.health, .complete)
    }

    func testComponentDiscoveryAndRoles() async throws {
        fixture = try makeApplication()
        let anatomy = try await analyze(fixture)

        func component(_ name: String) throws -> BundleComponent {
            try XCTUnwrap(anatomy.components.first { $0.name == name }, "no component named \(name)")
        }

        XCTAssertEqual(anatomy.mainExecutable?.id, "Contents/MacOS/Example")
        XCTAssertEqual(anatomy.mainExecutable?.role, .mainExecutable)
        XCTAssertEqual(try component("Example Helper").role, .helperExecutable)
        // Named in SMPrivilegedExecutables, so classified by the declaration rather than by folder.
        XCTAssertEqual(try component("com.example.app.updater").role, .privilegedHelper)
        XCTAssertEqual(try component("Sparkle.framework").type, .framework)
        XCTAssertEqual(try component("Sparkle.framework").bundleIdentifier, "org.sparkle-project.Sparkle")
        XCTAssertEqual(try component("libExample.dylib").type, .dynamicLibrary)
        XCTAssertEqual(try component("Helper.xpc").type, .xpcService)
        XCTAssertEqual(try component("Share.appex").type, .appExtension)
        XCTAssertEqual(try component("Share.appex").extensionPointName, "Share Extension")
        XCTAssertEqual(try component("Launcher.app").type, .loginItem)
        XCTAssertEqual(try component("Updater.app").type, .helperApplication)
    }

    func testFrameworkBinariesAreNotCountedAsSeparateExecutables() async throws {
        fixture = try makeApplication()
        let anatomy = try await analyze(fixture)
        // Three binaries sit in Contents/MacOS; the frameworks' own binaries belong to them.
        let executables = anatomy.components.filter { [.mainExecutable, .executable].contains($0.type) }
        XCTAssertEqual(Set(executables.map(\.name)), ["Example", "Example Helper", "com.example.app.updater"])
    }

    func testStructureAndSizesAddUp() async throws {
        fixture = try makeApplication()
        let anatomy = try await analyze(fixture)
        XCTAssertEqual(anatomy.structure.first { $0.type == .framework }?.count, 2)
        XCTAssertEqual(anatomy.structure.first { $0.type == .xpcService }?.count, 1)
        XCTAssertEqual(anatomy.structure.first { $0.type == .appExtension }?.count, 1)
        XCTAssertEqual(anatomy.structure.first { $0.type == .loginItem }?.count, 1)
        // The breakdown is shown as a whole, so it must account for every byte of the bundle.
        XCTAssertEqual(anatomy.sizeBreakdown.reduce(0) { $0 + $1.bytes }, anatomy.totalBytes)
        // And the structure rows must not bill the same bytes twice. The counts include nested
        // components; the sizes cover the outermost ones, or the rows would add up to more
        // than the bundle they describe.
        let structureBytes = anatomy.structure.reduce(0) { $0 + $1.bytes } + anatomy.resources.totalBytes
        XCTAssertLessThanOrEqual(structureBytes, anatomy.totalBytes)
        // Nesting must not be double-counted in the "largest" list.
        let largest = anatomy.largestComponents()
        XCTAssertTrue(largest.allSatisfy { $0.parentID == nil })
    }

    func testResourcesAndLocalizations() async throws {
        fixture = try makeApplication()
        let anatomy = try await analyze(fixture)
        let categories = Dictionary(uniqueKeysWithValues: anatomy.resources.categories.map { ($0.category, $0.fileCount) })
        XCTAssertEqual(categories[.icons], 1)
        XCTAssertEqual(categories[.images], 1)
        XCTAssertEqual(categories[.webAssets], 1)
        XCTAssertNotNil(categories[.configuration])
        XCTAssertEqual(Set(anatomy.resources.localizations.map(\.code)), ["en", "hu", "Base"])
        XCTAssertEqual(anatomy.resources.languageCount, 2)
        XCTAssertTrue(anatomy.resources.hasBaseLocalization)
    }

    func testPrivacyManifestsAreAttributedToTheComponentThatShipsThem() async throws {
        fixture = try makeApplication()
        let anatomy = try await analyze(fixture)
        XCTAssertEqual(anatomy.privacyManifestCount, 2)
        XCTAssertEqual(Set(anatomy.resources.privacyManifests.map(\.owner)),
                       ["Example.app", "Analytics.framework"])
        let framework = try XCTUnwrap(anatomy.components.first { $0.name == "Analytics.framework" })
        XCTAssertTrue(framework.carriesPrivacyManifest)
        XCTAssertTrue(anatomy.observations.contains { $0.type == .thirdPartyPrivacyManifest })
    }

    func testIntegrationsAreParsed() async throws {
        fixture = try makeApplication()
        let anatomy = try await analyze(fixture)
        XCTAssertEqual(anatomy.urlSchemes, ["example", "example-auth"])
        XCTAssertEqual(anatomy.metadata?.documentTypes.first?.extensions, ["example"])
        let exported = try XCTUnwrap(anatomy.metadata?.exportedTypes.first)
        XCTAssertEqual(exported.identifier, "com.example.project")
        // A leading dot in the tag specification is a spelling, not a different extension.
        XCTAssertEqual(exported.extensions, ["example", "exm"])
        XCTAssertEqual(exported.mimeTypes, ["application/x-example"])
        // UTTypeConformsTo is allowed to be a bare string as well as a list.
        XCTAssertEqual(anatomy.metadata?.importedTypes.first?.conformsTo, ["public.text"])
        XCTAssertEqual(anatomy.fileExtensions, ["example", "exm"])
    }

    func testLaunchBehaviorAndEnvironmentAreObserved() async throws {
        fixture = try makeApplication()
        let anatomy = try await analyze(fixture)
        // LSUIElement is written as the string "1" here, which is how many real apps spell it.
        XCTAssertEqual(anatomy.metadata?.launchBehavior, .agent)
        XCTAssertEqual(anatomy.metadata?.launchEnvironment.map(\.name), ["EXAMPLE_MODE"])
        XCTAssertTrue(anatomy.observations.contains { $0.type == .launchEnvironment })
        XCTAssertEqual(anatomy.metadata?.privilegedExecutables, ["com.example.app.updater"])
        let declared = try XCTUnwrap(anatomy.observations.first { $0.type == .privilegedHelperDeclared })
        // The declaration must not be reported as an installation.
        XCTAssertTrue(declared.detail.contains("separate question"))
    }

    func testRelationshipsCarryEvidence() async throws {
        fixture = try makeApplication()
        let anatomy = try await analyze(fixture)
        let service = try XCTUnwrap(anatomy.components.first { $0.name == "Helper.xpc" })
        let relationship = try XCTUnwrap(anatomy.relationships(for: service.id).first { $0.source == service.id })
        XCTAssertEqual(relationship.kind, .serviceOf)
        XCTAssertEqual(relationship.target, "Example.app")
        XCTAssertTrue(relationship.evidence.contains { $0.contains("inside the com.example.app namespace") })

        // A helper whose identifier is outside the namespace is reported as such, not omitted.
        let other = try XCTUnwrap(anatomy.components.first { $0.name == "Updater.app" })
        let outside = try XCTUnwrap(anatomy.relationships(for: other.id).first { $0.source == other.id })
        XCTAssertTrue(outside.evidence.contains { $0.contains("shares no reverse-DNS prefix") })
    }

    func testNamespaceEvidenceDistinguishesInsideFromMerelyRelated() {
        XCTAssertTrue(BundleAnalyzer.namespaceEvidence(component: "com.example.app.helper",
                                                       application: "com.example.app")
            .contains("inside the com.example.app namespace"))
        // A sibling under the same vendor is related, and saying only "outside" would read
        // like a finding when it is the ordinary way helpers are named.
        XCTAssertTrue(BundleAnalyzer.namespaceEvidence(component: "com.example.app-launcher",
                                                       application: "com.example.app")
            .contains("shares the reverse-DNS prefix com.example"))
        XCTAssertTrue(BundleAnalyzer.namespaceEvidence(component: "org.other.tool",
                                                       application: "com.example.app")
            .contains("shares no reverse-DNS prefix"))
        // The prefix must stop at the first difference, not collect every matching component.
        XCTAssertTrue(BundleAnalyzer.namespaceEvidence(component: "com.a.tool", application: "com.b.tool")
            .contains("shares no reverse-DNS prefix"))
    }

    // MARK: Awkward bundles

    func testMissingInfoPlistStillYieldsStructure() async throws {
        fixture = try BundleFixture(name: "NoPlist.app")
        try fixture.file("Contents/MacOS/NoPlist", contents: fixture.machO(), executable: true)
        try fixture.file("Contents/Resources/logo.png")
        let anatomy = try await analyze(fixture)
        XCTAssertNil(anatomy.metadata)
        XCTAssertEqual(anatomy.health, .incomplete)
        XCTAssertTrue(anatomy.observations.contains { $0.type == .missingInfoPlist })
        // The point of the case: structure survives the metadata being gone.
        XCTAssertEqual(anatomy.components.first?.name, "NoPlist")
        XCTAssertEqual(anatomy.resources.fileCount, 1)
    }

    func testCorruptInfoPlistIsReportedRatherThanThrown() async throws {
        fixture = try BundleFixture(name: "Corrupt.app")
        try fixture.corruptInfoPlist()
        try fixture.file("Contents/MacOS/Corrupt", contents: fixture.machO(), executable: true)
        let anatomy = try await analyze(fixture)
        XCTAssertNil(anatomy.metadata)
        XCTAssertNotNil(anatomy.metadataIssue)
        XCTAssertTrue(anatomy.observations.contains { $0.type == .unreadableInfoPlist })
    }

    func testDeclaredExecutableThatIsNotThere() async throws {
        fixture = try BundleFixture(name: "Gone.app")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.gone", "CFBundleExecutable": "Gone"])
        try fixture.file("Contents/Resources/logo.png")
        let anatomy = try await analyze(fixture)
        XCTAssertNil(anatomy.mainExecutable)
        XCTAssertEqual(anatomy.health, .incomplete)
        let observation = try XCTUnwrap(anatomy.observations.first { $0.type == .missingMainExecutable })
        XCTAssertTrue(observation.evidence.contains("CFBundleExecutable: Gone"))
    }

    func testFrameworkBundleInspectedOnItsOwn() async throws {
        fixture = try BundleFixture(name: "Standalone.framework")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.framework",
                               "CFBundleExecutable": "Standalone",
                               "CFBundlePackageType": "FMWK"],
                              at: "Versions/A/Resources/Info.plist")
        try fixture.file("Versions/A/Standalone", contents: fixture.machO(), executable: true)
        try fixture.symlink("Versions/Current", to: "A")
        try fixture.symlink("Standalone", to: "Versions/Current/Standalone")
        let anatomy = try await analyze(fixture)
        XCTAssertEqual(anatomy.kind, .framework)
        XCTAssertEqual(anatomy.identity.bundleIdentifier, "com.example.framework")
        // A framework keeps its binary under the version folder; the name at the top of the
        // bundle is a symlink, which the scan represents but never follows. The executable
        // reported has to be the file that is really there.
        XCTAssertEqual(anatomy.mainExecutable?.id, "Versions/A/Standalone")
        XCTAssertEqual(anatomy.mainExecutable?.type, .mainExecutable)
        XCTAssertFalse(anatomy.observations.contains { $0.type == .missingMainExecutable })
    }

    func testXPCServiceInspectedOnItsOwn() async throws {
        fixture = try BundleFixture(name: "Service.xpc")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.service",
                               "CFBundleExecutable": "Service", "CFBundlePackageType": "XPC!"])
        try fixture.file("Contents/MacOS/Service", contents: fixture.machO(), executable: true)
        let anatomy = try await analyze(fixture)
        XCTAssertEqual(anatomy.kind, .xpcService)
        XCTAssertEqual(anatomy.mainExecutable?.role, .mainExecutable)
        XCTAssertTrue(anatomy.observations.allSatisfy { $0.type != .packageTypeMismatch })
    }

    func testPackageTypeDisagreeingWithExtensionIsObserved() async throws {
        fixture = try BundleFixture(name: "Odd.app")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.odd", "CFBundlePackageType": "BNDL"])
        let anatomy = try await analyze(fixture)
        // The extension is what macOS dispatches on, so the kind follows it and the difference
        // is reported rather than resolved silently.
        XCTAssertEqual(anatomy.kind, .application)
        XCTAssertTrue(anatomy.observations.contains { $0.type == .packageTypeMismatch })
    }

    func testUnknownDirectoryIsShownNotTreatedAsAFault() async throws {
        fixture = try BundleFixture(name: "Custom.app")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.custom"])
        try fixture.directory("Contents/CustomRuntime")
        try fixture.file("Contents/CustomRuntime/runtime.dat")
        let anatomy = try await analyze(fixture)
        let custom = try XCTUnwrap(anatomy.directories.first { $0.path == "Contents/CustomRuntime" })
        XCTAssertFalse(custom.isStandard)
        XCTAssertNil(custom.purpose)
        let resources = try XCTUnwrap(anatomy.directories.first { $0.path == "Contents" })
        XCTAssertTrue(resources.isStandard)
        // An unrecognized folder is not an observation; it is ordinary.
        XCTAssertFalse(anatomy.observations.contains { $0.type == .unknownExecutable })
    }

    func testSymbolicLinkLoopDoesNotHangTheScan() async throws {
        fixture = try BundleFixture(name: "Loop.app")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.loop"])
        try fixture.directory("Contents/Frameworks")
        try fixture.symlink("Contents/Frameworks/Self", to: "../Frameworks")
        try fixture.symlink("Contents/Frameworks/Broken", to: "../Nowhere/Missing.framework")
        let anatomy = try await analyze(fixture)
        // Links are represented, never followed, so neither of these becomes a component.
        XCTAssertTrue(anatomy.components.isEmpty)
    }

    func testDeeplyNestedBundleIsFoundAndAttributedToItsParent() async throws {
        fixture = try BundleFixture(name: "Nest.app")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.nest", "CFBundleExecutable": "Nest"])
        try fixture.file("Contents/MacOS/Nest", contents: fixture.machO(), executable: true)
        try fixture.nestedBundle("Contents/Frameworks/Sparkle.framework",
                                 identifier: "org.sparkle-project.Sparkle", executable: "Sparkle")
        try fixture.nestedBundle("Contents/Frameworks/Sparkle.framework/XPCServices/Downloader.xpc",
                                 identifier: "org.sparkle-project.Downloader", executable: "Downloader")
        let anatomy = try await analyze(fixture)
        let service = try XCTUnwrap(anatomy.components.first { $0.name == "Downloader.xpc" })
        XCTAssertEqual(service.parentID, "Contents/Frameworks/Sparkle.framework")
        // The service is counted, and its bytes are not billed again beside the framework
        // that already contains them.
        let services = try XCTUnwrap(anatomy.structure.first { $0.type == .xpcService })
        XCTAssertEqual(services.count, 1)
        XCTAssertEqual(services.bytes, 0)
        XCTAssertTrue(services.hasNested)
        let framework = try XCTUnwrap(anatomy.components.first { $0.name == "Sparkle.framework" })
        XCTAssertEqual(anatomy.children(of: framework).map(\.name), ["Downloader.xpc"])
    }

    func testArchitectureGapIsObserved() async throws {
        fixture = try BundleFixture(name: "Mixed.app")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.mixed", "CFBundleExecutable": "Mixed"])
        // The main binary is arm64; the helper is x86_64 only.
        try fixture.file("Contents/MacOS/Mixed", contents: fixture.machO(), executable: true)
        try fixture.file("Contents/MacOS/Legacy", contents: fixture.machO(cpu: 0x01000007), executable: true)
        let anatomy = try await analyze(fixture)
        XCTAssertTrue(anatomy.observations.contains { $0.type == .architectureGap })
        XCTAssertEqual(anatomy.architectureGaps.map(\.name), ["Legacy"])
    }

    func testDeploymentTargetDifferenceIsObserved() async throws {
        fixture = try BundleFixture(name: "Deploy.app")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.deploy",
                               "CFBundleExecutable": "Deploy", "LSMinimumSystemVersion": "14.0"])
        try fixture.file("Contents/MacOS/Deploy", contents: fixture.machO(minimumOS: (13, 5)), executable: true)
        let anatomy = try await analyze(fixture)
        XCTAssertEqual(anatomy.mainExecutable?.builtMinimumSystem, "13.5")
        let observation = try XCTUnwrap(anatomy.observations.first { $0.type == .deploymentTargetMismatch })
        XCTAssertTrue(observation.evidence.contains("Info.plist: macOS 14.0"))
        // "Effective minimum" is the highest requirement, read numerically.
        XCTAssertEqual(anatomy.effectiveMinimumSystem, "14.0")
    }

    func testSigningIdentifierComparison() async throws {
        fixture = try makeApplication()
        let matching = try await analyze(fixture, signature: signature(identifier: "com.example.app"))
        XCTAssertEqual(matching.identity.identifierAgreement, .match)
        XCTAssertFalse(matching.observations.contains { $0.type == .identifierMismatch })

        let differing = try await analyze(fixture, signature: signature(identifier: "com.example.other"))
        XCTAssertEqual(differing.identity.identifierAgreement, .differs)
        let observation = try XCTUnwrap(differing.observations.first { $0.type == .identifierMismatch })
        XCTAssertTrue(observation.evidence.contains("Info.plist: com.example.app"))
        XCTAssertTrue(observation.evidence.contains("Code signature: com.example.other"))

        // With no signature read, the comparison is Unknown rather than a guess either way.
        let unsigned = try await analyze(fixture)
        XCTAssertEqual(unsigned.identity.identifierAgreement, .unknown)
    }

    func testVersionComparisonIsNumeric() {
        XCTAssertEqual(BundleAnatomy.compare("10.15", "9.0"), .orderedDescending)
        XCTAssertEqual(BundleAnatomy.compare("14.0", "14.0.1"), .orderedAscending)
        XCTAssertEqual(BundleAnatomy.compare("26", "26.0.0"), .orderedSame)
        // Nonsense must not crash the comparison; it sorts as zero.
        XCTAssertEqual(BundleAnatomy.compare("beta", "0"), .orderedSame)
    }

    // MARK: Raw Info.plist

    func testPropertyListTreeKeepsEveryKeyAndTellsBooleansFromNumbers() throws {
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.example.app",
            "LSUIElement": true,
            "NSAppleEventsUsageDescription": "Control other apps",
            "SomeVendorKey": ["nested": [1, 2, 3]],
            "CFBundleNumericThing": 42,
            "CFBundleBlob": Data([0, 1, 2, 3]),
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        let nodes = try BundlePropertyList.parse(data)
        let list = BundlePropertyList(nodes: nodes, url: nil)
        XCTAssertEqual(Set(nodes.map(\.key)), Set(info.keys))

        func node(_ key: String) throws -> BundlePropertyList.Node {
            try XCTUnwrap(nodes.first { $0.key == key })
        }
        // CFBoolean bridges to NSNumber; printing YES as 1 would be a lie about the file.
        XCTAssertEqual(try node("LSUIElement").value.display, "YES")
        XCTAssertEqual(try node("CFBundleNumericThing").value.display, "42")
        XCTAssertEqual(try node("CFBundleBlob").value.typeName, "Data")
        XCTAssertEqual(try node("SomeVendorKey").children?.first?.children?.count, 3)
        // An unknown key is kept and shown; it is simply undescribed.
        XCTAssertNil(try node("SomeVendorKey").definition)
        XCTAssertEqual(list.undefinedKeys, ["CFBundleBlob", "CFBundleNumericThing", "SomeVendorKey"])
        // Usage descriptions get their meaning from the privacy catalog rather than a table here.
        XCTAssertNotNil(try node("NSAppleEventsUsageDescription").definition)
        XCTAssertTrue(try node("CFBundleIdentifier").matches("bundle identifier"))
        XCTAssertFalse(try node("CFBundleIdentifier").matches("sparkle"))
    }

    func testPropertyListRejectsSomethingThatIsNotAPropertyList() {
        XCTAssertThrowsError(try BundlePropertyList.parse(Data("not a plist".utf8)))
    }

    // MARK: Helpers

    private func signature(identifier: String) -> CodeSignature {
        CodeSignature(presence: .signed, validation: .passed, identifier: identifier,
                      teamID: "ABCDE12345", certificates: [], hardenedRuntime: .yes, sandbox: .yes,
                      entitlements: [], rawEntitlements: nil, distribution: .notarized,
                      issue: nil, inspectedAt: Date())
    }
}

/// The second milestone: technology detection, duplicates, scripts, comparison and export.
///
/// Built on fixtures for the same reason as the rest — an Electron application, a bundle that
/// ships the same framework four times, or a script with an unusual shebang are all things you
/// cannot rely on finding installed.
final class BundleTechnologyTests: XCTestCase {
    private var fixture: BundleFixture!

    override func tearDown() {
        fixture?.remove()
        fixture = nil
        super.tearDown()
    }

    private func analyze(_ bundle: BundleFixture) async throws -> BundleAnatomy {
        let report = try AnatomyEngine().inspect(at: bundle.root)
        return await BundleAnalyzer().analyze(report: report, signature: nil)
    }

    // MARK: Runtimes

    func testElectronIsDetectedAndSubsumesChromiumAndNode() async throws {
        fixture = try BundleFixture(name: "Chatty.app")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.chatty", "CFBundleExecutable": "Chatty"])
        try fixture.file("Contents/MacOS/Chatty", contents: fixture.machO(), executable: true)
        try fixture.nestedBundle("Contents/Frameworks/Electron Framework.framework",
                                 identifier: "com.github.Electron", executable: "Electron Framework")
        try fixture.file("Contents/Frameworks/Electron Framework.framework/Resources/icudtl.dat")
        try fixture.file("Contents/Resources/app.asar")
        let anatomy = try await analyze(fixture)
        // Chromium and Node are what Electron *is*; reporting all three would be noise, so the
        // narrower findings fold into the one that explains them.
        XCTAssertEqual(anatomy.runtimes.map(\.kind), [.electron])
        let electron = try XCTUnwrap(anatomy.runtimes.first)
        XCTAssertTrue(electron.evidence.contains { $0.contains("Electron Framework.framework") })
        XCTAssertTrue(electron.evidence.contains { $0.contains("app.asar") })
        XCTAssertTrue(electron.evidence.contains { $0.contains("icudtl.dat") })
        XCTAssertTrue(anatomy.observations.contains { $0.type == .embeddedRuntime })
    }

    func testQtAndPythonAreDetectedFromTheirOwnFrameworks() async throws {
        fixture = try BundleFixture(name: "Science.app")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.science"])
        try fixture.nestedBundle("Contents/Frameworks/QtCore.framework",
                                 identifier: "org.qt-project.QtCore", executable: "QtCore")
        try fixture.nestedBundle("Contents/Frameworks/Python.framework",
                                 identifier: "org.python.python", executable: "Python")
        let anatomy = try await analyze(fixture)
        XCTAssertEqual(Set(anatomy.runtimes.map(\.kind)), [.qt, .python])
    }

    func testAFileMerelyNamedPythonIsNotARuntime() async throws {
        fixture = try BundleFixture(name: "Innocent.app")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.innocent"])
        try fixture.file("Contents/Resources/python")
        try fixture.file("Contents/Resources/electron-notes.txt")
        let anatomy = try await analyze(fixture)
        // Loose matching would fill this section with guesses, and a guess sitting beside real
        // evidence devalues the real evidence.
        XCTAssertTrue(anatomy.runtimes.isEmpty)
    }

    // MARK: Duplicates

    func testTheSameFrameworkShippedTwiceIsOneFinding() async throws {
        fixture = try BundleFixture(name: "Twice.app")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.twice", "CFBundleExecutable": "Twice"])
        try fixture.file("Contents/MacOS/Twice", contents: fixture.machO(), executable: true)
        try fixture.nestedBundle("Contents/Frameworks/Shared.framework",
                                 identifier: "com.vendor.Shared", executable: "Shared",
                                 extra: ["CFBundleShortVersionString": "2.0"])
        try fixture.nestedBundle("Contents/Helpers/Helper.app/Contents/Frameworks/Shared.framework",
                                 identifier: "com.vendor.Shared", executable: "Shared",
                                 extra: ["CFBundleShortVersionString": "1.0"])
        let anatomy = try await analyze(fixture)
        let duplicate = try XCTUnwrap(anatomy.duplicates.first { $0.name == "Shared.framework" })
        XCTAssertEqual(duplicate.copies, 2)
        XCTAssertEqual(duplicate.kind, .framework)
        // Two versions cannot simply be shared, and saying so is the difference between a
        // measurement and bad advice.
        XCTAssertFalse(duplicate.isSameVersion)
        XCTAssertEqual(duplicate.versionSummary, "1.0 and 2.0")
        XCTAssertTrue(anatomy.observations.contains { $0.type == .duplicateComponent })
    }

    func testResourcesOfTheSameNameButDifferentSizeAreNotDuplicates() async throws {
        fixture = try BundleFixture(name: "Localized.app")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.localized"])
        // What Electron does: one locale.pak per language, all called the same thing and none
        // of them the same file. Matching on name alone reports fifteen false duplicates and
        // buries the framework that really is shipped four times.
        try fixture.file("Contents/Resources/en.lproj/locale.pak", contents: Data(count: 2 << 20))
        try fixture.file("Contents/Resources/hu.lproj/locale.pak", contents: Data(count: 3 << 20))
        try fixture.file("Contents/Resources/a/shared.bin", contents: Data(count: 4 << 20))
        try fixture.file("Contents/Resources/b/shared.bin", contents: Data(count: 4 << 20))
        let anatomy = try await analyze(fixture)
        XCTAssertEqual(anatomy.duplicates.map(\.name), ["shared.bin"])
    }

    func testSmallRepeatedFilesAreNotReported() async throws {
        fixture = try BundleFixture(name: "Tidy.app")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.tidy"])
        try fixture.nestedBundle("Contents/XPCServices/A.xpc", identifier: "com.example.tidy.a", executable: "A")
        try fixture.nestedBundle("Contents/XPCServices/B.xpc", identifier: "com.example.tidy.b", executable: "B")
        let anatomy = try await analyze(fixture)
        // Every component ships an Info.plist; listing those would bury anything that matters.
        XCTAssertFalse(anatomy.duplicates.contains { $0.name == "Info.plist" })
    }

    func testComparingBytesSettlesWhatNameAndSizeCannot() throws {
        fixture = try BundleFixture(name: "Bytes.app")
        let same1 = try fixture.file("a.bin", contents: Data(repeating: 7, count: 4096))
        let same2 = try fixture.file("b.bin", contents: Data(repeating: 7, count: 4096))
        var different = Data(repeating: 7, count: 4096)
        different[4095] = 8
        let other = try fixture.file("c.bin", contents: different)
        XCTAssertEqual(BundleDuplicateDetector.areIdentical(same1, same2), true)
        XCTAssertEqual(BundleDuplicateDetector.areIdentical(same1, other), false)
        XCTAssertNil(BundleDuplicateDetector.areIdentical(same1, fixture.root.appendingPathComponent("nope.bin")))
    }

    // MARK: Scripts

    func testShebangIsReadRatherThanGuessedFromTheExtension() async throws {
        fixture = try BundleFixture(name: "Scripted.app")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.scripted"])
        try fixture.file("Contents/Resources/setup", contents: Data("#!/usr/bin/env python3\nprint(1)\n".utf8),
                         executable: true)
        try fixture.file("Contents/Resources/run.sh", contents: Data("#!/bin/bash\necho hi\n".utf8),
                         executable: true)
        try fixture.file("Contents/Resources/notes.sh", contents: Data("echo no shebang\n".utf8))
        let anatomy = try await analyze(fixture)
        let byPath = Dictionary(uniqueKeysWithValues: anatomy.scripts.map { ($0.path, $0) })
        // No extension at all, and still correctly identified as Python.
        let setup = try XCTUnwrap(byPath["Contents/Resources/setup"])
        XCTAssertEqual(setup.language, .python)
        XCTAssertEqual(setup.interpreter, "/usr/bin/env python3")
        XCTAssertTrue(setup.isExecutable)
        XCTAssertEqual(byPath["Contents/Resources/run.sh"]?.language, .shell)
        // Present, but not executable — which is a different fact and is reported as one.
        let notes = try XCTUnwrap(byPath["Contents/Resources/notes.sh"])
        XCTAssertFalse(notes.isExecutable)
        XCTAssertNil(notes.interpreter)
        XCTAssertEqual(anatomy.executableScripts.count, 2)
        XCTAssertTrue(anatomy.observations.contains { $0.type == .executableScript })
    }

    func testOrdinaryJavaScriptResourcesAreNotReportedAsScripts() async throws {
        fixture = try BundleFixture(name: "Web.app")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.web"])
        try fixture.file("Contents/Resources/bundle.js", contents: Data("var x = 1\n".utf8))
        try fixture.file("Contents/Resources/vendor.js", contents: Data("var y = 2\n".utf8))
        let anatomy = try await analyze(fixture)
        // An Electron app ships tens of thousands of these and none of them is a shell script.
        XCTAssertTrue(anatomy.scripts.isEmpty)
    }

    func testACompiledBinaryWithNoExtensionIsNotMistakenForAScript() async throws {
        fixture = try BundleFixture(name: "Binary.app")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.binary", "CFBundleExecutable": "Binary"])
        try fixture.file("Contents/MacOS/Binary", contents: fixture.machO(), executable: true)
        let anatomy = try await analyze(fixture)
        XCTAssertTrue(anatomy.scripts.isEmpty)
    }

    // MARK: Icon

    func testTheIconReportedIsTheFileTheBundleShips() async throws {
        fixture = try BundleFixture(name: "Pretty.app")
        // Declared without the extension, which is the common spelling.
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.pretty", "CFBundleIconFile": "AppIcon"])
        try fixture.file("Contents/Resources/AppIcon.icns")
        let anatomy = try await analyze(fixture)
        XCTAssertEqual(anatomy.iconPath, "Contents/Resources/AppIcon.icns")

        fixture.remove()
        fixture = try BundleFixture(name: "Catalog.app")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.catalog", "CFBundleIconName": "Icon"])
        try fixture.file("Contents/Resources/Assets.car")
        // A helper's own catalog, three folders down. Matching by suffix would report this as
        // the application's icon, which is what it did before this test existed.
        try fixture.file("Contents/Library/LoginItems/Launcher.app/Contents/Resources/Assets.car")
        let catalog = try await analyze(fixture)
        XCTAssertEqual(catalog.iconPath, "Contents/Resources/Assets.car")

        fixture.remove()
        fixture = try BundleFixture(name: "Missing.app")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.missing", "CFBundleIconFile": "Nope"])
        let missing = try await analyze(fixture)
        // Declaring an icon and shipping one are separate facts, and this is the second.
        XCTAssertEqual(missing.metadata?.iconName, "Nope")
        XCTAssertNil(missing.iconPath)
    }

    // MARK: Comparison and export

    func testComparisonReportsWhatMovedAndIgnoresWhatDidNot() async throws {
        fixture = try BundleFixture(name: "Before.app")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.app", "CFBundleExecutable": "App",
                               "CFBundleShortVersionString": "1.4", "CFBundleVersion": "100",
                               "CFBundleURLTypes": [["CFBundleURLSchemes": ["old"]]]])
        try fixture.file("Contents/MacOS/App", contents: fixture.machO(), executable: true)
        try fixture.nestedBundle("Contents/Frameworks/Kept.framework", identifier: "com.v.kept", executable: "Kept")
        try fixture.nestedBundle("Contents/XPCServices/Legacy.xpc", identifier: "com.example.app.legacy",
                                 executable: "Legacy")
        let before = try await analyze(fixture)

        let after = try BundleFixture(name: "After.app")
        defer { after.remove() }
        try after.infoPlist(["CFBundleIdentifier": "com.example.app", "CFBundleExecutable": "App",
                             "CFBundleShortVersionString": "1.5", "CFBundleVersion": "120",
                             "CFBundleURLTypes": [["CFBundleURLSchemes": ["old", "new"]]]])
        try after.file("Contents/MacOS/App", contents: after.machO(), executable: true)
        try after.nestedBundle("Contents/Frameworks/Kept.framework", identifier: "com.v.kept", executable: "Kept")
        try after.nestedBundle("Contents/Frameworks/SomeSDK.framework", identifier: "com.v.sdk", executable: "SomeSDK")
        let afterReport = try AnatomyEngine().inspect(at: after.root)
        let right = await BundleAnalyzer().analyze(report: afterReport, signature: nil)

        let comparison = BundleComparison.compare(before, right)
        XCTAssertTrue(comparison.hasDifferences)

        func change(_ group: BundleComparison.Change.Group, _ field: String, _ kind: BundleComparison.Change.Kind) -> BundleComparison.Change? {
            comparison.differences(in: group).first { $0.field == field && $0.kind == kind }
        }
        XCTAssertEqual(change(.identity, "Version", .changed)?.after, "1.5")
        XCTAssertEqual(change(.identity, "Build", .changed)?.after, "120")
        XCTAssertEqual(change(.components, "Framework", .added)?.after, "SomeSDK.framework")
        XCTAssertEqual(change(.components, "XPC Service", .removed)?.before, "Legacy.xpc")
        XCTAssertEqual(change(.integrations, "URL Scheme", .added)?.after, "new")
        // A framework present on both sides is not reported as added or removed.
        XCTAssertFalse(comparison.differences.contains { $0.before == "Kept.framework" || $0.after == "Kept.framework" })
        // The identifier did not move, so it appears only among the unchanged.
        XCTAssertFalse(comparison.differences.contains { $0.field == "Bundle Identifier" })
        XCTAssertTrue(comparison.changes.contains { $0.field == "Bundle Identifier" && $0.kind == .unchanged })
        XCTAssertTrue(comparison.markdown().contains("SomeSDK.framework"))
    }

    func testComparingABundleWithItselfFindsNothing() async throws {
        fixture = try BundleFixture(name: "Same.app")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.same", "CFBundleExecutable": "Same"])
        try fixture.file("Contents/MacOS/Same", contents: fixture.machO(), executable: true)
        let anatomy = try await analyze(fixture)
        let comparison = BundleComparison.compare(anatomy, anatomy)
        XCTAssertFalse(comparison.hasDifferences)
        XCTAssertEqual(comparison.sizeDelta, 0)
        XCTAssertTrue(comparison.markdown().contains("No differences"))
    }

    func testExportCarriesTheAnalysisAndItsQualifications() async throws {
        fixture = try BundleFixture(name: "Exported.app")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.exported", "CFBundleExecutable": "Exported",
                               "LSMinimumSystemVersion": "14.0",
                               "CFBundleURLTypes": [["CFBundleURLSchemes": ["exported"]]]])
        try fixture.file("Contents/MacOS/Exported", contents: fixture.machO(), executable: true)
        try fixture.nestedBundle("Contents/Frameworks/Kit.framework", identifier: "com.v.kit", executable: "Kit")
        let anatomy = try await analyze(fixture)

        let json = try BundleExport.json(anatomy)
        // Decoded with the exporter's own reader: a format only one side understands is not a
        // format, and a pipeline parsing this output is the one who finds that out.
        let decoded = try BundleExport.decode(json)
        XCTAssertEqual(decoded.identity.bundleIdentifier, "com.example.exported")
        XCTAssertEqual(decoded.bundleType, "macOS Application")
        XCTAssertEqual(decoded.urlSchemes, ["exported"])
        XCTAssertTrue(decoded.components.contains { $0.name == "Kit.framework" })
        XCTAssertTrue(decoded.components.contains { $0.role == "Main Executable" })
        // The qualification travels with the facts, so a reader who only sees the JSON is told
        // the same thing everyone else is told.
        XCTAssertTrue(decoded.disclaimer.contains("Nothing was executed"))

        let markdown = BundleExport.markdown(anatomy)
        XCTAssertTrue(markdown.contains("# Exported.app"))
        XCTAssertTrue(markdown.contains("com.example.exported"))
        XCTAssertTrue(markdown.contains("Kit.framework"))
        XCTAssertTrue(markdown.contains("Nothing was executed"))
    }

    // MARK: Standalone bundles

    func testNonApplicationBundlesCanBeOpenedDirectly() async throws {
        for name in ["Thing.framework", "Service.xpc", "Share.appex", "Plug.bundle", "Old.prefpane"] {
            let bundle = try BundleFixture(name: name)
            defer { bundle.remove() }
            try bundle.infoPlist(["CFBundleIdentifier": "com.example.\(bundle.root.pathExtension)"])
            let application = try await ApplicationScanner().application(at: bundle.root)
            // Anything but an app keeps its extension in its name: "Sparkle" and
            // "Sparkle.framework" are not interchangeable to somebody inspecting one.
            XCTAssertEqual(application.name, name)
        }
    }

    func testSomethingThatIsNotABundleIsStillRefused() async throws {
        fixture = try BundleFixture(name: "NotABundle.txt")
        do {
            _ = try await ApplicationScanner().application(at: fixture.root)
            XCTFail("a directory that is not a bundle should not be inspectable")
        } catch {}
    }

    // MARK: Treemap

    func testTreemapCoversItsBoundsWithoutOverlapping() {
        let items = [
            BundleTreemapLayout.Item(id: "a", title: "A", bytes: 500, symbol: nil),
            BundleTreemapLayout.Item(id: "b", title: "B", bytes: 300, symbol: nil),
            BundleTreemapLayout.Item(id: "c", title: "C", bytes: 150, symbol: nil),
            BundleTreemapLayout.Item(id: "d", title: "D", bytes: 50, symbol: nil),
        ]
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 200)
        let placed = BundleTreemapLayout.layout(items: items, in: bounds)
        XCTAssertEqual(placed.count, items.count)
        // Every tile stays inside the frame it was given.
        for tile in placed {
            XCTAssertTrue(bounds.insetBy(dx: -0.5, dy: -0.5).contains(tile.rect), "\(tile.item.id) escaped its bounds")
        }
        // Area is the encoding, so the areas have to be proportional to the values.
        let total = placed.reduce(0.0) { $0 + Double($1.rect.width * $1.rect.height) }
        XCTAssertEqual(total, Double(bounds.width * bounds.height), accuracy: 1)
        let a = try? XCTUnwrap(placed.first { $0.item.id == "a" })
        XCTAssertEqual(Double(a!.rect.width * a!.rect.height), 0.5 * total, accuracy: 1)
        // No two tiles may cover the same pixel.
        for (index, tile) in placed.enumerated() {
            for other in placed.dropFirst(index + 1) {
                XCTAssertFalse(tile.rect.insetBy(dx: 0.5, dy: 0.5).intersects(other.rect.insetBy(dx: 0.5, dy: 0.5)),
                               "\(tile.item.id) overlaps \(other.item.id)")
            }
        }
    }

    func testTreemapSurvivesDegenerateInput() {
        XCTAssertTrue(BundleTreemapLayout.layout(items: [], in: CGRect(x: 0, y: 0, width: 100, height: 100)).isEmpty)
        let zero = [BundleTreemapLayout.Item(id: "z", title: "Z", bytes: 0, symbol: nil)]
        XCTAssertTrue(BundleTreemapLayout.layout(items: zero, in: CGRect(x: 0, y: 0, width: 100, height: 100)).isEmpty)
        let one = [BundleTreemapLayout.Item(id: "o", title: "O", bytes: 1, symbol: nil)]
        XCTAssertTrue(BundleTreemapLayout.layout(items: one, in: .zero).isEmpty)
    }
}

/// Content digests: the part of the inspection that reads every byte, and therefore the part
/// that only ever runs when somebody asks for it.
final class BundleContentHashTests: XCTestCase {
    private var fixture: BundleFixture!

    override func tearDown() {
        fixture?.remove()
        fixture = nil
        super.tearDown()
    }

    func testFileDigestMatchesTheKnownValue() throws {
        fixture = try BundleFixture(name: "Hash.app")
        let url = try fixture.file("empty.bin", contents: Data())
        // SHA-256 of nothing, which every other tool on this machine agrees on.
        XCTAssertEqual(try BundleContentHash.file(at: url).hex,
                       "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        let abc = try fixture.file("abc.bin", contents: Data("abc".utf8))
        XCTAssertEqual(try BundleContentHash.file(at: abc).hex,
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(try BundleContentHash.file(at: abc).bytes, 3)
        XCTAssertEqual(try BundleContentHash.file(at: abc).fileCount, 1)
        XCTAssertFalse(try BundleContentHash.file(at: abc).isPartial)
    }

    func testAMissingFileFailsRatherThanHashingNothing() {
        let missing = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("no-such-file-\(UUID())")
        XCTAssertThrowsError(try BundleContentHash.file(at: missing))
    }

    func testComponentDigestIsStableAndCoversEveryFile() throws {
        fixture = try BundleFixture(name: "Component.app")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.component"])
        try fixture.file("Contents/MacOS/Component", contents: Data("binary".utf8), executable: true)
        try fixture.file("Contents/Resources/a.txt", contents: Data("a".utf8))
        try fixture.file("Contents/Resources/b.txt", contents: Data("b".utf8))

        let first = try BundleContentHash.component(at: fixture.root)
        let second = try BundleContentHash.component(at: fixture.root)
        // Enumeration order is not content order; the digest must not depend on it.
        XCTAssertEqual(first.hex, second.hex)
        XCTAssertEqual(first.fileCount, 4)
        XCTAssertFalse(first.isPartial)
    }

    func testEditingAFileChangesTheDigest() throws {
        fixture = try BundleFixture(name: "Edited.app")
        try fixture.file("Contents/Resources/a.txt", contents: Data("a".utf8))
        let before = try BundleContentHash.component(at: fixture.root)
        try fixture.file("Contents/Resources/a.txt", contents: Data("A".utf8))
        XCTAssertNotEqual(try BundleContentHash.component(at: fixture.root).hex, before.hex)
    }

    func testMovingAFileChangesTheDigest() throws {
        fixture = try BundleFixture(name: "Moved.app")
        try fixture.file("Contents/Resources/a.txt", contents: Data("a".utf8))
        let before = try BundleContentHash.component(at: fixture.root)
        try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("Contents/Resources/a.txt"))
        try fixture.file("Contents/Resources/renamed.txt", contents: Data("a".utf8))
        // The path is part of what is sealed: a bundle with the same bytes in different places
        // is a different bundle, and a digest that said otherwise would be useless for a diff.
        XCTAssertNotEqual(try BundleContentHash.component(at: fixture.root).hex, before.hex)
    }

    func testSymbolicLinksContributeTheirTargetAndAreNotFollowed() throws {
        fixture = try BundleFixture(name: "Linked.framework")
        try fixture.file("Versions/A/Linked", contents: Data("code".utf8), executable: true)
        try fixture.symlink("Versions/Current", to: "A")
        let before = try BundleContentHash.component(at: fixture.root)

        // Repointing the link changes nothing about the bytes on disk and everything about
        // what the framework resolves to, so the digest has to move.
        try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("Versions/Current"))
        try fixture.file("Versions/B/Linked", contents: Data("code".utf8), executable: true)
        try fixture.symlink("Versions/Current", to: "B")
        XCTAssertNotEqual(try BundleContentHash.component(at: fixture.root).hex, before.hex)
    }

    func testABudgetProducesAPartialDigestRatherThanASilentOne() throws {
        fixture = try BundleFixture(name: "Many.app")
        for index in 0..<12 {
            try fixture.file("Contents/Resources/file\(index).txt", contents: Data("\(index)".utf8))
        }
        let digest = try BundleContentHash.component(at: fixture.root, limit: 5)
        // A digest over part of a bundle is not a digest of that bundle, and a comparison built
        // on one presented as the other would be wrong everywhere.
        XCTAssertTrue(digest.isPartial)
        XCTAssertLessThanOrEqual(digest.fileCount, 5)
        XCTAssertFalse(try BundleContentHash.component(at: fixture.root).isPartial)
    }

    func testHashingIsCancellable() async throws {
        fixture = try BundleFixture(name: "Big.app")
        for index in 0..<200 {
            try fixture.file("Contents/Resources/f\(index).bin", contents: Data(count: 4096))
        }
        let root = fixture.root
        let task = Task.detached { try BundleContentHash.component(at: root) }
        task.cancel()
        do {
            _ = try await task.value
        } catch is CancellationError {
            return
        } catch {
            XCTFail("expected cancellation, got \(error)")
        }
        // Finishing before the cancel landed is acceptable; hanging is not.
    }

    // MARK: Comparison with digests

    func testComparisonTellsARebuildFromSomethingThatActuallyChanged() async throws {
        func build(_ name: String, framework: Data) throws -> BundleFixture {
            let bundle = try BundleFixture(name: name)
            try bundle.infoPlist(["CFBundleIdentifier": "com.example.app", "CFBundleExecutable": "App",
                                  "CFBundleShortVersionString": "1.0"])
            try bundle.file("Contents/MacOS/App", contents: bundle.machO(), executable: true)
            try bundle.nestedBundle("Contents/Frameworks/Kit.framework", identifier: "com.v.kit",
                                    executable: "Kit")
            try bundle.file("Contents/Frameworks/Kit.framework/Contents/Resources/data.bin", contents: framework)
            return bundle
        }

        func analyse(_ bundle: BundleFixture) async throws -> BundleAnatomy {
            let report = try AnatomyEngine().inspect(at: bundle.root)
            return await BundleAnalyzer().analyze(report: report, signature: nil)
        }

        // Same size, same version, different bytes — which is exactly the case version and size
        // cannot distinguish and the whole reason a digest option exists.
        fixture = try build("Left.app", framework: Data(repeating: 1, count: 1024))
        let right = try build("Right.app", framework: Data(repeating: 2, count: 1024))
        defer { right.remove() }
        let left = try await analyse(fixture)
        let after = try await analyse(right)

        let plain = BundleComparison.compare(left, after)
        XCTAssertFalse(plain.hasContentDigests)
        XCTAssertFalse(plain.differences.contains { $0.field.contains("Kit.framework") })

        func digests(_ anatomy: BundleAnatomy) throws -> [String: BundleContentHash.Digest] {
            var result: [String: BundleContentHash.Digest] = [:]
            for component in anatomy.components {
                result[component.id] = try BundleContentHash.component(at: component.url)
            }
            return result
        }
        let hashed = BundleComparison.compare(
            left, after, digests: .init(left: try digests(left), right: try digests(after)))
        XCTAssertTrue(hashed.hasContentDigests)
        let change = try XCTUnwrap(hashed.differences.first { $0.field == "Kit.framework contents" })
        XCTAssertEqual(change.kind, .changed)
        XCTAssertNotEqual(change.before, change.after)
        // The main executable is byte-identical in both, so it must not be reported as changed.
        XCTAssertFalse(hashed.differences.contains { $0.field == "App contents" })
        XCTAssertTrue(hashed.changes.contains { $0.field == "App contents" && $0.kind == .unchanged })
    }

    func testComparisonReportsAComponentThatGrewWithoutADigest() async throws {
        func build(_ name: String, padding: Int) throws -> BundleFixture {
            let bundle = try BundleFixture(name: name)
            try bundle.infoPlist(["CFBundleIdentifier": "com.example.app", "CFBundleExecutable": "App"])
            try bundle.file("Contents/MacOS/App", contents: bundle.machO(), executable: true)
            try bundle.nestedBundle("Contents/Frameworks/Kit.framework", identifier: "com.v.kit",
                                    executable: "Kit")
            try bundle.file("Contents/Frameworks/Kit.framework/Contents/Resources/pad.bin",
                            contents: Data(count: padding))
            return bundle
        }
        fixture = try build("Small.app", padding: 1024)
        let bigger = try build("Big.app", padding: 8192)
        defer { bigger.remove() }
        let left = await BundleAnalyzer().analyze(report: try AnatomyEngine().inspect(at: fixture.root), signature: nil)
        let right = await BundleAnalyzer().analyze(report: try AnatomyEngine().inspect(at: bigger.root), signature: nil)

        // Size costs nothing to compare, so it is always reported — the digest is only needed
        // for the case where the size did not move.
        let comparison = BundleComparison.compare(left, right)
        let change = try XCTUnwrap(comparison.differences.first { $0.field == "Kit.framework size" })
        XCTAssertEqual(change.kind, .changed)
    }

    func testExportCarriesDigestsOnlyWhenAsked() async throws {
        fixture = try BundleFixture(name: "Digested.app")
        try fixture.infoPlist(["CFBundleIdentifier": "com.example.digested", "CFBundleExecutable": "Digested"])
        try fixture.file("Contents/MacOS/Digested", contents: fixture.machO(), executable: true)
        let anatomy = await BundleAnalyzer().analyze(report: try AnatomyEngine().inspect(at: fixture.root),
                                                     signature: nil)
        let plain = try BundleExport.decode(try BundleExport.json(anatomy))
        XCTAssertTrue(plain.components.allSatisfy { $0.sha256 == nil })

        var digests: [String: BundleContentHash.Digest] = [:]
        for component in anatomy.components {
            digests[component.id] = try BundleContentHash.component(at: component.url)
        }
        let hashed = try BundleExport.decode(try BundleExport.json(anatomy, digests: digests))
        XCTAssertTrue(hashed.components.allSatisfy { ($0.sha256?.count ?? 0) == 64 })
    }
}
