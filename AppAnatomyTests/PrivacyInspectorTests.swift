import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// The rule the whole feature exists to hold: declaration, capability, permission and activity
/// are four different answers, and none of them may be derived from another.
///
/// Most of these tests are written against a fixture bundle on disk rather than against parsed
/// dictionaries, because the questions that actually go wrong are about *where* something was
/// found — a framework's versioned Resources folder, an extension inside PlugIns, the difference
/// between the application declaring something and an embedded SDK declaring it.
final class PrivacyInspectorTests: XCTestCase {

    // MARK: - Fixtures

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrivacyFixture-\(UUID().uuidString)").appendingPathComponent("Fixture.app")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Contents/Resources"),
                                                withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    private func writeInfo(_ values: [String: Any], at relative: String = "Contents/Info.plist") throws {
        let file = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0).write(to: file)
    }

    private func writeManifest(_ values: [String: Any], at relative: String) throws {
        let file = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0).write(to: file)
    }

    /// Entitlements handed over directly: a test cannot mint a signed bundle, and the capability
    /// layer still has to be exercised.
    private struct Entitlements: PrivacyCapabilitySource {
        let values: [String: PlistValue]
        func entitlements(at url: URL) -> [Entitlement] {
            values.keys.sorted().map { Entitlement(key: $0, value: values[$0]!) }
        }
    }

    private struct NoEntitlements: PrivacyCapabilitySource {
        func entitlements(at url: URL) -> [Entitlement] { [] }
    }

    private struct FixedPermissions: PrivacyPermissionProviding {
        let state: PrivacyPermissionState
        let source: PrivacyEvidence.Source
        func permission(for category: PrivacyCategory, bundleIdentifier: String?, now: Date) -> PrivacyPermission {
            PrivacyPermission(category: category, state: state, source: source, checkedAt: now, evidence: [])
        }
    }

    private struct ObservedActivity: PrivacyActivityProviding {
        let category: PrivacyCategory
        func activity(for category: PrivacyCategory, bundleIdentifier: String?) -> PrivacyActivity {
            PrivacyActivity(category: category, state: category == self.category ? .observed : .notObserved,
                            source: .runtimeObservation, component: ".", observedAt: Date())
        }
    }

    private func inspect(entitlements: any PrivacyCapabilitySource = NoEntitlements(),
                         permissions: any PrivacyPermissionProviding = SystemPrivacyPermissionProvider(),
                         activities: any PrivacyActivityProviding = UnmonitoredPrivacyActivityProvider())
        throws -> PrivacyInspection {
        try PrivacyInspector(permissions: permissions, activities: activities,
                             entitlements: entitlements).inspect(at: root)
    }

    // MARK: - Declarations

    func testUsageDescriptionsAreCategorisedWithTheirTextAndSource() throws {
        try writeInfo([
            "CFBundleIdentifier": "com.example.Fixture", "CFBundleName": "Fixture",
            "NSCameraUsageDescription": "Used for video calls.",
            "NSMicrophoneUsageDescription": "Used for dictation.",
            "NSContactsUsageDescription": "Used to find colleagues.",
            "NSCalendarsUsageDescription": "Used to show meetings.",
            "NSPhotoLibraryUsageDescription": "Used to attach pictures.",
            "NSBluetoothAlwaysUsageDescription": "Used for accessories.",
            "NSLocalNetworkUsageDescription": "Used to find printers.",
            "NSAppleEventsUsageDescription": "Used to control Finder.",
            "NSSpeechRecognitionUsageDescription": "Used for dictation."
        ])
        let inspection = try inspect()

        let camera = try XCTUnwrap(inspection.category(.camera))
        XCTAssertEqual(camera.declarationState, .present)
        XCTAssertEqual(camera.primaryUsageDescription, "Used for video calls.")
        XCTAssertEqual(camera.declarations.first?.key, "NSCameraUsageDescription")
        XCTAssertEqual(camera.declarations.first?.component, ".")
        XCTAssertEqual(camera.declarations.first?.evidence.location, "Contents/Info.plist")
        XCTAssertEqual(camera.declarations.first?.evidence.source, .infoPlist)

        for category in [PrivacyCategory.microphone, .contacts, .calendars, .photos, .bluetooth,
                         .localNetwork, .automation, .speechRecognition] {
            XCTAssertEqual(inspection.category(category)?.declarationState, .present,
                           "\(category.rawValue) should be declared")
        }
        // Declared is never granted, and never used. This is the whole feature in one assertion.
        XCTAssertEqual(camera.permission.state, .unavailable)
        XCTAssertEqual(camera.activity.state, .notMonitored)
        XCTAssertEqual(camera.capabilityState, .notDetected)
        XCTAssertEqual(inspection.summary.grantedPermissions, 0)
        XCTAssertEqual(inspection.summary.observedActivity, 0)
    }

    func testAnAreaWithNoDeclarationIsNotPresentAndAreasMacOSCannotDeclareAreNotApplicable() throws {
        try writeInfo(["CFBundleName": "Fixture"])
        let inspection = try inspect()
        XCTAssertEqual(inspection.category(.reminders)?.declarationState, .notPresent)
        XCTAssertEqual(inspection.category(.location)?.declarationState, .notPresent)
        // Nothing declares Full Disk Access, so "Not Declared" would read as a finding.
        for category in [PrivacyCategory.accessibility, .inputMonitoring, .fullDiskAccess, .developerTools] {
            XCTAssertEqual(inspection.category(category)?.declarationState, .notApplicable)
            XCTAssertEqual(inspection.category(category)?.permission.state, .unavailable)
        }
        XCTAssertEqual(inspection.categories.count, PrivacyCategory.allCases.count,
                       "Every area is answered, including the ones with nothing in them")
    }

    func testLocationAndPhotosKeepTheirVariantsApart() throws {
        try writeInfo([
            "NSLocationWhenInUseUsageDescription": "While you are using it.",
            "NSPhotoLibraryAddUsageDescription": "To save an export."
        ])
        let inspection = try inspect()

        let location = try XCTUnwrap(inspection.category(.location))
        let whenInUse = try XCTUnwrap(location.variants.first { $0.name == "When In Use" })
        let always = try XCTUnwrap(location.variants.first { $0.name == "Always" })
        XCTAssertTrue(whenInUse.declared)
        XCTAssertFalse(always.declared)
        XCTAssertEqual(always.state, "Not Declared")

        let photos = try XCTUnwrap(inspection.category(.photos))
        XCTAssertFalse(try XCTUnwrap(photos.variants.first { $0.name == "Read Access" }).declared)
        XCTAssertTrue(try XCTUnwrap(photos.variants.first { $0.name == "Add Only" }).declared)
    }

    func testLegacyKeysAreReportedAsLegacyAndNotAsFaults() throws {
        try writeInfo(["NSBluetoothPeripheralUsageDescription": "Older Bluetooth key.",
                       "NSLocationAlwaysUsageDescription": "Older location key."])
        let inspection = try inspect()
        let bluetooth = try XCTUnwrap(inspection.category(.bluetooth)?.declarations.first)
        XCTAssertTrue(bluetooth.deprecated)
        XCTAssertEqual(bluetooth.replacementKey, "NSBluetoothAlwaysUsageDescription")
        XCTAssertEqual(inspection.category(.bluetooth)?.declarationState, .present,
                       "A legacy key is still a declaration")
        let note = try XCTUnwrap(inspection.observations.first { $0.title == "Legacy privacy key in use" })
        XCTAssertEqual(note.tone, .information, "A superseded key is not a fault")
    }

    func testUnknownPrivacyKeysAreKeptRatherThanDropped() throws {
        try writeInfo(["NSSomethingEntirelyNewUsageDescription": "A key from a later macOS."])
        let inspection = try inspect()
        let declaration = try XCTUnwrap(inspection.category(.other)?.declarations.first)
        XCTAssertEqual(declaration.key, "NSSomethingEntirelyNewUsageDescription")
        XCTAssertEqual(declaration.usageDescription, "A key from a later macOS.")
        XCTAssertFalse(declaration.isKnown)
        XCTAssertEqual(declaration.displayName, declaration.key, "An unknown key keeps its own name")
        XCTAssertTrue(inspection.observations.contains { $0.title == "Unknown privacy declaration" })
    }

    func testDeclarationsForOtherPlatformsAreMarkedRatherThanTreatedAsMissing() throws {
        try writeInfo(["NSHealthShareUsageDescription": "iOS target shares this plist."])
        let inspection = try inspect()
        XCTAssertEqual(inspection.category(.other)?.declarations.first?.availability, .otherPlatform)
        let note = try XCTUnwrap(inspection.observations.first { $0.title == "Declaration macOS does not use" })
        XCTAssertEqual(note.tone, .information)
    }

    func testBonjourServiceTypesAreReportedUnderLocalNetwork() throws {
        try writeInfo(["NSLocalNetworkUsageDescription": "To find printers.",
                       "NSBonjourServices": ["_http._tcp", "_fixture._tcp"]])
        let fact = try XCTUnwrap(inspect().category(.localNetwork)?.facts.first)
        XCTAssertEqual(fact.label, "Bonjour Services")
        XCTAssertEqual(fact.values, ["_http._tcp", "_fixture._tcp"])
        XCTAssertEqual(fact.evidence.key, "NSBonjourServices")
    }

    // MARK: - Capabilities

    func testEntitlementsBecomeCapabilitiesAndNeverDeclarations() throws {
        try writeInfo(["NSCameraUsageDescription": "Used for video calls."])
        let inspection = try inspect(entitlements: Entitlements(values: [
            "com.apple.security.device.camera": .boolean(true),
            // Explicitly not taken: a false entitlement is not a capability.
            "com.apple.security.device.audio-input": .boolean(false)
        ]))
        let camera = try XCTUnwrap(inspection.category(.camera))
        XCTAssertEqual(camera.capabilityState, .available)
        XCTAssertEqual(camera.capabilities.first?.evidence.source, .codeSignature)
        XCTAssertEqual(camera.declarations.count, 1, "The entitlement must not become a declaration")
        XCTAssertEqual(inspection.category(.microphone)?.capabilityState, .notDetected)
        // And a capability is still not a permission.
        XCTAssertEqual(camera.permission.state, .unavailable)
    }

    func testAutomationTargetsComeFromTheSandboxExceptionThatNamesThem() throws {
        try writeInfo(["NSAppleEventsUsageDescription": "To control Finder."])
        let inspection = try inspect(entitlements: Entitlements(values: [
            "com.apple.security.temporary-exception.apple-events":
                .array([.string("com.apple.finder"), .string("com.example.unknown")])
        ]))
        let fact = try XCTUnwrap(inspection.category(.automation)?.facts.first { $0.label == "Automation Targets" })
        XCTAssertEqual(fact.values, ["Finder · com.apple.finder", "com.example.unknown"],
                       "A recognised target is named; one nobody knows is shown as written")
    }

    func testPreGrantEntitlementsBecomeCapabilitiesInTheAreasTheyName() throws {
        try writeInfo(["CFBundleName": "Fixture"])
        let inspection = try inspect(entitlements: Entitlements(values: [
            "com.apple.private.tcc.allow": .array([.string("kTCCServiceScreenCapture"),
                                                   .string("kTCCServiceCamera")])
        ]))
        XCTAssertEqual(inspection.category(.screenRecording)?.capabilityState, .available)
        XCTAssertEqual(inspection.category(.camera)?.capabilityState, .available)
        XCTAssertTrue(inspection.observations.contains { $0.title == "Privacy access pre-granted by entitlement" })
        // Pre-granted code is never prompted, so it must not collect a "missing declaration".
        XCTAssertFalse(inspection.observations.contains { $0.title == "Possible missing privacy declaration" })
    }

    func testMissingDeclarationIsReportedOnlyWhereMacOSWouldActuallyPrompt() throws {
        try writeInfo(["CFBundleName": "Fixture"])
        let inspection = try inspect(entitlements: Entitlements(values: [
            "com.apple.security.device.camera": .boolean(true),
            // Networking is needed for far more than the local network, so it must not produce one.
            "com.apple.security.network.client": .boolean(true),
            // Nothing declares a folder prompt's reason the same way, so this must not either.
            "com.apple.security.files.user-selected.read-write": .boolean(true)
        ]))
        let gaps = inspection.observations.filter { $0.title == "Possible missing privacy declaration" }
        XCTAssertEqual(gaps.map(\.category), [.camera])
        XCTAssertEqual(inspection.category(.localNetwork)?.capabilityState, .available,
                       "The capability is still reported; only the observation is withheld")
    }

    func testEmptyUsageDescriptionIsReportedBecauseThePromptWouldExplainNothing() throws {
        try writeInfo(["NSCameraUsageDescription": ""])
        let inspection = try inspect()
        XCTAssertEqual(inspection.category(.camera)?.declarationState, .present)
        XCTAssertNil(inspection.category(.camera)?.primaryUsageDescription)
        XCTAssertTrue(inspection.observations.contains { $0.title == "Empty usage description" })
    }

    // MARK: - Permissions and activity

    func testEveryPermissionStateSurvivesTheProviderUnchanged() throws {
        try writeInfo(["NSCameraUsageDescription": "Used for video calls."])
        for state in PrivacyPermissionState.allCases {
            let source: PrivacyEvidence.Source = state == .unavailable ? .unavailable : .systemAPI
            let inspection = try inspect(permissions: FixedPermissions(state: state, source: source))
            let camera = try XCTUnwrap(inspection.category(.camera))
            XCTAssertEqual(camera.permission.state, state)
            XCTAssertEqual(camera.permission.source, source)
            // A declaration never moves a permission, in either direction.
            XCTAssertEqual(camera.declarationState, .present)
        }
    }

    func testPermissionCountsFollowTheProviderAndUnknownIsNeverCountedAsGranted() throws {
        try writeInfo(["NSCameraUsageDescription": "Used for video calls."])
        let granted = try inspect(permissions: FixedPermissions(state: .granted, source: .systemAPI))
        XCTAssertEqual(granted.summary.grantedPermissions, PrivacyCategory.allCases.count)
        XCTAssertEqual(granted.summary.unknownPermissions, 0)

        let denied = try inspect(permissions: FixedPermissions(state: .denied, source: .systemAPI))
        XCTAssertEqual(denied.summary.deniedPermissions, PrivacyCategory.allCases.count)

        let undetermined = try inspect(permissions: FixedPermissions(state: .notDetermined, source: .systemAPI))
        XCTAssertEqual(undetermined.summary.grantedPermissions, 0)
        XCTAssertEqual(undetermined.summary.unknownPermissions, 0,
                       "Not Determined is an answer, and not the same as Unknown")

        let unknown = try inspect(permissions: FixedPermissions(state: .unknown, source: .systemAPI))
        XCTAssertEqual(unknown.summary.unknownPermissions, PrivacyCategory.allCases.count)
        XCTAssertEqual(unknown.summary.grantedPermissions, 0)
    }

    func testTheSystemProviderSaysUnavailableWithItsReasonRatherThanGuessing() {
        let permission = SystemPrivacyPermissionProvider()
            .permission(for: .camera, bundleIdentifier: "com.example.Fixture", now: Date())
        XCTAssertEqual(permission.state, .unavailable)
        XCTAssertEqual(permission.source, .unavailable)
        XCTAssertEqual(permission.certainty, .notObservable)
        XCTAssertFalse(permission.evidence.isEmpty, "An Unknown still has to say why")
    }

    func testNotMonitoredIsNotNotObserved() throws {
        try writeInfo(["NSMicrophoneUsageDescription": "Used for dictation."])
        let quiet = try inspect()
        XCTAssertEqual(quiet.category(.microphone)?.activity.state, .notMonitored)
        XCTAssertEqual(quiet.summary.observedActivity, 0)
        XCTAssertTrue(quiet.observations.contains { $0.title == "Runtime use was not observed" })

        let watched = try inspect(activities: ObservedActivity(category: .microphone))
        XCTAssertEqual(watched.category(.microphone)?.activity.state, .observed)
        XCTAssertEqual(watched.category(.camera)?.activity.state, .notObserved)
        XCTAssertEqual(watched.summary.observedActivity, 1)
        XCTAssertFalse(watched.observations.contains { $0.title == "Runtime use was not observed" },
                       "That line is only true while nothing is watching")
    }

    func testActivityWithoutADeclarationIsTheObservationWorthMaking() throws {
        try writeInfo(["CFBundleName": "Fixture"])
        let inspection = try inspect(activities: ObservedActivity(category: .camera))
        let note = try XCTUnwrap(inspection.observations.first {
            $0.title == "Activity observed without a matching declaration"
        })
        XCTAssertEqual(note.category, .camera)
    }

    // MARK: - Privacy manifests

    private let fullManifest: [String: Any] = [
        "NSPrivacyTracking": true,
        "NSPrivacyTrackingDomains": ["example-ads.com", "analytics.example.com"],
        "NSPrivacyCollectedDataTypes": [
            ["NSPrivacyCollectedDataType": "NSPrivacyCollectedDataTypeEmailAddress",
             "NSPrivacyCollectedDataTypeLinked": true,
             "NSPrivacyCollectedDataTypeTracking": true,
             "NSPrivacyCollectedDataTypePurposes": ["NSPrivacyCollectedDataTypePurposeAppFunctionality",
                                                    "NSPrivacyCollectedDataTypePurposeAnalytics"]],
            ["NSPrivacyCollectedDataType": "NSPrivacyCollectedDataTypeDeviceID",
             "NSPrivacyCollectedDataTypeLinked": false,
             "NSPrivacyCollectedDataTypeTracking": false,
             "NSPrivacyCollectedDataTypePurposes": ["NSPrivacyCollectedDataTypePurposeThirdPartyAdvertising"]]
        ],
        "NSPrivacyAccessedAPITypes": [
            ["NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryUserDefaults",
             "NSPrivacyAccessedAPITypeReasons": ["CA92.1"]],
            ["NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryFileTimestamp",
             "NSPrivacyAccessedAPITypeReasons": ["C617.1", "ZZ99.9"]]
        ]
    ]

    func testAManifestIsParsedIntoItsDeclarations() throws {
        try writeInfo(["CFBundleName": "Fixture"])
        try writeManifest(fullManifest, at: "Contents/Resources/PrivacyInfo.xcprivacy")
        let inspection = try inspect()

        let manifest = try XCTUnwrap(inspection.manifests.first)
        XCTAssertEqual(manifest.path, "Contents/Resources/PrivacyInfo.xcprivacy")
        XCTAssertTrue(manifest.isMainApplication)
        XCTAssertEqual(manifest.tracking, true)
        XCTAssertEqual(manifest.trackingDomains, ["example-ads.com", "analytics.example.com"])

        let email = try XCTUnwrap(manifest.collectedDataTypes.first)
        XCTAssertEqual(email.displayName, "Email Address")
        XCTAssertEqual(email.group, "Contact Info")
        XCTAssertTrue(email.linkedToUser)
        XCTAssertTrue(email.usedForTracking)
        XCTAssertEqual(email.purposes, ["App Functionality", "Analytics"])

        let defaults = try XCTUnwrap(manifest.requiredReasonAPIs.first { $0.displayName == "User Defaults APIs" })
        XCTAssertEqual(defaults.reasons.first?.code, "CA92.1")
        XCTAssertNotNil(defaults.reasons.first?.explanation)

        // A code nobody has documented is shown alone rather than beside an invented meaning.
        let timestamps = try XCTUnwrap(manifest.requiredReasonAPIs.first { $0.displayName == "File Timestamp APIs" })
        XCTAssertNil(try XCTUnwrap(timestamps.reasons.last).explanation)
        XCTAssertEqual(timestamps.reasons.last?.code, "ZZ99.9")
    }

    func testTrackingDeclaredFalseIsNotTheSameAsATrackingKeyThatIsAbsent() throws {
        try writeInfo(["CFBundleName": "Fixture"])
        try writeManifest(["NSPrivacyTracking": false], at: "Contents/Resources/PrivacyInfo.xcprivacy")
        XCTAssertEqual(try inspect().manifests.first?.tracking, false)

        try writeManifest(["NSPrivacyCollectedDataTypes": []], at: "Contents/Resources/PrivacyInfo.xcprivacy")
        XCTAssertNil(try inspect().manifests.first?.tracking,
                     "A manifest that never mentions tracking must not be reported as declaring no tracking")
    }

    func testNoManifestIsAnAnswerRatherThanAnAbsence() throws {
        try writeInfo(["CFBundleName": "Fixture"])
        let inspection = try inspect()
        XCTAssertTrue(inspection.manifests.isEmpty)
        XCTAssertEqual(inspection.summary.manifests, 0)
        XCTAssertEqual(inspection.aggregate.trackingDomainCount, 0)
        XCTAssertFalse(inspection.aggregate.declaresTracking,
                       "No manifest is not a declaration that nothing is tracked")
        XCTAssertTrue(inspection.observations.contains { $0.title == "No privacy manifest found" })
    }

    func testMalformedManifestsReportTheFailureInsteadOfCrashingOrLookingEmpty() throws {
        try writeInfo(["CFBundleName": "Fixture"])
        let file = root.appendingPathComponent("Contents/Resources/PrivacyInfo.xcprivacy")
        try Data("this is not a property list".utf8).write(to: file)
        let manifest = try XCTUnwrap(try inspect().manifests.first)
        XCTAssertNotNil(manifest.issue)
        XCTAssertNil(manifest.tracking)
        XCTAssertTrue(manifest.collectedDataTypes.isEmpty)

        // An array at the root parses as a plist and is still not a manifest.
        try PropertyListSerialization.data(fromPropertyList: ["not", "a", "dictionary"], format: .xml, options: 0)
            .write(to: file)
        XCTAssertNotNil(try inspect().manifests.first?.issue)

        // Fields of the wrong type are skipped; everything else in the file is still read.
        try writeManifest(["NSPrivacyTracking": "yes please",
                           "NSPrivacyTrackingDomains": "example.com",
                           "NSPrivacyCollectedDataTypes": [["NSPrivacyCollectedDataType": 42], "nonsense"],
                           "NSFutureAppleKey": ["whatever"]],
                          at: "Contents/Resources/PrivacyInfo.xcprivacy")
        let lenient = try XCTUnwrap(try inspect().manifests.first)
        XCTAssertNil(lenient.tracking)
        XCTAssertTrue(lenient.trackingDomains.isEmpty)
        XCTAssertTrue(lenient.collectedDataTypes.isEmpty)
        XCTAssertEqual(lenient.unknownKeys, ["NSFutureAppleKey"], "A key from a later schema is kept by name")
        XCTAssertNotNil(lenient.issue)
    }

    // MARK: - Components

    func testEmbeddedComponentsKeepTheirOwnDeclarationsAndManifests() throws {
        try writeInfo(["CFBundleIdentifier": "com.example.Fixture", "CFBundleName": "Fixture",
                       "NSCameraUsageDescription": "Used for video calls."])
        try writeInfo(["CFBundleIdentifier": "com.example.Analytics",
                       "NSLocationWhenInUseUsageDescription": "The SDK wants location."],
                      at: "Contents/Frameworks/AnalyticsSDK.framework/Versions/A/Resources/Info.plist")
        try writeManifest(fullManifest,
                          at: "Contents/Frameworks/AnalyticsSDK.framework/Versions/A/Resources/PrivacyInfo.xcprivacy")
        try writeInfo(["CFBundleIdentifier": "com.example.Fixture.Share",
                       "NSPhotoLibraryUsageDescription": "The extension reads photos."],
                      at: "Contents/PlugIns/Share.appex/Contents/Info.plist")

        let inspection = try inspect()
        XCTAssertEqual(inspection.components.map(\.kind).sorted { $0.rawValue < $1.rawValue },
                       [.appExtension, .framework, .mainApplication].sorted { $0.rawValue < $1.rawValue })

        // The application declared the camera; the SDK declared location; the extension photos.
        XCTAssertEqual(inspection.declaredBy(.camera), ["."])
        XCTAssertEqual(inspection.declaredBy(.location), ["Contents/Frameworks/AnalyticsSDK.framework"])
        XCTAssertEqual(inspection.declaredBy(.photos), ["Contents/PlugIns/Share.appex"])

        // Tracking is declared by the SDK, and is attributed to the SDK.
        XCTAssertEqual(inspection.aggregate.trackingDeclaredBy, ["AnalyticsSDK.framework"])
        XCTAssertEqual(inspection.aggregate.trackingDomains["example-ads.com"], ["AnalyticsSDK.framework"])
        let note = try XCTUnwrap(inspection.observations.first { $0.title.contains("Tracking declaration found") })
        XCTAssertTrue(note.evidence.contains("does not by itself mean the application tracks anybody"))
        XCTAssertFalse(inspection.observations.contains { $0.title == "The application declares tracking" })
        XCTAssertTrue(inspection.aggregate.componentsWithoutManifest.contains("Fixture"))
    }

    func testSeveralManifestsAreAggregatedWithWhoDeclaredEachThing() throws {
        try writeInfo(["CFBundleName": "Fixture"])
        try writeManifest(["NSPrivacyTracking": false,
                           "NSPrivacyCollectedDataTypes": [["NSPrivacyCollectedDataType": "NSPrivacyCollectedDataTypeCrashData"]]],
                          at: "Contents/Resources/PrivacyInfo.xcprivacy")
        try writeInfo(["CFBundleIdentifier": "com.example.Ads"],
                      at: "Contents/Frameworks/Ads.framework/Resources/Info.plist")
        try writeManifest(fullManifest, at: "Contents/Frameworks/Ads.framework/Resources/PrivacyInfo.xcprivacy")

        let inspection = try inspect()
        XCTAssertEqual(inspection.manifests.count, 2)
        XCTAssertEqual(inspection.aggregate.collectedDataTypes["Crash Data"], ["Fixture"])
        XCTAssertEqual(inspection.aggregate.collectedDataTypes["Device ID"], ["Ads.framework"])
        XCTAssertEqual(inspection.summary.collectedDataTypes, 3)
        XCTAssertEqual(inspection.summary.trackingDomains, 2)
        XCTAssertEqual(inspection.summary.requiredReasonAPIs, 2)
    }

    // MARK: - Export

    func testTheJSONSchemaKeepsTheFourLayersApart() throws {
        try writeInfo(["CFBundleName": "Fixture", "NSCameraUsageDescription": "Used for video calls."])
        let inspection = try inspect(entitlements: Entitlements(values: [
            "com.apple.security.device.camera": .boolean(true)
        ]))
        let json = try PrivacyExport.json(inspection)
        let decoded = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual(decoded["schema"] as? String, "appanatomy.privacy/1")

        let categories = try XCTUnwrap(decoded["categories"] as? [[String: Any]])
        let camera = try XCTUnwrap(categories.first { $0["category"] as? String == "Camera" })
        XCTAssertEqual(camera["declaration"] as? String, "Present")
        XCTAssertEqual(camera["capability"] as? String, "Available")
        XCTAssertEqual(camera["permission"] as? String, "Unavailable to App Anatomy")
        XCTAssertEqual(camera["activity"] as? String, "Not Monitored")

        XCTAssertTrue(PrivacyExport.markdown(inspection).contains("Usage description: \"Used for video calls.\""))
        XCTAssertTrue(PrivacyExport.summary(inspection).contains("Declarations: 1"))
    }

    // MARK: - Comparison

    func testAVersionDiffNamesWhatAppearedAndWhatWentAway() throws {
        try writeInfo(["CFBundleShortVersionString": "1.4", "CFBundleName": "Fixture",
                       "NSContactsUsageDescription": "To find colleagues."])
        let old = try inspect()
        try writeInfo(["CFBundleShortVersionString": "1.5", "CFBundleName": "Fixture",
                       "NSMicrophoneUsageDescription": "For dictation."])
        try writeManifest(["NSPrivacyTracking": true,
                           "NSPrivacyTrackingDomains": ["analytics.example.com"]],
                          at: "Contents/Resources/PrivacyInfo.xcprivacy")
        let new = try inspect()

        let comparison = PrivacyComparison.compare(old, new)
        XCTAssertTrue(comparison.hasDifferences)
        XCTAssertEqual(comparison.leftName, "Fixture 1.4")
        XCTAssertEqual(comparison.rightName, "Fixture 1.5")

        let microphone = try XCTUnwrap(comparison.declarationChanges.first { $0.field == "NSMicrophoneUsageDescription" })
        XCTAssertEqual(microphone.kind, .added)
        let contacts = try XCTUnwrap(comparison.declarationChanges.first { $0.field == "NSContactsUsageDescription" })
        XCTAssertEqual(contacts.kind, .removed)
        XCTAssertEqual(comparison.categoryChanges.first { $0.field == "Microphone" }?.after, "Declared")

        let tracking = try XCTUnwrap(comparison.manifestChanges.first { $0.field == "Tracking" })
        XCTAssertEqual(tracking.kind, .added)
        XCTAssertTrue(comparison.observations.contains { $0.title.contains("privacy declaration") })
        // Changed, never "worse".
        XCTAssertFalse(comparison.observations.contains { $0.evidence.lowercased().contains("worse") })
    }

    // MARK: - Policy and command line

    func testAPolicyChecksOnlyWhatWasAskedAndOnlyWhatCanBeEstablished() throws {
        try writeInfo(["CFBundleName": "Fixture", "NSCameraUsageDescription": "Used for video calls."])
        try writeManifest(["NSPrivacyTracking": true], at: "Contents/Resources/PrivacyInfo.xcprivacy")
        let inspection = try inspect()

        XCTAssertTrue(PrivacyPolicy().isEmpty)
        XCTAssertTrue(PrivacyPolicy().evaluate(inspection).checks.isEmpty,
                      "A policy nobody set states nothing")

        var policy = PrivacyPolicy()
        policy.forbiddenCategories = [.camera, .microphone]
        policy.requiredCategories = [.microphone]
        policy.requiresPrivacyManifest = true
        policy.forbidsDeclaredTracking = true
        let result = policy.evaluate(inspection)
        XCTAssertFalse(result.passed)
        XCTAssertEqual(result.checks.count, 5)
        XCTAssertFalse(try XCTUnwrap(result.checks.first { $0.name.contains("absent: Camera") }).passed)
        XCTAssertTrue(try XCTUnwrap(result.checks.first { $0.name.contains("absent: Microphone") }).passed)
        XCTAssertFalse(try XCTUnwrap(result.checks.first { $0.name.contains("present: Microphone") }).passed)
        XCTAssertTrue(try XCTUnwrap(result.checks.first { $0.name == "Privacy manifest present" }).passed)
        XCTAssertFalse(try XCTUnwrap(result.checks.first { $0.name == "Tracking not declared" }).passed)
    }

    func testForbiddenDeclarationNamesTheComponentItCameFrom() throws {
        try writeInfo(["CFBundleName": "Fixture"])
        try writeInfo(["NSCameraUsageDescription": "The SDK wants the camera."],
                      at: "Contents/Frameworks/SDK.framework/Resources/Info.plist")
        var policy = PrivacyPolicy()
        policy.forbiddenCategories = [.camera]
        let check = try XCTUnwrap(policy.evaluate(try inspect()).checks.first)
        XCTAssertFalse(check.passed)
        XCTAssertTrue(check.actual.contains("SDK.framework"))
    }

    func testTheCommandLineCarriesPrivacyExpectationsAlongsideSignatureOnes() throws {
        let inspect = try SignatureCommandLine.parse(["inspect", "/Applications/Fixture.app", "--privacy", "--json"])
        XCTAssertEqual(inspect, .inspect(path: "/Applications/Fixture.app", subject: .privacy, format: .json,
                                         includeNested: true, gatekeeper: false, onlineTrust: false))
        XCTAssertTrue(SignatureCommandLine.needsPrivacy(inspect))
        XCTAssertFalse(SignatureCommandLine.needsSignature(inspect))
        XCTAssertFalse(SignatureCommandLine.needsNestedCode(inspect),
                       "A privacy inspection must not pay for nested signature verification")

        let verify = try SignatureCommandLine.parse([
            "verify", "/Applications/Fixture.app", "--valid",
            "--forbid-privacy-declaration", "camera",
            "--require-privacy-declaration", "local-network",
            "--require-privacy-manifest", "--fail-if-tracking-declared"])
        guard case let .verify(_, signature, privacy, _, _) = verify else { return XCTFail("Expected a verify") }
        XCTAssertTrue(signature.requiresValidSignature)
        XCTAssertEqual(privacy.forbiddenCategories, [.camera])
        XCTAssertEqual(privacy.requiredCategories, [.localNetwork])
        XCTAssertTrue(privacy.requiresPrivacyManifest)
        XCTAssertTrue(privacy.forbidsDeclaredTracking)
        XCTAssertTrue(SignatureCommandLine.needsSignature(verify))
        XCTAssertTrue(SignatureCommandLine.needsPrivacy(verify))

        // A privacy-only verify is a complete verify.
        let privacyOnly = try SignatureCommandLine.parse([
            "verify", "/Applications/Fixture.app", "--fail-if-tracking-declared"])
        XCTAssertFalse(SignatureCommandLine.needsSignature(privacyOnly))

        XCTAssertThrowsError(try SignatureCommandLine.parse([
            "verify", "/Applications/Fixture.app", "--forbid-privacy-declaration", "webcam"])) { error in
            XCTAssertEqual(error as? SignatureCommandLine.ParseError, .unknownCategory("webcam"))
        }
        XCTAssertThrowsError(try SignatureCommandLine.parse([
            "verify", "/Applications/Fixture.app", "--forbid-privacy-declaration"])) { error in
            XCTAssertEqual(error as? SignatureCommandLine.ParseError, .missingValue("--forbid-privacy-declaration"))
        }
    }

    func testEveryCategoryHasACommandLineNameThatRoundTrips() {
        for category in PrivacyCategory.allCases {
            XCTAssertEqual(PrivacyCategory(commandLineName: category.commandLineName), category)
        }
        XCTAssertNil(PrivacyCategory(commandLineName: "nothing-like-this"))
    }
}
