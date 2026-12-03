import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// The rule the whole feature exists to hold: an entitlement is a capability a signature carries,
/// and it is not a permission, not a declaration, and not evidence of anything the code did.
///
/// The tests are written against a fixture bundle on disk with the entitlements handed in,
/// because the questions that actually go wrong are about *where* a capability was found. A
/// sandboxed application that ships an unsandboxed XPC service is the case component-level
/// reading exists for, and it cannot be exercised by interpreting one dictionary.
final class EntitlementsInspectorTests: XCTestCase {

    // MARK: - Fixtures

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("EntitlementsFixture-\(UUID().uuidString)")
            .appendingPathComponent("Fixture.app")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Contents/MacOS"),
                                                withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    /// Entitlements handed over per component path, because a test cannot mint a signed bundle
    /// and the interesting behaviour is exactly what happens when components differ.
    private struct Source: EntitlementsSource {
        /// Keyed by the last path component; "." is the bundle itself.
        var readings: [String: EntitlementsReading]
        var fallback = EntitlementsReading(entitlements: .known([], .observed("Fixture read.", by: .entitlements)))

        init(_ main: [String: PlistValue], nested: [String: [String: PlistValue]] = [:],
             hardenedRuntime: EvidenceState = .yes) {
            var readings = ["Fixture.app": Self.reading(main, hardenedRuntime)]
            for (name, values) in nested { readings[name] = Self.reading(values, hardenedRuntime) }
            self.readings = readings
        }

        private static func reading(_ values: [String: PlistValue],
                                    _ runtime: EvidenceState) -> EntitlementsReading {
            // One answer for both: read, and here is the list — empty or not.
            EntitlementsReading(
                entitlements: .known(values.keys.sorted().map { Entitlement(key: $0, value: values[$0]!) },
                                     .observed("Fixture read.", by: .entitlements)),
                rawEntitlements: nil, hardenedRuntime: runtime, teamIdentifier: "ABCDE12345",
                cdHash: Data(name(values).utf8))
        }

        /// A distinct seal per distinct entitlement set, so the deduplication has something
        /// real to compare rather than a constant.
        private static func name(_ values: [String: PlistValue]) -> String {
            values.keys.sorted().joined(separator: "\u{1}")
        }

        func read(at url: URL) -> EntitlementsReading {
            readings[url.lastPathComponent] ?? fallback
        }
    }

    private func makeExecutable(_ relative: String) throws {
        let file = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("binary".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    private func makeBundle(_ relative: String) throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent(relative)
                                                    .appendingPathComponent("Contents/MacOS"),
                                                withIntermediateDirectories: true)
    }

    /// A bundle directory with a property list and no executable: resources in a folder with a
    /// suffix, which is what `Knox_Knox.bundle` inside 1Password actually is.
    private func makeResourceBundle(_ relative: String, withPropertyList: Bool = true) throws {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Contents/Resources"),
                                                withIntermediateDirectories: true)
        guard withPropertyList else { return }
        let plist: [String: Any] = ["CFBundleIdentifier": "com.example.resources",
                                    "CFBundleName": url.lastPathComponent]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: url.appendingPathComponent("Contents/Info.plist"))
    }

    private func inspect(_ main: [String: PlistValue],
                         nested: [String: [String: PlistValue]] = [:],
                         hardenedRuntime: EvidenceState = .yes,
                         signature: CodeSignature? = nil) throws -> EntitlementsInspection {
        try EntitlementsAnalyzer(source: Source(main, nested: nested, hardenedRuntime: hardenedRuntime))
            .inspect(at: root, signature: signature, now: Date(timeIntervalSince1970: 0))
    }

    // MARK: - Nothing there

    /// Signed code that carries no entitlements is an answer, not an error, and must never be
    /// reported as one. §70 exists because "No Entitlements" and "Unable to Read" being the same
    /// row would make honest code look broken.
    func testNoEntitlementsIsAnAnswerAndNotAnError() throws {
        let inspection = try inspect([:])
        let main = try XCTUnwrap(inspection.main)
        XCTAssertEqual(main.determination.value?.isEmpty, true, "Read, and carrying none.")
        XCTAssertTrue(main.entitlements.isEmpty)
        XCTAssertNil(main.issue)
        XCTAssertTrue(inspection.issues.isEmpty)
        XCTAssertEqual(main.overview.total, 0)
        XCTAssertEqual(main.state(of: EntitlementCatalog.sandboxKey), .notPresent)
    }

    /// Unsigned code has nowhere to carry entitlements, which is a different answer from signed
    /// code that carries none. Collapsing them would be a claim about what the code may do.
    func testUnsignedIsNotTheSameAsCarryingNone() throws {
        let carriesNone = EntitlementsReading(
            entitlements: .known([], .observed("Read.", by: .entitlements)))
        let unsigned = EntitlementsReading(entitlements: .absent(.notApplicable(
            because: "No signature is present, and entitlements are carried inside one.")))

        XCTAssertEqual(carriesNone.entitlements.value, [], "An empty list is a complete answer.")
        XCTAssertNil(unsigned.entitlements.value, "There is no list, not an empty one.")
        XCTAssertNotEqual(carriesNone.entitlements.isKnown, unsigned.entitlements.isKnown)
        XCTAssertEqual(unsigned.entitlements.absence?.reason, .notApplicable)
        XCTAssertTrue(unsigned.entitlements.explanation?.hasPrefix(Absence.Reason.notApplicable.framing) ?? false,
                      "The absence is worded by the shared vocabulary, not by this call site.")
    }

    /// The signing state and the entitlement state are two questions, and answering the first
    /// does not answer the second.
    func testASigningStateDoesNotManufactureAnEntitlementResult() {
        let unsigned = EntitlementsReading(entitlements: .absent(.notApplicable(because: "No signature.")))
        XCTAssertNil(unsigned.entitlements.value,
                     "Knowing the code is unsigned must not produce an empty entitlement list.")
        XCTAssertFalse(unsigned.entitlements.isKnown)
    }

    /// A successful reading derives its confidence from the reading itself, never asserts it.
    func testTheConfidenceComesFromTheReadingRatherThanFromTheCallSite() throws {
        let inspection = try inspect([EntitlementCatalog.sandboxKey: .boolean(true)])
        let main = try XCTUnwrap(inspection.main)
        let confidence = try XCTUnwrap(main.determination.confidence)
        XCTAssertEqual(confidence.level, .confirmed)
        XCTAssertFalse(confidence.evidence.isEmpty, "A confidence with no evidence cannot exist.")
        XCTAssertTrue(confidence.evidence.allSatisfy(\.isAffirmative))
    }

    func testAnEmptyEntitlementListIsACompleteAnswerAndNotAnAbsence() throws {
        let inspection = try inspect([:])
        let main = try XCTUnwrap(inspection.main)
        XCTAssertTrue(main.wasRead)
        XCTAssertEqual(main.determination.value, [])
        XCTAssertNil(main.determination.absence)
        XCTAssertEqual(main.summary, "None", "Read and carrying none reads as None, never as a gap.")
        XCTAssertFalse(main.couldNotBeRead)
        XCTAssertFalse(main.carriesNoSignature)
    }

    func testAnUnreadableComponentIsNotShownAsCarryingNone() throws {
        try makeBundle("Contents/XPCServices/Locked.xpc")
        var source = Source([:])
        source.readings["Locked.xpc"] = EntitlementsReading(
            entitlements: .absent(.accessRestricted(because: "The file could not be opened for reading.")))
        let inspection = try EntitlementsAnalyzer(source: source)
            .inspect(at: root, now: Date(timeIntervalSince1970: 0))
        let locked = try XCTUnwrap(inspection.components.first { $0.path.hasSuffix("Locked.xpc") })

        XCTAssertFalse(locked.wasRead)
        XCTAssertTrue(locked.couldNotBeRead)
        XCTAssertEqual(locked.summary, "Access Restricted", "Never \"None\".")
        XCTAssertNil(locked.determination.value)
        XCTAssertNil(locked.determination.absence?.remediation,
                     "No action is offered, because none would help here.")
    }

    func testTheExportKeepsAnEmptyAnswerApartFromAMissingOne() throws {
        try makeBundle("Contents/XPCServices/Locked.xpc")
        var source = Source([:])
        source.readings["Locked.xpc"] = EntitlementsReading(
            entitlements: .absent(.notApplicable(because: "No signature is present.")))
        let inspection = try EntitlementsAnalyzer(source: source)
            .inspect(at: root, now: Date(timeIntervalSince1970: 0))
        let json = try EntitlementsExport.json(inspection)

        XCTAssertTrue(json.contains("\"status\" : \"known\""), "The read component carries a known empty list.")
        XCTAssertTrue(json.contains("\"status\" : \"Not Applicable\""))
        XCTAssertTrue(json.contains("\"reason\""))
        XCTAssertFalse(json.contains("\"availability\""), "The flag beside the list is gone.")
    }

    // MARK: - What the question applies to

    func testAResourceOnlyBundleIsNotAskedWhatItIsEntitledToDo() throws {
        try makeResourceBundle("Contents/PlugIns/Theme.bundle")
        let inspection = try inspect([:])

        XCTAssertNil(inspection.component("Contents/PlugIns/Theme.bundle"),
                     "A directory of images has no entitlements to carry, so it is not asked.")
        XCTAssertEqual(inspection.nonCodeComponents, ["Contents/PlugIns/Theme.bundle"],
                       "Left out of the results, not out of the record.")
        XCTAssertFalse(inspection.components.contains { $0.determination.absence != nil },
                       "And no component is left explaining an answer nobody wanted.")
    }

    func testTheBundleSuffixAloneDecidesNothing() throws {
        // Same extension, opposite answer: this one carries an executable.
        try makeBundle("Contents/PlugIns/Real.bundle")
        FileManager.default.createFile(
            atPath: root.appendingPathComponent("Contents/PlugIns/Real.bundle/Contents/MacOS/Real").path,
            contents: Data("binary".utf8))
        try makeResourceBundle("Contents/PlugIns/Theme.bundle")
        let inspection = try inspect([:])

        XCTAssertNotNil(inspection.component("Contents/PlugIns/Real.bundle"),
                        "A .bundle that holds code is code.")
        XCTAssertNil(inspection.component("Contents/PlugIns/Theme.bundle"))
    }

    func testAComponentThatCannotBeReadKeepsItsPlaceRatherThanBeingAssumedHarmless() throws {
        // No property list at all: the scan cannot speak for it, so it stays in scope. Dropping
        // something on a guess is the worse of the two failures.
        try makeResourceBundle("Contents/PlugIns/Mystery.bundle", withPropertyList: false)
        let inspection = try inspect([:])

        XCTAssertNotNil(inspection.component("Contents/PlugIns/Mystery.bundle"))
        XCTAssertTrue(inspection.nonCodeComponents.isEmpty)
    }

    func testCodeBearingComponentsAreStillInspectedExactlyAsBefore() throws {
        try makeBundle("Contents/XPCServices/Sync.xpc")
        FileManager.default.createFile(
            atPath: root.appendingPathComponent("Contents/XPCServices/Sync.xpc/Contents/MacOS/Sync").path,
            contents: Data("binary".utf8))
        let inspection = try inspect([EntitlementCatalog.sandboxKey: .boolean(true)],
                                     nested: ["Sync.xpc": [EntitlementCatalog.sandboxKey: .boolean(true)]])
        let sync = try XCTUnwrap(inspection.component("Contents/XPCServices/Sync.xpc"))
        XCTAssertTrue(sync.wasRead)
        XCTAssertEqual(sync.state(of: EntitlementCatalog.sandboxKey), .enabled)
    }

    func testAnUnsignedExecutableIsADifferentStatementFromAResourceDirectory() throws {
        // Both end up saying "not applicable" about entitlements, and they are not the same
        // finding: one is code nobody signed, the other is not code at all. The first keeps its
        // row and its explanation; the second never gets one.
        try makeBundle("Contents/XPCServices/Unsigned.xpc")
        FileManager.default.createFile(
            atPath: root.appendingPathComponent("Contents/XPCServices/Unsigned.xpc/Contents/MacOS/Unsigned").path,
            contents: Data("binary".utf8))
        try makeResourceBundle("Contents/PlugIns/Theme.bundle")

        var source = Source([:])
        source.readings["Unsigned.xpc"] = EntitlementsReading(entitlements: .absent(.notApplicable(
            because: "No signature is present, and entitlements are carried inside one.")))
        let inspection = try EntitlementsAnalyzer(source: source)
            .inspect(at: root, now: Date(timeIntervalSince1970: 0))

        let unsigned = try XCTUnwrap(inspection.component("Contents/XPCServices/Unsigned.xpc"))
        XCTAssertEqual(unsigned.determination.absence?.reason, .notApplicable)
        XCTAssertNil(unsigned.determination.value, "Unsigned code is not code carrying an empty list.")
        XCTAssertNil(inspection.component("Contents/PlugIns/Theme.bundle"),
                     "The resource directory is not in the entitlement domain at all.")
    }

    func testAResourceOnlyComponentIsNeverTurnedIntoAnEmptyResult() throws {
        try makeResourceBundle("Contents/PlugIns/Theme.bundle")
        let inspection = try inspect([:])
        XCTAssertFalse(inspection.components.contains { $0.path.hasSuffix("Theme.bundle") },
                       "known([]) means inspected code carrying none, and this was not inspected.")
    }

    // MARK: - Sandbox

    func testSandboxEnabledIsReadWithItsEvidence() throws {
        let inspection = try inspect([EntitlementCatalog.sandboxKey: .boolean(true)])
        let main = try XCTUnwrap(inspection.main)
        XCTAssertEqual(main.state(of: EntitlementCatalog.sandboxKey), .enabled)
        let entitlement = try XCTUnwrap(main.entitlement(EntitlementCatalog.sandboxKey))
        XCTAssertEqual(entitlement.displayName, "App Sandbox")
        XCTAssertEqual(entitlement.category, .sandbox)
        XCTAssertEqual(entitlement.evidence.source, .codeSignature)
        XCTAssertEqual(entitlement.evidence.key, EntitlementCatalog.sandboxKey)
        XCTAssertEqual(entitlement.evidence.value, "Yes")
        XCTAssertTrue(inspection.observations.contains { $0.title == "App Sandbox is enabled" })
    }

    /// An entitlement set to false is present and switched off, which is not the same as absent.
    func testSandboxSetToFalseIsDisabledRatherThanAbsent() throws {
        let inspection = try inspect([EntitlementCatalog.sandboxKey: .boolean(false)])
        let main = try XCTUnwrap(inspection.main)
        XCTAssertEqual(main.state(of: EntitlementCatalog.sandboxKey), .disabled)
        XCTAssertFalse(main.state(of: EntitlementCatalog.sandboxKey).isRequested)
        XCTAssertNotNil(main.entitlement(EntitlementCatalog.sandboxKey))
    }

    /// An application with no sandbox is not a finding. The wording has to stay flat, because
    /// most software outside the Mac App Store is in exactly this position.
    func testNoSandboxIsStatedWithoutAlarm() throws {
        let inspection = try inspect([EntitlementCatalog.networkClientKey: .boolean(true)])
        let observation = try XCTUnwrap(inspection.observations.first { $0.title.contains("App Sandbox") })
        XCTAssertEqual(observation.tone, .information)
        XCTAssertTrue(observation.evidence.contains("is not a fault"))
    }

    // MARK: - Network

    func testNetworkClientAndServerAreSeparateAnswers() throws {
        let inspection = try inspect([EntitlementCatalog.networkClientKey: .boolean(true)])
        let overview = try XCTUnwrap(inspection.main).overview
        XCTAssertEqual(overview.networkClient, .enabled)
        XCTAssertEqual(overview.networkServer, .notPresent)
    }

    func testNetworkServerIsMarkedSecurityRelevantWithoutBeingCalledDangerous() throws {
        let definition = try XCTUnwrap(EntitlementCatalog.definition(for: EntitlementCatalog.networkServerKey))
        XCTAssertTrue(definition.securityRelevant)
        XCTAssertFalse(definition.meaning.lowercased().contains("dangerous"))
        XCTAssertFalse(definition.meaning.lowercased().contains("unsafe"))
    }

    // MARK: - File access

    /// Read / write implies read, and the summary has to say the stronger of the two rather than
    /// listing both or picking the first it finds.
    func testFileAccessReportsTheStrongestGrant() throws {
        let inspection = try inspect([
            "com.apple.security.files.user-selected.read-only": .boolean(true),
            "com.apple.security.files.user-selected.read-write": .boolean(true),
            "com.apple.security.files.downloads.read-only": .boolean(true)
        ])
        let main = try XCTUnwrap(inspection.main)
        XCTAssertEqual(main.userSelectedFileAccess, "Read / Write")
        let profile = main.sandboxProfile()
        XCTAssertEqual(profile.fileAccess.first { $0.name == "Downloads" }?.access, "Read Only")
        XCTAssertEqual(profile.fileAccess.first { $0.name == "Pictures" }?.access, "Not Granted")
    }

    /// An area nobody asked for is shown as Not Granted rather than left out, because an absent
    /// row reads as "not checked".
    func testUngrantedFileAreasAreStillListed() throws {
        let profile = try XCTUnwrap(inspect([:]).main).sandboxProfile()
        XCTAssertEqual(profile.fileAccess.count, EntitlementCatalog.fileAccessAreas.count)
        XCTAssertTrue(profile.fileAccess.allSatisfy { $0.access == "Not Granted" })
    }

    // MARK: - Temporary exceptions

    func testTemporaryExceptionIsReportedWithItsPathsAndWithoutAVerdict() throws {
        let key = "com.apple.security.temporary-exception.files.absolute-path.read-write"
        let inspection = try inspect([key: .array([.string("/Library/Example/")])])
        let exception = try XCTUnwrap(inspection.temporaryExceptions.first)
        XCTAssertEqual(exception.key, key)
        XCTAssertEqual(exception.values, ["/Library/Example/"])
        let entitlement = try XCTUnwrap(inspection.main?.entitlement(key))
        XCTAssertTrue(entitlement.securityRelevant)
        XCTAssertEqual(entitlement.state, .configured)
        let observation = try XCTUnwrap(inspection.observations.first { $0.title.contains("temporary sandbox exception") })
        XCTAssertEqual(observation.tone, .notable)
        XCTAssertFalse(observation.evidence.lowercased().contains("dangerous"))
    }

    // MARK: - Application groups

    func testApplicationGroupsAreConfiguredRatherThanBoolean() throws {
        let inspection = try inspect([
            EntitlementCatalog.applicationGroupsKey: .array([.string("group.com.example.shared"),
                                                             .string("group.com.example.widget")])
        ])
        let main = try XCTUnwrap(inspection.main)
        XCTAssertEqual(main.state(of: EntitlementCatalog.applicationGroupsKey), .configured)
        XCTAssertEqual(main.overview.applicationGroups, 2)
        XCTAssertEqual(main.strings(EntitlementCatalog.applicationGroupsKey),
                       ["group.com.example.shared", "group.com.example.widget"])
    }

    /// The relationship the Uninstall inspector needs: an App Group entitlement naming a
    /// container is proof the container belongs to this application, not a resemblance.
    func testApplicationGroupBecomesARelationshipAcrossComponents() throws {
        try makeBundle("Contents/XPCServices/Helper.xpc")
        let inspection = try inspect(
            [EntitlementCatalog.applicationGroupsKey: .array([.string("group.com.example.shared")])],
            nested: ["Helper.xpc": [EntitlementCatalog.applicationGroupsKey:
                                        .array([.string("group.com.example.shared")])]])
        let relationship = try XCTUnwrap(inspection.relationships.first { $0.kind == .applicationGroup })
        XCTAssertEqual(relationship.identifier, "group.com.example.shared")
        XCTAssertTrue(relationship.isShared)
        XCTAssertEqual(relationship.members.count, 2)
        XCTAssertTrue(relationship.members.contains("."))
        XCTAssertTrue(relationship.members.contains("Contents/XPCServices/Helper.xpc"))
        XCTAssertEqual(relationship.entitlementKey, EntitlementCatalog.applicationGroupsKey)
        XCTAssertEqual(relationship.evidence.source, .codeSignature)
    }

    /// One component naming a group is a fact about that component, not a relationship. Calling
    /// it shared would be an application sharing something with itself.
    func testASingleComponentGroupIsNotReportedAsShared() throws {
        let inspection = try inspect(
            [EntitlementCatalog.applicationGroupsKey: .array([.string("group.com.example.solo")])])
        let relationship = try XCTUnwrap(inspection.relationships.first { $0.kind == .applicationGroup })
        XCTAssertFalse(relationship.isShared)
        XCTAssertTrue(inspection.sharedRelationships.isEmpty)
    }

    // MARK: - Keychain

    func testKeychainGroupsSharedByTwoComponentsAreEvidenceOfSharedSecrets() throws {
        try makeBundle("Contents/Library/LoginItems/Login.app")
        let group = "ABCDE12345.com.example.shared"
        let inspection = try inspect(
            [EntitlementCatalog.keychainGroupsKey: .array([.string(group)])],
            nested: ["Login.app": [EntitlementCatalog.keychainGroupsKey: .array([.string(group)])]])
        let relationship = try XCTUnwrap(inspection.relationships.first { $0.kind == .keychainGroup })
        XCTAssertEqual(relationship.identifier, group)
        XCTAssertTrue(relationship.isShared)
        XCTAssertTrue(relationship.kind.meaning.contains("keychain items"))
        XCTAssertTrue(inspection.observations.contains { $0.title.contains("Keychain access group shared") })
    }

    // MARK: - Apple Events

    /// The distinction the whole feature turns on: the entitlement is a capability, and macOS
    /// still asks the person. The observation has to say so in as many words.
    func testAppleEventsEntitlementIsNotDescribedAsPermission() throws {
        let inspection = try inspect([EntitlementCatalog.appleEventsKey: .boolean(true)])
        let observation = try XCTUnwrap(inspection.observations.first { $0.title.contains("Apple Events") })
        XCTAssertTrue(observation.evidence.contains("capability, not a permission"))
        XCTAssertEqual(try XCTUnwrap(inspection.main).overview.appleEvents, .enabled)
    }

    // MARK: - Hardened Runtime

    func testJITIsReportedInsideItsRuntimeContext() throws {
        let inspection = try inspect([EntitlementCatalog.jitKey: .boolean(true)], hardenedRuntime: .yes)
        let profile = try XCTUnwrap(inspection.main).hardenedRuntimeProfile
        XCTAssertEqual(profile.enabled, .yes)
        XCTAssertEqual(profile.requestedCount, 1)
        XCTAssertEqual(profile.summary, "Hardened Runtime, with 1 exception requested")
        // Absent exceptions are still listed: "not requested" is an answer.
        XCTAssertEqual(profile.exceptions.count, EntitlementCatalog.hardenedRuntimeKeys.count)
        XCTAssertEqual(profile.exceptions.first { $0.key == EntitlementCatalog.libraryValidationKey }?.state,
                       .notPresent)
    }

    /// JIT is how browsers run JavaScript. The observation must not call it a fault.
    func testJITObservationStaysNeutral() throws {
        let inspection = try inspect([EntitlementCatalog.jitKey: .boolean(true)])
        let observation = try XCTUnwrap(inspection.observations.first { $0.title.contains("JIT") })
        XCTAssertEqual(observation.tone, .notable)
        XCTAssertTrue(observation.evidence.contains("Ordinary in browsers"))
        for word in ["dangerous", "unsafe", "vulnerability", "malware"] {
            XCTAssertFalse(observation.evidence.lowercased().contains(word), word)
        }
    }

    func testDisabledLibraryValidationIsReportedWithWhatItWaives() throws {
        let inspection = try inspect([EntitlementCatalog.libraryValidationKey: .boolean(true)])
        let entitlement = try XCTUnwrap(inspection.main?.entitlement(EntitlementCatalog.libraryValidationKey))
        XCTAssertEqual(entitlement.category, .hardenedRuntime)
        XCTAssertTrue(entitlement.securityRelevant)
        XCTAssertTrue(try XCTUnwrap(entitlement.meaning).contains("signed by other teams"))
    }

    /// An exception without the runtime it relaxes is worth saying, and is not the same claim.
    func testRuntimeExceptionWithoutHardenedRuntimeIsCalledOut() throws {
        let inspection = try inspect([EntitlementCatalog.jitKey: .boolean(true)], hardenedRuntime: .no)
        XCTAssertTrue(inspection.observations.contains {
            $0.title == "Runtime exceptions without the Hardened Runtime"
        })
    }

    /// One observation per exception, not one per component. Eight identical paragraphs would
    /// bury the one that matters.
    func testOneObservationPerExceptionAcrossComponents() throws {
        try makeBundle("Contents/XPCServices/A.xpc")
        try makeBundle("Contents/XPCServices/B.xpc")
        let jit: [String: PlistValue] = [EntitlementCatalog.jitKey: .boolean(true)]
        let inspection = try inspect(jit, nested: ["A.xpc": jit, "B.xpc": jit])
        let jitObservations = inspection.observations.filter { $0.title.contains("JIT") }
        XCTAssertEqual(jitObservations.count, 1)
        XCTAssertNil(jitObservations[0].component)
        XCTAssertTrue(jitObservations[0].evidence.contains("A.xpc"))
    }

    // MARK: - Debug entitlement

    func testDebugEntitlementInADistributedBuildIsNamedAsSuch() throws {
        let signature = CodeSignature(
            presence: .signed, validation: .passed, identifier: "com.example.app", teamID: "ABCDE12345",
            certificates: [], hardenedRuntime: .yes, sandbox: .no, entitlements: [], rawEntitlements: nil,
            distribution: .notarized, issue: nil, inspectedAt: Date(timeIntervalSince1970: 0))
        let inspection = try inspect(["com.apple.security.get-task-allow": .boolean(true)],
                                     signature: signature)
        let observation = try XCTUnwrap(inspection.observations.first { $0.title.contains("Debug entitlement") })
        XCTAssertEqual(observation.title, "Debug entitlement in a distribution-signed build")
        XCTAssertTrue(observation.evidence.contains("notarized software"))
        // Still not a verdict.
        XCTAssertFalse(observation.evidence.lowercased().contains("vulnerability"))
    }

    func testDebugEntitlementWithoutDistributionContextIsPlainlyStated() throws {
        let inspection = try inspect(["get-task-allow": .boolean(true)])
        let observation = try XCTUnwrap(inspection.observations.first { $0.title.contains("Debug entitlement") })
        XCTAssertEqual(observation.title, "Debug entitlement is enabled")
        XCTAssertTrue(try XCTUnwrap(inspection.main).allowsDebuggerAttachment)
    }

    // MARK: - iCloud

    func testICloudContainersAndServicesAreReadAsConfiguration() throws {
        let inspection = try inspect([
            EntitlementCatalog.iCloudContainersKey: .array([.string("iCloud.com.example.app")]),
            EntitlementCatalog.iCloudServicesKey: .array([.string("CloudKit")]),
            "com.apple.developer.ubiquity-kvstore-identifier": .string("ABCDE12345.com.example.app")
        ])
        let iCloud = try XCTUnwrap(inspection.main).iCloud
        XCTAssertEqual(iCloud.state, .configured)
        XCTAssertEqual(iCloud.containers, ["iCloud.com.example.app"])
        XCTAssertTrue(iCloud.usesCloudKit)
        XCTAssertEqual(iCloud.keyValueStore, "ABCDE12345.com.example.app")
    }

    // MARK: - Associated domains

    func testAssociatedDomainsAreListedAsTheyWereWritten() throws {
        let inspection = try inspect([
            EntitlementCatalog.associatedDomainsKey: .array([.string("applinks:example.com"),
                                                             .string("webcredentials:example.com")])
        ])
        let identifiers = try XCTUnwrap(inspection.main).identifiers(signatureTeam: nil)
        XCTAssertEqual(identifiers.associatedDomains, ["applinks:example.com", "webcredentials:example.com"])
    }

    // MARK: - Identifiers

    func testApplicationIdentifierIsSplitIntoTeamPrefixAndBundleIdentifier() throws {
        let inspection = try inspect(["application-identifier": .string("ABCDE12345.com.example.app")])
        let identifiers = try XCTUnwrap(inspection.main).identifiers(signatureTeam: "ABCDE12345")
        XCTAssertEqual(identifiers.teamPrefix, "ABCDE12345")
        XCTAssertEqual(identifiers.bundleIdentifier, "com.example.app")
        XCTAssertFalse(identifiers.teamIdentifiersDiffer)
    }

    /// Apple's own system applications are provisioned without a team prefix. Splitting
    /// `com.apple.Notes` at the first dot would invent a team called "com".
    func testAnIdentifierWithNoTeamPrefixIsNotSplit() throws {
        let inspection = try inspect(["com.apple.application-identifier": .string("com.apple.Notes")])
        let identifiers = try XCTUnwrap(inspection.main).identifiers(signatureTeam: nil)
        XCTAssertNil(identifiers.teamPrefix)
        XCTAssertEqual(identifiers.bundleIdentifier, "com.apple.Notes")
    }

    /// A difference between the two is a fact, not a fault, and the wording has to say so.
    func testTeamIdentifierMismatchIsStatedWithoutCallingItInvalid() throws {
        let signature = CodeSignature(
            presence: .signed, validation: .passed, identifier: "com.example.app", teamID: "ZZZZZ99999",
            certificates: [], hardenedRuntime: .yes, sandbox: .no, entitlements: [], rawEntitlements: nil,
            distribution: .notarized, issue: nil, inspectedAt: Date(timeIntervalSince1970: 0))
        let inspection = try inspect([EntitlementCatalog.teamIdentifierKey: .string("ABCDE12345")],
                                     signature: signature)
        let observation = try XCTUnwrap(inspection.observations.first { $0.title.contains("Team identifier differs") })
        XCTAssertEqual(observation.tone, .notable)
        XCTAssertFalse(observation.evidence.lowercased().contains("invalid"))
    }

    // MARK: - Keys with no entry

    /// The future-proofing rule. A key this build has never heard of must survive to the screen
    /// with its raw value, because Apple adds entitlements every year.
    func testUnknownEntitlementIsKeptWithItsRawValue() throws {
        let inspection = try inspect(["com.vendor.special-capability": .string("configured")])
        let entitlement = try XCTUnwrap(inspection.main?.entitlement("com.vendor.special-capability"))
        XCTAssertFalse(entitlement.isKnown)
        XCTAssertEqual(entitlement.classification, .unknown)
        XCTAssertNil(entitlement.meaning)
        XCTAssertEqual(entitlement.rawDisplay, "configured")
        XCTAssertEqual(entitlement.displayName, "Special Capability")
        XCTAssertEqual(entitlement.category, .other)
        XCTAssertTrue(inspection.observations.contains { $0.title.contains("no entry for") })
    }

    /// Apple's private namespace is a fact about the name. Anything less certain stays unknown.
    func testApplePrivateNamespaceIsClassifiedAndOtherApplekeysAreNot() {
        XCTAssertEqual(EntitlementCatalog.classification(of: "com.apple.private.tcc.allow"), .appleRestricted)
        XCTAssertEqual(EntitlementCatalog.classification(of: "com.apple.developer.brand-new-2027"), .likelyPrivate)
        XCTAssertEqual(EntitlementCatalog.classification(of: "com.vendor.thing"), .unknown)
        XCTAssertEqual(EntitlementCatalog.classification(of: EntitlementCatalog.sandboxKey), .known)
    }

    /// Two private keys ending in the same word must not both read as "Allow".
    func testInferredNamesDisambiguateWithTheComponentBeforeTheTail() {
        XCTAssertEqual(EntitlementCatalog.inferredName(of: "com.apple.private.tcc.allow"), "TCC Allow")
        XCTAssertEqual(EntitlementCatalog.inferredName(of: "com.apple.private.dprivacyd.allow"),
                       "Dprivacyd Allow")
        XCTAssertEqual(EntitlementCatalog.inferredName(of: "com.vendor.special-capability"),
                       "Special Capability")
    }

    // MARK: - Value types

    func testArrayDictionaryAndDataValuesAreAllHandled() throws {
        let inspection = try inspect([
            "com.apple.security.application-groups": .array([.string("group.one")]),
            "com.apple.security.scripting-targets": .dictionary(["com.example.target": .array([.string("read")])]),
            "com.vendor.blob": .data(Data([0x01, 0x02])),
            "com.vendor.count": .number("42")
        ])
        let main = try XCTUnwrap(inspection.main)
        XCTAssertEqual(main.state(of: "com.apple.security.scripting-targets"), .configured)
        XCTAssertEqual(main.entitlement("com.apple.security.scripting-targets")?.values,
                       ["com.example.target: read"])
        XCTAssertEqual(main.entitlement("com.vendor.blob")?.valueKind, "Data")
        XCTAssertEqual(main.entitlement("com.vendor.count")?.state, .configured)
    }

    /// An empty list is present and names nothing, which is neither enabled nor absent.
    func testAnEmptyArrayIsPresentRatherThanConfiguredOrAbsent() throws {
        let inspection = try inspect([EntitlementCatalog.associatedDomainsKey: .array([])])
        XCTAssertEqual(try XCTUnwrap(inspection.main).state(of: EntitlementCatalog.associatedDomainsKey),
                       .present)
    }

    /// A value of the wrong shape is reported as a mismatch rather than read as a false.
    func testAValueOfTheWrongTypeIsReportedRatherThanReadAsFalse() throws {
        let inspection = try inspect([EntitlementCatalog.sandboxKey: .string("true")])
        let entitlement = try XCTUnwrap(inspection.main?.entitlement(EntitlementCatalog.sandboxKey))
        XCTAssertEqual(entitlement.state, .configured)
        XCTAssertNotNil(entitlement.valueMismatch)
        XCTAssertTrue(try XCTUnwrap(entitlement.valueMismatch).contains("Expected boolean"))
        XCTAssertTrue(inspection.observations.contains { $0.title.contains("unexpected type") })
    }

    /// A value of a type this build does not model must not crash and must not vanish.
    func testAnUnreadableValueTypeSurvivesAsUnknown() throws {
        let inspection = try inspect(["com.vendor.odd": .unknown("CFURLRef")])
        let entitlement = try XCTUnwrap(inspection.main?.entitlement("com.vendor.odd"))
        XCTAssertEqual(entitlement.state, .unknown)
        XCTAssertEqual(entitlement.valueKind, "Unknown (CFURLRef)")
        XCTAssertNotNil(entitlement.valueMismatch)
    }

    /// A dictionary with one unreadable value keeps the rest of the dictionary. Dropping the
    /// whole key because one leaf was odd is how an inspector goes quietly wrong.
    func testAPlistDictionaryKeepsReadableValuesBesideUnreadableOnes() throws {
        let value = PlistValue(["good": "yes", "odd": URL(fileURLWithPath: "/tmp")] as [String: Any])
        guard case .dictionary(let values)? = value else { return XCTFail("not a dictionary") }
        XCTAssertEqual(values["good"], .string("yes"))
        guard case .unknown? = values["odd"] else { return XCTFail("the odd value was dropped") }
    }

    // MARK: - Components

    /// The case the whole component model exists for: a sandboxed application that ships a
    /// service which is not sandboxed.
    func testComponentsWithDifferentEntitlementsAreReadSeparately() throws {
        try makeBundle("Contents/XPCServices/Unsandboxed.xpc")
        let inspection = try inspect(
            [EntitlementCatalog.sandboxKey: .boolean(true),
             EntitlementCatalog.networkClientKey: .boolean(true)],
            nested: ["Unsandboxed.xpc": [EntitlementCatalog.networkServerKey: .boolean(true)]])

        XCTAssertEqual(inspection.components.count, 2)
        let service = try XCTUnwrap(inspection.component("Contents/XPCServices/Unsandboxed.xpc"))
        XCTAssertEqual(service.kind, .xpcService)
        XCTAssertEqual(service.state(of: EntitlementCatalog.sandboxKey), .notPresent)
        XCTAssertEqual(service.state(of: EntitlementCatalog.networkServerKey), .enabled)
        XCTAssertEqual(try XCTUnwrap(inspection.main).state(of: EntitlementCatalog.networkServerKey),
                       .notPresent)
        let observation = try XCTUnwrap(inspection.observations.first { $0.title.contains("without the sandbox") })
        XCTAssertEqual(observation.tone, .notable)
    }

    /// The map a reader uses to answer "which part of this app has that?".
    func testTheKeyMapNamesEveryComponentThatCarriesAKey() throws {
        try makeBundle("Contents/XPCServices/Helper.xpc")
        let inspection = try inspect(
            [EntitlementCatalog.networkClientKey: .boolean(true)],
            nested: ["Helper.xpc": [EntitlementCatalog.networkClientKey: .boolean(true),
                                    EntitlementCatalog.jitKey: .boolean(true)]])
        let map = Dictionary(uniqueKeysWithValues: inspection.keyMap.map { ($0.key, $0.components) })
        XCTAssertEqual(map[EntitlementCatalog.networkClientKey]?.count, 2)
        XCTAssertEqual(map[EntitlementCatalog.jitKey], ["Contents/XPCServices/Helper.xpc"])
    }

    /// A loose executable beside the main one is its own component and is not folded in.
    func testALooseToolIsItsOwnComponent() throws {
        try makeExecutable("Contents/MacOS/updater")
        let inspection = try inspect([:], nested: ["updater": [EntitlementCatalog.jitKey: .boolean(true)]])
        let tool = try XCTUnwrap(inspection.component("Contents/MacOS/updater"))
        XCTAssertEqual(tool.kind, .tool)
        XCTAssertEqual(tool.state(of: EntitlementCatalog.jitKey), .enabled)
    }

    // MARK: - Counts

    func testSummaryCountsAreCountsAndNotAScore() throws {
        try makeBundle("Contents/XPCServices/Helper.xpc")
        let inspection = try inspect(
            [EntitlementCatalog.sandboxKey: .boolean(true),
             EntitlementCatalog.applicationGroupsKey: .array([.string("group.com.example.shared")]),
             "com.vendor.unknown": .boolean(true)],
            nested: ["Helper.xpc": [EntitlementCatalog.jitKey: .boolean(true)]])
        let counts = inspection.summary
        XCTAssertEqual(counts.components, 2)
        XCTAssertEqual(counts.componentsWithEntitlements, 2)
        XCTAssertEqual(counts.totalEntitlements, 4)
        XCTAssertEqual(counts.distinctKeys, 4)
        XCTAssertEqual(counts.unknownKeys, 1)
        XCTAssertEqual(counts.applicationGroups, 1)
        XCTAssertEqual(counts.securityRelevant, 1)
    }

    // MARK: - Search

    func testSearchingForNetworkFindsEveryNetworkCapability() throws {
        let inspection = try inspect([
            EntitlementCatalog.networkClientKey: .boolean(true),
            EntitlementCatalog.networkServerKey: .boolean(true),
            EntitlementCatalog.networkExtensionKey: .array([.string("packet-tunnel-provider")]),
            EntitlementCatalog.sandboxKey: .boolean(true)
        ])
        let matches = try XCTUnwrap(inspection.main).entitlements.filter { $0.matches("network") }
        XCTAssertEqual(matches.count, 3)
        // Searching a value finds the row too, not only the key.
        let byValue = try XCTUnwrap(inspection.main).entitlements.filter { $0.matches("packet-tunnel") }
        XCTAssertEqual(byValue.count, 1)
    }

    // MARK: - Network extension and Endpoint Security

    func testNetworkExtensionProviderTypesAreNamedAndKeptRaw() throws {
        let inspection = try inspect([
            EntitlementCatalog.networkExtensionKey: .array([.string("packet-tunnel-provider"),
                                                            .string("app-proxy-provider"),
                                                            .string("future-provider-nobody-knows")])
        ])
        let capabilities = try XCTUnwrap(inspection.main).systemCapabilities
        XCTAssertEqual(capabilities.networkExtension, .configured)
        XCTAssertEqual(capabilities.networkExtensionTypes,
                       ["Packet Tunnel Provider", "App Proxy Provider", "future-provider-nobody-knows"])
        XCTAssertEqual(capabilities.networkExtensionRawTypes.count, 3)
    }

    func testEndpointSecurityIsReportedWithoutClaimingItIsUsed() throws {
        let inspection = try inspect([EntitlementCatalog.endpointSecurityKey: .boolean(true)])
        let observation = try XCTUnwrap(inspection.observations.first { $0.title.contains("Endpoint Security") })
        XCTAssertTrue(observation.evidence.contains("not evidence that the application uses them"))
    }

    // MARK: - Policy

    func testPolicyChecksEverySignedComponentRatherThanTheOuterSignature() throws {
        try makeBundle("Contents/XPCServices/Unsandboxed.xpc")
        let inspection = try inspect(
            [EntitlementCatalog.sandboxKey: .boolean(true)],
            nested: ["Unsandboxed.xpc": [EntitlementCatalog.networkServerKey: .boolean(true)]])

        var policy = EntitlementPolicy()
        policy.requiresSandboxEverywhere = true
        policy.forbidsNetworkServer = true
        let result = policy.evaluate(inspection, now: Date(timeIntervalSince1970: 0))
        XCTAssertFalse(result.passed)
        XCTAssertEqual(result.failures.count, 2)
        XCTAssertTrue(result.failures.allSatisfy { $0.actual.contains("Unsandboxed.xpc") })
    }

    /// A framework runs inside its host's sandbox and has none of its own. A check that flagged
    /// every shipped framework would be noise, and noise is how a CI check gets switched off.
    func testTheSandboxCheckIgnoresCodeThatCannotBeAProcess() throws {
        try makeBundle("Contents/Frameworks/Shipped.framework")
        try makeBundle("Contents/XPCServices/Service.xpc")
        let inspection = try inspect(
            [EntitlementCatalog.sandboxKey: .boolean(true)],
            nested: ["Service.xpc": [EntitlementCatalog.sandboxKey: .boolean(true)]])
        XCTAssertTrue(inspection.components.contains { $0.kind == .framework })

        var policy = EntitlementPolicy()
        policy.requiresSandboxEverywhere = true
        let result = policy.evaluate(inspection, now: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(result.passed, result.failures.map(\.actual).joined())
    }

    /// An XPC service that inherits its parent's sandbox is sandboxed. Failing it would push a
    /// developer to add an entitlement that would be wrong.
    func testInheritingASandboxSatisfiesTheSandboxCheck() throws {
        try makeBundle("Contents/XPCServices/Service.xpc")
        let inspection = try inspect(
            [EntitlementCatalog.sandboxKey: .boolean(true)],
            nested: ["Service.xpc": [EntitlementCatalog.inheritKey: .boolean(true)]])
        var policy = EntitlementPolicy()
        policy.requiresSandboxEverywhere = true
        XCTAssertTrue(policy.evaluate(inspection, now: Date(timeIntervalSince1970: 0)).passed)
    }

    func testAnEmptyPolicyRequiresNothingAndChecksNothing() throws {
        let result = EntitlementPolicy().evaluate(try inspect([:]), now: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(result.checks.isEmpty)
        XCTAssertTrue(result.passed)
        XCTAssertTrue(EntitlementPolicy().isEmpty)
    }

    /// A component whose entitlements could not be read fails a forbidding check rather than
    /// being waved through: "we could not tell" is not "no" when somebody is about to ship.
    func testAnUnreadableComponentFailsAForbiddingCheck() throws {
        try makeBundle("Contents/XPCServices/Locked.xpc")
        var source = Source([EntitlementCatalog.sandboxKey: .boolean(true)])
        source.readings["Locked.xpc"] = EntitlementsReading(
            entitlements: .absent(.accessRestricted(because: "The file could not be opened for reading.")),
            issue: "not readable")
        let inspection = try EntitlementsAnalyzer(source: source)
            .inspect(at: root, now: Date(timeIntervalSince1970: 0))
        var policy = EntitlementPolicy()
        policy.forbiddenEntitlements = [EntitlementCatalog.libraryValidationKey]
        let result = policy.evaluate(inspection, now: Date(timeIntervalSince1970: 0))
        XCTAssertFalse(result.passed)
        XCTAssertTrue(result.failures[0].actual.contains("could not be read"))
    }

    func testForbiddingADebugEntitlementNamesTheComponentThatCarriesIt() throws {
        try makeBundle("Contents/Library/LoginItems/Login.app")
        let inspection = try inspect([:], nested: ["Login.app": ["get-task-allow": .boolean(true)]])
        var policy = EntitlementPolicy()
        policy.forbidsDebugEntitlement = true
        let result = policy.evaluate(inspection, now: Date(timeIntervalSince1970: 0))
        XCTAssertFalse(result.passed)
        XCTAssertTrue(result.failures[0].actual.contains("Contents/Library/LoginItems/Login.app"))
    }

    // MARK: - Comparison

    func testComparisonReportsAddedRemovedAndChangedWithoutJudgement() throws {
        let before = try inspect([EntitlementCatalog.sandboxKey: .boolean(true),
                                  EntitlementCatalog.applicationGroupsKey: .array([.string("group.one")])])
        let after = try inspect([EntitlementCatalog.sandboxKey: .boolean(true),
                                 EntitlementCatalog.networkServerKey: .boolean(true),
                                 EntitlementCatalog.applicationGroupsKey:
                                    .array([.string("group.one"), .string("group.two")])])
        let comparison = EntitlementsComparison.between(before, after)
        XCTAssertTrue(comparison.hasDifferences)
        XCTAssertEqual(comparison.added.map(\.field), [EntitlementCatalog.networkServerKey])
        XCTAssertTrue(comparison.changed.contains { $0.field == EntitlementCatalog.applicationGroupsKey })
        let observation = try XCTUnwrap(comparison.observations.first)
        XCTAssertTrue(observation.evidence.contains("not whether it should have"))
        for word in ["worse", "regression", "dangerous"] {
            XCTAssertFalse(observation.evidence.lowercased().contains(word), word)
        }
    }

    func testTwoComponentsOfOneApplicationCanBeCompared() throws {
        try makeBundle("Contents/XPCServices/Helper.xpc")
        let inspection = try inspect(
            [EntitlementCatalog.sandboxKey: .boolean(true),
             EntitlementCatalog.networkClientKey: .boolean(true),
             EntitlementCatalog.applicationGroupsKey: .array([.string("group.one"), .string("group.two")])],
            nested: ["Helper.xpc": [EntitlementCatalog.sandboxKey: .boolean(true),
                                    EntitlementCatalog.applicationGroupsKey: .array([.string("group.one")])]])
        let main = try XCTUnwrap(inspection.main)
        let helper = try XCTUnwrap(inspection.component("Contents/XPCServices/Helper.xpc"))
        let comparison = EntitlementsComparison.between(main, helper, leftName: "Main App", rightName: "Helper")
        let groups = try XCTUnwrap(comparison.capabilityChanges.first { $0.field == "Application Groups" })
        XCTAssertEqual(groups.before, "2")
        XCTAssertEqual(groups.after, "1")
        XCTAssertEqual(groups.kind, .changed)
        XCTAssertTrue(comparison.capabilityChanges.contains { $0.field == "App Sandbox" && $0.kind == .unchanged })
        XCTAssertEqual(comparison.removed.map(\.field), [EntitlementCatalog.networkClientKey])
    }

    // MARK: - Export

    func testJSONExportCarriesBothTheInterpretationAndTheRawValue() throws {
        let inspection = try inspect([EntitlementCatalog.sandboxKey: .boolean(true),
                                      EntitlementCatalog.applicationGroupsKey: .array([.string("group.one")])])
        let json = try EntitlementsExport.json(inspection)
        XCTAssertTrue(json.contains(EntitlementsExport.schema))
        XCTAssertTrue(json.contains("\"displayName\" : \"App Sandbox\""))
        XCTAssertTrue(json.contains("\"key\" : \"\(EntitlementCatalog.sandboxKey)\""))
        XCTAssertTrue(json.contains("group.one"))
        // The note that keeps a machine reader from drawing the wrong conclusion.
        XCTAssertTrue(json.contains("not evidence of a granted permission"))
        let parsed = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        XCTAssertEqual(parsed?["schema"] as? String, EntitlementsExport.schema)
    }

    func testPlistExportNamesWhatItCouldNotWriteInsteadOfInventingIt() throws {
        let inspection = try inspect([EntitlementCatalog.sandboxKey: .boolean(true),
                                      "com.vendor.odd": .unknown("CFURLRef")])
        let plist = EntitlementsExport.plist(try XCTUnwrap(inspection.main))
        XCTAssertTrue(plist.contains("com.vendor.odd"))
        XCTAssertTrue(plist.contains("Omitted, value not readable"))
        XCTAssertTrue(plist.contains(EntitlementCatalog.sandboxKey))
    }

    func testMarkdownExportStatesThatThereIsNoScore() throws {
        let markdown = EntitlementsExport.markdown(try inspect([EntitlementCatalog.sandboxKey: .boolean(true)]))
        XCTAssertTrue(markdown.contains("Counts, not a score"))
        XCTAssertTrue(markdown.contains("not proof that the person using this Mac granted a permission"))
    }

    // MARK: - Command line

    func testTheCommandLineAcceptsTheEntitlementsSubject() throws {
        let command = try SignatureCommandLine.parse(["inspect", "App.app", "--entitlements", "--json"])
        guard case let .inspect(path, subject, format, _, _, _, _) = command else {
            return XCTFail("not an inspect command")
        }
        XCTAssertEqual(path, "App.app")
        XCTAssertEqual(subject, .entitlements)
        XCTAssertEqual(format, .json)
        XCTAssertTrue(SignatureCommandLine.needsEntitlements(command))
        XCTAssertFalse(SignatureCommandLine.needsSignature(command))
    }

    func testTheCommandLineCarriesEntitlementExpectations() throws {
        let command = try SignatureCommandLine.parse(
            ["verify", "App.app", "--all-sandboxed", "--no-network-server", "--library-validation",
             "--forbid-entitlement-anywhere", "com.apple.security.cs.debugger"])
        guard case let .verify(_, signature, _, entitlements, _) = command else {
            return XCTFail("not a verify command")
        }
        XCTAssertTrue(signature.isEmpty)
        XCTAssertTrue(entitlements.requiresSandboxEverywhere)
        XCTAssertTrue(entitlements.forbidsNetworkServer)
        XCTAssertTrue(entitlements.forbidsDisabledLibraryValidation)
        XCTAssertEqual(entitlements.forbiddenEntitlements, ["com.apple.security.cs.debugger"])
        XCTAssertTrue(SignatureCommandLine.needsEntitlements(command))
    }

    /// A flag's value is never the next flag, and a verify with only entitlement expectations is
    /// still a verify with expectations.
    func testEntitlementFlagsRefuseAFlagAsTheirValue() {
        XCTAssertThrowsError(try SignatureCommandLine.parse(
            ["verify", "App.app", "--forbid-entitlement-anywhere", "--all-sandboxed"])) { error in
            XCTAssertEqual(error as? SignatureCommandLine.ParseError,
                           .missingValue("--forbid-entitlement-anywhere"))
        }
    }

    // MARK: - The catalog itself

    /// Nothing in the knowledge base may read as a verdict. This is the rule that is easiest to
    /// break by accident while writing a hundred one-line explanations.
    func testNoCatalogEntryCallsACapabilityDangerous() {
        let forbidden = ["dangerous", "unsafe", "malware", "malicious", "suspicious", "vulnerability"]
        for definition in EntitlementCatalog.definitions {
            let text = (definition.meaning + " " + (definition.securityContext ?? "")).lowercased()
            for word in forbidden {
                XCTAssertFalse(text.contains(word), "\(definition.key) says \(word)")
            }
        }
    }

    /// Every key appears once. A duplicate would silently win the lookup and shadow the other.
    func testCatalogKeysAreUnique() {
        let keys = EntitlementCatalog.definitions.map(\.key)
        XCTAssertEqual(Set(keys).count, keys.count)
    }

    /// The keys the interpreter reaches for by name must all exist in the catalog, or a
    /// capability would be shown with an inferred name in the middle of an explained section.
    func testNamedKeysAllHaveDefinitions() {
        var named = [EntitlementCatalog.sandboxKey, EntitlementCatalog.inheritKey,
                     EntitlementCatalog.networkClientKey, EntitlementCatalog.networkServerKey,
                     EntitlementCatalog.applicationGroupsKey, EntitlementCatalog.keychainGroupsKey,
                     EntitlementCatalog.appleEventsKey, EntitlementCatalog.appleEventsExceptionKey,
                     EntitlementCatalog.teamIdentifierKey, EntitlementCatalog.libraryValidationKey,
                     EntitlementCatalog.jitKey, EntitlementCatalog.networkExtensionKey,
                     EntitlementCatalog.endpointSecurityKey, EntitlementCatalog.systemExtensionKey,
                     EntitlementCatalog.iCloudContainersKey, EntitlementCatalog.ubiquityContainersKey,
                     EntitlementCatalog.iCloudServicesKey, EntitlementCatalog.associatedDomainsKey]
        named += EntitlementCatalog.hardenedRuntimeKeys
        named += EntitlementCatalog.debugKeys
        named += EntitlementCatalog.applicationIdentifierKeys
        named += EntitlementCatalog.pushEnvironmentKeys
        named += EntitlementCatalog.fileAccessAreas.flatMap { [$0.readOnly, $0.readWrite] }
        named += EntitlementCatalog.deviceAreas.map(\.key)
        for key in named {
            XCTAssertNotNil(EntitlementCatalog.definition(for: key), key)
        }
    }

    /// Every definition must land in the category its own key implies, so a reader who filters
    /// by Network is not shown a subset of the network entitlements.
    func testHardenedRuntimeKeysAreAllInTheHardenedRuntimeCategory() {
        for key in EntitlementCatalog.hardenedRuntimeKeys {
            XCTAssertEqual(EntitlementCatalog.definition(for: key)?.category, .hardenedRuntime, key)
        }
    }
}
